// LensAdd.shader - what the sun does inside the lens (Cold Smoke src/09_post.js lensFlare L274-307 and sunVis L73-94):
// the glare veil, the 14-ray starburst, the slow-motion anamorphic streak and the beams, added to the finished scene
// (alpha pass, last: over every particle, before the film curve - where the original adds it). Driven by fx/Lens.lua.
//
// shading_model_particle_unlit + blend_add + hint_depth_texture keeps it in the alpha pass with the scene depth
// (SceneDepthCopy) on unit 1; blend_add of the particle model outputs ALBEDO * ALPHA (ALPHA = 1 here).
// The sun's visibility is worked out in vertex() (16 + 24 depth taps, the original's 1x1 pass) and handed to every
// pixel; the original eased it over frames (alpha 0.3) - see Lens.lua for what stands in for that.
shader_type spatial;
render_mode shading_model_particle_unlit, blend_add, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/lib/Globals.shaderinc"
#include "res://Shaders/lib/Common.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform sampler2D cloud_sun : hint_default_white, filter_nearest;     // sky/Clouds.lua: the cumulus in front of the sun (1x1)
uniform sampler2D spray_tau : hint_default_black;                     // thrown snow optical depth (x), from fx/Spray when it exists
uniform sampler2D vis_tex : hint_default_white, filter_nearest;         // fx/Lens.lua: the eased sun visibility (1x1, R disc, G open sky)

#include "res://Shaders/lib/PostFx.shaderinc"

uniform vec4 m_p;         // x rayBase * rays, y rayOcc * rays, z rayFall, w beam taps (12 .. 32; 0 = no beams)
uniform vec4 m_q;         // x flare (moon 0.55), y burst / (1 - bloom mix) (fx/Lens.lua), z slow 0..1, w speed 0..1
uniform vec4 m_v;         // x visibility override (< 0: use the depth taps), y 1 = read the eased vis_tex, z 1 = spray_tau bound, w spare
uniform vec4 m_g;         // x new ghosts (ghosts x 1.3, ghost c) / (1 - bloom mix), yzw spare

varying vec4 v_vis;       // x the sun's disc visibility (all terms), y open sky round it, z spray tau at the sun, w spare
varying vec4 v_pz;        // xy (A, B) of the depth mapping

// ---- the ghosts (09_post.js ghostDisc / ghost / lensGhosts, L248-272, ghost c): the sun's image thrown back and forth
// between the lens's own surfaces, strung along the line from the sun through the middle of the frame, each fringed
// like a rainbow and clipped to a cat's eye away from the axis. p: this pixel, a: the sun, both from the middle in
// picture heights.
float ghostDisc(vec2 p, vec2 a, float k, vec2 u, float r, float soft, float squ)
{
    vec2 q = p - a * k;
    float x = length(vec2(dot(q, u) * squ, q.x * u.y - q.y * u.x)) / r;
    return 1.0 - smoothstep(1.0 - soft, 1.0, x);
}
vec3 ghost(vec2 p, vec2 a, float k, float r, float dk, float soft, float cat)
{
    float la = max(length(a), 1e-4);
    vec2 u = a / la;
    float squ = 1.0 + cat * abs(k) * la;
    vec2 q = p - a * k;
    float rb = r + dk * la;
    if (dot(q, q) >= rb * rb) { return vec3(0.0); }
    return vec3(ghostDisc(p, a, k + dk, u, r, soft, squ), ghostDisc(p, a, k, u, r, soft, squ), ghostDisc(p, a, k - dk, u, r, soft, squ));
}
vec3 lensGhosts(vec2 uv)
{
    float asp = u_camBasis.y;
    vec2 p = (uv - vec2(0.5)) * vec2(asp, 1.0);
    vec2 a = (u_sunScr.xy - vec2(0.5)) * vec2(asp, 1.0);
    vec3 g = vec3(1.0, 0.86, 0.38) * ghost(p, a, 0.12, 0.04, 0.06, 0.7, 0.3) * 0.15;
    g += vec3(0.95, 0.62, 1.0) * ghost(p, a, -0.34, 0.1, 0.02, 0.5, 0.3) * 0.08;
    g += vec3(1.0, 0.95, 0.8) * ghost(p, a, -0.95, 0.04, 0.055, 0.8, 1.2) * 0.15;
    g += vec3(1.0, 0.7, 0.95) * ghost(p, a, -1.3, 0.22, 0.03, 0.9, 0.4) * 0.03;
    g += vec3(0.55, 1.0, 0.75) * ghost(p, a, 0.55, 0.022, 0.035, 0.7, 0.2) * 0.07;
    g += vec3(1.0, 0.55, 0.95) * ghost(p, a, 1.55, 0.11, 0.025, 0.45, 0.25) * 0.06;
    return u_sunCol.rgb * g;
}

void vertex()
{
    POSITION = vec4(VERTEX.x * 2.0, VERTEX.z * 2.0, 0.5, 1.0);
    vec2 pz = vec2(PROJECTION_MATRIX[2][2], PROJECTION_MATRIX[3][2]);
    float tau = textureLod(spray_tau, clamp(u_sunScr.xy, vec2(0.0), vec2(1.0)), 0.0).x;
    vec2 vw;
    float vis;
    if (m_v.y > 0.5)
    {
        vw = textureLod(vis_tex, vec2(0.5), 0.0).xy;          // eased; spray, cumulus and sunScr.z already in
        vis = vw.x;
    }
    else
    {
        vw = sunVisTaps(pz, u_res.xy);
        vis = vw.x * exp(-tau * 0.9) * textureLod(cloud_sun, vec2(0.5), 0.0).x;
    }
    if (m_v.x >= 0.0) { vis = m_v.x; }
    v_vis = vec4(vis * u_sunScr.z, vw.y, tau, 0.0);
    v_pz = vec4(pz, 0.0, 0.0);
}

