// Deer.shader - the deer (Models/Figures/Fauna/Deer.mdl, skinned) and the stag's antlers (DeerAntlers.mdl, a static
// model on the head bone, in the head's own frame; u_fauna.w = 1). Port of Cold Smoke's DEER_FS (src/08b_deer.js
// L424-511): the winter coat painted from the bind-pose position / normal (dark spine and neck, pale belly, the cream
// rump patch, dark tail, dark shanks paler inside, the face: dark bridge, pale nose ring and chin, ear linings, the
// black nose, eyes and hooves), snow sifted on the back and caked on the shanks, the hair's streaks and their relief;
// the antlers dark and grooved at the burr, worn pale toward the tips. Common lighting: FaunaCommon.shaderinc.
//
// The original folds a hind's antlers into the skull in its vertex shader; here the hind simply has no antler model.
// The original bakes the bind head frame into the shader text (/*HEAD*/, 5 decimals): FaunaBind.shaderinc (generated
// by tools/bake/bake_fauna.js) holds it at full precision.
//
// Lua: scripts/figures/Fauna/FaunaView.lua. Samplers: sky_lut (SceneAtmo, unit 0), detail_map (unit 1).

shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#include "FaunaCommon.shaderinc"
#include "FaunaBind.shaderinc"

// the original's Tex.detail (Textures/Sky/Detail.png): x, y, z, w four independent noise channels
uniform sampler2D detail_map : filter_linear_mipmap, repeat_enable;

void vertex()
{
    if (u_fauna.w > 0.5)
    {
        // the antlers: own coordinates = the head bone's frame (original: x right, y up, z back); the original keeps
        // their bind-pose position (Fh applied) as bp and their own y as mat.z (the tip gradient)
        vec3 p = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
        vec3 n = vec3(NORMAL.x, NORMAL.y, -NORMAL.z);
        v_bp = vec4(DEER_HB + p.x * DEER_HX + p.y * DEER_HY + p.z * DEER_HZ, p.y);
        v_bn = vec4(n.x * DEER_HX + n.y * DEER_HY + n.z * DEER_HZ, 0.0);
    }
    else
    {
        // the bind pose in the original's frame (bp / bn); (the deer's caster is not pushed along the normal: 08b's
        // shadow VS takes s.wp as it is)
        v_bp = vec4(VERTEX.x, VERTEX.y, -VERTEX.z, 0.0);
        v_bn = vec4(NORMAL.x, NORMAL.y, -NORMAL.z, 0.0);
    }
}

