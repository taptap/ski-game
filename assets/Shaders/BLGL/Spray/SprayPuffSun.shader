// The snow cloud as the sun sees it (Cold Smoke src/10_spray.js PUFF_SUN_VS / PUFF_SUN_FS): every puff, projected
// into the 40 m window of the sun's shadow box that follows the skier, adds (tau, tau z, tau z^2, tau) to a 512^2
// RGBA16F map (z: metres along the light from the skier's light depth). Drawn by the custom pass "spraysun"
// (scripts/fx/SprayPasses.lua) before the scene; read through sprayTau() (SprayLib.shaderinc).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D recs : filter_nearest, repeat_disable;
uniform vec4 u_sn = vec4(2.0, 62.0, 12288.0, 0.0);   // x shadow gain (shadowK, thinner by night), y shadow range, z ring size

varying vec2 v_uv;
varying vec4 v_d0;

void vertex() {
    vec4 clip = vec4(2.0, 2.0, 2.0, 1.0);
    vec2 uv = vec2(0.0);
    vec4 d0 = vec4(0.0);
    int idx = int(VERTEX.x + 0.5);
    if (float(idx) < u_sn.z && u_sn.x > 0.0) {
        vec4 a0 = recFetch(recs, idx, 0, 4);
        vec4 a1 = recFetch(recs, idx, 1, 4);
        vec4 a2 = recFetch(recs, idx, 2, 4);
        vec4 a3 = recFetch(recs, idx, 3, 4);
        a0.xyz += u_recOff.xyz;
        PuffS s = puffState(a0, a1, a2, a3);
        if (s.dens >= 0.004) {
            vec2 corner = VERTEX.yz;
            vec3 c = spraySunSpace(s.pos);
            clip = vec4((c.xy + corner * (s.r * 1.15 / u_sn.y)) * u_sprayT.x - u_sprayT.yz, 0.5, 1.0);
            uv = corner;
            // (by night the moon's shadow of the cloud is as thin as the cloud is shown)
            d0 = vec4(s.dens * u_sn.x, (c.z - u_sprayT.w) * 1199.0, 0.0, 0.0);
        }
    }
    POSITION = clip;
    v_uv = uv;
    v_d0 = d0;
}

void fragment() {
    float k = 1.0 - dot(v_uv, v_uv);
    vec4 o = vec4(0.0);
    if (k > 0.0) {
        float t = v_d0.x * k * k * 0.75;
        float z = v_d0.y;
        o = vec4(t, t * z, t * z * z, t);
    }
    ALBEDO = o.rgb;
    ALPHA = o.a;
}
