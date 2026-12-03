// LensSnow.shader - snow on the glass that stays snow (Cold Smoke src/09_post.js lensSnow / snoCrumbs L381-434, the
// default 'lens b' / 'lsnow b') and the blinkers at speed and in slow motion (L500-503), drawn over the finished scene
// in the alpha pass (render order 252: after every particle, before LensAdd's flare). Driven by fx/Lens.lua.
//
// Premultiplied blend: out = ALBEDO + dst * (1 - ALPHA). With the blinker factor f and the snow's cover m:
//   ALBEDO = f * (m * snow + glint), ALPHA = 1 - f * (1 - m)   ->   out = f * (mix(dst, snow, m) + glint)
// which is the original's order (snow mixed in, darkened with everything else at the end).
// The snow is lit by "the scene's own glow behind it" (the original's bloom): glow_tex is a small copy of the
// screen made right after the screenread pass (fx/PostFx.lua inserts the copy into the render path).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/lib/Globals.shaderinc"
#include "res://Shaders/lib/Common.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform sampler2D cloud_sun : hint_default_white, filter_nearest;
uniform sampler2D spray_tau : hint_default_black;
uniform sampler2D glow_tex : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D vis_tex : hint_default_white, filter_nearest;         // fx/Lens.lua: the eased sun visibility (1x1, R disc, G open sky)

#include "res://Shaders/lib/PostFx.shaderinc"

uniform vec4 m_w;         // x wet (how much is left 0..1), y wetAge (s), z wetSeed, w spare
uniform vec4 m_wb;        // xy wetBias (from the side -1..1, from below 0..1), z wetNew (still snow 1..0), w spare
uniform vec4 m_ws;        // x wetBlow (log of the spread), y wetLook (1 = stays snow), zw wetC (uv the lens heads for)
uniform vec4 m_ls;        // lsnow b: x size 0.62, y cover 0.55, z softness 1, w spare
uniform vec4 m_q;         // x flare, y spare, z slow 0..1, w speed 0..1
uniform vec4 m_v;         // x visibility override (< 0: the depth taps), y debug: 1 = show the glow behind the glass, z 1 = eased vis_tex

varying vec4 v_vis;       // x the sun's visibility

struct Sno { float m; float g; float t; };

// how thickly the snow landed on each part of the glass (pc: picture heights): more on the side it came from, little
// straight in front of the skier
float wetDens(vec2 pc)
{
    float asp = u_camBasis.y;
    vec2 u = pc / vec2(asp, 1.0) * 2.0 - 1.0;
    vec2 k = pc - vec2(0.5 * asp, 0.64);
    return max(1.0 + 0.85 * m_wb.x * u.x + 0.4 * m_wb.y * u.y, 0.15) * (1.0 - 0.8 * exp(-dot(k, k) * 9.0));
}

Sno snoCrumbs(vec2 p, float n, float seed, float dens, vec2 life, float px)
{
    Sno o;
    o.m = 0.0; o.g = 0.0; o.t = 0.0;
    vec2 g = p * n;
    vec2 id = floor(g);
    vec2 f = g - id;
    vec3 h = hash33(vec3(id, seed + 3.0));
    vec3 k = hash33(vec3(id, seed + 41.0));
    // each crumb is torn away at its own moment as the snow goes, and shrinks toward it
    float s = smoothstep(0.0, 0.22, m_w.x - mix(life.x, life.y, k.x));
    if (s > 0.0 && h.z <= dens * wetDens((id + 0.5) / n))
    {
        float r0 = mix(0.12, 0.20, k.y * k.y) * m_ls.x;
        vec2 q = f - (vec2(2.2 * r0) + h.xy * (1.0 - 4.4 * r0));
        // a clot of snow: a core and four lumps of their own sizes thrown out round it
        float e = length(q * vec2(1.0, mix(0.8, 1.25, h.x))) / r0;
        for (int i = 0; i < 4; i++)
        {
            vec3 j = hash33(vec3(id, seed + 59.0 + float(i) * 13.0));
            float rl = r0 * mix(0.35, 0.80, j.z * j.z);
            e = min(e, length(q - (j.xy - 0.5) * r0 * 2.2) / rl);
        }
        e /= mix(0.35, 1.0, s);
        // the edge frays into grains; as soft as the lens is out of focus, never softer than a pixel or two
        vec2 fq = (p * n) * 7.0 + h.xy * 50.0;
        float fr = 0.55 * vnoise2(fq) + 0.30 * vnoise2(fq * 2.7 + 3.1) + 0.15 * vnoise2(fq * 7.3 + 1.7) - 0.5;
        float grain = hash21(floor(p * 900.0 + h.xy * 97.0));
        float ee = e + fr * 0.75 + (grain - 0.5) * 0.30 * smoothstep(0.6, 1.0, e);
        float soft = max(mix(0.08, 0.30, m_ls.z), px * n / r0 * 2.5);
        o.m = sstep(1.0 + soft, 1.0 - soft * 1.6, ee) * mix(0.55, 1.0, sstep(1.0, 0.35, ee)) * mix(0.80, 0.97, k.z) * min(s * 1.6, 1.0);
        // single crystals out in the fraying edge, and stood proud on the crumb: some catch the sun
        vec2 gc = floor(p * 220.0 + h.xy * 13.0);
        vec3 gh = hash33(vec3(gc, seed + 5.0));
        vec2 gd = fract(p * 220.0 + h.xy * 13.0) - (0.25 + 0.5 * gh.xy);
        float spec = sstep(0.30, 0.0, length(gd)) * step(0.82, gh.z) * sstep(1.45, 0.75, ee) * s;
        o.m = max(o.m, spec * 0.7);
        o.g = spec * step(0.93, gh.z);
        o.t = fr + 0.6 * (grain - 0.5) * sstep(0.9, 0.4, ee);
        o.m *= m_ls.y;
    }
    return o;
}

