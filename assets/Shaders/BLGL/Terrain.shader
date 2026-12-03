// The terrain: snow, rock and glitter on the 8-level clipmap and the fine patch under the skier.
// Port of Cold Smoke 04_terrain.js (terrainVertex / patchVertex / TERRAIN_FS) with 04b_snow.js (Variants 'snowr' b:
// soft glints, berms, groomed run; 'glint' b; 'rock' b). Lua side: scripts/terrain/Terrain.lua (a material per level
// + the patch), data: scripts/terrain/Clipmap.lua. Everything is computed in the ORIGINAL render frame (x right, y up,
// z uphill = engine z negated), so the formulas read as the original's.
//
// Lighting split (docs/port/03 §3.0, verify-render.md 1a): the sun is the engine's directional light; light() takes
// only the sun colour from u_sunCol. Everything the original multiplies by the shadow term sh is folded in fragment()
// into coefficients of sh, sh0 - sh and sh (1 - sh), carried to light() in two varyings (plus ALBEDO / BACKLIGHT /
// ROUGHNESS for the red-rock walls); everything else (sky, bounce, twilight, sky reflection, far forest, spindrift,
// headlamp) goes to EMISSION, fog to FOG.
//
// The sun's shadow is the original's (04_terrain.js L1012 shadowSoft: soft, contact-hardening, from the game's own
// 62 m sun map, render/SunDepth.lua through lib/SkiShadow.shaderinc), and beyond that map, as there, none: the forest
// streaks stand in, weighted by the map's own coverage (shadowCover). The material does not receive the engine's
// cascades (shadows_disabled: their PCF is not paid either; it still casts into them and into SunDepth). Without
// SunDepth (off, or before its first frame) the snow has no map shadow, as beyond the box. docs/port/verify-softshadow.md
shader_type spatial;
render_mode cull_back, world_vertex_coords, ambient_light_disabled, shadows_disabled;

// the skier's tracks (scripts/terrain/Tracks.lua binds tTrk / tTrkL / tTrkF on every terrain material)
#define SKI_TRACKS

#include "res://Shaders/lib/Globals.shaderinc"
#include "res://Shaders/lib/Common.shaderinc"
// the thrown snow's shadow (SL.sprayTau): sampler spray_sun, bound by scripts/fx/Spray.lua (Spray.bindSunTau)
#include "res://Shaders/BLGL/Spray/SpraySunTau.shaderinc"
// the sun's map (sampler sun_depth, bound by render/SunDepth.lua through Globals). Samplers (the engine's limit of 8):
// spray_sun, sun_depth, clipH, clipNS, snowTex, tTrk, tTrkL, tTrkF; the sky LUT is read from rows 512..575 of clipNS
// (SKI_SKY_LUT_FETCH below, copied there by scripts/terrain/Clipmap.lua CM.copySky)
#include "res://Shaders/lib/SkiShadow.shaderinc"

// clip atlases (scripts/terrain/Clipmap.lua): H rgba32f 2048 x 256 (height - 0.36 z, density, mountain/-rock, trunk AO),
// NS rgba16f 2048 x 512 (rows 0..255 N: slope x, slope z, ao, density; rows 256..511 S: horizon tan, 1/d, h, mountain)
uniform highp sampler2D clipH : filter_nearest, repeat_disable;
uniform highp sampler2D clipNS : filter_nearest, repeat_disable;

