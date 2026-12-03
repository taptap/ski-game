// The glare of a lantern's flame: what the lens and the frosty air make of a small, very bright source. Port of Cold
// Smoke src/14b_gates.js GLARE_VS / GLARE_FS: a quad drawn straight in clip space (POSITION), core never smaller than
// a pixel, additive. One StaticModel per lit lantern (scripts/trees/Gates.lua), corner = VERTEX_ID % 4.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

#include "res://Shaders/BLGL/Trees/GateCommon.shaderinc"

instance uniform vec4 g0 = vec4(0.0);   // the flame (original render frame), lantern on
instance uniform vec4 g1 = vec4(0.5, 1.0, 0.0, 0.0);   // own number, scale

varying vec4 v_uv;
varying vec4 v_ex;
varying vec4 v_wp;

void vertex()
{
    float idx = mod(float(VERTEX_ID), 4.0);
    vec2 corner = vec2(mod(idx, 2.0), floor(idx * 0.5)) * 2.0 - 1.0;
    vec3 camE = CAMERA_POSITION_WORLD;
    vec3 c = toEngine(g0.xyz);
    float d = length(camE - c);
    c.y = c.y + max(0.0, 4.0 * u_camBasis.x * u_res.w * d - 0.10);
    vec3 toC = camE - c;
    float pull = min(0.20 + 0.05 * max(d - 4.0, 0.0), 0.5 * d);
    vec4 cp = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(c + toC * (pull / max(d, 0.25)), 1.0));
    float rw = 0.85 / (max(d, 0.1) * u_camBasis.x);
    float r = max(rw, 0.072);
    POSITION = vec4(cp.x + corner.x * r / u_camBasis.y * cp.w, cp.y + corner.y * r * cp.w, cp.z, cp.w);
    v_uv = vec4(corner, 0.0, 0.0);
    v_ex = vec4(g0.w * flameK(g1.x) * g1.y, rw / r, r * 0.5 * u_res.y, g1.x);
    v_wp = vec4(c, 0.0);
}

void fragment()
{
    float d = length(v_uv.xy);
    if (d >= 1.0) { discard; }
    float s = v_ex.y;
    float rpx = v_ex.z;
    float F = sq(s * rpx);
    float cw = max(0.026 * s, 1.15 / rpx);
    float core = exp(-sq(d / cw)) * min(14.0, F);
    float aur = min(0.60, 0.22 * sqrt(F)) * exp(-d * rpx / (0.008 * u_res.y));
    float dw = min(d / s, 1.0);
    float halo = exp(-dw * 5.5) * sq(1.0 - dw);
    float an = atan(v_uv.y, v_uv.x) / 6.2832 * 14.0 + 0.31;
    float da = (an - floor(an + 0.5)) * 0.4488;
    float ray = exp(-sq(dw * sin(da) / (0.004 + 0.02 * dw))) * exp(-dw * 10.0) * (1.0 - dw) * s * s;
    vec3 col = (vec3(1.0, 0.82, 0.55) * core + lantCol() * (aur + halo * 0.34 + ray * 0.8)) * v_ex.x;
    ALBEDO = col * (1.0 - fogAmount(v_wp.xyz, CAMERA_POSITION_WORLD)) * sq(1.0 - d * d);
}
