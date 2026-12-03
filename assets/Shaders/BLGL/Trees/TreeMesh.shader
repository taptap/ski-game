// A tree drawn as real geometry (the fine and the coarse level): port of Cold Smoke src/14_trees.js treeVertex
// (TREE_SSL), TREE_FS and the tree shadow pass. One material per kind (u_tp), one StaticModel per tree and level;
// the original's 16-float instance record arrives as four instance uniforms (engine instancing batches them).
//
// Model data (tools/bake/bake_trees.js): POSITION / NORMAL in the ORIGINAL model frame (not flipped), COLOR =
// (kind, ao, open, bough id + 1) / 255, UV = tx.xy, UV2 = tx.zw. The node sits at the tree's foot (engine render
// space, incl. the original's 0.10 s sink) with a uniform scale s and no turn: vertex() does all of treeVertex in the
// original render frame and writes the offset from the foot back in object space (z negated, divided by s).
// Variants: tpass b (the boughs give way round the body; a window to the skier), tgrain b, tvar c.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Trees/TreeCommon.shaderinc"

// the original's Tex.detail (512^2 fbm: RG slopes, B height, A white noise), trilinear, repeat
uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;
// the sun's shadow as the original reads it for a tree (sampler sun_depth, render/SunDepth.lua); the material does not
// receive the engine cascades (shadows_disabled): docs/port/verify-softshadow.md
#include "res://Shaders/lib/SkiShadow.shaderinc"

uniform vec4 u_tp = vec4(0.0, 3.0, 0.0, 1.0);   // x gust phase at the render origin, y HWV of the kind, z kind, w vary
uniform vec4 u_tk = vec4(0.0);                  // the skier among the boughs: xy velocity (original x, z), z on, w window

instance uniform vec4 i0 = vec4(0.0, 0.0, 0.0, 1.0);   // foot (original render frame) xyz, size s = height / 10
instance uniform vec4 i1 = vec4(1.0, 0.0, 0.0, 1.0);   // cos, sin of the turn; LOD band lo, hi
instance uniform vec4 i2 = vec4(0.0, 0.0, 1.0, 1.0);   // lean x, z; girth; snow load
instance uniform vec4 i3 = vec4(0.5, 0.0, 0.0, 0.0);   // seed (stand), shake, shed bough id, shed time

varying vec4 v_bp;     // bind-pose position (original model frame); w: tx.x (the snow's height, sunk when shed)
varying vec4 v_sunA;   // fragment -> light: rgb sun term not shadowed (A0), a: the shadow (sun map, own shade, cloud)
varying vec4 v_sunB;   // rgb sun term x shadow (A1)

#define TREE_V0 (-0.9)
#define TREE_DV 11.35