void fragment()
{
    vec2 uv = SCREEN_UV;
    vec2 res = VIEWPORT_SIZE;
    float asp = u_camBasis.y;
    vec2 aspv = vec2(asp, 1.0);
    vec2 s = u_sunScr.xy;
    vec2 d = (uv - s) * aspv;
    float r = length(d);
    float vis = v_vis.x;
    vec3 sc = u_sunCol.rgb;

    // the veil of glare
    vec3 f = sc * (1.7 * exp(-r * 30.0) + 0.11 * exp(-r * 6.5) + 0.030 * exp(-r * 2.4));
    // starburst: thin rays, each with its own length
    if (m_q.y != 0.0)
    {
        float NR = 14.0;
        float a = atan(d.y, d.x) / 6.2832 * NR + 0.31;
        float k = floor(a + 0.5);
        float da = (a - k) * 6.2832 / NR;
        k = k - NR * floor(k / NR);
        float h = fract(sin(k * 91.7 + 3.1) * 43758.5);
        float len = 0.018 + 0.055 * h * h + 0.008 * sin(u_time.x * (0.7 + h) + k);
        float ray = exp(-sq(r * sin(da) / (0.0014 + 0.013 * r))) * exp(-r / max(len, 0.01));
        f += sc * ray * (1.15 * m_q.y);
    }
    f *= vis;
    // slow motion is shot through an anamorphic: a thin blue streak across the sun
    f += sc * vec3(0.40, 0.66, 1.0) * ((exp(-abs(d.y) * 150.0) + 0.3 * exp(-abs(d.y) * 36.0)) * exp(-abs(d.x) * 3.2) * 0.2 * m_q.z * vis);

    // beams: the glare the air throws back, cut into streaks by whatever stands in front of the sun. The original
    // sweeps a quarter-resolution sky mask twice toward the sun (12 taps each, the first weighted by closeness to the
    // sun); here one jittered sweep of the depth itself, the same weights.
    // TODO(port): if the jitter grain shows in motion, do the original's two quarter-resolution sweeps in an aux view
    // reading PostFx.depthTexture() (as SunVis does) and sample the result here.
    float fall = exp(-r * m_p.z);
    if (m_p.w > 0.5 && u_sunScr.z > 0.5 && fall > 0.004)
    {
        vec2 dir = s - uv;
        float jit = ign(FRAGCOORD.xy + 5.588238 * (u_origin.w - 64.0 * floor(u_origin.w / 64.0)));
        float ax = 0.0;
        float ay = 0.0;
        for (int i = 0; i < 32; i++)
        {
            if (float(i) < m_p.w)
            {
                float t = (float(i) + jit) / m_p.w;
                vec2 q = uv + dir * t;
                float m = 0.0;
                if (q.x > 0.0 && q.x < 1.0 && q.y > 0.0 && q.y < 1.0)
                {
                    m = isSky(depthAt(q, res), v_pz.xy) ? 1.0 : 0.0;
                    // (the curtain of thrown snow cuts the beams too: 09_post.js rayMask)
                    if (m_v.z > 0.5 && m > 0.0) { m *= exp(-textureLod(spray_tau, q, 0.0).x * 0.9); }
                }
                else { m = 1.0; }
                float g = exp(-length((q - s) * aspv) / 0.07);
                ax += m * g;
                ay += g;
            }
        }
        float beam = ax / max(ay, 1e-5);
        f += sc * vec3(1.0, 0.94, 0.84) * (beam * fall * (m_p.x + m_p.y * smoothstep(0.0, 0.45, 1.0 - v_vis.y)) * u_sunScr.z);
    }

    // the ghosts. The original lays them over the finished picture after its film curve (a veil of colour in
    // display light); here they go in before the engine's LUT. Where the curve is linear (sky, mid tones) adding
    // ghost x exposure after it equals adding ghost before it, so the scene-light amount is the original's divided
    // by the bloom-mix share the exposure carries (m_g.x); toward the shoulder (bright sunlit snow) they come out
    // fainter by the curve's slope. The LUT also saturates (1.22 x 1.1) what the original added after it: undone.
    // TODO(port): exact everywhere only with a post-LUT add (engine change: a hook after the LUT in the bloom combine).
    if (vis * m_g.x > 0.0005)
    {
        vec3 gh = lensGhosts(uv) * (m_g.x * vis);          // (x flare with the rest below)
        float gl = luma(gh);
        f += vec3(gl) + (gh - vec3(gl)) * (1.0 / 1.342);
    }

    // the blinkers at speed and in slow motion (09_post.js L502-503; the vignette itself is the engine's)
    vec2 c = uv - 0.5;
    float e2 = 3.0 * c.x * c.x + c.y * c.y;
    float blink = 1.0 - (0.15 * m_q.w + 0.12 * m_q.z) * smoothstep(0.35, 1.0, e2);
    ALBEDO = f * m_q.x * blink;
    ALPHA = 1.0;
}
