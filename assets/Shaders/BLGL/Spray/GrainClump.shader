// The clumps in thrown snow (Cold Smoke src/10b_grains.js CLUMP_VS / CLUMP_FS): a camera-facing card with a lumpy
// disc, smeared along its motion over the shutter, lit as a white solid (wrapped sun, sky and slope, light through the
// small ones against the sun), tumbling. Premultiplied. Alpha pass, renderorder 235.
// The original's six varyings are packed into four: the lamp's light and direction are worked out again in the
// fragment from the clump's position, and the per-pixel scene-depth test is the hardware depth test (the card is
// drawn at the clump's own depth; the original allowed 4 cm).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D recs : filter_nearest, repeat_disable;
uniform highp sampler2D spray_acc : filter_nearest, repeat_disable;
uniform vec4 u_kp = vec4(1.5, 8192.0, 1.0, 0.0);    // shutter, ring size, enabled, night
uniform vec4 u_kq = vec4(639.0, 359.0, 0.0, 0.0);   // half-res max x, y

varying vec4 v_a;      // uv (px along / across the streak), hl, R
varying vec4 v_b;      // rp, streak axis xy, tumble phase
varying vec4 v_c;      // coverage * fade * veil, sun visibility, seed, mu (view . sun)
varying vec4 v_d;      // size, render position (original frame)

void vertex() {
    vec4 clip = vec4(2.0, 2.0, 2.0, 1.0);
    vec4 va = vec4(0.0);
    vec4 vb = vec4(0.0);
    vec4 vc = vec4(0.0);
    vec4 vd = vec4(0.0);
    int idx = int(VERTEX.x + 0.5);
    if (float(idx) < u_kp.y && u_kp.z > 0.5) {
        vec4 a0 = recFetch(recs, idx, 0, 4);
        vec4 a1 = recFetch(recs, idx, 1, 4);
        vec4 a2 = recFetch(recs, idx, 2, 4);
        vec4 a3 = recFetch(recs, idx, 3, 4);
        a0.xyz += u_recOff.xyz;
        float t = u_camPosO.w - a0.w;
        if (t > 0.0 && t < a2.z) {
            mat4 vp = PROJECTION_MATRIX * VIEW_MATRIX;
            mat4 pvp = PROJECTION_MATRIX * u_prevView;
            float tau = a2.x;
            float size = a2.w;
            // the flight with a linear drag whose terminal speed is the clump's: a true arc (the CPU finds where it lands)
            vec3 vT = vec3(a3.x, -a2.y, a3.y);
            float ex = exp(-t / tau);
            vec3 pos = a0.xyz + (a1.xyz - vT) * (tau * (1.0 - ex)) + vT * t;
            vec3 vel = (a1.xyz - vT) * ex + vT;
            vec3 rel = pos - u_camPosO.xyz;
            float zv = dot(rel, u_camF.xyz);
            vec4 cp = vp * vec4(oE(pos), 1.0);
            vec2 ndc = cp.xy / max(cp.w, 1e-4);
            if (zv >= 0.45 && abs(ndc.x) <= 1.2 && abs(ndc.y) <= 1.2) {
                float sc = u_res.y / 1170.0;
                float rp = 0.5 * size * u_res.y / (2.0 * u_camR.w * zv);
                float coc = min(u_dof.y * abs(1.0 / u_dof.x - 1.0 / zv), u_dof.z) * sc;
                float R = sqrt(rp * rp + coc * coc + 0.3 * sc * sc);
                // where it was a shutter ago: a streak
                vec4 pp = pvp * vec4(oE(pos - vel * u_misc.z), 1.0);
                vec2 mv = vec2(0.0);
                if (pp.w > 0.05) { mv = (ndc - pp.xy / pp.w) * vec2(0.5, -0.5) * u_res.xy * (u_dof.w * u_kp.x / max(u_misc.z, 0.004)); }
                float ml = length(mv);
                vec2 ax = vec2(1.0, 0.0);
                if (ml > 0.3) { ax = mv / ml; } else { ml = 0.0; }
                ml = min(ml, 0.1 * u_res.y);
                float hl = ml * 0.5;
                vec2 corner = VERTEX.yz;
                vec2 lp = corner * vec2(hl + R * 1.15 + 1.5, R * 1.15 + 1.5);
                vec2 opx = ax * lp.x + vec2(-ax.y, ax.x) * lp.y;
                clip = vec4((ndc + opx * vec2(2.0, -2.0) * u_res.zw) * cp.w, cp.z, cp.w);
                // behind the thick of the cloud it is lost; in the thin of it, veiled
                ivec2 hp = clamp(ivec2((vec2(ndc.x, -ndc.y) * 0.5 + 0.5) * u_res.xy * 0.5), ivec2(0, 0), ivec2(u_kq.xy));
                vec4 oc = clamp(texelFetch(spray_acc, hp, 0), vec4(-30000.0), vec4(30000.0));
                float Tv = 1.0;
                if (oc.x > 0.001 && oc.w > 1e-7) {
                    float zn = oc.z / oc.w + u_dof.x;
                    Tv = exp(-0.45 * oc.x * smoothstep(zn - 0.1, zn + 1.2, zv));
                }
                float ts = sprayTau(pos, 0.05);
                float vis = spraySunVis(pos, 0.002) * (0.58 * exp(-0.85 * ts) + 0.42 * exp(-0.16 * ts));
                // a smeared or blurred lump covers less of each pixel it is spread over
                float cov = min(1.0, (rp * rp + 0.3 * sc * sc) / (R * R)) / (1.0 + 0.9 * hl / R);
                // (one within a stride or two of the lens is a blur crossing the picture in a frame)
                float fade = smoothstep(0.0, 0.025, t) * smoothstep(0.9, 2.4, zv);
                va = vec4(lp, hl, R);
                vb = vec4(rp, ax, a1.w * 6.2832 + t * a3.z);
                vc = vec4(cov * fade * Tv, vis, a1.w, dot(normalize(rel), sunO()));
                vd = vec4(size, pos);
            }
        }
    }
    POSITION = clip;
    v_a = va;
    v_b = vb;
    v_c = vc;
    v_d = vd;
}

