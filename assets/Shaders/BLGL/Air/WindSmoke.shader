// Smoke off the crests: a wisp of a streamer, a soft card stretched along the way it goes, fibres running the same
// way. Port of Cold Smoke's src/11b_wind.js PLUME_VS (L226-L256) + WISP_FS (L327-L342), premultiplied.
// Mesh: scripts/fx/Air.lua's shared quad mesh; quad number = j * PS + i (streamer j, wisp i).
// u_p = (wisps per streamer PS, plume variant (b = 1), PS0 / PS (thicker wisps on a lower quality), -).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"
#include "res://Shaders/BLGL/Air/AirWind.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform vec4 u_p;

varying vec4 v_uv;
varying vec4 v_c;
varying vec4 v_z;

void vertex()
{
    POSITION = vec4(2.0, 2.0, 2.0, 1.0);
    v_uv = vec4(0.0);
    v_c = vec4(0.0);
    v_z = vec4(0.0);
    uint PS = uint(u_p.x + 0.5);
    uint iid = uint(VERTEX.x + 0.5);
    uint j = iid / PS;
    uint i = iid - j * PS;
    Plume P = plumeAt(j, i, 1u, u_p.y, u_time.x);
    vec3 cam = CAMERA_POSITION_WORLD;
    vec3 fwd = normalize(INV_VIEW_MATRIX[2].xyz);
    vec3 rel = P.pos - cam;
    float zv = dot(rel, fwd);
    float dist = length(rel);
    float s = P.s;
    // thin: what makes it read is the many wisps over each other, each one hardly there
    float dens = P.str * P.em * smoothstep(0.0, 0.07, s) * pow(1.0 - s, 1.4) * 3.6 * max(u_p.z, 1.0)
               * (0.55 + 0.9 * P.seed) * smoothstep(2.0, 6.0, zv);
    if (P.ok > 0.5 && zv >= 0.5 && dens >= 0.002)
    {
        vec2 corner = VERTEX.yz;
        vec3 V = rel / dist;
        vec3 ax = P.dir - V * dot(P.dir, V);
        float axl = length(ax);
        if (axl < 0.05) { ax = normalize(cross(vec3(0.0, 1.0, 0.0), V)); } else { ax = ax / axl; }
        vec3 ay = normalize(cross(V, ax));
        // (never smaller than about a pixel and a half across)
        float px = zv * u_camBasis.x * 2.0 * u_res.w;
        float r0 = P.L * mix(0.009 + 0.036 * s, 0.016 + 0.060 * s, u_p.y) * (0.6 + 0.8 * fract(P.seed * 7.3));
        float r = max(r0, px * 1.5);
        float st = 3.0 + 4.0 * s;
        vec3 wp = P.pos + ax * (corner.x * r * st) + ay * (corner.y * r);
        POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
        v_uv = vec4(corner, fract(P.seed * 13.1), fract(P.seed * 29.7));
        vec3 col = windLight(P.pos, V, 1.0);
        // (b: snow dust scatters every colour alike: toward white)
        col = mix(col, vec3(luma(col)) * vec3(1.04, 1.0, 0.97), 0.55 * u_p.y);
        col = applyFog(col, P.pos, cam);
        v_c = vec4(col, min(dens, 0.55) * min(1.0, sq(r0 / r)) * mix(1.0, 0.75, fogAmount(P.pos, cam)));
        v_z = vec4(zv, r * 0.9, st, 0.0);
    }
}

void fragment()
{
    float dz = texture(depth_tex, SCREEN_UV).r;
    vec4 vq = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
    float sz = vq.w > 1e-6 ? min(abs(vq.z / vq.w), u_camBasis.w) : u_camBasis.w;
    vec4 o = wispShade(v_uv, v_c, v_z, sz);
    ALBEDO = o.rgb;
    ALPHA = o.a;
}
