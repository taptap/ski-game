// The veil of heavy snow: how much falling snow lies between the eye and what the scene shows there, and the light it
// scatters toward the eye (the overcast's own, the sun's where it is out, the city's glow after dark, a flash).
// Port of Cold Smoke's src/11_dust.js veilFS (L188-L223). Full screen, drawn first in the air's alpha-pass group;
// the original's `trans` blend (dst = light + dst * T) as premultiplied alpha: ALBEDO = light, ALPHA = 1 - T.
// u_va = (thickness per metre, the distance it levels off over, its thickness against the sky, -); u_vb = overcast
// light; u_vc = the city's glow; u_vd = (the flash's direction (original frame), its light); u_ve = (how far the wind
// has carried the air mod 1024 m (original frame), game time mod 1024 s); u_city.x = the city's bearing.
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"

uniform highp sampler2D depth_tex : hint_depth_texture;
uniform vec4 u_va;
uniform vec4 u_vb;
uniform vec4 u_vc;
uniform vec4 u_vd;
uniform vec4 u_ve;
uniform vec4 u_city;

void vertex()
{
    POSITION = vec4(VERTEX.y, VERTEX.z, 0.5, 1.0);
}

void fragment()
{
    // scene distance along the camera axis (reverse-Z: the sky reads 0 -> far)
    float dz = texture(depth_tex, SCREEN_UV).r;
    vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
    float far = u_camBasis.w;
    float zf = vp.w > 1e-6 ? min(abs(vp.z / vp.w), far) : far;
    // the ray (original frame: camera basis from INV_VIEW_MATRIX, z negated)
    vec2 ndc = vec2(SCREEN_UV.x * 2.0 - 1.0, 1.0 - SCREEN_UV.y * 2.0);
    vec3 rv = vec3(ndc.x * u_camBasis.x * u_camBasis.y, ndc.y * u_camBasis.x, 1.0);
    vec3 dvE = (INV_VIEW_MATRIX * vec4(rv, 0.0)).xyz;
    float len = length(rv);
    vec3 d = oE(dvE / len);
    vec3 camO = oE(CAMERA_POSITION_WORLD);
    float r = zf * len;
    float sky = smoothstep(9000.0, 13000.0, zf);
    // it builds with distance and levels off (the cloud it falls from is near overhead)
    float tau = u_va.x * u_va.y * (1.0 - exp(-r / u_va.y));
    // (thinner in the first fifteen metres: the near trees and the skier keep their darks)
    tau -= 0.3 * u_va.x * min(r, 15.0);
    // (the low sky lies behind the most snow)
    tau = mix(tau, u_va.z * (1.0 - 0.45 * smoothstep(0.0, 0.5, d.y) + 0.5 * sstep(0.22, 0.0, d.y)), sky);
    // denser sheets drift across on the wind: read where the line of sight crosses shells 14, 34 and 75 m out
    vec3 w = u_origin.xyz - u_ve.xyz + vec3(0.0, u_ve.w, 0.0);
    float s1 = tnoise3((camO + d * 14.0 + w) * 0.25);
    float s2 = tnoise3((camO + d * 34.0 + w) * 0.25 + vec3(91.0, 17.0, 53.0));
    float s3 = tnoise3((camO + d * 75.0 + w) * 0.12 + vec3(37.0, 71.0, 13.0));
    tau *= 1.0 + 0.8 * (s1 - 0.5) * smoothstep(12.0, 18.0, r) + 0.7 * (s2 - 0.5) * smoothstep(30.0, 40.0, r)
         + 0.6 * (s3 - 0.5) * smoothstep(65.0, 90.0, r) * (1.0 - sky);
    float T = exp(-tau);
    vec3 sunO = oE(u_sunDir.xyz);
    float mu = dot(d, sunO);
    // (the sun's light thrown forward by the snow, held to a few times the overcast's own light)
    vec3 sf = mix(u_sunCol.rgb, vec3(luma(u_sunCol.rgb)), 0.3) * (0.05 + 0.11 * hg(mu, 0.6) + 0.04 * hg(mu, 0.93));
    sf *= min(1.0, 2.5 * luma(u_vb.rgb) / max(luma(sf), 1e-6));
    vec3 c = u_vb.rgb + sf;
    float az = atan(d.x, -d.z) - u_city.x;
    az = atan(sin(az), cos(az));
    c += u_vc.rgb * ((0.08 + 1.6 * exp(-abs(az) / 0.35)) * sstep(0.3, -0.05, d.y));
    c += vec3(0.78, 0.86, 1.0) * (u_vd.w * (0.9 + 2.0 * exp(-sq(acos(clamp(dot(d, u_vd.xyz), -1.0, 1.0))) / 0.15)));
    ALBEDO = c * (1.0 - T);
    ALPHA = 1.0 - T;
}