Sno lensSnow(vec2 uv, float pxh)
{
    float asp = u_camBasis.y;
    vec2 c = m_ws.zw * vec2(asp, 1.0);
    // undo the spreading: where this pixel's snow lay when it landed
    vec2 p1 = uv * vec2(asp, 1.0);
    vec2 dv = p1 - c;
    float rr = length(dv);
    vec2 p = c + dv * exp(-m_ws.x * (0.75 + 0.5 * rr));
    Sno a = snoCrumbs(p, 2.6, m_w.z, 0.75, vec2(0.03, 0.55), pxh);
    Sno b = snoCrumbs(p + vec2(0.29, 0.53), 7.0, m_w.z + 17.0, 0.45, vec2(0.15, 0.75), pxh);
    Sno o;
    o.m = 1.0 - (1.0 - a.m) * (1.0 - b.m);
    o.g = max(a.g, b.g);
    o.t = a.m > b.m ? a.t : b.t;
    return o;
}

// the glow behind the glass (stands in for the original's bloom: a wide soft average of the scene)
vec3 glowAt(vec2 uv)
{
    vec3 s = textureLod(glow_tex, uv, 0.0).rgb * 0.2;
    for (int i = 0; i < 8; i++)
    {
        float a = float(i) * 0.7854 + 0.39;
        vec2 o = vec2(cos(a) / u_camBasis.y, sin(a)) * 0.06;
        s += textureLod(glow_tex, clamp(uv + o, vec2(0.0), vec2(1.0)), 0.0).rgb * 0.1;
    }
    return s;
}

void vertex()
{
    POSITION = vec4(VERTEX.x * 2.0, VERTEX.z * 2.0, 0.5, 1.0);
    vec2 pz = vec2(PROJECTION_MATRIX[2][2], PROJECTION_MATRIX[3][2]);
    vec2 vw;
    float vis;
    if (m_v.z > 0.5)
    {
        vw = textureLod(vis_tex, vec2(0.5), 0.0).xy;
        vis = vw.x;
    }
    else
    {
        vw = sunVisTaps(pz, u_res.xy);
        float tau = textureLod(spray_tau, clamp(u_sunScr.xy, vec2(0.0), vec2(1.0)), 0.0).x;
        vis = vw.x * exp(-tau * 0.9) * textureLod(cloud_sun, vec2(0.5), 0.0).x;
    }
    if (m_v.x >= 0.0) { vis = m_v.x; }
    v_vis = vec4(vis * u_sunScr.z, vw.y, 0.0, 0.0);
}

void fragment()
{
    vec2 uv = SCREEN_UV;
    float asp = u_camBasis.y;
    float vis = v_vis.x;
    vec2 c = uv - 0.5;
    // the blinkers (the vignette itself is the engine's)
    float e2 = 3.0 * c.x * c.x + c.y * c.y;
    float fb = 1.0 - (0.15 * m_q.w + 0.12 * m_q.z) * smoothstep(0.35, 1.0, e2);

    float m = 0.0;
    vec3 snow = vec3(0.0);
    vec3 glint = vec3(0.0);
    if (m_w.x > 0.004 && m_ws.y > 0.0)
    {
        Sno sn = lensSnow(uv, 1.0 / max(VIEWPORT_SIZE.y, 1.0));
        if (sn.m > 0.0)
        {
            // lit by all that is in front of the lens: the scene's glow behind it, the sky, and the sun from in front
            float rs = length((u_sunScr.xy - uv) * vec2(asp, 1.0));
            vec3 bloom = glowAt(uv);
            float bl = luma(bloom);
            vec3 sc = max(mix(bloom, vec3(bl), 0.6) * 1.35, u_ambSky.rgb * 1.3 + u_sunCol.rgb * (vis * (0.18 + 0.6 * exp(-rs * 1.6))));
            m = sn.m * m_wb.z;
            snow = sc * (1.0 + 0.55 * sn.t);
            glint = u_sunCol.rgb * (sn.g * m_wb.z * vis * m_q.x * 1.2);
        }
    }
    if (m_v.y > 0.5) { m = 1.0; snow = glowAt(uv); glint = vec3(0.0); }
    ALBEDO = fb * (m * snow + glint);
    ALPHA = 1.0 - fb * (1.0 - m);
}
