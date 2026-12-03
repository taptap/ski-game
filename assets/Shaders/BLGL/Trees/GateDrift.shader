// The snow trodden in round the foot of a jump flag, laid over the finished snow and thinning to nothing at its rim:
// port of Cold Smoke src/14b_gates.js PROP_VS / PROP_FS part 0 (pipeDrift: premultiplied, no depth write, nudged 5 cm
// toward the lens so the snow never cuts through it). One StaticModel per flag (scripts/trees/Gates.lua).
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, blend_premul_alpha, depth_draw_never;

#include "res://Shaders/BLGL/Trees/GateCommon.shaderinc"

uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;

instance uniform vec4 j0 = vec4(0.0, 0.0, 0.0, 1.0);
instance uniform vec4 j1 = vec4(0.0, 0.0, 0.0, 0.5);
instance uniform vec4 j2 = vec4(0.11, 0.0, 0.62, 0.0);

varying vec4 v_pm;
varying vec4 v_lp;

void vertex()
{
    vec4 pm = vec4(UV, UV2);
    vec3 n;
    vec3 lp;
    vec3 wp = propVertex(VERTEX, NORMAL, pm, j0, j1, j2, n, lp);
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    wp += normalize(camO - wp) * 0.05;
    vec3 rel = wp - j0.xyz;
    VERTEX = vec3(rel.x, rel.y, -rel.z);
    NORMAL = vec3(n.x, n.y, -n.z);
    v_pm = pm;
    v_lp = vec4(lp, 0.0);
}

void fragment()
{
    vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    vec3 V = normalize(camO - wp);
    vec3 N = normalize(vec3(NORMAL.x, NORMAL.y, -NORMAL.z));
    float k = j1.z * flameK(j1.w);
    vec3 lv = v_lp.xyz - wp;
    float l2 = dot(lv, lv);
    vec3 Ll = lv * inversesqrt(max(l2, 1e-4));
    vec3 El = lantCol() * (k * GATE_LI / (l2 + 0.02));
    vec3 Eh = tLampLight(wp);
    vec3 Lh = normalize(tLampPos() - wp);
    vec4 nz = texture(tDetail, (wp.xz + u_origin.xz) * 1.75 + wp.yy * 0.9);
    N = normalize(N + vec3(nz.x - 0.5, 0.0, nz.y - 0.5) * 0.40);
    vec3 a1;
    vec3 eT = gateSnowSplit(N, V, v_pm.z, a1);
    eT += vec3(0.93, 0.955, 0.985) * (El * sat((dot(N, Ll) + 0.3) / 1.3) + Eh * sat((dot(N, Lh) + 0.1) / 1.1));
    float al = 1.0 - smoothstep(0.42, 0.97, v_pm.y + (nz.z - 0.5) * 0.25);
    EMISSION = eT;
    ALBEDO = a1 * tCloudShade(wp);
    ALPHA = al;
    PREMUL_ALPHA_FACTOR = al;
    FOG = tFog(wp, camO);
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS) { DIFFUSE_LIGHT += u_sunCol.rgb * (ALBEDO * ATTENUATION); }
}
