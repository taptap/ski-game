// The snow cloud from the camera (Cold Smoke src/10_spray.js PUFF_VS / PUFF_FS): every puff adds, order-independent,
// (tau, tau w vis, tau w zf, tau w) to a half-resolution RGBA16F buffer, w = exp(-zf 1.4) so the nearest lumps decide
// the cloud's visible surface. Drawn by the custom pass "sprayacc" (scripts/fx/SprayPasses.lua) right after the scene
// depth copy, so the soft occlusion reads THIS frame's full-resolution scene depth (unit 1), as the original does.
// Half-float guards kept: zf clamped to [-4.5, 8], w bounded (a hard landing must not overflow into a black hole).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D recs : filter_nearest, repeat_disable;
uniform sampler2D t_detail : filter_linear_mipmap, repeat_enable;
uniform highp sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec4 u_hx2 = vec4(0.75, 0.0, 0.06, 1.3);    // nearBlur, shutter / dt, streakMax, lens
uniform vec4 u_fc = vec4(0.0, 1.0, 1.0, 12288.0);   // face, grainy, enabled, ring size

varying vec2 v_uv;
varying vec4 v_d0;
varying vec4 v_d1;
varying vec4 v_d2;

void vertex() {
    vec4 clip = vec4(2.0, 2.0, 2.0, 1.0);
    vec2 uv = vec2(0.0);
    vec4 d0 = vec4(0.0);
    vec4 d1 = vec4(0.0);
    vec4 d2 = vec4(0.0);
    int idx = int(VERTEX.x + 0.5);
    if (float(idx) < u_fc.w && u_fc.z > 0.5) {
        mat4 vp = PROJECTION_MATRIX * VIEW_MATRIX;
        mat4 pvp = PROJECTION_MATRIX * u_prevView;
        vec4 a0 = recFetch(recs, idx, 0, 4);
        vec4 a1 = recFetch(recs, idx, 1, 4);
        vec4 a2 = recFetch(recs, idx, 2, 4);
        vec4 a3 = recFetch(recs, idx, 3, 4);
        a0.xyz += u_recOff.xyz;
        PuffS s = puffState(a0, a1, a2, a3);
        vec2 corner = VERTEX.yz;
        float seed = a1.w;
        vec3 pos = s.pos;
        float r = s.r;
        vec3 rel = pos - u_camPosO.xyz;
        float zc = dot(rel, u_camF.xyz);
        // it dissolves before it reaches the lens: the curtain is something to look at, not to be blinded by
        float lens = mix(u_hx2.w, 0.32, u_fc.x);
        float dens = s.dens * smoothstep(lens, lens * 3.0 + 0.7, zc);
        if (s.dens > 0.0 && zc >= 0.35 && dens >= 0.002) {
            vec2 sv = vec2(dot(s.sm, u_camR.xyz), dot(s.sm, u_camU.xyz));
            float sl = length(sv);
            vec2 ax = vec2(1.0, 0.0);
            if (sl > 1e-3) { ax = sv / sl; }
            float st0 = 1.0 + min(sl / r, 3.2);
            // the shutter: a lump two strides from the camera is a streak along the way it went past
            vec4 c0 = vp * vec4(oE(pos), 1.0);
            vec4 c1 = pvp * vec4(oE(pos - s.vel * u_misc.z), 1.0);
            vec2 mb = vec2(0.0);
            if (c0.w > 0.05 && c1.w > 0.05) { mb = (c0.xy / c0.w - c1.xy / c1.w) * vec2(u_camU.w, 1.0) * (0.5 * u_hx2.y); }
            float ml = length(mb);
            if (ml > u_hx2.z) { mb *= u_hx2.z / ml; }
            vec2 mw = mb * (zc * u_camR.w);
            vec2 sa = ax * (r * (st0 - 1.0));
            if (dot(sa, mw) < 0.0) { sa = -sa; }
            vec2 sc = sa + mw;
            float cl = length(sc);
            if (cl > 1e-4) { ax = sc / cl; }
            float rl = r + cl;
            // ...and it is far out of focus there: a wider, softer disc, so a handful close by run together into a veil
            float bw = u_hx2.x * pow(max(1.0 - zc / 4.0, 0.0), 1.2);
            float rc = 0.42 * zc * u_camR.w;
            float rb = min(sqrt(r * r + bw * bw), max(rc, r));
            float ra = min(sqrt(rl * rl + bw * bw), max(rc * 1.5, r * st0));
            float st = ra / rb;
            float blur = max(1.0 - (r * r) / (rb * rb), 1.0 - smoothstep(1.4, 2.8, zc));
            dens *= (r * r * st0) / (ra * rb);
            if (dens >= 0.0012) {
                vec2 off = ax * (corner.x * ra) + vec2(-ax.y, ax.x) * (corner.y * rb);
                clip = vp * vec4(oE(pos + u_camR.xyz * off.x + u_camU.xyz * off.y), 1.0);
                uv = corner;
                // sun reaching this puff: through terrain, trees and the skier (sun depth map, 4 taps), past the mountain...
                vec3 L = sunO();
                float vis = spraySunVis4(pos + L * (0.12 + r * 0.6), r * 0.6 + 0.05, 0.0015);
                // ...and through the rest of the curtain, taken at this corner so the shading runs smoothly across it
                vec3 wc = pos + u_camR.xyz * (off.x * 0.7) + u_camU.xyz * (off.y * 0.7);
                float ts = sprayTau(wc, r * 0.5);
                vis *= 0.58 * exp(-0.85 * ts) + 0.42 * exp(-0.16 * ts);
                d0 = vec4(dens / sqrt(st0), vis, zc, rb);
                d1 = vec4(fract(seed * 13.7), fract(seed * 29.3), seed * 6.2832 + s.t * (fract(seed * 5.3) - 0.5) * 0.9, pow(s.lf, 0.7));
                // feather the last of the card so no lump ever ends on a perfect arc, more the nearer it is
                d2 = vec4(a3.z, st, blur, mix(0.14, 1.0, 1.0 - smoothstep(3.0, 5.5, zc)));
            }
        }
    }
    POSITION = clip;
    v_uv = uv;
    v_d0 = d0;
    v_d1 = d1;
    v_d2 = d2;
}

