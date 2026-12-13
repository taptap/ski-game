// Skier.shader - the skier's body (the default Tripo3D skin, Models/Figures/Skier.mdl). Port of Cold Smoke's SKIER_FS
// (src/08_skier.js L1550-2058): the Tripo branch (L1886-1991: albedo x AO, normal map x1.75, ORM -> the original's
// specP/specS/gloss/sheen/cloth/shell, the programmatic beanie / goggle strap / iridium lens / gaiter recolours, the
// brown Tripo pack repainted as a dark nylon pack, Gore-Tex micro-folds, snow on the trouser cuffs) and the common tail
// (SkierCommon.shaderinc). Vertex stage: the cloth's flutter in the wind of the run (L1165-1195).
//
// Defaults the original runs with for this body (no ?dev): body c -> nb = 0, kit = 0, hand glove off; cloth b -> the
// cloth uniforms q.z = q.w = 1 (kz = 1, folds at full depth). Marks (bind-pose frames): SkierMarks.shaderinc.
//
// Lua: scripts/figures/SkierView.lua (material, textures, u_clothWind / u_skier per frame, Globals registration).
// Samplers: sky_lut (SceneAtmo, unit 0), albedo_map 1, normal_map 2, (unit 3 reserved: skinning), orm_map 4,
// detail_map 5, sun_depth 6 (SkiShadow: the figure's sun shadow, SkierCommon.shaderinc v_sh).

shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#include "SkierCommon.shaderinc"
#include "SkierMarks.shaderinc"

// raw texture values (no sRGB decode): the original reads the JPEG bytes and applies pow 2.2 itself, and its recolour
// masks test the raw values
uniform sampler2D albedo_map : filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_map : filter_linear_mipmap, repeat_enable;
// texture unit 3 belongs to the skinning matrices on skinned models (surface-shader.md: "蒙皮模型占 unit 3"): units
// follow declaration order (sky_lut 0, albedo 1, normal 2), so this placeholder takes 3 and is never sampled. Without
// it orm_map landed on unit 3 and read bone matrices: garbage roughness / metalness, NaN, black bloom blocks.
uniform sampler2D skin_unit3_reserved;
uniform sampler2D orm_map : filter_linear_mipmap, repeat_enable;
uniform sampler2D detail_map : filter_linear_mipmap, repeat_enable;
// the sun's shadow as the original reads it (SkiShadow: sampler sun_depth, unit 6; included after the samplers above so
// unit 3 stays the placeholder's; bound by render/SunDepth.lua through Globals)
#include "res://Shaders/lib/SkiShadow.shaderinc"

// the wind of the run on the cloth (SkierPose.world.clothWind): xyz direction (engine world space), w amplitude
uniform vec4 u_clothWind = vec4(0.0, 0.0, 1.0, 0.0);

// first person (SkierView.setFirstPerson, 07d_fpv.js L840-848): x / y engine bone-index bit masks (bits 0..15, 16..28)
// of the bones left out of the colour pass, z 1 = on, w 1 = the whole figure left out (the shadow pass ignores discard)
uniform vec4 u_skierGone = vec4(0.0, 0.0, 0.0, 0.0);

// which body (SkierView BODIES): x 1 = the default Tripo body, with its programmatic recolours (beanie, goggle strap and
// lenses, gaiter, the brown pack) and the pack left out of the flutter; 0 = another body, drawn from its own maps as they
// are (those recolours find their regions by bind-pose position and texel colour, which only fit the default body)
uniform vec4 u_body = vec4(1.0, 0.0, 0.0, 0.0);

varying vec4 v_bp;      // xyz: bind-pose position in the ORIGINAL frame (VERTEX.x, VERTEX.y, -VERTEX.z); w: weight on
                        // the bones left out (first person)

// how much of a vertex's skin weight is on the bones u_skierGone leaves out
float skierGoneW(uvec4 bi, vec4 bw)
{
    float g = 0.0;
    for (int i = 0; i < 4; i++)
    {
        uint b = bi[i];
        float m = b < 16u ? u_skierGone.x : u_skierGone.y;
        float s = float(b < 16u ? b : b - 16u);
        g += bw[i] * mod(floor(m / exp2(s) + 1e-3), 2.0);
    }
    return g;
}