// the sky-view LUT (128 x 64) from rows 512..575 of clipNS, bilinear and clamped as SceneAtmo's own sampler
// (lib/SceneAtmo.shaderinc SKI_SKY_LUT_FETCH: no sky_lut sampler on this material)
#define SKI_SKY_LUT_FETCH
vec3 skyLutFetch(vec2 uv)
{
    vec2 st = uv * vec2(128.0, 64.0) - 0.5;
    vec2 c0 = floor(st);
    vec2 f = st - c0;
    ivec2 i0 = clamp(ivec2(c0), ivec2(0), ivec2(127, 63));
    ivec2 i1 = clamp(ivec2(c0) + ivec2(1), ivec2(0), ivec2(127, 63));
    ivec2 o = ivec2(0, 512);
    vec3 a = texelFetch(clipNS, o + i0, 0).rgb;
    vec3 b = texelFetch(clipNS, o + ivec2(i1.x, i0.y), 0).rgb;
    vec3 c = texelFetch(clipNS, o + ivec2(i0.x, i1.y), 0).rgb;
    vec3 d = texelFetch(clipNS, o + i1, 0).rgb;
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// tSnow, tSnowF, tDetail (layers 0, 1, 2)
uniform sampler2DArray snowTex : filter_linear_mipmap, repeat_enable;
#ifdef SKI_TRACKS
// the three maps of 17_tracks.js (near heights, near baked light, far): scripts/terrain/Tracks.lua
uniform sampler2D tTrk : filter_linear_mipmap, repeat_enable;
uniform sampler2D tTrkL : filter_linear_mipmap, repeat_enable;
uniform sampler2D tTrkF : filter_linear_mipmap, repeat_enable;
#endif

// per level (the original's M.lv, M.tc, M.p, M.pt, M.pk, M.alp)
uniform vec4 u_lv;     // x cell, y cx - origin.x / cell, z cz - origin.z / cell, w geomorph on (patch: quad in cells)
uniform vec4 u_tc;     // xy own window centre texel (& 255), zw parent's
uniform vec4 u_p;      // x HREF * origin.z - origin.y, y level (-1 patch), z parent scale (0.5 / 1), w sky sheen
uniform vec4 u_pt;     // x rock bands blend, y extra rock, zw patch corner (render frame)
uniform vec4 u_pk;     // xy patch centre (render), z ski depth D, w patch in use
uniform vec4 u_alp;    // x mountain style (0 hanyan, 1 alpine, 2 redrock)
uniform vec4 u_atl;    // x atlas column of this level, y of the parent
uniform vec4 u_ptc;    // xy patch corner texel in level 0
// tracks (17_tracks.js Tracks.frame, render frame) - zero until the tracks port sets them (Terrain.tracks)
uniform vec4 u_tk;     // trail box: xy axis, zw extent along it
uniform vec4 u_tb;     // x, y extent across; z snow open ahead of the boot; w riding deep (0..1)
uniform vec4 u_sa0;    // ski A: C, A, B (skiPress / skiShade)
uniform vec4 u_sa1;
uniform vec4 u_sa2;
uniform vec4 u_sb0;    // ski B
uniform vec4 u_sb1;
uniform vec4 u_sb2;
uniform vec4 u_la0;    // leg A: knee (w shin radius), hip (w thigh radius)
uniform vec4 u_la1;
uniform vec4 u_lb0;    // leg B
uniform vec4 u_lb1;
// SnowLook (04b_snow.js): sf (fine glints, soft glints), sg (groomed, berms, tsh, tier), sn (table z0, 1/dz, on), ct
uniform vec4 u_sf;
uniform vec4 u_sg;
uniform vec4 u_sn;
uniform vec4 u_ct[16];

varying vec4 v_misc;   // x geomorph al, y patch displacement dy
varying vec4 v_snw;    // the run's lie (snowCourse): x - centre, half width, powder, ridge
varying vec4 v_sunA;   // rgb: coefficient of sh; a: of (sh0 - sh) * ALBEDO
varying vec4 v_sunB;   // x: of sh (1 - sh) * ALBEDO * SSS colour; y: extra occlusion shX; z: contact shadow cap; w: trW * forest

#include "res://Shaders/lib/TerrainVertex.shaderinc"
#include "res://Shaders/lib/TerrainAtmo.shaderinc"
#include "res://Shaders/lib/TerrainLib.shaderinc"

void vertex()
{
    float on = IN_SHADOW_PASS ? 0.0 : 1.0;
    TerrV t;
    if (u_p.y < -0.5) { t = patchVertex(UV, on); } else { t = terrainVertex(UV, on); }
    vec3 P = vec3(t.wp.x, t.wp.y, -t.wp.z);
    // into the sun's maps the snow goes 10 cm further from the sun than it is (04_terrain.js L198), and, as the
    // original's rasterizer slope bias of that pipeline (L197: depthBias 2, depthBiasSlope 4), 4 map texels times the
    // slope of the snow against the light further still: so the snow does not shadow itself at a low sun through the
    // 1 cm receiver bias of shadowSoft. The SunDepth view has no raster bias, so it is done here per vertex (the slope
    // from the level's heights). Along u_sunDir (engine space): the SunDepth view has no light, its
    // MAIN_LIGHT_DIRECTION is the engine default (0, 0, -1)
    if (IN_SHADOW_PASS)
    {
        vec3 Ls = normalize(u_sunDir.xyz);
        float push = 0.10;
        if (u_p.y > -0.5)
        {
            ivec2 tv = ivec2(u_tc.xy + UV - vec2(64.0));
            float c2 = 2.0 * u_lv.x;
            float sx = (clipFetchH(u_atl.x, tv + ivec2(1, 0)) - clipFetchH(u_atl.x, tv - ivec2(1, 0))) / c2;
            float sz = (clipFetchH(u_atl.x, tv + ivec2(0, 1)) - clipFetchH(u_atl.x, tv - ivec2(0, 1))) / c2 + 0.36;
            float nl = max(dot(normalize(vec3(-sx, 1.0, sz)), Ls), 0.05);
            push += 4.0 * 124.0 / max(u_sdP.y, 1.0) * min(sqrt(max(1.0 - nl * nl, 0.0)) / nl, 10.0);
        }
        P -= Ls * push;
    }
    VERTEX = P;
    NORMAL = vec3(0.0, 1.0, 0.0);
    v_misc = vec4(t.al, t.dy, 0.0, 0.0);
    v_snw = u_sn.z > 0.5 ? snowCourse(t.wp) : vec4(0.0, 40.0, 0.0, 0.0);
}

vec4 nsFetch(float col, ivec2 t, int row) { return texelFetch(clipNS, ivec2(int(col), row) + (t & ivec2(255)), 0); }
// bilinear inside a level's toroidal window; tc in texels (the original's uv * 256 - 0.5)
vec4 nsBil(float col, vec2 tc, int row)
{
    vec2 c0 = floor(tc);
    vec2 f = tc - c0;
    ivec2 i0 = ivec2(c0);
    ivec2 i1 = i0 + ivec2(1);
    return mix(mix(nsFetch(col, i0, row), nsFetch(col, ivec2(i1.x, i0.y), row), f.x),
        mix(nsFetch(col, ivec2(i0.x, i1.y), row), nsFetch(col, i1, row), f.x), f.y);
}

void fragment()
{
    vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    vec3 player = playerO();
    float al = v_misc.x;
    // where this point lies in its level's window and its parent's (the original's uvn, in texels)
    vec2 rel = wp.xz / u_lv.x - u_lv.yz;
    vec2 tcf = u_tc.xy + rel;
    vec2 tcc = u_tc.zw + rel * u_p.z;
    vec4 sm = nsBil(u_atl.x, tcf, 0);
    vec4 hz4 = nsBil(u_atl.x, tcf, 256);
    if (al > 0.0)
    {
        sm = mix(sm, nsBil(u_atl.y, tcc, 0), al);
        hz4 = mix(hz4, nsBil(u_atl.y, tcc, 256), al);
    }
    vec3 camO = vec3(CAMERA_POSITION_WORLD.x, CAMERA_POSITION_WORLD.y, -CAMERA_POSITION_WORLD.z);
    vec3 toCam = camO - wp;
    float dist = length(toCam);
    vec3 V = toCam / dist;
    vec3 L = tSunDir();
    vec2 wxz = wp.xz + u_origin.xz;
    // wind-worked snow at three sizes: drifts, slabs and ripples, grain
    vec4 d1 = texSnow(wxz / 12.8);
    vec4 d2 = texSnowF(wxz / 2.56 + vec2(0.37, 0.11));
    vec4 d3 = texSnow(wxz / 40.96 + vec2(0.71, 0.23));
    float f1 = 1.0 - smoothstep(40.0, 420.0, dist);
    float f2 = 1.0 - smoothstep(5.0, 46.0, dist);
    float f3 = 1.0 - smoothstep(60.0, 420.0, dist);
    vec3 Nm = normalize(vec3(-sm.x, 1.0, -sm.y));
    float mnt = sat(hz4.w);
    // crags on the walls, finer than the mesh can carry
    vec4 e1 = texDetail(wxz / 341.33333 + vec2(0.13, 0.71));
    vec4 e2 = texDetail(wxz / 1024.0 + vec2(0.57, 0.29));
    float q1 = e1.z * 2.0 - 1.0;
    float q2 = e2.z * 2.0 - 1.0;
    float cw = mnt * smoothstep(50.0, 170.0, dist);
    vec2 cs = ((q1 / sqrt(q1 * q1 + 0.012)) * (e1.xy - 0.5) * 1.5 + (q2 / sqrt(q2 * q2 + 0.012)) * (e2.xy - 0.5) * 1.9) * (-cw);
    vec3 Nc = normalize(vec3(-(sm.x + cs.x * 0.4), 1.0, -(sm.y + cs.y * 0.4)));
    // what holds snow on a wall: the ledge at the top of each bed, a gully, relief too small for the mesh
    float tau = 0.0;
    float bench = 0.0;
    float hold = 0.0;
    vec4 sa = vec4(0.5);
    float lb = 0.5;
    vec4 e3 = vec4(0.5);
    float conc = (1.0 - sm.z) * 2.0;
    if (mnt > 0.001)
    {
        tau = strataAt(wxz, wp.y + u_origin.y);
        lb = texDetailLod(vec2((wxz.x + wxz.y) / 1024.0, (floor(tau + 0.5) + 0.5) / 16.0), 1.0).z;
        bench = smoothstep(0.30, 0.44, abs(fract(tau) - 0.5) + (lb - 0.5) * 0.5);
        sa = texDetail(vec2((wxz.x + wxz.y) / 1024.0, tau));
        e3 = texDetail(wxz / 73.0 + vec2(0.41, 0.07));
        hold = bench * 0.16 + conc * 0.40 + max((sa.z - 0.5) * 0.10 + (e1.z - 0.5) * 0.22 + (e2.z - 0.5) * 0.12 + (e3.z - 0.5) * 0.28, -0.20);
    }
    // rock shows through where the mountain is too steep to hold snow; toward the run, under trees and near the lens
    // the snow closes over it
    float rgate = sat((mnt - 0.07) * 9.0) * (1.0 - smoothstep(0.04, 0.25, sm.w));
    float shut = 0.30 * (1.0 - smoothstep(45.0, 120.0, dist)) + 0.5 * (1.0 - rgate);
    float rock = (1.0 - smoothstep(0.548, 0.612, Nc.y + (d1.z - 0.5) * 0.16 + hold + shut)) * step(0.001, rgate);
    vec3 rk = vec3(0.0, 0.5, 0.0);       // (x: top of the band in the bed, y: its height, z: in the band)
    if (u_alp.x > 1.5 && mnt > 0.001)
    {
        // Red Rock Crest: every steep face is bare sandstone; snow only on floors, banks and ledges
        float wy = wp.y + u_origin.y;
        float driftN = texDetail(vec2((wxz.x + wxz.y) / 36.0, wy / 24.0)).z;
        float edgeMask = smoothstep(0.006, 0.030, mnt);
        float steepRock = 1.0 - smoothstep(0.68, 0.78, Nc.y + (driftN - 0.5) * 0.14);
        rock = steepRock * edgeMask * (1.0 - smoothstep(0.04, 0.25, sm.w));
    }
    else if (u_pt.x > 0.001 && mnt > 0.001)
    {
        // (Variants 'rock' b) bands: the riser of each bed of the strata, cut into blocks by four families of joints
        float fr = fract(tau);
        float bed = floor(tau);
        float bm = bed - 16.0 * floor(bed / 16.0);
        float bn = texDetailLod(vec2((wxz.x + wxz.y) / 2900.0 + bm * 0.37, (wxz.x - wxz.y) / 4100.0 + bm * 0.213), 0.0).z;
        float cl = sat((0.86 + u_pt.y - Nc.y - shut) * 3.4 + (bn - 0.5) * 4.0 + (lb - 0.5) * 0.8 - conc * 1.1 - smoothstep(0.04, 0.25, sm.w) * 2.0);
        float hw = cl * (0.42 + 0.5 * u_pt.y);
        float ctr = 0.47 + (sa.x - 0.5) * 0.08;
        float top = ctr + hw + (sa.x - 0.5) * 0.05 + (e1.z - 0.5) * 0.03;
        float bot = ctr - hw + (e3.z - 0.5) * 0.40 * hw + (e2.z - 0.5) * 0.30 * hw + max(conc - 0.15, 0.0) * 0.8;
        float ew = 0.02 + dist * 0.00003;
        float rb = sat((top - fr) / ew) * sat((fr - bot) / (ew * 2.5)) * smoothstep(0.05, 0.12, hw);
        rb = max(rb, sat(cl * 2.0 - 0.95) * (1.0 - smoothstep(0.44, 0.56, lb + (sa.x - 0.5) * 0.3))) * step(0.001, rgate);
        vec2 fd = normalize(sm.xy + vec2(1e-5, 0.0));
        vec4 jw = pow(abs(vec4(fd.x, fd.y, (fd.x + fd.y) * 0.70711, (fd.x - fd.y) * 0.70711)), vec4(10.0));
        float jo = fract(sin(bm * 12.9898 + 4.1) * 43758.547) * 0.22 + (e1.z - 0.5) * 0.30 + (e3.z - 0.5) * 0.16;
        vec4 jc = vec4(wxz.y * (11.0 / 1024.0), wxz.x * (11.0 / 1024.0), (wxz.x - wxz.y) * (8.0 / 1024.0), (wxz.x + wxz.y) * (8.0 / 1024.0)) + jo;
        vec4 jA = smoothstep(vec4(0.035), vec4(0.075), abs(fract(jc) - 0.5));
        vec4 jB = smoothstep(vec4(0.04), vec4(0.10), abs(fract(jc * 3.0 + vec4(0.31, 0.57, 0.13, 0.79) + (sa.y - 0.5) * 0.8) - 0.5) + (sa.z - 0.5) * 0.25);
        float jm = dot(jw, jA * mix(vec4(1.0), jB, 0.6)) / (jw.x + jw.y + jw.z + jw.w);
        rb *= mix(1.0, jm, smoothstep(0.02, 0.10, hw));
        rk = vec3(top, max(top - bot, 0.05), rb);
        rock = mix(rock, rb, u_pt.x);
    }
    // boulders and drops out on the run (marked below zero in the mountain channel): bare where steep
    float frock = sat(-hz4.w * 1.4);
    if (frock > 0.001)
    {
        tau = strataAt(wxz, wp.y + u_origin.y);
        rock = max(rock, smoothstep(0.42, 0.62, frock * 0.8 + (d2.z - 0.5) * 0.55 + (d1.z - 0.5) * 0.35)
            * (1.0 - smoothstep(0.56, 0.76, Nc.y + (d2.z - 0.5) * 0.18 + (d1.z - 0.5) * 0.1)));
    }
    vec2 sdir0 = normalize(L.xz + vec2(1e-4, 0.0));
    float tanE0 = L.y / max(length(L.xz), 1e-3);
    vec2 g1 = snowSlope(d1) * (0.81 * f1);
    vec2 g2 = snowSlope(d2) * (0.81 * f2);
    vec2 g3 = snowSlope(d3) * (0.5 * f3);
    vec2 slope = sm.xy + cs + g1 + g2 + g3;
    if (u_alp.x < 1.5) { slope += snowSlope(d1) * rock * 1.2; }
    // --- the groomed run (snr6): ripples planed off, the corduroy and the lanes of the passes
    float groom = 0.0;
    float lane = 1.0;
    float fu = abs(dFdx(v_snw.x)) + abs(dFdy(v_snw.x));
    if (u_sg.x > 0.5 && u_sg.w < 1.5 && u_alp.x < 1.5)
    {
        groom = (1.0 - smoothstep(-1.0, 6.0, abs(v_snw.x) - v_snw.y)) * (1.0 - smoothstep(0.02, 0.12, mnt)) * (1.0 - v_snw.z) * (1.0 - v_snw.w) * (1.0 - rock);
        slope -= (g1 * 0.6 + g2) * (0.85 * groom);
        float gk = groom * (1.0 - smoothstep(60.0, 320.0, dist));
        if (gk > 0.002)
        {
            float u = v_snw.x;
            float P = 0.032;
            float t = fract(u / P) * 2.0 - 1.0;
            float rib = -4.0 * t * 0.0035 / P * (1.0 - smoothstep(0.18 * P, 0.55 * P, fu));
            float lu = u / 4.2;
            float li = floor(lu);
            float lf2 = lu - li;
            float lr = fract(sin(li * 12.9898 + 4.1) * 43758.547);
            lane = 1.0 + (lr - 0.5) * 0.05 * gk;
            float seam = (smoothstep(0.0, 0.02, lf2) - smoothstep(0.02, 0.05, lf2) - smoothstep(0.95, 0.98, lf2) + smoothstep(0.98, 1.0, lf2)) * 0.6 * (1.0 - smoothstep(0.1, 0.4, fu));
            slope.x += (rib + (lr - 0.5) * 0.06 + seam) * gk;
        }
    }
    // --- the middle distance (15..250 m): wind pillows and sastrugi, light and shade only
    float fM = smoothstep(12.0, 32.0, dist) * (1.0 - smoothstep(170.0, 300.0, dist)) * (1.0 - rock) * (1.0 - 0.6 * smoothstep(0.04, 0.25, sm.w));
    float KP = 1.8;
    float KS = 0.42;
    vec2 gM = vec2(0.0);
    float mshM = 1.0;
    vec2 jaM = dFdx(wxz);
    vec2 jbM = dFdy(wxz);
    if (fM > 0.002 && u_sg.z < 0.5)
    {
        vec4 pz = texDetail(wxz / 512.0 + vec2(0.23, 0.67));
        float wS = smoothstep(0.42, 0.62, pz.z);
        float wP = 0.55 + 0.45 * (1.0 - smoothstep(0.40, 0.62, pz.z));
        float lP = footLod(jaM * 4.0, jbM * 4.0);
        vec2 sk = vec2(16.0, 2.0);
        float lS = footLod(jaM * sk, jbM * sk);
        vec4 pil = texDetailLod(wxz / 128.0 + vec2(0.61, 0.17), lP);
        vec4 sas = texDetailLod(vec2(wxz.x / 32.0, wxz.y / 256.0) + vec2(0.29, 0.83), lS);
        float qs = sas.z * 2.0 - 1.0;
        float rs = qs / sqrt(qs * qs + 0.015);
        gM = (pil.xy - 0.5) * (KP * 96.0 / 128.0) * wP - rs * (sas.xy - 0.5) * vec2(KS * 96.0 / 32.0, KS * 96.0 / 256.0) * wS;
        // the crests' shadows: is the relief 3 m toward the sun higher than the sun stands above this spot?
        float hp = (pil.z - 0.5) * 2.32 * KP * wP - sqrt(qs * qs + 0.015) * KS * wS;
        vec2 sp = wxz + sdir0 * 3.0;
        float qs2 = texDetailLod(vec2(sp.x / 32.0, sp.y / 256.0) + vec2(0.29, 0.83), lS).z * 2.0 - 1.0;
        float hs = (texDetailLod(sp / 128.0 + vec2(0.61, 0.17), lP).z - 0.5) * 2.32 * KP * wP - sqrt(qs2 * qs2 + 0.015) * KS * wS;
        float tM = max(tanE0 - dot(sm.xy, sdir0), 0.03);
        mshM = 1.0 - fM * smoothstep(tM * 0.8, tM * 1.3 + 0.02, (hs - hp) / 3.0);
        gM *= fM;
    }
    slope += gM;
    // a ledge is flatter than the face it sits on (and the snow on the bench above each band)
    float cap = smoothstep(rk.x, rk.x + 0.015, fract(tau)) * (1.0 - smoothstep(rk.x + 0.07, rk.x + 0.14, fract(tau))) * step(0.001, rk.y - 0.051) * u_pt.x;
    slope *= 1.0 - 0.45 * max(bench, cap) * (1.0 - rock) * (1.0 - smoothstep(0.62, 0.80, Nc.y)) * sat(mnt * 5.0);
    vec2 sdir = normalize(L.xz + vec2(1e-4, 0.0));
    float tanE = L.y / max(length(L.xz), 1e-3);
    // the sun's height above the lie of the slope here
    float t3 = max(tanE - dot(sm.xy, sdir), 0.03);
    // the skier's own tracks (17_tracks.js): height against untouched snow, slopes, wall shadow, sky
    float trH = 0.0;
    vec2 trS = vec2(0.0);
    float trSh = 1.0;
    float trAo = 1.0;
    float trC = 0.0;
    float trG = 0.0;
    vec2 ja = dFdx(wxz);
    vec2 jb = dFdy(wxz);
    vec2 pr = wp.xz - player.xz;
    float pd = length(pr);
#ifdef SKI_TRACKS
    // (maps and u_tk / u_tb from scripts/terrain/Tracks.lua; verified in docs/port/verify-tracks.md)
    float ta = dot(pr, u_tk.xy);
    float tbb = dot(pr, vec2(-u_tk.y, u_tk.x));
    if (pd < 21.0 && ta > u_tk.z && ta < u_tk.w && tbb > u_tb.x && tbb < u_tb.y)
    {
        float la = length(ja);
        float lb2 = length(jb);
        float fp = pow(min(la, lb2), 0.6) * pow(max(la, lb2), 0.4);
        float wN = 1.0 - smoothstep(4.2, 4.8, pd);
        if (wN > 0.0)
        {
            float tl = clamp(log2(fp * 80.0), 0.0, 6.0);
            vec2 tu = wxz / 12.8;
            float wb = sat(1.0 - tl * 2.0);
            vec4 lt = vec4(0.0);
            if (wb < 1.0) { lt = textureLod(tTrkL, tu, tl) * (1.0 - wb); }
            if (wb > 0.0) { lt += trackSmooth(tu, 1.0) * wb; }
            vec4 tq = textureLod(tTrk, tu, tl);
            trH = tq.x * wN;
            trG = tq.y * wN;
            trC = trH;
            if (wb > 0.0 && pd < 2.4) { trC = mix(trH, trackSmooth(tu, 0.0).x, wb); }
            trS = lt.zw * wN;
            trSh = 1.0 - wN * smoothstep(0.47, 0.53, lt.x);
            trAo = mix(1.0, lt.y, wN);
        }
        if (wN < 1.0)
        {
            float wF = (1.0 - wN) * (1.0 - smoothstep(17.5, 21.0, pd));
            float tl = max(log2(fp * 20.0), 0.0);
            float te = exp2(floor(tl)) / 1024.0;
            vec2 tu = wxz / 51.2;
            vec4 fq = textureLod(tTrkF, tu, tl);
            float h0 = fq.x;
            trH += (h0 - 0.6) * 0.8 * wF;
            trG += fq.y * wF;
            trS += vec2(textureLod(tTrkF, tu + vec2(te, 0.0), tl).x - textureLod(tTrkF, tu - vec2(te, 0.0), tl).x,
                textureLod(tTrkF, tu + vec2(0.0, te), tl).x - textureLod(tTrkF, tu - vec2(0.0, te), tl).x) * (0.8 * wF / (te * 102.4));
            float hz = (textureLod(tTrkF, tu + sdir * (0.07 / 51.2), tl).x - h0) / 0.07;
            hz = max(hz, (textureLod(tTrkF, tu + sdir * (0.16 / 51.2), tl).x - h0) / 0.16);
            hz = max(hz, (textureLod(tTrkF, tu + sdir * (0.36 / 51.2), tl).x - h0) / 0.36);
            trSh *= 1.0 - wF * smoothstep(t3 * 0.7, t3 * 1.3, hz * 0.8);
            trAo *= 1.0 - wF * 0.18 * sat((0.6 - h0) * 19.2);
        }
    }
#endif
    // what a ski leaves: pressed snow ironed to a dull gloss (pol), pushed-aside snow loose and bright (loose)
    float lg = sat(trG);
    float pol = smoothstep(0.001, 0.009, -trH) * (1.0 - lg);
    float loose = max(smoothstep(0.0, 0.03, trH), lg);
    slope += trS - g2 * (0.9 * pol);
    if (lg > 0.02)
    {
        float fpl = max(length(ja), length(jb));
        vec4 gq = texDetailLod(wxz / 0.6 + vec2(0.43, 0.19), max(log2(fpl * 512.0 / 0.6) + 0.5, 0.0));
        slope += (gq.xy - 0.5) * (0.9 * lg * (1.0 - smoothstep(0.02, 0.08, fpl)));
    }
    // skis, boots and legs on the snow: x the sun they take, y the sky
    vec2 skS = vec2(1.0);
    if (pd < 2.4 && u_tb.w < 0.98) { skS = mix(contactShade(wp + vec3(0.0, trC - v_misc.y, 0.0), L), vec2(1.0), smoothstep(0.1, 0.6, u_tb.w)); }
    vec3 N = normalize(vec3(-slope.x, 1.0, -slope.y));
    float ndl = dot(N, L);
    float nv = max(dot(N, V), 0.0);
    // every slab edge and ripple shadows the snow behind it (the baked horizon toward the sun against its height)
    float t1 = max(t3 - dot(g3, sdir), 0.03);
    float t2 = max(t1 - dot(g1, sdir), 0.03);
    float msh = (1.0 - smoothstep(t3 * 0.8, t3 * 1.25 + 0.03, d3.w * 0.5 * f3)) * (1.0 - smoothstep(t1 * 0.8, t1 * 1.25 + 0.03, d1.w * 0.81 * f1))
        * (1.0 - smoothstep(t2 * 0.8, t2 * 1.25 + 0.03, d2.w * 0.81 * f2 * (1.0 - pol)));
    // the mountain's own long shadow: is the sun above the crest that stands between it and this spot?
    float far = smoothstep(-0.010, 0.022, tanE - hz4.x);
    // --- spindrift: streams a hand high that the wind carries down the open slope
    float drift = u_ambGnd.w * (1.0 - smoothstep(50.0, 260.0, dist)) * (1.0 - rock) * (1.0 - smoothstep(0.08, 0.35, sm.w));
    float dView = 0.0;
    float dSun = 0.0;
    vec2 dpar = wxz + (V.xz - N.xz * nv) / max(nv, 0.07) * 0.16;
    float tm = u_time.x;
    if (drift > 0.003)
    {
        float lod = 2.0 + max(log2(dist / 14.0), 0.0);
        float zg = wxz.y + tm * 10.0;
        float gust = drift * smoothstep(0.40, 0.60, texDetailLod(vec2(3.0 * wxz.x + zg, 3.0 * zg - wxz.x) / 1024.0, 2.0).z);
        if (gust > 0.003)
        {
            dView = gust * driftRho(dpar, tm, lod);
            dSun = gust * driftRho(wxz + sdir * (0.16 / tanE), tm, lod);
        }
    }
    // the shadow term sh of the original (04_terrain.js L1012-1015):
    //   sh0 = min(shX, skS.x), sh = sh0 * trW * (forest streaks beyond the shadow map)
    //   (shX: the sun map's shadowSoft (bias 0.00001; 1 beyond the box), the thrown snow's own shadow
    //   exp(-0.9 sprayTau), the micro relief, the mountain's horizon, the drift, the cloud shadows)
    float trW = trSh;
    vec2 sso = sunShadowSoftE(VERTEX, 0.00001, L.y);
    float shX = sso.x * mix(1.0, msh * mshM, u_fx.w) * far * exp(-0.9 * sprayTau(wp, 0.0)) * (1.0 - 0.30 * (1.0 - exp(-dSun * 2.4))) * tCloudShade(wp);
    // beyond the shadow map the forest shades its own floor in streaks along the sun's bearing (a stand-in shadow),
    // weighted by how far the map answers for this point (the original's shadowCover; 0 without SunDepth)
    float cover = sunShadowCoverE(VERTEX);
    float patc = 1.0;
    if (cover < 0.999)
    {
        vec2 so = sdir / u_lv.x;
        float den = nsBil(u_atl.x, tcf + so * 21.0, 0).w;
        if (al > 0.0) { den = mix(den, nsBil(u_atl.y, tcc + so * (21.0 * u_p.z), 0).w, al); }
        if (u_sg.z < 0.5)
        {
            float d7 = nsBil(u_atl.x, tcf + so * 7.0, 0).w;
            float d38 = nsBil(u_atl.x, tcf + so * 38.0, 0).w;
            if (al > 0.0)
            {
                d7 = mix(d7, nsBil(u_atl.y, tcc + so * (7.0 * u_p.z), 0).w, al);
                d38 = mix(d38, nsBil(u_atl.y, tcc + so * (38.0 * u_p.z), 0).w, al);
            }
            den = (d7 + den + d38) * 0.3333;
        }
        float lit = exp(-8.5 * den);
        // (sheared along the sun's bearing rather than turned, so the pattern survives the 1024 m origin steps;
        // SUNK = round(9 sunX / sunZ) / 9 for the fixed bearing -0.2)
        vec2 sqv = vec2(wxz.x - 0.222222 * wxz.y, wxz.y);
        float sn = texSnow(sqv * vec2(9.0 / 1024.0, 1.0 / 1024.0)).z * 0.6 + texSnow(sqv * vec2(27.0 / 1024.0, 4.0 / 1024.0) + vec2(0.31, 0.57)).z * 0.4;
        float thr = (1.0 - lit) * 1.2;
        float pat = mix(smoothstep(thr - 0.2, thr, sat((sn - 0.5) * 2.2 + 0.5)), lit, smoothstep(220.0, 560.0, dist));
        patc = mix(pat, 1.0, cover);
    }
    float trWp = trW * patc;
    float shUp = min(shX, skS.x) * trWp;      // sh where the shadow map is lit
    float ao = sm.z * trAo * skS.y;
    // --- snow
    float wrap = sat((ndl + 0.12) / 1.12);
    vec3 Hh = normalize(V + L);
    float fres = pow(1.0 - nv, 5.0);
    vec3 albedo = vec3(0.93, 0.955, 0.985);
    // toward a low sun the snow is a field of small blue shadows with light on their rims
    float back = sat(dot(normalize(-V.xz + vec2(1e-5, 0.0)), sdir));
    float mic = mix(1.0 - 0.75 * back * back * sat(1.0 - tanE * 1.2), 1.0, 0.15 * pol);
    float mu = dot(-V, L);
    float fwd = pow(sat(mu * 0.5 + 0.5), 6.0) * (0.25 + 0.75 * fres) * sat(ndl * 4.0 + 0.6);
    albedo *= lane;
    vec3 sunCol = u_sunCol.rgb;
    vec3 fill = sunCol * (0.04 * (1.0 - far));
    vec3 amb = u_ambSky.rgb * (1.3 + 0.8 * N.y) + u_ambGnd.rgb * (0.50 - 0.45 * N.y) + fill + tTwiLight(N);
    // sun coefficients of the snow: sh * K1 + (sh0 - sh) * K2 * albedo + sh (1 - sh) * albedo * SSS
    vec3 K1 = albedo * (wrap * mic + fwd * 0.22 * (1.0 + 2.5 * loose));
    float K2 = fwd * 0.22 * 0.8 * loose;
    vec3 E1 = albedo * amb * ao;
    // the crust's sheen toward the light
    float nh = sat(dot(N, Hh));
    float vh = sat(dot(V, Hh));
    float F = 0.02 + 0.98 * pow(1.0 - vh, 5.0);
    float spec = (0.75 * ggxD(nh, mix(0.16, 0.08, pol)) + 0.25 * ggxD(nh, 0.02)) * F * sat(ndl) / (4.0 * vh * vh + 0.05) * (1.0 + 0.35 * pol);
    // glitter: single crystals flashing, cells about six pixels on screen both ways
    float det = ja.x * jb.y - ja.y * jb.x;
    float idet = det / (det * det + 1e-12);
    vec2 fxz = max(abs(ja), abs(jb));
    float fsh = min(fxz.x, fxz.y);
    float lvl = log2(max(fsh, 0.0004) * 6.0 / 0.004);
    float l0 = floor(lvl);
    float lf = lvl - l0;
    float gcs = 0.004 * exp2(l0);
    float gcl = gcs * exp2(clamp(round(log2(max(fxz.x, fxz.y) / max(fsh, 1e-6))), 0.0, 5.0));
    vec2 c0 = fxz.x < fxz.y ? vec2(gcs, gcl) : vec2(gcl, gcs);
    vec4 sp = vec4(0.0);
    float spFade = 1.0 - smoothstep(20.0, 300.0, dist);
    // (snr2) soft glints, as many to a pixel at any distance, going over into their mean sheen further off
    float dens = mix(1.0, 0.6, groom);
    float fg = u_sf.x;
    float gF = mix(1.0 - smoothstep(22.0, 220.0, dist), 1.0 - smoothstep(14.0, 110.0, dist), fg);
    if (gF > 0.0 && shUp > 0.0 && rock < 1.0)
    {
        sp = mix(sparkSoft(wxz, c0, N, Hh, ja, jb, idet, 380.0), sparkSoft(wxz + vec2(3.7, 9.1), c0 * 2.0, N, Hh, ja, jb, idet, 380.0), lf);
        if (loose > 0.05 && u_sg.w < 1.5) { sp += sparkSoft(wxz + vec2(7.3, 1.9), c0 * 0.5, N, Hh, ja, jb, idet, 380.0) * (1.6 * loose); }
    }
    vec3 gl = min(sp.rgb * (mix(30.0, 9.0, fg) * u_fx.y * gF * dens * (1.0 - 0.7 * pol) * (1.0 + 1.5 * loose)), vec3(mix(7.0, 3.0, fg)));
    float sheen = mix(0.05, 0.10, fg) * u_fx.y * dens * (1.0 - gF) * (1.0 - smoothstep(120.0, 600.0, dist)) * pow(sat(dot(N, Hh)), 4.0);
    K1 += (vec3(spec) + gl + sheen) * (1.0 - rock);
    // the crust mirrors the sky it faces, the more so the lower the eye
    vec3 Rv = reflect(-V, N);
    E1 += tSkyLut(normalize(vec3(Rv.x, abs(Rv.y) * 0.5 + 0.03, Rv.z))) * (pow(1.0 - nv, 4.0) * u_p.w * ao * (1.0 - rock) * (1.0 + 0.8 * pol));
    // --- rock
    float rockW = 0.0;          // how much of the colour is rock
    vec3 rcE = vec3(0.0);       // rock: everything but the sun
    vec3 RK = vec3(0.0);        // rock: coefficient of its sun shadow (sh, or on Red Rock Crest S * shRR)
    float shRR = 0.0;
    if (rock > 0.001)
    {
        // layers along the beds, following the dip, so they run across a face whatever its steepness
        vec4 sb = texDetail(vec2((wxz.x - wxz.y) / 1024.0 + 0.37, tau * 0.25 + 0.61));
        float lay = sat(0.5 + ((sb.z - 0.5) * 1.7 + (sa.z - 0.5) * 0.9) * mix(1.0, 0.55, smoothstep(500.0, 1600.0, dist)));
        vec3 ra = mix(vec3(0.125, 0.120, 0.128), vec3(0.31, 0.29, 0.265), lay);
        ra = mix(ra, vec3(0.29, 0.21, 0.15), smoothstep(0.55, 0.75, sb.z) * 0.35);
        ra = mix(ra, vec3(0.085, 0.082, 0.09), (1.0 - smoothstep(0.22, 0.36, sb.z)) * 0.6) * (0.80 + 0.40 * e1.z);
        // every bed is its own rock (bed mod 16), the tone drifting slowly along it
        float bq = floor(tau);
        float bh = fract(sin((bq - 16.0 * floor(bq / 16.0)) * 78.233 + 1.3) * 43758.547);
        float bt = sat(bh + (sa.w - 0.5) * 0.25 + (sb.x - 0.5) * 0.3);
        vec3 tone = mix(vec3(0.60, 0.65, 0.75), vec3(1.06, 1.00, 0.91), smoothstep(0.18, 0.34, bt));
        tone = mix(tone, vec3(1.30, 0.97, 0.73), smoothstep(0.58, 0.70, bt));
        tone = mix(tone, vec3(1.42, 1.37, 1.27), smoothstep(0.86, 0.95, bt));
        ra *= mix(vec3(1.0), tone, u_pt.x);
        float rrCrev = 1.0;
        float rrLedgeSnow = 0.0;
        vec3 rrWallN = Nm;
        float rrMicroSh = 1.0;
        if (u_alp.x > 1.5)
        {
            float wy = wp.y + u_origin.y;
            vec3 p3 = vec3(wxz.x, wy, wxz.y);
            vec3 Tt = normalize(vec3(-Nm.z, 0.0, Nm.x + 1e-4));
            vec3 Bt = normalize(cross(Nm, Tt));
            float eps = clamp(dist * 0.0045, 0.08, 0.65);
            vec3 r0 = rrRockEval(p3, dist);
            vec3 rT = rrRockEval(p3 + Tt * eps, dist);
            vec3 rB = rrRockEval(p3 + Bt * eps, dist);
            float dT = (rT.x - r0.x) / eps;
            float dB = (rB.x - r0.x) / eps;
            rrWallN = normalize(Nm - Tt * clamp(dT * 1.35, -2.4, 2.4) - Bt * clamp(dB * 1.35, -2.4, 2.4));
            rrCrev = r0.y;
            float lT = dot(L, Tt);
            float lB = dot(L, Bt);
            float lN = max(dot(L, Nm), 0.12);
            vec3 stepDir = Tt * lT + Bt * lB;
            float rS1 = rrRockEval(p3 + stepDir * 0.55, dist).x - r0.x - lN * 0.42;
            float rS2 = rrRockEval(p3 + stepDir * 1.45, dist).x - r0.x - lN * 1.05;
            rrMicroSh = 1.0 - 0.78 * sat(max(rS1 * 1.8, rS2 * 1.2));
            float u1 = p3.x * 0.866 + p3.z * 0.500;
            vec4 sVar = texDetail(vec2(u1 / 48.0 + 0.21, wy / 11.0));
            vec4 sGrit = texSnowF(vec2(u1 / 1.6 + 0.11, wy / 1.3 + 0.37));
            float gritFade = 1.0 - smoothstep(10.0, 110.0, dist);
            float bandH = sat(sVar.z * 0.58 + r0.x * 0.28);
            vec3 terr = mix(vec3(0.42, 0.175, 0.098), vec3(0.85, 0.43, 0.225), bandH);
            terr = mix(terr, vec3(0.94, 0.64, 0.42), smoothstep(0.64, 0.86, sVar.w) * 0.42);
            float edgeWear = smoothstep(0.75, 1.35, r0.x);
            terr = mix(terr, vec3(0.96, 0.62, 0.40), edgeWear * 0.26);
            float grain = 1.0 + (sGrit.z - 0.5) * 0.24 * gritFade;
            ra = terr * grain * (0.36 + 0.64 * rrCrev);
            float ledgeMask = smoothstep(0.58, 0.67, Nm.y + (sVar.y - 0.5) * 0.14) + smoothstep(0.32, 0.46, rrWallN.y) * r0.z * 0.88;
            rrLedgeSnow = sat(ledgeMask) * (1.0 - frock);
        }
        else if (u_alp.x > 0.5)
        {
            vec3 gran = mix(vec3(0.010, 0.011, 0.014), vec3(0.034, 0.036, 0.042), lay) * (0.72 + 0.55 * e1.z);
            ra = mix(ra, gran, 0.96);
        }
        // each bed weathers back a little further than its neighbour: steps across the face that catch the low sun
        vec3 tdir = vec3(0.0, 1.0, 0.0) - N * N.y;
        float frr = fract(tau);
        float fs = fract(tau * 7.0 + 0.75 * sin(tau * 6.2831853 + sa.x * 3.0) + (sa.x - 0.5) * 0.9);
        float saw = (smoothstep(0.0, 0.85, fs) - smoothstep(0.85, 1.0, fs)) * 2.0 - 1.0;
        float ov = smoothstep(rk.x - 0.10 * rk.y - 0.045, rk.x - 0.015, frr) * (1.0 - smoothstep(rk.x - 0.012, rk.x + 0.01, frr)) * u_pt.x * (1.0 - frock);
        vec3 NrBase = normalize(N - tdir * mix((sa.y - 0.5) * 1.6 + (sb.y - 0.5) * 1.2, -0.9 * saw + (sa.y - 0.5) * 0.6 - 1.4 * ov, u_pt.x));
        vec3 Nr = u_alp.x > 1.5 ? rrWallN : NrBase;
        // snow along the lip of every thin bed, the rock under each lip in its shadow, cracks down through the beds
        float nearR = 1.0 - smoothstep(420.0, 1100.0, dist);
        float lip = smoothstep(0.80, 0.90, fs) * smoothstep(0.38, 0.56, sb.x + (e1.z - 0.5) * 0.45) * nearR;
        float under = smoothstep(0.52, 0.72, fs) * (1.0 - smoothstep(0.80, 0.86, fs)) * nearR;
        float ck = texDetail(vec2((wxz.x + wxz.y) / 43.0, tau * 0.55 + 0.19)).z;
        if (u_alp.x < 1.5)
        {
            ra *= (1.0 - 0.42 * under) * (1.0 - 0.45 * (1.0 - smoothstep(0.27, 0.36, ck)) * nearR);
            ra *= (1.0 + 0.25 * u_pt.x) * (1.0 - 0.6 * ov);
        }
        // a boulder or a drop out on the run: weathered granite, lighter than the beds of the walls
        float alpK = step(0.5, u_alp.x);
        vec3 bldCol = u_alp.x > 1.5 ? vec3(0.52, 0.26, 0.13) : mix(vec3(0.17, 0.16, 0.15), vec3(0.038, 0.040, 0.046), alpK);
        ra = mix(ra, bldCol * (0.6 + 0.8 * e1.z) * (0.7 + 0.6 * lay), frock * 0.8);
        float rFill = mix(1.5, 0.35, alpK);
        float rAmbK = u_alp.x > 1.5 ? 0.42 : mix(1.0, 0.55, alpK);
        vec3 canyonBounce = u_alp.x > 1.5 ? vec3(0.46, 0.24, 0.22) * (0.58 + 0.42 * u_sunDir.w) * (0.50 + 0.50 * rrCrev) : vec3(0.0);
        float ovK = u_alp.x > 1.5 ? 0.0 : ov;
        vec3 rrSkyHem = u_ambSky.rgb * (0.35 + 1.45 * sat(Nr.y)) * rAmbK;
        vec3 rrSnowBounce = u_ambGnd.rgb * (0.55 + 0.55 * sat(-Nr.y)) * rAmbK;
        vec3 rAmbTerm = u_alp.x > 1.5 ? (rrSkyHem + rrSnowBounce) * (0.35 + 0.65 * rrCrev)
            : u_ambSky.rgb * (1.3 + 0.8 * Nr.y) * rAmbK + u_ambGnd.rgb * (0.50 - 0.45 * Nr.y) * rAmbK;
        rcE = ra * (rAmbTerm + fill * rFill + tTwiLight(Nr) + canyonBounce) * ao * (1.0 - 0.6 * ovK);
        RK = ra * sat(dot(Nr, L)) * (1.0 - 0.85 * ovK);
        if (u_alp.x > 1.5)
        {
            // Red Rock Crest: its own shadow (map * horizon * sandstone micro-shadow) and a faint sheen
            RK += vec3(pow(sat(dot(Nr, Hh)), 22.0) * 0.09 * rrCrev);
            shRR = sso.x * far * rrMicroSh * tCloudShade(wp);
        }
        rockW = rock * (1.0 - (u_alp.x > 1.5 ? rrLedgeSnow * 0.96 : 0.9 * lip));
    }
    // distant forest reads as a dark speckled carpet
    float kc = 0.0;
    vec3 fcE = vec3(0.0);
    float carpet = sm.w * smoothstep(390.0, 470.0, dist);
    if (carpet > 0.001)
    {
        float sp2 = noiseBil(wxz / 61.0).z * 0.5 + d1.z * 0.5;
        float k = smoothstep(0.30, 0.62, sp2 * (0.55 + sm.w));
        vec3 fc0 = mix(vec3(0.035, 0.07, 0.06), vec3(0.25, 0.30, 0.36), 0.35);
        fcE = mix(fc0, vec3(0.012, 0.022, 0.020), step(0.5, u_alp.x)) * (sunCol * 0.35 + amb * mix(1.0, 0.55, step(0.5, u_alp.x)));
        kc = k * carpet * 0.85;
    }
    // the blowing snow itself, in the air: lit by the same sun and sky; its crystals flash as they pass
    float trV = 1.0;
    vec3 dLitE = vec3(0.0);
    vec3 dSunK = vec3(0.0);
    if (dView > 0.002)
    {
        trV = exp(-dView * min(1.0 / max(nv, 0.05), 4.5) * 0.42);
        vec2 fp = dpar + vec2(0.0, tm * 9.0);
        vec4 fsp = min(mix(sparkSoft(fp, c0, N, Hh, ja, jb, idet, 380.0), sparkSoft(fp + vec2(5.3, 2.9), c0 * 2.0, N, Hh, ja, jb, idet, 380.0), lf), vec4(0.1));
        dLitE = albedo * amb * (1.0 - trV);
        dSunK = albedo * (0.50 + 2.6 * hg(mu, 0.72)) * (1.0 - trV) + fsp.rgb * (70.0 * u_fx.y * spFade * min(dView * 1.6, 1.0));
    }
    // after dark, the headlamp's pool (no shadow: it goes straight to the emission)
    vec3 lampE = vec3(0.0);
    if (u_lamp.w > 0.0)
    {
        vec3 ll = tLampLight(wp);
        if (ll.x > 0.00002)
        {
            vec3 Ld = normalize(tLampPos() - wp);
            float nl = sat((dot(N, Ld) + 0.10) / 1.10);
            vec4 sl = min(sparkSoft(wxz + vec2(1.3, 7.7), c0, N, normalize(V + Ld), ja, jb, idet, 380.0), vec4(0.27));
            float lk = 1.25 / (1.0 + ll.x * nl / 0.45);
            lampE = ll * (mix(albedo, vec3(0.16, 0.15, 0.14), rock) * (nl * trW * lk) + sl.rgb * (26.0 * u_fx.y * spFade * (1.0 - rock)));
        }
    }
    // --- assemble: col = trV * ((1 - kc) * ((1 - rockW) * snow + rockW * rock) + kc * carpet) + spindrift + lamp
    float M = (1.0 - kc) * trV;
    EMISSION = M * ((1.0 - rockW) * E1 + rockW * rcE) + trV * kc * fcE + dLitE + lampE;
    vec3 A = M * (1.0 - rockW) * K1 + dSunK;
    if (u_alp.x <= 1.5) { A += M * rockW * RK; }
    v_sunA = vec4(A, M * (1.0 - rockW) * K2);
    v_sunB = vec4(M * (1.0 - rockW) * 0.6, shX, skS.x, trWp);
    ALBEDO = albedo;
    BACKLIGHT = u_alp.x > 1.5 ? M * rockW * RK : vec3(0.0);
    ROUGHNESS = shRR;
    // fog: the cloud-sea height fog with the sky's colour; on the alpine mountains a thin air perspective instead
    if (u_alp.x > 0.5)
    {
        float af = sat(dist / 24000.0) * 0.35 + tFogAmount(wp, camO) * u_twi.w;
        vec3 vd = -V;
        vec3 hd = normalize(vec3(vd.x, max(vd.y, -0.02) * 0.4 + 0.03, vd.z));
        FOG = vec4(tSkyLut(hd), sat(af));
    }
    else
    {
        FOG = tFog(wp, camO);
    }
}

void light()
{
    // only the sun (or moon), the original's single key light. Its shadow is the sun map's, already in v_sunB.y /
    // ROUGHNESS (shadows_disabled: no cascades here); its colour is the original's sunCol (u_sunCol), so the terrain
    // does not depend on the light's brightness calibration
    if (LIGHT_IS_DIRECTIONAL)
    {
        float sh0 = min(v_sunB.y, v_sunB.z);
        float sh = sh0 * v_sunB.w;
        vec3 c = v_sunA.rgb * sh + ALBEDO * (v_sunA.a * (sh0 - sh)) + ALBEDO * vec3(0.55, 0.32, 0.22) * (v_sunB.x * sh * (1.0 - sh))
            + BACKLIGHT * ROUGHNESS;
        DIFFUSE_LIGHT += u_sunCol.rgb * c;
    }
}