// a lump of thrown snow built the way a cloud is: a soft round body, billowed outline, eroded where it is thin
vec4 puffShade(vec2 q, vec4 d0, vec4 d1, vec4 d2, float sz) {
    vec4 o = vec4(0.0);
    float dd = dot(q, q);
    if (dd < 1.0) {
        float k = 1.0 - dd;
        float e = d1.w;
        float ang = d1.z;
        float cs = cos(ang);
        float sn = sin(ang);
        vec2 qr = vec2(q.x * cs - q.y * sn, q.x * sn + q.y * cs);
        float n1 = texture(t_detail, qr * 0.30 + d1.xy).z;
        float bill = 1.0 - abs(n1 - 0.5) * 2.6;                    // ridged: round tops, creased between (cauliflower)
        vec2 lm = vec2(q.x * d2.y, q.y) * d0.w;                     // metres across the card
        float n2 = texture(t_detail, lm * 0.85 + d1.yx * 3.0).z;
        float F = k + (bill - 0.45) * (0.34 + 0.40 * e) + (n2 - 0.5) * 0.7;
        float dsh = smoothstep(0.02, 0.30 + 0.35 * e, F);
        // erosion: it bites only where the density is low, so the rim crumbles and the core is untouched
        float gn = 0.5;
        if (u_fc.y > 0.5) { gn = texture(t_detail, lm * 0.034 + d1.xy * 7.0).w; }
        float ek = (0.8 + 0.5 * e) * (1.0 - d2.z) * mix(0.6, 1.0, d2.x);
        float ee = sat((gn * 0.9 + n2 * 0.5) * (1.0 - dsh * dsh) * ek);
        float de = sat((dsh - ee) / max(1.0 - ee, 0.05));
        float m = mix(de * mix(0.55 + 0.45 * k, 0.40 + 0.60 * k, smoothstep(0.1, 0.5, e)) * smoothstep(0.0, d2.w, k), 1.5 * k * k, d2.z);
        float hh = d0.w * sqrt(k) + 0.02;
        float front = sat((sz - (d0.z - hh)) / (2.0 * hh));
        float tau = d0.x * m * front;
        // depth of this lump's near face, weighted so the nearest lumps decide the visible surface (bounded: half floats)
        float zf = clamp(d0.z - hh * (0.8 + 0.4 * bill) - u_dof.x, -4.5, 8.0);
        float w = exp(-max(zf, -1.5) * 1.4);
        o = vec4(tau, tau * w * d0.y, tau * w * zf, tau * w);
    }
    return o;
}

void fragment() {
    vec4 lz = linDepthCoef(INV_PROJECTION_MATRIX * vec4(0.0, 0.0, 0.0, 1.0), INV_PROJECTION_MATRIX * vec4(0.0, 0.0, 1.0, 1.0));
    float sz = linDepthFrom(texelFetch(depth_tex, ivec2(FRAGCOORD.xy) * 2, 0).r, lz);
    vec4 o = puffShade(v_uv, v_d0, v_d1, v_d2, sz);
    ALBEDO = o.rgb;
    ALPHA = o.a;
}
