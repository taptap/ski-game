// The storm lantern at the foot of a jump flag (iron and glass, a flame after sunset): port of Cold Smoke
// src/14b_gates.js PROP_VS / PROP_FS (parts 2 and 3). One StaticModel per flag (scripts/trees/Gates.lua).
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled;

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
    vec3 toC = camO - wp;
    float dist = length(toC);
    vec3 V = toC / dist;
    vec3 L = tSunDir();
    vec3 N = normalize(vec3(NORMAL.x, NORMAL.y, -NORMAL.z));
    float part = floor(v_pm.x + 0.5);
    float k = j1.z * flameK(j1.w);
    vec3 lv = v_lp.xyz - wp;
    float l2 = dot(lv, lv);
    vec3 Ll = lv * inversesqrt(max(l2, 1e-4));
    vec3 El = lantCol() * (k * GATE_LI / (l2 + 0.02));
    vec3 Eh = tLampLight(wp);
    vec3 Lh = normalize(tLampPos() - wp);
    vec4 nz = texture(tDetail, (wp.xz + u_origin.xz) * 1.75 + wp.yy * 0.9);
    float ndv = abs(dot(N, V));
    if (dot(N, V) < 0.0) { N = -N; }
    vec3 amb = u_ambSky.rgb * (0.5 + 0.5 * N.y) + u_ambGnd.rgb * (0.5 - 0.5 * N.y) * 1.25 + tTwiLight(N);
    vec3 Hh = normalize(V + L);
    vec3 eT;
    vec3 a1;
    if (part > 2.5)
    {
        // the globe: by day you look through it at the snow beyond; alight, a flame stands there instead
        vec3 R = reflect(-V, N);
        vec3 env = tSkyLut(normalize(vec3(R.x, abs(R.y) * 0.9 + 0.02, R.z)));
        float fr = 0.04 + 0.96 * pow(1.0 - ndv, 5.0);
        float vv = v_pm.y;
        float stub = (1.0 - smoothstep(0.16, 0.34, vv)) * smoothstep(0.62, 0.86, ndv);
        vec3 sa1;
        vec3 se = gateSnowSplit(vec3(0.0, 1.0, 0.0), V, 0.75, sa1);
        vec3 tint = vec3(0.60, 0.70, 0.68) * (0.30 + 0.70 * ndv) * (1.0 - stub) * (1.0 - fr);
        eT = se * tint + vec3(0.03) * amb * stub * (1.0 - fr) + env * (fr * 0.45);
        a1 = sa1 * tint + vec3(0.9 * pow(max(dot(N, Hh), 0.0), 220.0) + 0.05 * pow(max(dot(N, Hh), 0.0), 12.0));
        float band = smoothstep(0.0, 0.30, vv) * (1.0 - smoothstep(0.50, 1.0, vv));
        float f = (vv - 0.14) / 0.52;
        float tt = u_time.x;
        float sd = j1.w;
        vec3 camR = toEngine(INV_VIEW_MATRIX[0].xyz);
        float lat = dot(N, camR) - f * (0.10 * sin(tt * 7.3 + sd * 40.0) + 0.05 * sin(tt * 17.0 + sd * 23.0));
        float wd = 0.72 * sqrt(sat(f)) * sat(1.0 - f);
        float fl = (1.0 - smoothstep(wd * 0.30, wd + 0.03, abs(lat))) * step(0.0, f) * step(f, 1.0);
        eT += lantCol() * (k * (0.50 + 1.4 * ndv * band + 5.0 * fl)) + vec3(1.0, 0.84, 0.56) * (k * 34.0 * fl * fl);
    }
    else
    {
        // black enamelled iron, snow lying wherever it can
        float snowy = smoothstep(0.50, 0.80, N.y + (nz.z - 0.5) * 0.7);
        vec3 alb = mix(vec3(0.020, 0.021, 0.024), vec3(0.90, 0.92, 0.95), snowy);
        float ndl = dot(N, L);
        eT = alb * amb + tSkyLut(normalize(vec3(N.x, abs(N.y) + 0.05, N.z))) * (0.05 * pow(1.0 - ndv, 3.0) * (1.0 - snowy));
        eT += alb * (min(El, vec3(7.0)) * sat(dot(N, Ll) * 0.5 + 0.5) + Eh * sat(dot(N, Lh) * 0.7 + 0.3)) + lantCol() * (k * 0.10 * pow(1.0 - ndv, 2.0) * (1.0 - snowy));
        a1 = alb * sat(ndl) + vec3((1.0 - snowy) * 0.6 * pow(max(dot(N, Hh), 0.0), 48.0) * sat(ndl * 4.0));
    }
    EMISSION = eT;
    ALBEDO = a1 * tCloudShade(wp);
    FOG = tFog(wp, camO);
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS) { DIFFUSE_LIGHT += u_sunCol.rgb * (ALBEDO * ATTENUATION); }
}
