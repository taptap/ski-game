// PostScreen.shader - the full-screen quad of the screenread pass (scripts/fx/PostFx.lua): Cold Smoke's camera motion
// blur (src/09_post.js pMB, L130-198) with the speed fringe of the composite (L452-457) folded into its taps, and the
// water beads on the glass (composite lensWet, L308-380, L445-471: what is left of the snow as it melts).
// The screenread pass runs after the opaque + alpha-tested scene and before the alpha pass (thrown snow, crystals,
// flakes ...), which is where the original blurs: particles streak themselves and are not smeared again.
// Depth: SceneDepthCopy on unit 1 (reverse-Z on D3D11). Engine space throughout (Globals.shaderinc).
shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/lib/Globals.shaderinc"
#include "res://Shaders/lib/Common.shaderinc"

uniform sampler2D screen_tex : hint_screen_texture;
uniform highp sampler2D depth_tex : hint_depth_texture;
uniform sampler2D cloud_sun : hint_default_white, filter_nearest;     // sky/Clouds.lua: the cumulus in front of the sun (1x1)
uniform sampler2D spray_tau : hint_default_black;                     // thrown snow optical depth (x)
uniform sampler2D glow_tex : hint_default_black, filter_linear, repeat_disable;   // last frame's 1/16 copy (PostFx glow)
uniform sampler2D vis_tex : hint_default_white, filter_nearest;         // fx/Lens.lua: the eased sun visibility (1x1, R disc, G open sky)

#include "res://Shaders/lib/PostFx.shaderinc"

uniform mat4 m_pv;        // the view matrix the last frame was drawn with, in this frame's engine space (origin shifts undone)
uniform vec4 m_p;         // x shutter / dt, y blurMax (picture heights), z blurFar, w 1 = taps by streak length (mbtap b)
uniform vec4 m_q;         // x blur on 0/1 (quality), y fringe (fringe x speed), z debug view (0 off, 1 depth, 2 speed), w spare
uniform vec4 m_rd;        // radial corners: xy radC (uv), z radial (picture heights at the corner), w radIn
uniform vec4 m_sc;        // xyz the skier's body ball centre (engine space), w 1 = present
uniform vec4 m_d0;        // a deer keeping pace (engine space), w size (0 = none)
uniform vec4 m_d1;
uniform vec4 m_k0;        // skis and poles: segment a.xyz .. b.xyz, a.w the half width kept sharp (0 = none)
uniform vec4 m_k1;
uniform vec4 m_k2;
uniform vec4 m_k3;
uniform vec4 m_k4;
uniform vec4 m_k5;
uniform vec4 m_k6;
uniform vec4 m_k7;
uniform vec4 m_w;         // water: x wet, y wetAge, z wetSeed, w wetLook (1 = snow stays snow: lens b)
uniform vec4 m_wb;        // xy wetBias, z wetNew, w flare
uniform vec4 m_wm;        // x 1 / (1 - engine bloom mix), y 1 = read the eased vis_tex, zw spare

varying vec4 v_pz;        // xy (A, B) of the depth mapping, zw spare
varying vec4 v_vis;       // x the sun's visibility (for the beads' light)