vec3 twiLightO(vec3 N) {
    vec3 L = sunO();
    vec2 h = normalize(L.xz + vec2(1e-5, 0.0));
    float g = sat(dot(N, vec3(h.x * 0.97, 0.24, h.y * 0.97)) * 0.5 + 0.5);
    return u_twi.rgb * (g * g * g);
}

vec4 clumpShade(vec4 a, vec4 b, vec4 c, vec4 d) {
    vec4 o = vec4(0.0);
    float hl = a.z;
    float R = a.w;
    float rp = b.x;
    // the nearest point of the streak, in units of the drawn radius
    vec2 q = vec2(a.x - clamp(a.x, -hl, hl), a.y) / max(R, 1e-4);
    float r = length(q);
    if (r <= 1.2 && R > 0.0) {
        // back to the axes of the screen (x right, y down)
        vec2 ax = b.yz;
        vec2 s = vec2(ax.x * q.x - ax.y * q.y, ax.y * q.x + ax.x * q.y);
        // a lump, not a ball: its outline goes in and out, and turns as it tumbles (blurred, the detail goes)
        float sd = c.z * 40.0;
        float ph = b.w;
        float th = atan(s.y, s.x);
        float sharp = rp / R;
        float rim0 = 0.80 + 0.11 * sin(2.0 * th + ph + sd) + 0.08 * sin(3.0 * th - 1.3 * ph + sd * 1.7) + 0.05 * sin(5.0 * th + 2.1 * ph + sd * 2.3);
        float rim = mix(0.92, rim0, sharp);
        float w = max(1.4 / R, 1.0 - sharp);
        float al = sstep(rim + 0.5 * w, rim - 0.5 * w, r);
        if (al >= 0.003) {
            // its normal: a ball's, bent by a few knobs that turn with it
            vec2 nxy = vec2(s.x, -s.y) / rim;
            nxy += 0.22 * vec2(sin(s.x * 5.0 + ph * 1.3 + sd), cos(s.y * 4.0 - ph + sd * 0.7)) * sharp;
            float l2 = dot(nxy, nxy);
            if (l2 > 0.97) { nxy *= sqrt(0.97 / l2); }
            float nz = sqrt(max(1.0 - dot(nxy, nxy), 0.0));
            vec3 N = normalize(u_camR.xyz * nxy.x + u_camU.xyz * nxy.y - u_camF.xyz * nz);
            // lit as the snow it came from: the sun on the side that faces it, the sky, the slope from below, the lamp
            vec3 L = sunO();
            float wrap = sat((dot(N, L) + 0.2) / 1.2);
            vec3 amb = u_ambSky.rgb * (1.3 + 0.8 * N.y) + u_ambGnd.rgb * (0.50 - 0.45 * N.y) + twiLightO(N);
            vec3 col = 0.9 * (u_sunCol.rgb * (wrap * c.y) + amb);
            vec3 ll = lampLightO(d.yzw);
            vec3 Ld = vec3(0.0, 1.0, 0.0);
            if (u_lamp.w > 0.0) { Ld = normalize(oE(u_lamp.xyz) - d.yzw); }
            col += ll * (0.9 * sat(dot(N, Ld)) + 0.1);
            // light gets into it and out again: against the sun its edge glows, its shaded side is lit a little
            float mu = c.w;
            col += u_sunCol.rgb * (c.y * (0.18 + 0.55 * sat(mu) * pow(1.0 - nz, 2.0) + 0.25 * hg(mu, 0.5) * 12.566 * 0.12));
            // (a crumb a centimetre across is thin enough that the sun comes through it whole)
            float thin = 1.0 - 0.7 * smoothstep(0.012, 0.07, d.x);
            col += u_sunCol.rgb * (c.y * thin * 2.6 * pow(sat(mu), 2.0));
            // (no two alike)
            col *= 0.7 + 0.6 * fract(c.z * 23.7);
            // (by night a clump is as faint as the veil it flies in unless the lamp has it)
            al *= c.x * mix(1.0, sat(0.25 + luma(ll) * 8.0), u_kp.w);
            o = vec4(col * al, al);
        }
    }
    return o;
}

void fragment() {
    vec4 o = clumpShade(v_a, v_b, v_c, v_d);
    ALBEDO = o.rgb;
    ALPHA = o.a;
}
