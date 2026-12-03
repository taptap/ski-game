// Light in the air: the headlamp's beam in the thin ice haze over the slope after dark (and, in heavy snow, the sun's
// glow in it when a break lets the sun out). Port of Cold Smoke's src/15_shafts.js SHAFT_MARCH_FS (L46-L113).
// The original marches at half resolution, smooths and upsamples depth-aware; here one full-resolution full-screen
// quad does the march per pixel and adds the light (blend_add), so no offscreen target, blur or upsample is needed.
// u_sp = (march range m, 1 / haze scale height, HG g, sigma * gain); u_sq = (wisp noise offset (original frame,
// wrapped 256), wisp scale); u_sr = (wisp floor, wisp gain, lamp air (0 = no beam), sun march on 0/1).
// Sun march: every step reads the sun depth map (render/SunDepth.lua, lib/SkiShadow.shaderinc: shadowFast, bias
// 0.0006) times the mountain's shadow (station): the beams between the trees' and the skier's shadows.
shader_type spatial;
render_mode shading_model_particle_unlit, blend_add, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform vec4 u_sp;
uniform vec4 u_sq;
uniform vec4 u_sr;

const int LAMP_STEPS = 16;

void vertex()
{
    POSITION = vec4(VERTEX.y, VERTEX.z, 0.5, 1.0);
}

void fragment()
{
    float dz = texture(depth_tex, SCREEN_UV).r;
    vec4 vq = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
    float far = u_camBasis.w;
    float zf = vq.w > 1e-6 ? min(abs(vq.z / vq.w), far) : far;
    vec2 ndc = vec2(SCREEN_UV.x * 2.0 - 1.0, 1.0 - SCREEN_UV.y * 2.0);
    vec3 rv = vec3(ndc.x * u_camBasis.x * u_camBasis.y, ndc.y * u_camBasis.x, 1.0);
    float len = length(rv);
    vec3 d = normalize((INV_VIEW_MATRIX * vec4(rv, 0.0)).xyz);      // engine space
    vec3 cam = CAMERA_POSITION_WORLD;
    float tmax = min(zf * len, u_sp.x);
    float mu = dot(d, u_sunDir.xyz);
    float tanE = u_sunDir.y / max(length(u_sunDir.xz), 1e-3);
    // (the steps are offset per pixel by a pattern; held still with the trees' 'tgrain' b, u_lampDir.w = 1)
    float jit = ign(FRAGCOORD.xy + 5.588238 * (u_origin.w - 64.0 * floor(u_origin.w / 64.0)) * (1.0 - u_lampDir.w));
    vec3 air = vec3(0.0);
    if (u_sr.w > 0.5)
    {
        vec3 g0 = station(cam);
        // a ray that climbs out of the layer has nothing more to find up there: stop where it leaves
        float top = 4.6 / u_sp.y;
        float h0 = max(cam.y - g0.x, 0.0);
        float hE = cam.y + d.y * tmax - station(cam + d * tmax).x;
        if (hE > top) { tmax *= clamp((top - h0) / max(hE - h0, 1e-3), 0.02, 1.0); }
        float acc = 0.0;
        float t0 = 0.0;
        // steps crowd toward the camera (t = tmax u^2): beams are finest where they are nearest
        for (int k = 0; k < 6; k++)
        {
            float t1 = tmax * sq(float(k + 1) / 6.0);
            vec3 g1 = station(cam + d * t1);
            for (int i = 0; i < 4; i++)
            {
                float u = (float(k) + (float(i) + jit) * 0.25) / 6.0;
                float t = tmax * u * u;
                vec3 p = cam + d * t;
                vec3 g = mix(g0, g1, (t - t0) / max(t1 - t0, 1e-4));
                float hgt = max(p.y - g.x, 0.0);
                float mtn = smoothstep(-0.010, 0.022, tanE - g.y + hgt * g.z);
                float wn = tnoise3(oE(p) * u_sq.w + u_sq.xyz);
                float dens = exp(-hgt * u_sp.y) * (u_sr.x + u_sr.y * smoothstep(0.30, 0.78, wn));
                acc += sunShadowPointE(p, 0.0006) * mtn * dens * u;
            }
            g0 = g1;
            t0 = t1;
        }
        float ph = 0.86 * hg(mu, u_sp.z) + 0.14 * hg(mu, 0.35);
        air = u_sunCol.rgb * (SKI_PI * ph * u_sp.w * tmax * (2.0 / 24.0) * acc);
    }
    // after dark the same haze (and the fine snow falling through it) shows the beam of the headlamp. The steps are
    // spaced by the angle they subtend at the lamp: they crowd where its light is strongest
    if (u_lamp.w > 0.0 && u_sr.z > 0.0)
    {
        vec3 rel = u_lamp.xyz - cam;
        float tc = dot(rel, d);
        float D = sqrt(max(dot(rel, rel) - tc * tc, 0.0) + 30.0);
        // (heavy snow raises lampAir over 0.012: then, lamp at the lens, its first metres of air are thinned: a cone
        // ahead, not a ball)
        float nearL = sstep(2.6, 1.0, length(rel)) * sat(u_sr.z / 0.012 - 1.0);
        // (a lens in front of the skier with the lamp turned toward it: the march starts just past the lamp, so the
        // beam does not fog the figure)
        float tEnd = min(zf * len, 80.0);
        float facing = smoothstep(0.05, 0.45, dot(u_lampDir.xyz, -rel) / max(length(rel), 1e-3)) * smoothstep(1.2, 2.2, length(rel));
        float tS = min(facing * max(tc + 0.6, 0.0), tEnd);
        float th0 = atan(tS - tc, D);
        float th1 = atan(tEnd - tc, D);
        // (the original takes 6 jittered steps at half resolution and smooths them with a depth-aware 3x3 blur; at
        // full resolution without the blur 6 steps left a visible grain, so LAMP_STEPS steps with white-noise jitter,
        // and the ground under the ray interpolated between its two ends instead of read at every step)
        vec3 gA = station(cam + d * tS);
        vec3 gB = station(cam + d * tEnd);
        float jl = hashu(uint(FRAGCOORD.x) * 1973u + uint(FRAGCOORD.y) * 9277u + uint(u_origin.w) * 26699u);
        float a = 0.0;
        for (int i = 0; i < LAMP_STEPS; i++)
        {
            float t = tc + D * tan(mix(th0, th1, (float(i) + jl) / float(LAMP_STEPS)));
            vec3 p = cam + d * t;
            vec3 dl = p - u_lamp.xyz;
            float gy = mix(gA.x, gB.x, sat((t - tS) / max(tEnd - tS, 1e-3)));
            float hgt = max(p.y - gy, 0.0);
            float wn = tnoise3(oE(p) * (u_sq.w * 2.3) + u_sq.xyz * 2.3);
            a += lampCone(dot(dl, u_lampDir.xyz) / sqrt(max(dot(dl, dl), 1e-4))) * exp(-hgt * u_sp.y)
               * (0.55 + 0.9 * smoothstep(0.25, 0.80, wn)) * mix(1.0, smoothstep(1.0, 12.0, t), nearL);
        }
        air += vec3(1.0, 0.85, 0.64) * (u_lamp.w * u_sr.z * a * (th1 - th0) / (float(LAMP_STEPS) * D));
    }
    ALBEDO = air;
    ALPHA = 1.0;
}