// ---- water on the glass (lens b: only what is left of the snow as it melts - few small beads, no runs)
struct Wet { vec2 d; vec2 f; float m; float e; float gl; };
Wet wetNone() { Wet w; w.d = vec2(0.0); w.f = vec2(0.0); w.m = 0.0; w.e = 0.0; w.gl = 0.0; return w; }
float wetDens(vec2 pc)
{
    float asp = u_camBasis.y;
    vec2 u = pc / vec2(asp, 1.0) * 2.0 - 1.0;
    vec2 k = pc - vec2(0.5 * asp, 0.64);
    return max(1.0 + 0.85 * m_wb.x * u.x + 0.4 * m_wb.y * u.y, 0.15) * (1.0 - 0.8 * exp(-dot(k, k) * 9.0));
}
// one bead, from where this pixel stands in it
Wet wetLens(vec2 nn, float r, float s, vec2 sd)
{
    Wet w = wetNone();
    float l = length(nn);
    if (l < 1.0)
    {
        w.m = sstep(1.0, 0.5, l) * s;
        w.d = nn * (-2.4 * r * w.m);
        w.f = nn * -0.42;
        w.e = (0.35 + 0.65 * max(-dot(nn, sd), 0.0)) * smoothstep(0.55, 0.85, l) * sstep(1.0, 0.86, l) * s;
        vec2 gp = nn + sd * 0.45;
        w.gl = exp(-dot(gp, gp) * 24.0) * s;
    }
    return w;
}
Wet wetBeads(vec2 p, float n, float seed, float dens, vec2 life, vec2 sd)
{
    vec2 g = p * n;
    vec2 id = floor(g);
    vec2 f = g - id;
    vec3 h = hash33(vec3(id, seed));
    vec3 k = hash33(vec3(id, seed + 31.0));
    float s = smoothstep(0.0, 0.28, m_w.x - mix(life.x, life.y, k.x));
    if (s <= 0.0 || h.z > dens * wetDens((id + 0.5) / n)) { return wetNone(); }
    float r0 = mix(0.07, 0.19, k.y * k.y) * mix(1.0, 0.6, u_skyP.w);
    vec2 q = f - (vec2(1.5 * r0) + h.xy * (1.0 - 3.0 * r0));
    float th = atan(q.y, q.x + 1e-6);
    float r = r0 * (0.4 + 0.6 * s) * (1.0 + 0.08 * sin(2.0 * th + k.z * 6.28) + 0.07 * sin(3.0 * th + h.x * 6.28) + 0.04 * sin(5.0 * th + h.y * 6.28));
    return wetLens(q / r, r / n, s, sd);
}
// TODO(port): wetRun (the beads that run down the glass) is left out: its density is 0.10 * (1 - wetLook) = 0 under
// the default lens b; port it with 09_post.js L352-369 if 'lens a' is ever offered.
Wet lensWet(vec2 uv)
{
    float asp = u_camBasis.y;
    vec2 p = uv * vec2(asp, 1.0);
    vec2 sd = normalize((u_sunScr.xy - uv) * vec2(asp, 1.0) + vec2(1e-4, 0.0));
    float k = mix(1.0, 0.3, m_w.w);
    Wet a = wetBeads(p, 4.5, m_w.z, 0.22 * k, vec2(0.02, 0.60), sd);
    Wet b = wetBeads(p + vec2(0.37, 0.19), 12.0, m_w.z + 7.0, 0.16 * k, vec2(0.30, 0.80), sd);
    Wet w;
    w.d = (a.d + b.d) / vec2(asp, 1.0);
    w.f = (a.f + b.f) / vec2(asp, 1.0);
    w.m = min(a.m + b.m, 1.0);
    w.e = a.e + b.e;
    w.gl = a.gl + 0.6 * b.gl;
    return w;
}

