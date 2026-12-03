// The far forest: every tree beyond the meshes as a card (a photograph of its kind from 12 bearings). Port of Cold
// Smoke src/14_trees.js cardVS / TREE_CARD_FS / treeCardShadow. The original rebuilt an instance list every frame;
// here each super-chunk of the course's tree grid is one static mesh (scripts/trees/TreeCards.lua: 10 corners per
// tree), and the per-frame choice the original made on the CPU is made per vertex from uniforms: the far edge (R,
// grown in over 60 m), the meshes' range r1c with its hand-over band (the card fades in by the still grain as the mesh
// fades out), the view wedge in which trees are meshes at all (out of it they stay cards, for their shadows).
//
// Vertex data (per corner): POSITION = foot (original axes, relative to the node), NORMAL = (s, cos, sin),
// TANGENT = (lean x, lean z, half-width x girth), UV = (corner 0..9, kind), UV2 = (seed, 8.5 x forest density
// toward the sun), COLOR = (ground slope at the foot x, z) / 4 + 0.5, load / 1.2.
//
// Shadows: in the shadow pass the card turns to the sun (alpha 0.62 at mip 1). The card does NOT take the engine's
// shadow (a camera-facing card would shade itself with its own sun-facing twin; shadows_disabled: not even computed).
// As the original: inside the sun's 62 m map (render/SunDepth.lua) it reads that map where the ray to the sun leaves
// the crown, beyond it (where nearly all cards are) the analytic own shade + the forest toward the sun.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Trees/TreeCommon.shaderinc"

uniform sampler2D tA : filter_linear_mipmap, repeat_disable;   // normal xy, depth, coverage
uniform sampler2D tB : filter_linear_mipmap, repeat_disable;   // snow, ao x open, snow depth share, bark
// the sun's map as the original reads it for a card inside its box (sampler sun_depth, render/SunDepth.lua)
#include "res://Shaders/lib/SkiShadow.shaderinc"

uniform vec4 u_cw = vec4(0.0, 1.0, 1.0, 7.0);       // the view wedge: forward xz (original frame), half-width slope, margin
uniform vec4 u_cr = vec4(48.0, 48.0, 8.0, 460.0);   // x mesh reach RM, y mesh range r1c, z its hand-over band, w far R
uniform vec4 u_cp = vec4(0.0);                      // the lens (original render frame) xyz, w vary (tvar != a)

varying vec4 v_a;   // photographs: k0 (k1 = k0 + 1 mod 12), kind, blend; uv.y
varying vec4 v_b;   // cos, sin, fade (card share); uv.x
varying vec4 v_c;   // size s, half-width x s, load, 8.5 x density
varying vec4 v_d;   // ground plane at the foot: slope x, z, height offset; seed

#define NK 12.0
#define NV 10.0
#define KSTEP 0.523599
#define V0C (-0.9)
#define V1C 10.45
#define DR2 7.2
#define PITCH_C 0.992809
#define PITCH_S 0.119712
#define PITCH_T 0.120579

