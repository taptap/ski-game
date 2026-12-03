// Blue marking dye sprayed across a jump's takeoff and landing: port of Cold Smoke src/14b_gates.js sheetVS + DYE_FS.
// A sheet cut from the terrain's 0.5 m grid (scripts/trees/Gates.lua), multiplied over the snow; node at the jump's
// anchor (engine render space), positions in the original frame relative to it.
// Vertex data: POSITION, NORMAL = st.xyz (along the stroke, across it, its length), UV = (st.w width, sd.x which stroke),
// UV2 = (sd.y 1 = a line down the hill, sd.z strength).
shader_type spatial;
render_mode unshaded, blend_mul, depth_draw_never, cull_disabled;

#include "res://Shaders/BLGL/Trees/GateCommon.shaderinc"

uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;

instance uniform vec4 u_off = vec4(0.0);   // anchor (original render frame), w: fade x dye
instance uniform vec4 u_p = vec4(0.0);     // x night (0..1), zw the terrain's lift round the skier (D, deep)
instance uniform vec4 u_l0 = vec4(0.0, -10000.0, 0.0, 0.0);   // the four lanterns nearest (render frame, strength)
instance uniform vec4 u_l1 = vec4(0.0, -10000.0, 0.0, 0.0);
instance uniform vec4 u_l2 = vec4(0.0, -10000.0, 0.0, 0.0);
instance uniform vec4 u_l3 = vec4(0.0, -10000.0, 0.0, 0.0);

varying vec4 v_st;
varying vec4 v_sd;

void vertex()
{
    vec3 wp = VERTEX + u_off.xyz;
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    float d = length(camO - wp);
    // (beyond the terrain's finest ring the drawn snow is coarser: the sheet rides a little higher the farther off)
    wp.y = wp.y + 0.004 + 0.00002 * d * d;
    // (round the skier the drawn snow is raised by the depth the skis ride at: the sheet goes up with it)
    vec3 pl = vec3(u_player.x, u_player.y, -u_player.z);
    wp.y = wp.y + u_p.z * smoothstep(mix(2.15, 7.5, u_p.w), mix(1.0, 3.0, u_p.w), length(wp.xz - pl.xz));
    // (and a little toward the lens, as the original's clip-z offset, so the snow never cuts through it)
    wp += normalize(camO - wp) * min(0.012 + 0.0002 * d * d, 0.5 * d);
    vec3 rel = wp - u_off.xyz;
    VERTEX = vec3(rel.x, rel.y, -rel.z);
    v_st = vec4(NORMAL, UV.x);
    v_sd = vec4(UV.y, UV2.x, UV2.y, 0.0);
}

float lantE(vec4 l, vec3 wp) { vec3 d = l.xyz - wp; return l.w * GATE_LI * 0.62 / (dot(d, d) + 0.03); }

