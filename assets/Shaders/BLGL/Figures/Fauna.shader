// Fauna.shader - the snow hare, the fox, the ibex (horns included) and the golden eagle (Models/Figures/Fauna/
// {Hare,Fox,Ibex,Eagle}.mdl, skinned). Port of Cold Smoke's FAUNA_FS (src/08c_fauna.js L1167-1237): each vertex carries
// its own painted colour and how furry it is (COLOR: rgb, a = fur, baked from the original's paint()), and what it is
// made of (UV.x: 0 coat, 1 horn, 2 the vane of a feather; UV.y: the sky it sees, AO); the hair's streaks and locks
// (Tex.detail, finer on a small animal), the eye (a dark wet ball with its own colour round a pupil of its kind's shape),
// snow sifted on the back and on a face just pushed into it, the dithered fade in and out. Lighting:
// FaunaCommon.shaderinc (wrap / fuzz / rim / feather translucency / glints / headlamp + eye shine / fog).
//
// Per-kind numbers (the original's uniforms q / e0 / e1 / e2, K.tex / K.eye / K.eyeCol / K.pupil) are material
// parameters set by scripts/figures/Fauna/FaunaView.lua. Samplers: sky_lut (SceneAtmo, unit 0), detail_map (unit 1).

shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#include "FaunaCommon.shaderinc"

uniform sampler2D detail_map : filter_linear_mipmap, repeat_enable;

// x how fine its hair (the detail's scale), y how strongly it streaks the coat, z how rough it makes the surface,
// w where in the model (bind z, original frame) its face begins
uniform vec4 u_tex = vec4(3.0, 0.7, 0.2, -9.0);
// the eye: xyz its centre in the bind pose (original frame, x mirrored), w its radius
uniform vec4 u_eye0 = vec4(0.0, 0.0, 0.0, 0.01);
// rgb the colour round the pupil
uniform vec4 u_eye1 = vec4(0.3, 0.2, 0.05, 0.0);
// xy the pupil's shape (across, up)
uniform vec4 u_eye2 = vec4(0.6, 0.6, 0.0, 0.0);

void vertex()
{
    // the bind pose in the original's frame (bp / bn); the caster pushed 0.03 m along the normal (08c shadow VS)
    v_bp = vec4(VERTEX.x, VERTEX.y, -VERTEX.z, 0.0);
    v_bn = vec4(NORMAL.x, NORMAL.y, -NORMAL.z, 0.0);
    if (IN_SHADOW_PASS)
    {
        VERTEX += NORMAL * 0.03;
    }
}

void fragment()
{
    if (faunaFadeCut(FRAGCOORD.xy, IN_SHADOW_PASS))
    {
        discard;
    }
    vec3 bp = v_bp.xyz;
    vec3 bn = normalize(v_bn.xyz);
    vec3 N0 = normalize(NORMAL);
    vec3 N = N0;
    vec3 V = normalize(CAMERA_POSITION_WORLD - VERTEX);
    float q = u_tex.x;
    // hair lies along the body: streaks drawn out from nose to tail (finer on a small animal)
    vec4 hair = texture(detail_map, vec2(bp.z * 1.2 + bp.y * 0.4, bp.y * 6.5 + bp.x * 5.0) * q);
    vec4 fine = texture(detail_map, (bp.zy * 12.0 + bp.xx * vec2(7.0, 5.0)) * q);
    vec3 alb = COLOR.rgb;
    float fur = sat(COLOR.a);
    // what it is made of: a coat (how furry is painted in with the colour: bare skin shines, and the wet of a nose),
    // horn, or the vane of a feather
    float cls = UV.x;
    float horn = step(0.5, cls) * step(cls, 1.5);
    float vane = step(1.5, cls);
    float sheen = 0.9;
    float specS = 0.025 + 0.10 * horn + 0.05 * vane;
    float specP = 16.0 + 14.0 * horn;
    float gloss = (1.0 - smoothstep(0.0, 0.5, fur)) * (1.0 - horn) * (1.0 - vane);
    // (and in locks, which is what is seen of a coat from farther than its hairs can be)
    vec4 lock = texture(detail_map, vec2(bp.z * 0.42 + bp.y * 0.15, bp.y * 1.9 + bp.x * 1.5) * q);
    alb *= mix(1.0, (0.84 + 0.32 * hair.z) * (0.92 + 0.16 * fine.x) * (0.80 + 0.40 * lock.z), fur * u_tex.y);
    // the eye: a dark wet ball with its own colour round the pupil
    vec3 eq = vec3(abs(bp.x), bp.y, bp.z) - u_eye0.xyz;
    float ed = length(eq) / u_eye0.w;
    float eye = sstep(1.0, 0.86, ed);
    if (eye > 0.0)
    {
        float iris = sstep(0.80, 0.70, ed) * smoothstep(0.30, 0.42, length(vec2(eq.z / u_eye2.x, eq.y / u_eye2.y)) / u_eye0.w);
        alb = mix(alb, mix(vec3(0.006, 0.005, 0.005), u_eye1.rgb, iris), eye);
        gloss = max(gloss, 0.95 * eye);
        fur *= 1.0 - eye;
    }
    sheen = mix(0.25, 0.95, fur);
    // snow sifted along the back
    float snow = u_fauna.y;
    float dust = smoothstep(0.50, 0.92, bn.y) * smoothstep(0.50, 0.80, fine.w * 0.55 + hair.x * 0.5 + 0.12 * snow) * fur * snow;
    alb = mix(alb, vec3(0.80, 0.84, 0.90), dust * 0.42);
    // and a face that has just been pushed into it comes out white
    float pw = u_fauna.z;
    float face = pw * sstep(u_tex.w + 0.02, u_tex.w - 0.07, bp.z) * sstep(0.75, 0.30, fine.w * 0.6 + hair.x * 0.5 + 0.55 * (1.0 - pw));
    alb = mix(alb, vec3(0.82, 0.85, 0.90), face * 0.9);
    // the lie of the hair roughens the surface
    N = normalize(N + ((hair.xyz - 0.5) + (lock.xyz - 0.5) * 0.7) * u_tex.z * fur);

    EMISSION = faunaAmbient(alb, N, N0, V, VERTEX, UV.y, sheen, gloss);
    FOG = fogOut(VERTEX, CAMERA_POSITION_WORLD);
    ALBEDO = alb;
    NORMAL = N;
    METALLIC = 0.0;
    ROUGHNESS = 1.0;
    BACKLIGHT = vec3(vane, gloss, 0.0);
    v_m1 = vec4(specP, specS, sheen, fur);
    v_m2 = vec4(N0, 0.0);
}