void vertex()
{
    vec3 foot = VERTEX;                                  // original axes, from the node
    vec3 nodeE = MODEL_MATRIX[3].xyz;
    vec3 i0 = vec3(nodeE.x, nodeE.y, -nodeE.z) + foot;   // original render frame
    float s0 = NORMAL.x;
    float cs = NORMAL.y;
    float sn = NORMAL.z;
    vec3 tg = TANGENT;
    float load = COLOR.z * 1.2;
    float corner = mod(float(VERTEX_ID), 10.0);     // (10 corners per tree, in order)
    float kind = UV.y;
    float seed = UV2.x;
    float den8 = UV2.y;
    vec2 gs = (COLOR.xy - 0.5) * 4.0;
    // which trees are cards this frame, and how much
    vec2 dxz = i0.xz - u_cp.xz;
    float d = length(dxz);
    float al = dot(dxz, u_cw.xy);
    float sd = abs(dxz.x * u_cw.y - dxz.y * u_cw.x);
    bool cand = d < u_cr.x && al > -u_cw.w && sd < max(al, 0.0) * u_cw.z + u_cw.w;
    float fade = cand ? 1.0 - smoothstep(u_cr.y, u_cr.y - u_cr.z, d) : 1.0;
    float sc = s0 * smoothstep(u_cr.w, u_cr.w - 60.0, d);
    bool gone = fade <= 0.0 || sc <= 0.0;
    float cx = mod(corner, 2.0);
    float cy = floor(corner * 0.5 + 0.01) * 0.25;
    vec2 dh = IN_SHADOW_PASS ? normalize(tSunDir().xz + vec2(1e-5, 0.0)) : normalize(u_cp.xz - i0.xz + vec2(1e-5, 0.0));
    vec2 dl = vec2(dh.x * cs - dh.y * sn, dh.x * sn + dh.y * cs);
    float ang = atan(dl.x, dl.y) / KSTEP + NK;
    float k0 = floor(ang);
    float fr = ang - k0;
    vec3 rt = vec3(dh.y, 0.0, -dh.x);
    float uu = cx * 2.0 - 1.0;
    float vv = mix(V0C, V1C, cy);
    float q = sat(vv * 0.1);
    vec2 ln = tg.xy * (q * q * 10.0 * sc);
    // (the original sinks the card's foot by 0.10 s into the snow)
    vec3 wp = i0 + rt * (uu * tg.z * sc) + vec3(ln.x, vv * sc - 0.10 * sc, ln.y);
    if (gone) { wp = i0; }
    vec3 rel = wp - vec3(nodeE.x, nodeE.y, -nodeE.z);
    VERTEX = vec3(rel.x, rel.y, -rel.z);
    // (the card's own uv goes to the fragment in v_a.w / v_b.w: vertex writes to UV do not reach fragment(), and in
    // the shadow pass neither do writes to UV2)
    v_a = vec4(k0 - NK * floor(k0 / NK), kind, smoothstep(0.15, 0.85, fr), 1.0 - cy);
    v_b = vec4(cs, sn, fade, cx);
    v_c = vec4(sc, tg.z * sc, load, den8);
    v_d = vec4(gs, i0.y - dot(gs, i0.xz), seed);
}

// a normal out of a photograph's frame into the tree's
vec3 cardN(vec2 e, float ph)
{
    float cp = cos(ph);
    float sp = sin(ph);
    vec3 x = vec3(cp, 0.0, -sp);
    vec3 z = vec3(sp * PITCH_C, PITCH_S, cp * PITCH_C);
    vec3 y = cross(z, x);
    vec2 n = e * 2.0 - 1.0;
    return x * n.x + y * n.y + z * sqrt(max(1.0 - dot(n, n), 0.0));
}