void vertex()
{
    vec3 bp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    v_bp = vec4(bp, u_skierGone.z > 0.5 ? skierGoneW(BONE_INDICES, BONE_WEIGHTS) : 0.0);
    // the cloth flutters in the wind of the run: two frequencies along the normal and a trail downwind, on the jacket and
    // the trousers (the Tripo body: by height, not on the pack, more at the hem and the sleeves)
    float wAmp = u_clothWind.w;
    if (wAmp > 0.005)
    {
        float y0 = bp.y;
        float isClothY = smoothstep(0.30, 0.42, y0) * (1.0 - smoothstep(1.34, 1.44, y0));
        float isPack = smoothstep(0.10, 0.15, bp.z) * smoothstep(0.94, 1.01, y0) * (1.0 - smoothstep(1.38, 1.45, y0)) * (1.0 - smoothstep(0.15, 0.20, abs(bp.x))) * u_body.x;
        // (x * x, not pow(x, 2.0): HLSL's pow of a negative base is NaN)
        float hq = (y0 - 0.84) / 0.13;
        float hemK = exp(-hq * hq);
        float sleeveK = smoothstep(0.18, 0.27, abs(bp.x)) * smoothstep(0.88, 1.00, y0);
        float cm = isClothY * (1.0 - isPack) * (0.55 + 0.75 * hemK + 0.35 * sleeveK);
        if (cm > 0.005)
        {
            // the skinned vertex's own (blended) matrix carries world directions into the bind pose and back
            mat3 Rm = mat3(MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz, MODEL_MATRIX[2].xyz);
            mat3 Ri = transpose(Rm);
            vec3 wDirW = u_clothWind.xyz;
            vec3 wDirO = Ri * wDirW;
            vec3 nW = normalize(Rm * NORMAL);
            float t = u_time.x;
            float ph1 = t * 32.0 + bp.y * 24.0 + bp.x * 18.0;
            float ph2 = t * 13.0 + bp.y * 10.0 - bp.z * 14.0;
            float quick = sin(ph1);
            float lazy = sin(ph2);
            float lee = 0.50 + 0.50 * sat(dot(nW, wDirW));
            float nDisp = (0.65 * quick + 0.35 * lazy) * 0.012;
            float trail = (0.007 + 0.011 * hemK) * (0.45 + 0.55 * lazy);
            float k = cm * wAmp * lee;
            VERTEX += (NORMAL * nDisp + wDirO * trail) * k;
            float rDeriv = (0.65 * cos(ph1) + 0.25 * cos(ph2)) * 0.13 * k;
            // (the original's cross(n, up + wind * 0.35) in its right-handed frame is minus the same cross product here)
            vec3 upO = Ri * vec3(0.0, 1.0, 0.0);
            vec3 tang = normalize(-cross(NORMAL, upO + wDirO * 0.35) + vec3(1e-4, 0.0, 0.0));
            NORMAL = normalize(NORMAL + tang * rDeriv);
        }
    }
    // into the sun's maps the figure goes 3 cm out along its normal, as the original's skierShadow pass (08_skier.js
    // L1109, "poles and limbs are thinner than a texel"): without it every limb's shadow on the snow is 6 cm narrower
    // in the 6 cm texels of the sun map (docs/port/verify-softshadow.md). The figure reads its own shadow with a 1.9 m
    // bias (SkierCommon v_sh), so it does not shadow itself through this.
    if (IN_SHADOW_PASS)
    {
        mat3 Rs = mat3(MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz, MODEL_MATRIX[2].xyz);
        VERTEX += NORMAL * (0.03 / max(length(Rs * NORMAL), 1e-4));
    }
}