// anything else that keeps pace with the lens (a deer running alongside): 0 on it, 1 away from it
float rider(vec3 wp, vec4 c)
{
    if (c.w <= 0.0) { return 1.0; }
    return smoothstep(1.35 * c.w, 2.0 * c.w, length((wp - c.xyz) * vec3(1.0, 0.8, 1.0)));
}
// along a ski or a pole: 0 on it, 1 as far again out
float limb(vec3 wp, vec4 a, vec4 b)
{
    if (a.w <= 0.0) { return 1.0; }
    vec3 ab = b.xyz - a.xyz;
    float h = clamp(dot(wp - a.xyz, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);
    return smoothstep(a.w, 2.0 * a.w, length(wp - a.xyz - ab * h));
}
float keepAt(vec3 wp)
{
    float k = m_sc.w > 0.0 ? smoothstep(1.05, 1.6, length(wp - m_sc.xyz)) : 1.0;
    k *= rider(wp, m_d0) * rider(wp, m_d1);
    k *= limb(wp, m_k0, m_k1) * limb(wp, m_k2, m_k3) * limb(wp, m_k4, m_k5) * limb(wp, m_k6, m_k7);
    return k;
}
// a tap held to cap (exposed luminance) and greyed above it, by k (0: as it is)
vec3 tame(vec3 s, float ex, float k, float cap)
{
    float le = luma(s) * ex;
    if (le <= cap || k <= 0.0) { return s; }
    vec3 g = mix(s, vec3(luma(s)), k * smoothstep(cap, 3.0 * cap, le));
    return g * mix(1.0, cap / le, k);
}
// the scene at q, red and blue parted by `off` (the speed fringe) when it is worth a look
vec3 sceneAt(vec2 q, vec2 off, float on)
{
    vec3 c = textureLod(screen_tex, q, 0.0).rgb;
    if (on > 0.0)
    {
        c.r = textureLod(screen_tex, clamp(q - off, vec2(0.0), vec2(1.0)), 0.0).r;
        c.b = textureLod(screen_tex, clamp(q + off, vec2(0.0), vec2(1.0)), 0.0).b;
    }
    return c;
}

void vertex()
{
    // Models/Plane.mdl: x, z in [-0.5, 0.5] -> the whole picture
    POSITION = vec4(VERTEX.x * 2.0, VERTEX.z * 2.0, 0.5, 1.0);
    vec2 pz = vec2(PROJECTION_MATRIX[2][2], PROJECTION_MATRIX[3][2]);
    v_pz = vec4(pz, 0.0, 0.0);
    float vis = 0.0;
    if (m_w.x > 0.004)
    {
        if (m_wm.y > 0.5)
        {
            vis = textureLod(vis_tex, vec2(0.5), 0.0).x * u_sunScr.z;
        }
        else
        {
            vec2 vw = sunVisTaps(pz, u_res.xy);
            float tau = textureLod(spray_tau, clamp(u_sunScr.xy, vec2(0.0), vec2(1.0)), 0.0).x;
            vis = vw.x * exp(-tau * 0.9) * textureLod(cloud_sun, vec2(0.5), 0.0).x * u_sunScr.z;
        }
    }
    v_vis = vec4(vis, 0.0, 0.0, 0.0);
}

void fragment()
{
    vec2 res = VIEWPORT_SIZE;
    vec2 uv0 = SCREEN_UV;
    vec2 uv = uv0;
    // the water beads: a bead is a small strong lens far out of focus - the sharp picture is read a little way off
    // inside it, its inside is mostly glow (snow not yet melted is not water: wk)
    Wet wt = wetNone();
    if (m_w.x > 0.004)
    {
        wt = lensWet(uv0);
        float wk = 1.0 - m_wb.z;
        wt.d *= wk; wt.f *= wk; wt.m *= wk; wt.e *= wk; wt.gl *= wk;
        uv = clamp(uv0 + wt.d, vec2(0.0), vec2(1.0));
    }
    vec2 pz = v_pz.xy;
    float asp = u_camBasis.y;
    vec2 aspv = vec2(asp, 1.0);
    vec3 cR = (INV_VIEW_MATRIX * vec4(1.0, 0.0, 0.0, 0.0)).xyz;
    vec3 cU = (INV_VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz;
    vec3 cF = (INV_VIEW_MATRIX * vec4(0.0, 0.0, 1.0, 0.0)).xyz;
    vec3 cam = CAMERA_POSITION_WORLD;

    // the speed fringe: toward the sides red and blue part company (09_post.js L454-457)
    vec2 c = uv0 - 0.5;
    vec2 cp = c * aspv;
    vec2 off = c * (dot(cp, cp) / (0.25 * (asp * asp + 1.0)) * m_q.y);
    float fon = (m_q.y > 0.004 * 0.005 && length(off * res) > 0.25) ? 1.0 : 0.0;
    vec3 c0 = sceneAt(uv, off, fon);
    vec3 outc = c0;

    float z = zFromDepth(depthAt(uv, res), pz);
    vec3 wp = cam + screenRayUv(uv, cR, cU, cF) * z;
    vec2 vel = vec2(0.0);
    float lp = 0.0;
    if (m_q.x > 0.0)
    {
        vec4 pc = PROJECTION_MATRIX * (m_pv * vec4(wp, 1.0));
        float keep = keepAt(wp);
        vel = (uv - ndcToUv(pc.xy / max(abs(pc.w), 1e-6))) * m_p.x;
        vel *= keep * mix(1.0, m_p.z, smoothstep(150.0, 700.0, z)) * step(0.01, pc.w);
        // the corners drawn out toward where the lens is heading (edge b)
        if (m_rd.z > 0.0)
        {
            vec2 rc = (uv - m_rd.xy) * aspv;
            float e = smoothstep(m_rd.w, 1.414, length((uv - vec2(0.5)) * 2.0));
            float lr = m_rd.z * e * sqrt(e) * keep;
            float lv = length(vel * aspv);
            if (lr > lv) { vel += rc / (max(length(rc), 1e-4) * aspv) * (lr - lv); }
        }
        float len = length(vel * aspv);
        if (len > m_p.y) { vel *= m_p.y / len; }
        lp = min(len, m_p.y) * res.y;
        if (lp >= 0.8)
        {
            // white noise per frame (the interleaved-gradient pattern beats with the snow's ripples)
            float fr = u_origin.w - 64.0 * floor(u_origin.w / 64.0);
            float n = fract(sin(dot(FRAGCOORD.xy + vec2(fr * 7.31, fr * 3.17), vec2(12.9898, 78.233))) * 43758.5453);
            float ex = u_ambSky.w;
            float kk = smoothstep(5.0, 16.0, lp);
            float cap = max(1.15 * luma(c0), 1.2 * luma(u_sunCol.rgb + u_ambSky.rgb)) * ex;
            vec3 acc = tame(c0, ex, kk, cap) * 0.25;
            float ws = 0.25;
            float n0 = clamp(ceil(lp / 3.0), 9.0, 16.0);
            int nt = int(mix(n0, clamp(ceil(lp / 1.5) + 1.0, 2.0, n0), m_p.w));
            float nf = float(nt);
            for (int i = 0; i < 16; i++)
            {
                if (i < nt)
                {
                    vec2 q = clamp(uv + vel * ((float(i) + n) / nf - 0.5), vec2(0.0), vec2(1.0));
                    // what rides with the lens (the skier) leaves no streak on the ground behind it
                    float zq = zFromDepth(depthAt(q, res), pz);
                    vec3 wq = cam + screenRayUv(q, cR, cU, cF) * zq;
                    float w = keepAt(wq);
                    vec3 s = tame(sceneAt(q, off, fon), ex, kk, cap);
                    acc += s * w;
                    ws += w;
                }
            }
            outc = acc / ws;
        }
    }
    if (wt.m > 0.0)
    {
        float vis = v_vis.x;
        vec2 uvb = clamp(uv0 + wt.f, vec2(0.0), vec2(1.0));
        vec3 bloom = textureLod(glow_tex, uvb, 0.0).rgb;
        // (the engine adds its own 6 % of bloom over everything afterwards: only the bead's extra share here)
        outc = mix(outc, bloom, min(4.0 * wt.m * m_wm.x, 1.0));
        float rs = length((u_sunScr.xy - uv0) * aspv);
        outc = mix(outc, max(outc, u_ambSky.rgb * 1.2 + u_sunCol.rgb * (0.35 * vis)), m_wb.z * wt.m);
        // water gathers light, it does not stand in front of it: a bead is never darker than the picture it sits on
        float lo = luma(textureLod(screen_tex, uv0, 0.0).rgb);
        outc *= mix(1.0, max(1.0, lo / max(luma(outc), 1e-5)), wt.m);
        outc = outc * (1.0 + 0.45 * wt.e * (1.0 - m_wb.z) * (0.4 + 0.6 * vis))
             + u_sunCol.rgb * (vis * m_wb.w * (0.6 * wt.gl + wt.m * (0.015 + 0.14 * exp(-rs * 2.4))));
    }

    if (m_q.z > 0.5)
    {
        // debug views: 1 = view depth (0..50 m in R, 0..2 km in G), 2 = streak length (px / 40) and keep mask
        if (m_q.z < 1.5) { outc = vec3(z / 50.0, z / 2000.0, isSky(depthAt(uv, res), pz) ? 1.0 : 0.0); }
        else { outc = vec3(lp / 40.0, keepAt(wp), 0.0); }
    }
    ALBEDO = outc;
}
