// SkierParts.shader - the skier's hard parts: skis (Models/Figures/Ski.mdl), poles (Pole.mdl) and ski bindings
// (SkiBinding.mdl), each a StaticModel child of its bone node, in the bone's own frame. Port of Cold Smoke's SKIER_FS
// branches id 9 (skis, L1863-1881), id 10 (poles, L1882-1885) and 11 (bindings, L1992-1995) with the common tail
// (SkierCommon.shaderinc).
//
// The original hands each part's own coordinates to the shader (mat.z / mat.w: the ski's own z and its own normal's y,
// the pole's own y): here they are the object-space VERTEX / NORMAL of the vertex stage (the mesh is in that frame).
// The bindings paint by the bind-pose position bp: the foot's bind frame is a pure x offset (+-0.155 m), so its y and z
// are the binding's own.

shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#include "SkierCommon.shaderinc"
// the sun's shadow as the original reads it (sampler sun_depth; SkierCommon.shaderinc v_sh)
#include "res://Shaders/lib/SkiShadow.shaderinc"

// x: the original material id: 9 ski, 10 pole, 11 binding
uniform vec4 u_part = vec4(9.0, 0.0, 0.0, 0.0);

varying vec4 v_bp;      // xyz: own coordinates in the ORIGINAL frame (VERTEX.x, VERTEX.y, -VERTEX.z); w: own normal's y

void vertex()
{
    v_bp = vec4(VERTEX.x, VERTEX.y, -VERTEX.z, NORMAL.y);
    // into the sun's maps 3 cm out along the normal, as the original's whole figure (08_skier.js L1109; Skier.shader)
    if (IN_SHADOW_PASS)
    {
        mat3 Rs = mat3(MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz, MODEL_MATRIX[2].xyz);
        VERTEX += NORMAL * (0.03 / max(length(Rs * NORMAL), 1e-4));
    }
}

void fragment()
{
    // (first person: u_skier.w = 1, the first-person kit stands in for this part; only its shadow is left)
    if (skierLensCut(VERTEX, CAMERA_POSITION_WORLD, FRAGCOORD.xy) || u_skier.w > 0.5)
    {
        discard;
    }
    float id = u_part.x;
    vec3 bp = v_bp.xyz;
    vec3 N = normalize(NORMAL);
    vec3 V = normalize(CAMERA_POSITION_WORLD - VERTEX);
    vec3 orange = SKIER_ORANGE;
    vec3 alb = vec3(0.5);
    float specP = 20.0;
    float specS = 0.03;
    float gloss = 0.0;
    if (id < 9.5)
    {
        // skis: graphic topsheet, bright base, steel edges (mat.z = own z, mat.w = own normal y)
        float z = bp.z;
        float wv = v_bp.w;
        float top = smoothstep(0.55, 0.8, wv);
        float base = sstep(-0.55, -0.8, wv);
        // (the same pair as the first-person view's: lemon going lime toward the tip, a black band with a pale pinstripe
        // further back, an orange tail)
        float fz = fract(z * 3.2 + 0.87);
        float rear = sstep(-0.20, -0.25, z) * smoothstep(-0.46, -0.44, z);
        vec3 topc = mix(vec3(0.930, 0.780, 0.035), vec3(0.420, 0.800, 0.040), sstep(-0.64, -0.93, z));
        topc = mix(topc, vec3(0.018, 0.020, 0.026), step(0.5, fz) * rear);
        topc = mix(topc, vec3(0.85, 0.87, 0.86), sstep(0.03, 0.02, abs(fz - 0.5)) * rear);
        topc = mix(topc, orange, smoothstep(0.55, 0.60, z));
        // the sides: a black sidewall with the steel edge a thin bright line along its foot and a narrower one where it
        // turns into the topsheet; the base: black sintered with the topsheet's lemon in two thin bars by the tip and
        // the maker's block by the tail
        float steel = smoothstep(-0.70, -0.60, wv) * sstep(-0.38, -0.50, wv);
        float bev = smoothstep(0.38, 0.46, wv) * sstep(0.62, 0.52, wv);
        vec3 sideC = mix(vec3(0.035, 0.037, 0.042), vec3(0.62, 0.63, 0.65), steel);
        sideC = mix(sideC, vec3(0.42, 0.43, 0.45), bev);
        float bz = min(min(abs(z + 0.700), abs(z + 0.672)), abs(z - 0.400) * 0.35);
        vec3 baseC = mix(vec3(0.030, 0.032, 0.036), vec3(0.930, 0.780, 0.035) * 0.75, sstep(0.0075, 0.0055, bz));
        alb = mix(sideC, topc, top);
        alb = mix(alb, baseC, base);
        specS = mix(mix(1.0, 2.4, max(steel, bev)), 0.5, top);
        specS = mix(specS, 0.7, base);
        specP = mix(90.0, 140.0, steel);
        gloss = mix(mix(0.18, 0.55, max(steel, bev)), 0.10, top);
        gloss = mix(gloss, 0.14, base);
    }
    else if (id < 10.5)
    {
        // poles: black glossy shaft, the jacket's orange on the grip (top 18 cm), dark baskets (mat.z = own y)
        float y = bp.y;
        alb = mix(vec3(0.015, 0.015, 0.015), vec3(0.950, 0.255, 0.026), step(-0.105, y));
        // (dark: in a tuck they point straight back at the lens, and pale ones read as a pair of eyes)
        alb = mix(alb, vec3(0.050, 0.055, 0.065), step(y, -1.025) * step(-1.06, y));
        specS = 0.6;
        specP = 80.0;
        gloss = 0.08;
    }
    else
    {
        // bindings: black housings on a grey plate, the heel lever in the jacket's orange
        alb = mix(vec3(0.035, 0.037, 0.042), vec3(0.30, 0.32, 0.34), step(bp.y, 0.047));
        alb = mix(alb, orange, step(0.212, bp.z) * step(0.086, bp.y));
        specS = 0.45;
        specP = 70.0;
        gloss = 0.05;
    }
    // (common tail: no folds, no weave (cloth 0), ao 1, sheen 0, shell 0)
    float nk = u_skier.x;
    vec3 albL = alb;
    alb = mix(alb, vec3(dot(alb, vec3(0.30, 0.55, 0.15))), 0.4 * nk);
    float lift = 1.0 - 0.7 * nk;

    EMISSION = skierAmbient(alb, albL, N, V, VERTEX, 1.0, 0.0, 0.0, gloss, vec3(1.0), 0.0, 0.0, nk);
    FOG = fogOut(VERTEX, CAMERA_POSITION_WORLD);
    ALBEDO = alb;
    NORMAL = N;
    METALLIC = 0.0;
    ROUGHNESS = 1.0;
    BACKLIGHT = vec3(0.0);
    v_m1 = vec4(specP, specS, 0.0, 0.0);
    v_m2 = vec4(0.0, lift, 0.0, 0.0);
    // (L2009: pushed 3.5 cm off the surface, bias 0.0016: the legs do not shade the skis)
    v_sh = vec4(sunShadowAtE(VERTEX + N * 0.035, 0.0016) * cloudShade(VERTEX), sunShadowValid() ? 1.0 : 0.0, 0.0, 0.0);
}