void fragment()
{
    vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    float p = v_st.x;
    float q = v_st.y;
    float len = v_st.z;
    float sd = v_sd.x;
    vec4 n0 = texture(tDetail, vec2(p * 0.027 + sd * 7.3, sd * 3.1 + 0.2));
    vec4 n1 = texture(tDetail, vec2(p * 0.11 + sd * 3.7, sd * 5.3 + 0.6));
    float c = ((n0.z - 0.5) * 0.85 + (n1.z - 0.5) * 0.16) * mix(1.0, 0.4, v_sd.y);
    float fp = abs(dFdx(q)) + abs(dFdy(q));
    float wt = v_st.w * (0.74 + 0.52 * n1.x) * mix(1.0, 0.55 + 0.45 * smoothstep(-0.5, 0.5, p / len), v_sd.y);
    float w = max(wt, fp * max(1.8, 0.0034 * u_res.y));
    float cov = 0.55 + 0.45 * sat(wt / w);
    vec4 fine = texture(tDetail, vec2(p, q) * 0.83 + sd);
    vec4 grain = texture(tDetail, vec2(p, q) * 3.9 + sd * 2.0);
    vec4 blot = texture(tDetail, vec2(p * 0.37 + sd * 1.7, q * 0.52 + sd * 4.1));
    float d = abs(q - c) - 0.5 * w;
    float edge = d + (fine.z - 0.5) * 0.34 + (blot.z - 0.5) * 0.30 + (grain.z - 0.5) * 0.08;
    float aw = max(0.03, 0.5 * fp);
    vec4 mot = texture(tDetail, vec2(p * 0.21 + sd * 9.0, q * 0.35 + sd * 2.0));
    float core = (1.0 - smoothstep(-0.30 - aw, 0.10 + aw, edge)) * (0.48 + 0.52 * smoothstep(0.26, 0.66, mot.z * 0.5 + fine.z * 0.3 + blot.x * 0.2));
    float soak = 0.34 * exp(-max(edge, 0.0) / 0.14);
    vec4 drop = texture(tDetail, vec2(p, q) * 1.9 + sd * 4.0);
    float mist = 0.55 * exp(-max(d, 0.0) / 0.26) * smoothstep(0.64, 0.76, drop.z);
    float rho = max(core, max(soak, mist));
    vec2 wxz = wp.xz;
    float gA = texture(tDetail, wxz * 0.135 + sd).w;
    float gB = texture(tDetail, wxz * 0.052 + sd * 3.0).w;
    float gC = texture(tDetail, wxz * 0.019 + sd * 5.0).z;
    float gr = smoothstep(0.22, 0.78, gA * 0.5 + gB * 0.3 + gC * 0.2);
    rho = sat(rho * (0.20 + 1.60 * gr) - 0.06 * (1.0 - gr)) * cov;
    vec4 str = texture(tDetail, vec2(p * 1.3 + sd * 5.0, q * 0.06 + p * 0.043 + sd * 3.0));
    vec4 bun = texture(tDetail, vec2(p * 0.083 + sd * 2.0, p * 0.011 + sd * 7.0));
    float mid = exp(-sq(p / (0.26 * len))) * (1.0 - v_sd.y) * smoothstep(0.30, 0.62, bun.z + 0.12);
    rho *= 1.0 - mid * (0.06 + 0.36 * smoothstep(0.40, 0.60, str.z + (bun.x - 0.5) * 0.25));
    rho = max(rho, 0.34 * mid * smoothstep(0.50, 0.68, str.z) * exp(-max(q - 0.3 * v_st.w, 0.0) / 0.55) * step(0.0, q) * (1.0 - smoothstep(0.85, 1.20, q)));
    rho *= smoothstep(0.0, 0.7, 0.5 * len - abs(p) + (fine.z - 0.5) * 0.5) * mix(1.0, smoothstep(-0.52, -0.05, p / len), v_sd.y);
    vec3 nw = normalize(cross(dFdx(wp), dFdy(wp)));
    rho *= smoothstep(0.84, 0.95, abs(nw.y));
    float ndv = abs(dot(nw, normalize(camO - wp)));
    rho *= mix(0.72, 1.0, smoothstep(0.03, 0.30, ndv));
    rho *= v_sd.z * u_off.w * (1.0 - tFogAmount(wp, camO));
    vec3 Td = pow(vec3(0.13, 0.32, 0.74), vec3(sat(rho) * 1.05));
    float El = dot(tLampLight(wp), vec3(0.3, 0.55, 0.15));
    El += lantE(u_l0, wp) + lantE(u_l1, wp) + lantE(u_l2, wp) + lantE(u_l3, wp);
    float Dn = dot(u_sunCol.rgb, vec3(0.3, 0.55, 0.15)) * max(tSunDir().y, 0.0) + dot(u_ambSky.rgb, vec3(0.3, 0.55, 0.15)) * 1.6;
    float lit = smoothstep(0.15, 0.75, El / (El + Dn + 1e-5));
    vec3 Tn = pow(vec3(0.30, 0.33, 0.42), vec3(sat(rho) * 1.05));
    ALBEDO = mix(Td, Tn, u_p.x * (1.0 - lit));
}