void fragment()
{
    vec2 uv = vec2(v_b.w, v_a.w);
    float w = v_a.z;
    float k0 = v_a.x;
    float k1 = mod(k0 + 1.0, NK);
    float kind = v_a.y;
    vec2 uv0 = vec2((k0 + uv.x) / NK, (kind + uv.y) / NV);
    vec2 uv1 = vec2((k1 + uv.x) / NK, uv0.y);
    if (IN_SHADOW_PASS)
    {
        float k = w > 0.5 ? k1 : k0;
        // (the shadow pass honours only the alpha scissor, not discard: verify-trees.md)
        ALPHA = textureLod(tA, vec2((k + uv.x) / NK, uv0.y), 1.0).a < 0.62 ? 0.0 : 1.0;
        ALPHA_SCISSOR_THRESHOLD = 0.5;
        ALBEDO = vec3(0.0);
    }
    else
    {
        vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
        vec3 camO = toEngine(CAMERA_POSITION_WORLD);
        float g = treeGrain(FRAGCOORD.xy);
        vec3 toC = camO - wp;
        float dist = length(toC);
        float lod = clamp(log2(256.0 / (V1C - V0C) / max(v_c.x, 1e-3) * dist * 2.0 * u_camBasis.x / u_res.y), 0.0, 5.0);
        vec4 a0 = textureLod(tA, uv0, lod);
        vec4 a1 = textureLod(tA, uv1, lod);
        vec3 V = toC / dist;
        float kd = smoothstep(1.5, 5.0, dist);
        float al = mix(a0.a, a1.a, w);
        // (tgrain b: the outline cut clean at the middle of the band)
        if (al < 0.67 || (v_b.z < 0.999 && g < 1.0 - v_b.z) || g > kd || kd < 0.34) { discard; }
        vec4 b = mix(textureLod(tB, uv0, lod), textureLod(tB, uv1, lod), w);
        vec3 nl = normalize(mix(cardN(a0.xy, k0 * KSTEP), cardN(a1.xy, k1 * KSTEP), w));
        vec3 N = vec3(nl.x * v_b.x + nl.z * v_b.y, nl.y, nl.z * v_b.x - nl.x * v_b.y);
        // every pixel back where it stood on the tree
        float dz = (mix(a0.z, a1.z, w) - 0.5) * DR2 * v_c.x;
        vec3 Vh = normalize(vec3(V.x, 0.0, V.z) + vec3(1e-5, 0.0, 0.0));
        vec3 wt = wp + Vh * dz + vec3(0.0, dz * PITCH_T, 0.0);
        // (a bough the slope has buried stays buried)
        if (wt.y < dot(v_d.xy, wt.xz) + v_d.z - 0.12 * v_c.x) { discard; }
        float ln = snowLine(v_c.z) / 0.16;
        float snow = b.x * smoothstep(ln - 0.08, ln + 0.08, b.z + 0.08);
        float ao = b.y;
        float bark = b.w;
        float thin = (1.0 - b.x) * (1.0 - b.w);
        vec3 tn = vec3(1.0);
        vec3 tb = vec3(1.0);
        if (u_cp.w > 0.5) { tn = needleTint(v_d.w, kind); tb = barkTint(v_d.w, kind); }
        // the tree's own shade, worked out: the far side of the crown in shade, less so toward the thin top
        vec3 L = tSunDir();
        float hq = sat(1.0 - uv.y);
        vec2 Lh = normalize(L.xz + vec2(1e-5, 0.0));
        vec2 pr = vec2(Vh.z, -Vh.x) * ((uv.x * 2.0 - 1.0) * v_c.y) + Vh.xz * dz;
        float rs = dot(pr, Lh);
        float ownS = smoothstep(mix(-0.45, -0.8, hq * hq), 0.25, rs / (v_c.y * (1.0 - 0.8 * hq) + 0.3));
        ownS = max(ownS, smoothstep(0.55, 0.95, N.y) * (0.25 + 0.45 * hq) * sat(L.y * 4.0 + 0.1));
        ownS = ownS * mix(1.0, smoothstep(0.12, 0.55, b.y), 0.6);
        // what stands toward the sun: the forest's density (beyond the original's shadow map: all of a card's life)
        vec3 wq = wt + L * (max(0.0, v_c.y * (1.0 - 0.6 * hq) + 0.4 * v_c.x - rs) / max(length(L.xz), 0.2));
        // inside the sun's map, as the original (14_trees.js L1330-1332): the map where the ray to the sun leaves the
        // crown (clear of the card's own sun-facing twin), bias 0.0003 (36 cm); the density stands in only beyond the
        // map, by its coverage (shadowCover). Without SunDepth: 1 and 0, the density everywhere.
        float shC = sunShadowAtE(toEngine(wq + N * 0.25), 0.0003);
        float cov = sunShadowCoverE(toEngine(wq));
        float shX = ownS * tCloudShade(wq) * shC * mix(exp(-v_c.w * pow(1.0 - hq, 1.5)), 1.0, cov);
        vec3 eT; vec3 a0T; vec3 a1T;
        treeLightSplit(snow, bark, thin, 0.4, ao, 1.0, N, V, L, tn, tb, eT, a0T, a1T);
        EMISSION = eT + treeLamp(snow, bark, ao, N, wt);
        // fragment -> light through the light stage's own inputs (verify-render.md 1a: carried unclamped)
        ALBEDO = a1T;
        BACKLIGHT = a0T;
        ROUGHNESS = shX;
        FOG = tFog(wp, camO);
        ALPHA = 1.0;
        ALPHA_SCISSOR_THRESHOLD = 0.5;
    }
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS)
    {
        DIFFUSE_LIGHT += u_sunCol.rgb * (BACKLIGHT + ALBEDO * ROUGHNESS);
    }
}