void fragment()
{
    float antler = u_fauna.w;
    vec3 bp = v_bp.xyz;
    vec3 bn = normalize(v_bn.xyz);
    float ax = abs(bp.x);
    float own = v_bp.w;
    vec3 N0 = normalize(NORMAL);
    vec3 N = N0;
    vec3 V = normalize(CAMERA_POSITION_WORLD - VERTEX);
    vec3 dq = bp - DEER_HB;
    vec3 hq = vec3(dot(dq, DEER_HX), dot(dq, DEER_HY), dot(dq, DEER_HZ));
    // hair lies along the body: streaks drawn out from nose to tail
    vec4 hair = texture(detail_map, vec2(bp.z * 1.2 + bp.y * 0.4, bp.y * 6.5 + bp.x * 5.0));
    vec4 fine = texture(detail_map, bp.zy * 12.0 + bp.xx * vec2(7.0, 5.0));
    vec3 alb = vec3(0.5);
    float sheen = 0.9;
    float specS = 0.025;
    float specP = 16.0;
    float gloss = 0.0;
    float fur = 1.0;
    float ao = 1.0;
    if (antler > 0.5)
    {
        // antler: dark and grooved at the burr, worn pale toward the points
        float tip = smoothstep(0.10, 0.80, own);
        alb = mix(vec3(0.085, 0.056, 0.034), vec3(0.50, 0.44, 0.34), tip * tip) * (0.75 + 0.5 * hair.z);
        sheen = 0.12;
        specS = 0.16;
        specP = 34.0;
        fur = 0.0;
    }
    else
    {
        ao = UV.y;
        // winter coat: grey-brown, darker along the spine and on the neck, pale underneath, a cream patch round the tail
        vec3 coat = vec3(0.118, 0.080, 0.052);
        coat = mix(coat, vec3(0.058, 0.040, 0.028), 0.65 * sstep(0.13, 0.02, ax) * smoothstep(0.55, 0.95, bn.y) * step(-0.75, bp.z));
        float neck = sstep(-0.50, -0.64, bp.z) * smoothstep(-0.06, 0.02, hq.z + 0.02);
        coat = mix(coat, vec3(0.070, 0.048, 0.033), 0.75 * neck);
        float under = sstep(-0.15, -0.70, bn.y) * smoothstep(0.50, 0.74, bp.y) * smoothstep(-0.62, -0.50, bp.z);
        coat = mix(coat, vec3(0.30, 0.255, 0.20), 0.8 * under);
        float rump = smoothstep(0.585, 0.665, bp.z - 0.55 * abs(bp.y - 1.02) - 0.25 * ax) * smoothstep(0.80, 0.90, bp.y);
        coat = mix(coat, vec3(0.44, 0.375, 0.27), rump);
        // the tail, dark down its back
        coat = mix(coat, vec3(0.050, 0.035, 0.025), sstep(0.045, 0.02, ax) * smoothstep(0.66, 0.70, bp.z) * smoothstep(1.02, 1.08, bp.y));
        // legs: dark shanks, paler down the inside
        float legK = sstep(0.66, 0.50, bp.y);
        coat = mix(coat, vec3(0.055, 0.039, 0.028), 0.7 * legK);
        coat = mix(coat, vec3(0.24, 0.205, 0.16), 0.5 * legK * sstep(0.02, -0.5, bn.x * sign(bp.x)));
        // face: darker bridge, pale ring behind a black nose, pale chin and throat, the insides of the ears
        float face = sstep(0.02, -0.03, hq.z + 0.02) * smoothstep(1.45, 1.52, bp.y);
        coat = mix(coat, vec3(0.095, 0.066, 0.045), face * 0.6);
        coat = mix(coat, vec3(0.34, 0.295, 0.23), face * sstep(0.035, 0.0, abs(hq.z + 0.325)) * 0.85);
        coat = mix(coat, vec3(0.36, 0.31, 0.245), face * sstep(-0.02, -0.07, hq.y) * sstep(-0.03, -0.12, hq.z) * 0.8);
        float earIn = smoothstep(0.10, 0.13, hq.y) * sstep(0.03, -0.01, dot(bn, vec3(0.0, 0.3, 1.0)));
        alb = coat * (0.84 + 0.32 * hair.z) * (0.92 + 0.16 * fine.x);
        alb = mix(alb, vec3(0.28, 0.23, 0.19), 0.5 * earIn * step(1.6, bp.y));
        // nose, eyes, hooves
        float nose = face * sstep(-0.365, -0.385, hq.z) * smoothstep(-0.075, -0.045, hq.y);
        alb = mix(alb, vec3(0.012, 0.011, 0.012), nose);
        gloss = 0.5 * nose;
        fur = 1.0 - nose;
        float eye = sstep(0.021, 0.015, length(vec3(abs(hq.x), hq.y, hq.z) - vec3(0.071, 0.050, -0.142)));
        alb = mix(alb, vec3(0.010, 0.008, 0.007), eye);
        gloss = max(gloss, 0.9 * eye);
        fur *= 1.0 - eye;
        float hoof = sstep(0.082, 0.070, bp.y);
        alb = mix(alb, vec3(0.022, 0.019, 0.018), hoof);
        specS = mix(specS, 0.35, hoof);
        specP = mix(specP, 50.0, hoof);
        fur *= 1.0 - hoof;
        sheen = mix(0.25, 0.95, fur);
        // snow: sifted along the back and into the mane, caked on the shanks
        float snow = u_fauna.y;
        float dust = smoothstep(0.50, 0.92, bn.y) * smoothstep(0.50, 0.80, fine.w * 0.55 + hair.x * 0.5 + 0.12 * snow) * fur * snow;
        float cake = sstep(0.38, 0.13, bp.y) * smoothstep(0.38, 0.66, fine.z) * (1.0 - hoof);
        alb = mix(alb, vec3(0.80, 0.84, 0.90), max(dust * 0.42, cake * 0.7));
    }
    // the lie of the hair roughens the surface
    N = normalize(N + (hair.xyz - 0.5) * 0.30 * fur);

    EMISSION = faunaAmbient(alb, N, N0, V, VERTEX, ao, sheen, gloss);
    FOG = fogOut(VERTEX, CAMERA_POSITION_WORLD);
    ALBEDO = alb;
    NORMAL = N;
    METALLIC = 0.0;
    ROUGHNESS = 1.0;
    BACKLIGHT = vec3(0.0, gloss, 0.0);      // (x vane: none on a deer, y gloss: to light())
    v_m1 = vec4(specP, specS, sheen, fur);
    v_m2 = vec4(N0, 0.0);
}