void vertex()
{
    vec3 pos = VERTEX;
    vec3 nrm = NORMAL;
    vec4 c = VERTEX_COLOR;
    vec4 mat = vec4(floor(c.x * 255.0 + 0.5), c.y, c.z, floor(c.w * 255.0 + 0.5) - 1.0);
    vec4 tx = vec4(UV, UV2);
    float sc = i0.w;
    float gi = i2.z;
    float lev = tx.w;
    float tm = u_time.x;
    float isSnow = step(mat.x, 0.5);
    float curt = step(1.5, mat.x) * step(mat.x, 2.5) + step(4.5, mat.x);
    vec3 p = vec3(pos.x * gi, pos.y, pos.z * gi);
    float hh = tx.x;
    // a bough that sheds: its snow sinks and is gone, the bough springs up, swings and settles
    if (i3.w > 0.0005 && abs(mat.w - i3.z) < 0.5)
    {
        float gone = smoothstep(0.0, 0.4, i3.w);
        p.y = p.y - isSnow * tx.x * gone * 0.9 + lev * lev * 0.05 * (1.0 - exp(-4.0 * i3.w) * cos(i3.w * 15.0));
        hh = mix(tx.x, mix(tx.x, -0.3, gone), isSnow);
    }
    float ph = fract(i3.x) * 6.2832;
    vec2 wv = vec2(u_wind.x, -u_wind.z);
    float wl = max(length(wv), 0.05);
    vec2 wd = wv / wl;
    // gusts cross the forest as slow waves
    float gu = 0.5 + 0.5 * sin(dot(i0.xz, wd) * 0.045 + u_tp.x - tm * 0.8);
    float amp = (0.25 + 0.75 * gu * gu) * clamp(wl / 1.3, 0.3, 2.5);
    float shk = i3.y;
    float q = sat(pos.y * 0.1);
    p.y = p.y + lev * lev * (0.010 * amp * sin(tm * 2.3 + mat.w * 1.7 + ph) + 0.020 * shk * sin(tm * 21.0 + mat.w * 2.3));
    p = p + nrm * (curt * tx.z * (0.03 * amp * sin(tm * 3.1 + tx.x * 5.0 + ph) + 0.03 * shk * sin(tm * 23.0 + tx.x * 9.0)));
    vec3 lp = p * sc;
    // the stem bends from the foot, nodding with the gusts and circling a little; and it never grew quite straight
    vec2 bend = (wd * (0.55 + 0.45 * sin(tm * 1.13 + ph)) + vec2(-wd.y, wd.x) * (0.5 * sin(tm * 1.71 + ph * 1.3))) * (0.075 * amp)
              + vec2(sin(tm * 17.0 + ph), cos(tm * 15.0 + ph)) * (0.03 * shk) + i2.xy * 10.0;
    vec2 off = bend * (q * q * sc);
    vec3 wp = i0.xyz + vec3(lp.x * i1.x + lp.z * i1.y + off.x, lp.y, lp.z * i1.x - lp.x * i1.y + off.y);
    // the skier pushing through (tpass b): the boughs give way round a short capsule laid back along the way it came
    if (u_tk.z > 0.5)
    {
        vec3 pl = vec3(u_player.x, u_player.y, -u_player.z);
        vec3 rel = wp - pl;
        float dyv = rel.y - clamp(rel.y, 0.0, 1.85);
        vec2 back = -u_tk.xy * 0.2;
        float bl2 = max(dot(back, back), 1e-4);
        float tb = clamp(dot(rel.xz, back) / bl2, 0.0, 1.0);
        vec2 dxz = rel.xz - back * tb;
        float dh = length(dxz);
        float RB = 0.9;
        float wgt = (1.0 - smoothstep(0.0, RB, sqrt(dh * dh + dyv * dyv * 2.0))) * (1.0 - 0.55 * tb) * sat(lev * 1.2);
        if (wgt > 0.0)
        {
            float spd = length(u_tk.xy);
            vec2 along = spd > 0.5 ? u_tk.xy / spd : vec2(0.0);
            vec2 disp = (dxz / max(dh, 0.05) * (RB - min(dh, RB)) * 0.85 + along * (0.3 * sat(spd / 12.0))) * wgt;
            wp = wp + vec3(disp.x, 0.10 * wgt, disp.y);
        }
    }
    vec3 n = normalize(vec3(nrm.x, nrm.y * gi, nrm.z));
    vec3 tn = vec3(n.x * i1.x + n.z * i1.y, n.y, n.z * i1.x - n.x * i1.y);
    vec3 rel0 = wp - i0.xyz;
    VERTEX = vec3(rel0.x, rel0.y, -rel0.z) / sc;
    NORMAL = vec3(tn.x, tn.y, -tn.z);
    v_bp = vec4(pos, hh);     // (w: tx.x after shedding; vertex writes to UV do not reach fragment())
}

