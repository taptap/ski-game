// Drift along the ground: wisps a hand high in a box that rides ahead of the lens, carried with the air, thick only in
// streams that wander across the slope and break up, and only where a gust is passing. Port of Cold Smoke's
// src/11b_wind.js GROUND_VS (L281-L323) + WISP_FS, premultiplied; the ground under each wisp from the terrain's level-1
// heights (10_spray.js GROUND_SSL groundH over Terrain.heightBinding(1)).
// u_g = (box, carried x, carried z (original frame, mod 65536), amount); u_d = (wind direction x, z (original frame),
// speed, gust key of the render-space origin); u_o = (origin mod 65536 x, z, the wind's mean bearing x, z);
// u_hx = heightBinding(1).xf; u_hc = (atlas column, HREF_SLOPE, on 0/1, -).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"
#include "res://Shaders/BLGL/Air/AirWind.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform sampler2D air_h : filter_nearest, repeat_disable;
uniform vec4 u_g;
uniform vec4 u_d;
uniform vec4 u_o;
uniform vec4 u_hx;
uniform vec4 u_hc;
uniform vec4 u_dbg;   // dev: x = 1 draws every wisp opaque red (scripts/dev/fx/air/RunAir.lua dbgGround)

varying vec4 v_uv;
varying vec4 v_c;
varying vec4 v_z;

float hTexel(ivec2 t) { return texelFetch(air_h, ivec2(int(u_hc.x), 0) + (t & ivec2(255)), 0).x; }

// ground height under an original-frame render-space point (x, z)
float groundH(vec2 pxz)
{
    float r = 0.0;
    if (u_hc.z > 0.5)
    {
        vec2 g = pxz * u_hx.x + u_hx.yz;
        vec2 c0 = floor(g);
        vec2 f = g - c0;
        ivec2 i0 = ivec2(c0);
        float h00 = hTexel(i0);
        float h10 = hTexel(i0 + ivec2(1, 0));
        float h01 = hTexel(i0 + ivec2(0, 1));
        float h11 = hTexel(i0 + ivec2(1, 1));
        r = mix(mix(h00, h10, f.x), mix(h01, h11, f.x), f.y) + u_hc.y * pxz.y + u_hx.w;
    }
    else
    {
        r = -1e4;
    }
    return r;
}

void vertex()
{
    POSITION = vec4(2.0, 2.0, 2.0, 1.0);
    v_uv = vec4(0.0);
    v_c = vec4(0.0);
    v_z = vec4(0.0);
    vec3 cam = CAMERA_POSITION_WORLD;
    vec3 fwd = normalize(INV_VIEW_MATRIX[2].xyz);
    float Wb = u_g.x;
    uint id = uint(VERTEX.x + 0.5);
    vec3 h = hashu3(id * 3u + 51u);
    vec3 h2 = hashu3(id * 3u + 2087u);
    float wk = 0.8 + 0.4 * h2.x;
    vec3 ctr = oE(cam + fwd * (0.32 * Wb));
    vec2 q = h.xy * Wb + u_g.yz * wk;
    vec2 rel = (fract((q - ctr.xz - u_o.xy) / Wb + 0.5) - 0.5) * Wb;
    vec2 pxz = ctr.xz + rel;
    float edge = max(abs(rel.x), abs(rel.y)) / Wb;
    // the streams: ribbons across the mean wind that wander and wriggle as the air carries them, broken into lengths
    vec2 pa = pxz + u_o.xy - u_g.yz * wk;
    float al = dot(pa, u_o.zw);
    float ac = u_o.z * pa.y - u_o.w * pa.x;
    float tm = u_time.x;
    float sn = sin(ac * 2.6 + 2.4 * sin(al * 0.09 + tm * 0.23) + 1.2 * sin(al * 0.23 - tm * 0.41 + ac * 0.3));
    float brk = smoothstep(-0.2, 0.6, sin(al * 0.045 + ac * 0.11 + 1.7) + 0.6 * sin(al * 0.13 - ac * 0.05 - tm * 0.15));
    float strm = smoothstep(0.35, 0.92, sn) * brk;
    float gu = gustAt(tm, u_d.w + dot(pxz, u_d.xy) * 0.06);
    float dens = u_g.w * strm * (0.12 + 0.88 * smoothstep(0.35, 0.78, gu)) * sstep(0.5, 0.38, edge) * (0.4 + 0.6 * h2.z) * 2.6;
    float gy = groundH(pxz);
    float hh = 0.03 + 0.20 * h.z * h.z;
    vec3 pos = oE(vec3(pxz.x, gy + hh, pxz.y));
    vec3 rp = pos - cam;
    float zv = dot(rp, fwd);
    float dist = length(rp);
    dens *= smoothstep(1.5, 5.0, zv);
    dens = max(dens, u_dbg.x);
    if (dens >= 0.002 && zv >= 0.5)
    {
        vec2 corner = VERTEX.yz;
        vec3 V = rp / dist;
        vec3 dw = oE(vec3(u_d.x, 0.0, u_d.y));
        vec3 ax = dw - V * dot(dw, V);
        float axl = length(ax);
        if (axl < 0.08) { ax = normalize(cross(vec3(0.0, 1.0, 0.0), V)); } else { ax = ax / axl; }
        vec3 ay = normalize(cross(V, ax));
        // long and low: one to three metres along the wind, a hand or two high; the higher ones longer and thinner
        float ry = 0.05 + 0.10 * h2.y + hh * 0.4;
        float rx = 0.8 + 1.8 * h.z + 0.6 * h2.y;
        float px = zv * u_camBasis.x * 2.0 * u_res.w;
        float ryp = max(ry, px * 1.5);
        vec3 wp = pos + ax * (corner.x * rx) + ay * (corner.y * ryp);
        POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
        v_uv = vec4(corner, fract(h2.x * 13.1), fract(h.x * 29.7));
        vec3 col = windLight(pos, V, 2.2);
        col = applyFog(col, pos, cam);
        v_c = vec4(col, min(dens, 0.5) * min(1.0, ry / ryp));
        if (u_dbg.x > 0.5) { v_c = vec4(1.0, 0.0, 0.0, 1.0); }
        v_z = vec4(zv, 0.18, rx / max(ryp, 0.01), 1.0);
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