void fragment()
{
    // (first person: what the first-person kit stands in for, or the whole figure, out of the colour pass)
    if (skierLensCut(VERTEX, CAMERA_POSITION_WORLD, FRAGCOORD.xy) || v_bp.w > 0.5 || u_skierGone.w > 0.5)
    {
        discard;
    }
    vec3 bp = v_bp.xyz;
    vec3 N = normalize(NORMAL);
    vec3 V = normalize(CAMERA_POSITION_WORLD - VERTEX);
    vec4 weave = texture(detail_map, bp.xy * 3.1 + bp.zz * vec2(2.3, 1.7));
    // px: how much of the body one pixel covers (m)
    float px = length(dFdx(bp)) + length(dFdy(bp));
    const float kz = 1.0;
    vec3 tl = skierTl(bp);
    vec3 hd3 = skierHd3(bp);
    float ao = COLOR.r;
    vec3 orange = SKIER_ORANGE;

    // ---- Tripo3D PBR: albedo, normal map (x1.75), ORM
    vec2 uvS = UV;
    vec4 ts = texture(albedo_map, uvS);
    vec4 orm = texture(orm_map, uvS);
    float pRough = clamp(orm.g, 0.08, 0.96);
    float pMetal = orm.b;
    vec3 alb = pow(max(ts.rgb, vec3(0.0001)), vec3(2.2)) * (0.62 + 0.38 * ao);
    vec3 nm = texture(normal_map, uvS).xyz * 2.0 - 1.0;
    // (the original builds T, B from screen derivatives, B = dP/dv, and adds T x - B y; the baked tangent frame has
    // BINORMAL = -dP/dv (verify-figures.md "Bake"), so the same normal is T x + B y here. Checked against the
    // derivative frame ported literally (sign flipped for the mirrored world): mean |diff| 0.02 sRGB levels)
    N = normalize(N * nm.z + (TANGENT * nm.x + BINORMAL * nm.y) * 1.75);
    // specular sharpness / strength and the sky's reflection from roughness and metalness
    float smoothK = 1.0 - pRough;
    float specP = mix(14.0, 160.0, smoothK * smoothK);
    float specS = mix(0.03, 0.55, smoothK * smoothK) + pMetal * 0.65;
    float gloss = max(smoothK * smoothK * 0.28, pMetal * 0.55);
    vec3 glossTint = mix(vec3(1.0), alb, pMetal);
    float sheen = mix(0.42, 0.08, smoothK) * (1.0 - pMetal);
    float cloth = (1.0 - pMetal) * smoothstep(0.25, 0.65, pRough);
    float shell = 0.38 * (1.0 - pMetal);
    float lensK = 0.0;
    float lensV = 0.0;

    // ---- the head: an orange ribbed beanie, a dark goggle strap, iridium gold-orange mirror lenses, a slate gaiter
    float tsMax = max(ts.r, max(ts.g, ts.b));
    float inHead = step(length(hd3), 0.19) * u_body.x;
    float beanieCut = mix(0.020, -0.028, smoothstep(-0.02, 0.05, hd3.z));
    float gogStrap = inHead * sstep(0.018, 0.012, abs(hd3.y - 0.002)) * step(-0.03, hd3.z) * sstep(0.32, 0.22, tsMax);
    float isBeanie = inHead * smoothstep(beanieCut - 0.005, beanieCut + 0.007, hd3.y) * sstep(0.32, 0.22, tsMax) * (1.0 - gogStrap);
    float isGogLens = inHead * step(hd3.z, -0.055) * smoothstep(-0.088, -0.082, hd3.y) * sstep(0.018, 0.012, hd3.y) * step(abs(hd3.x), 0.088)
        * smoothstep(0.22, 0.28, ts.r) * sstep(0.62, 0.54, ts.r) * step(abs(ts.r - ts.b), 0.09);
    float isGaiter = inHead * sstep(beanieCut + 0.002, beanieCut - 0.010, hd3.y) * step(-0.145, hd3.y) * sstep(0.26, 0.18, tsMax) * (1.0 - isGogLens) * (1.0 - gogStrap);
    if (isBeanie > 0.02)
    {
        float bLum = dot(ts.rgb, vec3(0.30, 0.59, 0.11));
        float bRib = clamp(0.42 + bLum * 3.8, 0.35, 1.15);
        vec3 bCol = orange * bRib * (0.62 + 0.38 * ao);
        alb = mix(alb, bCol, isBeanie);
        sheen = mix(sheen, 0.55, isBeanie);
        specS = mix(specS, 0.03, isBeanie);
    }
    if (gogStrap > 0.02)
    {
        float sStripe = sstep(0.004, 0.0015, abs(hd3.y - 0.002));
        vec3 sCol = mix(vec3(0.020, 0.022, 0.028), vec3(0.38, 0.40, 0.44), sStripe * 0.65);
        alb = mix(alb, sCol, gogStrap);
        specS = mix(specS, 0.06, gogStrap);
    }
    if (isGaiter > 0.02)
    {
        vec3 gCol = vec3(0.24, 0.27, 0.33) * (0.65 + 0.35 * ao);
        alb = mix(alb, gCol, isGaiter);
        sheen = mix(sheen, 0.45, isGaiter);
        specS = mix(specS, 0.03, isGaiter);
    }
    if (isGogLens > 0.02)
    {
        alb = mix(alb, vec3(0.12, 0.032, 0.010), isGogLens);
        gloss = mix(gloss, 0.92, isGogLens);
        glossTint = mix(glossTint, vec3(1.0, 0.44, 0.10), isGogLens);
        lensK = max(lensK, isGogLens);
        lensV = clamp((hd3.y + 0.035) * 15.0, -1.0, 1.0);
        specS = mix(specS, 1.4, isGogLens);
        specP = mix(specP, 200.0, isGogLens);
        cloth = mix(cloth, 0.0, isGogLens);
    }

    // ---- the flat brown Tripo pack on the back (tl.z > 0.095) -> a matte dark ballistic-nylon freeride pack
    float isBrownPack = step(0.095, tl.z) * smoothstep(0.38, 0.48, ts.r) * sstep(0.82, 0.72, ts.r) * smoothstep(0.14, 0.22, ts.b) * sstep(0.50, 0.40, ts.r - ts.b) * u_body.x;
    // crisp Gore-Tex micro-folds and a woven grid
    float fGrid = sin(bp.x * 260.0) * sin(bp.y * 260.0) * sat(1.4 - px * 180.0);
    float fold = 0.0024 * skN(bp.xy * 16.0 + bp.zz * vec2(12.0, 10.0)) * sat(1.6 - px * 50.0) + 0.00045 * fGrid;
    // a little snow on the trouser cuffs above the boots
    float cuffSnow = sstep(0.32, 0.16, bp.y) * smoothstep(0.50, 0.85, weave.z * 0.65 + skN(bp.xz * 22.0) * 0.6 + 0.35);
    alb = mix(alb, vec3(0.80, 0.85, 0.92), cuffSnow * 0.30 * (1.0 - isBrownPack));
    if (isBrownPack > 0.05)
    {
        // TODO(port): the ripstop grid shimmers a little when backlit at 5 m (as in the original: same px fade)
        float rip = (step(0.82, fract(tl.x * 95.0)) + step(0.82, fract(tl.y * 95.0))) * 0.5 * sat(1.5 - px * 140.0);
        vec3 pAlb = vec3(0.024, 0.030, 0.044) * (0.90 + 0.18 * rip) * (0.72 + 0.28 * ao);
        // top lid seam + waterproof zip + pale reflective piping
        float lidD = abs(tl.y - 0.055 + 0.14 * tl.x * tl.x);
        float lidZip = sstep(0.0055, 0.0020, lidD) * step(abs(tl.x), 0.105);
        float pipeL = sstep(0.0032, 0.0010, abs(lidD - 0.009)) * step(abs(tl.x), 0.098);
        pAlb = mix(pAlb, vec3(0.008, 0.009, 0.012), lidZip);
        pAlb = mix(pAlb, vec3(0.55, 0.58, 0.62), pipeL * 0.75);
        // lower front stash pocket + vertical centre zip + orange zip pull
        vec2 pkB = abs(vec2(tl.x, tl.y + 0.095)) - vec2(0.068, 0.072);
        float pkSd = length(max(pkB, vec2(0.0))) + min(max(pkB.x, pkB.y), 0.0);
        float pkEdge = abs(pkSd);
        float pkSeam = sstep(0.0045, 0.0015, pkEdge);
        float inPk = step(pkSd, 0.0);
        pAlb = mix(pAlb, vec3(0.034, 0.042, 0.060), inPk * 0.65);
        pAlb = mix(pAlb, vec3(0.008, 0.010, 0.014), pkSeam * 0.85);
        float cZip = sstep(0.0035, 0.0012, abs(tl.x)) * step(-0.155, tl.y) * step(tl.y, -0.035);
        float zPull = sstep(0.009, 0.004, length(vec2(tl.x, tl.y + 0.045)));
        pAlb = mix(pAlb, vec3(0.010, 0.010, 0.012), cZip);
        pAlb = mix(pAlb, vec3(0.95, 0.28, 0.03), zPull);
        // two vertical webbing compression straps + dark buckles
        float stD = abs(abs(tl.x) - 0.078);
        float strap = sstep(0.012, 0.008, stD) * step(-0.22, tl.y) * step(tl.y, 0.14);
        float bkl = sstep(0.015, 0.010, stD) * sstep(0.016, 0.011, abs(tl.y + 0.01));
        float daisy = strap * step(0.75, fract(tl.y * 32.0));
        pAlb = mix(pAlb, vec3(0.014, 0.017, 0.024), strap * 0.9);
        pAlb = mix(pAlb, vec3(0.10, 0.11, 0.13), bkl);
        pAlb = mix(pAlb, vec3(0.06, 0.07, 0.09), daisy * 0.6);
        float pFold = 0.0022 * strap + 0.0030 * bkl - 0.0025 * lidZip - 0.0020 * pkSeam + 0.0005 * rip;
        alb = mix(alb, pAlb, isBrownPack);
        fold = mix(fold, pFold, isBrownPack);
        specS = mix(specS, 0.14 + 0.25 * bkl, isBrownPack);
        specP = mix(specP, 48.0, isBrownPack);
        sheen = mix(sheen, 0.18, isBrownPack);
    }

    // ---- the common tail: the folds as light sees them (sd = 1: no seam lines on this body; dark = 0)
    alb *= 1.0 - 0.30 * sat(-fold * 95.0);
    N = skierFoldNormal(N, V, VERTEX, fold);
    // fabric micro-relief: Tex.detail's slopes and height added in the ORIGINAL world axes (z mirrored here)
    vec3 wv = weave.xyz - 0.5;
    N = normalize(N + vec3(wv.x, wv.y, -wv.z) * (0.22 * cloth));
    // night: by moonlight the eye sees little colour; the lifts that make the figure stand out by day fall away
    float nk = u_skier.x;
    vec3 albL = alb;
    alb = mix(alb, vec3(dot(alb, vec3(0.30, 0.55, 0.15))), 0.4 * nk);
    float lift = 1.0 - 0.7 * nk;

    EMISSION = skierAmbient(alb, albL, N, V, VERTEX, ao, sheen, shell * kz, gloss, glossTint, lensK, lensV, nk);
    FOG = fogOut(VERTEX, CAMERA_POSITION_WORLD);
    ALBEDO = alb;
    NORMAL = N;
    METALLIC = 0.0;
    ROUGHNESS = 1.0;
    BACKLIGHT = alb * (0.24 * cloth * lift);
    v_m1 = vec4(specP, specS, sheen, cloth);
    v_m2 = vec4(shell * kz, lift, lensK, lensV);
    // (L2009: the final normal, pushed 3.5 cm off the surface, bias 0.0016)
    v_sh = vec4(sunShadowAtE(VERTEX + N * 0.035, 0.0016) * cloudShade(VERTEX), sunShadowValid() ? 1.0 : 0.0, 0.0, 0.0);
}