void fragment()
{
    vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    vec4 c = COLOR;
    vec4 mat = vec4(floor(c.x * 255.0 + 0.5), c.y, c.z, floor(c.w * 255.0 + 0.5) - 1.0);
    vec4 tx = vec4(v_bp.w, UV.y, UV2);
    float load = i2.w;
    // (screen derivatives first, before any discard)
    vec3 dpx = dFdx(wp);
    vec3 dpy = dFdy(wp);
    vec2 d1 = dFdx(tx.xy);
    vec2 d2 = dFdy(tx.xy);
    float fw = sqrt(0.5 * (dot(d1, d1) + dot(d2, d2)));
    float seed = fract(i3.x);
    vec4 n1 = texture(tDetail, v_bp.xz * 0.23 + v_bp.yy * vec2(0.17, 0.11) + seed);    // lumps
    vec4 n2 = texture(tDetail, v_bp.xy * 1.9 + v_bp.zz * vec2(1.3, 1.7));            // needles, grain
    if (IN_SHADOW_PASS)
    {
        // into the sun's map: the twigs throw the shadow of what is left of them, a pillow of its true outline
        // (the shadow pass honours only the alpha scissor, not discard: verify-trees.md)
        ALPHA = treeCut(mat, tx, 0.07, snowLine(load)) < 0.5 ? 0.0 : 1.0;
        ALPHA_SCISSOR_THRESHOLD = 0.5;
        ALBEDO = vec3(0.0);
    }
    else
    {
        vec3 toC = camO - wp;
        float dist = length(toC);
        vec3 V = toC / dist;
        // the hand-over between levels of detail (each level keeps its share of a still grain); a bough about to brush
        // the lens thins out and is gone
        float g = treeGrain(FRAGCOORD.xy);
        float kd = smoothstep(0.8, 1.7, dist);
        if (u_tk.w > 0.5) { kd = dist > 0.7 ? mix(0.4, 1.0, smoothstep(0.9, 3.2, dist)) : 0.0; }
        float keep = min(i1.w, kd);
        if (kd < 0.34 || g < i1.z || (keep < 0.999 && g >= keep)) { discard; }
        // tpass b: the boughs right between the lens and the skier are thinned, in a window that narrows toward the figure
        if (u_tk.w > 0.5)
        {
            vec3 pc = vec3(u_player.x, u_player.y + 0.9, -u_player.z);
            vec3 ab = pc - camO;
            float L2 = dot(ab, ab);
            if (L2 > 1.0)
            {
                float tt = clamp(dot(wp - camO, ab) / L2, 0.0, 1.0);
                vec3 dq = wp - camO - ab * tt;
                float rd = length(vec3(dq.x, dq.y * 0.55, dq.z));
                float rad = mix(2.0, 0.85, tt);
                float hole = (1.0 - smoothstep(rad * 0.5, rad, rd)) * (1.0 - smoothstep(0.82, 0.93, tt));
                if (hole > 0.0 && g < hole) { discard; }
            }
        }
        // which face of what is this (pillows and the stem are solid: their inner faces are never seen)
        // (a snow cushion's rim triangles have corner normals > 120 deg apart: the interpolated normal can pass through
        // zero, and normalize(0) is NaN, which the engine bloom spreads into an 18 px black square; verify-cliffs.md)
        vec3 nn = vec3(NORMAL.x, NORMAL.y, -NORMAL.z);
        float nl2 = dot(nn, nn);
        vec3 N0 = nl2 > 1e-12 ? nn * inversesqrt(nl2) : vec3(0.0, 1.0, 0.0);
        vec3 Ng = normalize(cross(dpx, dpy));
        if (dot(Ng, V) < 0.0) { Ng = -Ng; }
        float fc = dot(N0, Ng);
        if (fc < -0.2 && (mat.x < 0.5 || (mat.x > 2.5 && mat.x < 3.5))) { discard; }
        vec3 N = fc < 0.0 ? -N0 : N0;
        float ln = snowLine(load);
        if (treeCut(mat, tx, fw, ln + (n1.z - 0.5) * 0.03) < 0.5) { discard; }
        vec3 windO = vec3(u_wind.x, 0.0, -u_wind.z);
        float plast = dot(N, normalize(vec3(-windO.x, 0.3, -windO.z) + vec3(1e-4, 0.0, 0.0)));
        float snow; float bark; float thin; float tone; vec3 Ns;
        treeSurface(mat, tx, N, n1, n2, ln, load, plast, fw, snow, bark, thin, tone, Ns);
        vec3 tn = vec3(1.0);
        vec3 tb = vec3(1.0);
        if (u_tp.w > 0.5) { tn = needleTint(seed, u_tp.z); tb = barkTint(seed, u_tp.z); }
        vec3 L = tSunDir();
        // the sun's map as the original reads it here (14_trees.js L1261-1263): off the surface by 10 cm + 0.4 % of the
        // distance, along the normal turned to the sun for a sheet of twigs, bias 0.00012 (14 cm): a tree sees the
        // shadow of its own next tier, not of the twigs it sits in (the engine cascades' small bias shaded every tier
        // from the one above, 1-3 units too dark; this material no longer receives them: shadows_disabled)
        vec3 Nq = (thin > 0.5 && dot(N, L) < 0.0) ? -N : N;
        float shM = sunShadowAtE(toEngine(wp + Nq * (0.10 + 0.004 * dist)), 0.00012);
        // beyond the sun's map the tree still stands in its own shade (worked out as on a card, so the two agree),
        // weighted by the map's own coverage (shadowCover; 0 without SunDepth: the own shade everywhere)
        float shX = tCloudShade(wp) * shM;
        float cover = sunShadowCoverE(VERTEX);
        if (cover < 0.999)
        {
            float hq = sat((v_bp.y - TREE_V0) / TREE_DV);
            float ivz = dot(wp.xz - i0.xz, normalize(L.xz + vec2(1e-5, 0.0)));
            float ivw = u_tp.y * i2.z * i0.w;
            float ownS = smoothstep(mix(-0.45, -0.8, hq * hq), 0.25, ivz / (ivw * (1.0 - 0.8 * hq) + 0.3));
            ownS = max(ownS, smoothstep(0.55, 0.95, Ns.y) * (0.25 + 0.45 * hq) * sat(L.y * 4.0 + 0.1));
            ownS = ownS * mix(1.0, smoothstep(0.12, 0.55, mat.y * (0.3 + 0.7 * mat.z)), 0.6);
            shX = shX * mix(ownS, 1.0, cover);
        }
        vec3 eT; vec3 a0T; vec3 a1T;
        treeLightSplit(snow, bark, thin, tone, mat.y, mat.z, Ns, V, L, tn, tb, eT, a0T, a1T);
        EMISSION = clamp(eT + treeLamp(snow, bark, mat.y, Ns, wp), vec3(0.0), vec3(6e4));
        v_sunA = vec4(a0T, shX);
        v_sunB = vec4(a1T, 0.0);
        ALBEDO = vec3(0.0);
        FOG = tFog(wp, camO);
        ALPHA = 1.0;
        ALPHA_SCISSOR_THRESHOLD = 0.5;
    }
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS)
    {
        // (the sun map's shadow is in v_sunA.a already; shadows_disabled: no cascades here)
        float sh = v_sunA.a;
        DIFFUSE_LIGHT += u_sunCol.rgb * (v_sunA.rgb + v_sunB.rgb * sh);
    }
}
