// Fpv.shader - the skier's own arms, gloves, poles and skis seen from the helmet (Models/Figures/FpvArms.mdl,
// FpvSkis.mdl). Port of Cold Smoke's src/07d_fpv.js shaders() (L486-786): the vertex stage's finger opening, sleeve
// folds, ski tip flutter, forearm twist and two-bone blend; the fragment's ripstop shell, piping, stitches, cuff tab,
// ribbed gaiter, glove leather / woven shell / quilting / knuckle guard / logo, leash webbing, grip / shaft print /
// basket holes, ski topsheet (lemon -> lime, the maker's two peaks, chevron, pinstripes, black band with a carbon
// weave, orange tail), bevel, steel edge and base, the snow that sticks and the crystals that flash, the figure's own
// lighting, fluorescent ink, the headlamp's cone, the near-lens greying and the fog.
//
// The vertex stream holds the original frame (tools/bake/bake_fpv.js): POSITION / NORMAL the bind (straight-arm) space,
// COLOR = mat (id, ao, z, w), UV + UV2 = the part coordinates (uv4), TANGENT = (a * 16 + b, share of a, twist share).
// u_fpvBones holds per bone the 3 rows of S * root * bone (S = diag(1, 1, -1)) minus the node's position, so VERTEX
// leaves vertex() in the node's (unrotated) space and everything after that is engine space.
//
// Split between the engine's stages (as SkierCommon.shaderinc): fragment() writes everything the sun does not light
// (EMISSION: sky and snow light, sheen of the sky, gloss, the sky's reflection, the headlamp) and FOG; light() the
// sun's (or moon's) terms with ATTENUATION as the original's shadow. Both are mixed toward the snow / the fluorescent
// ink and greyed near the lens the same way (all of it linear, so the split is exact).
// Lua: scripts/figures/Fpv.lua. Samplers: sky_lut (SceneAtmo, unit 0), detail_map (Tex.detail).

shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#include "res://Shaders/lib/SceneAtmo.shaderinc"

uniform sampler2D detail_map : filter_linear_mipmap, repeat_enable;

// 10 bones x 3 rows: right 0..4 (upper arm, forearm, hand, pole, ski), left 5..9
uniform vec4 u_fpvBones[30];
uniform vec4 u_fpvTw = vec4(0.0, 0.0, 0.0, 0.0);      // x/y forearm twist (right, left), z/w lower fingers opened (right, left)
uniform vec4 u_fpvBend = vec4(0.0, 0.0, 0.0, 0.0);    // x/y elbow bend (right, left), z flutter, w time (s, mod 512)
uniform vec4 u_fpvSki = vec4(0.0, 0.0, 1.0, 1.0);     // x/y ski tip flutter (right, left), z daylight, w new body (1)
uniform vec4 u_fpvFx = vec4(0.22, 0.45, 0.0, 0.0);    // x snow on the kit, y lamp spill, z bury, w flow

varying vec4 v_bp;      // xyz: bind position (original frame; the left side moved off: its snow is its own)
varying vec4 v_bn;      // xyz: bind normal (original frame)
varying vec4 v_m1;      // fragment -> light: specP, specS, sheen, cloth
varying vec4 v_m2;      // fragment -> light: snow clump, fluorescent share, near-lens greying, crystal

const vec3 FPV_ORANGE = vec3(0.950, 0.255, 0.026);    // SKIER_LOOK jacket
const vec3 FPV_NAVY = vec3(0.018, 0.030, 0.055);      // sleeveFore
const vec3 FPV_PALE = vec3(0.86, 0.87, 0.85);         // sleeveBand
const vec3 FPV_SKI_Y = vec3(0.93, 0.78, 0.035);       // ski
const vec3 FPV_SKI_L = vec3(0.42, 0.80, 0.04);        // skiTip
const vec3 FPV_SKI_K = vec3(0.018, 0.020, 0.026);     // skiMark
const vec3 FPV_SHAFT = vec3(0.015, 0.015, 0.015);     // pole
const vec3 FPV_GRIP = vec3(0.95, 0.255, 0.026);       // poleGrip
const vec3 FPV_BASKET = vec3(0.05, 0.055, 0.065);     // poleBasket
const vec3 FPV_SNOW = vec3(0.90, 0.93, 0.98);

vec3 fpvBoneP(int i, vec3 p)
{
    vec4 q = vec4(p, 1.0);
    return vec3(dot(u_fpvBones[i * 3], q), dot(u_fpvBones[i * 3 + 1], q), dot(u_fpvBones[i * 3 + 2], q));
}
vec3 fpvBoneN(int i, vec3 n)
{
    return vec3(dot(u_fpvBones[i * 3].xyz, n), dot(u_fpvBones[i * 3 + 1].xyz, n), dot(u_fpvBones[i * 3 + 2].xyz, n));
}

// the shell's folds, metres out along the normal. s: metres from the shoulder; th: angle round the arm (the inside of
// the elbow at a quarter turn). L1 0.30, LA 0.56, SL_HEM 0.538
float fpvFold(float s, float th, float bend, float tw, float fl, float t)
{
    float q = (s - 0.30) / 0.062;
    float el = exp(-q * q);
    float ins = max(sin(th), 0.0);
    float b = sat(bend / 1.9);
    float h = 0.0065 * b * el * pow(ins, 1.5) * cos((s - 0.30) * 202.683 + 1.3 * sin(th * 2.0)) - 0.0035 * b * el * max(-sin(th), 0.0);
    float fa = smoothstep(0.28, 0.36, s) * sstep(0.525, 0.485, s);
    float ua = smoothstep(0.03, 0.10, s) * sstep(0.31, 0.23, s);
    h += 0.0030 * fa * clamp(tw, -1.2, 1.2) * sin(th * 2.0 + (s - 0.30) * 26.0 * sign(tw));
    h += 0.0032 * (fa + ua) * (sin(th * 3.0 + s * 31.0) * sin(s * 47.0 + 1.7) + 0.6 * sin(th * 2.0 - s * 23.0 + 0.8));
    h += 0.0040 * smoothstep(0.43, 0.49, s) * sstep(0.538, 0.526, s) * sin(th * 5.0 + 9.0 * s + 2.0 * sin(s * 140.0));
    h += 0.0030 * fl * (fa + ua) * sin(th * 3.0 + s * 38.0 - t * 31.0) * sin(th - t * 13.0 + s * 9.0);
    return h * smoothstep(-0.02, 0.05, s);
}

void vertex()
{
    vec3 p0 = VERTEX;
    vec3 n0 = NORMAL;
    vec3 p = p0;
    vec3 nn = n0;
    vec4 mat = COLOR;
    vec4 uv = vec4(UV, UV2);
    float bA = floor(TANGENT.x / 16.0 + 0.001);
    float bB = TANGENT.x - bA * 16.0;
    float wa = TANGENT.y;
    float twk = TANGENT.z;
    float id = floor(mat.x + 0.5);
    float left = step(4.5, bA);
    float sg = 1.0 - 2.0 * left;
    float tw = mix(u_fpvTw.x, u_fpvTw.y, left);
    float opn = mix(u_fpvTw.z, u_fpvTw.w, left);
    float bend = mix(u_fpvBend.x, u_fpvBend.y, left);
    if (id > 1.5 && id < 2.5 && mat.z > 0.0)
    {
        // the lower fingers letting the pole swing: a turn about the knuckles' line
        float ang = -opn * mat.z * sg;
        float c = cos(ang);
        float s = sin(ang);
        vec3 k = vec3(0.0, 0.94000, -0.34200);
        vec3 o = vec3(0.01340 * sg, -0.00443, -0.65994);
        vec3 q = p - o;
        p = o + q * c + cross(k, q) * s + k * (dot(k, q) * (1.0 - c));
        nn = nn * c + cross(k, nn) * s + k * (dot(k, nn) * (1.0 - c));
    }
    if (id > 0.5 && id < 1.5 && mat.z < 0.5)
    {
        // the shell's folds: pushed out along the normal, the normal leaned to match
        float s = uv.x;
        float th = uv.y;
        float r = max(uv.z, 0.01);
        float twr = tw * sg;
        float h0 = fpvFold(s, th, bend, twr, u_fpvBend.z, u_fpvBend.w);
        float hs = (fpvFold(s + 0.004, th, bend, twr, u_fpvBend.z, u_fpvBend.w) - h0) / 0.004;
        float ht = (fpvFold(s, th + 0.06, bend, twr, u_fpvBend.z, u_fpvBend.w) - h0) / (0.06 * r);
        p += nn * h0;
        nn = normalize(vec3(nn.x + ht * sin(th) * sg, nn.y - ht * cos(th), nn.z + hs));
    }
    if (id > 7.5)
    {
        // a ski's tip is never still: it flutters with the snow going under it
        float g = sstep(-0.30, -0.96, p.z);
        float amp = mix(u_fpvSki.x, u_fpvSki.y, left);
        p.y += amp * g * g;
        nn = normalize(vec3(nn.x, nn.y, nn.z + nn.y * amp * 5.5 * g * (1.0 - g)));
    }
    // (branch a takes the forearm's twist: a turn about the arm's own line)
    vec3 pa = p;
    vec3 na = nn;
    if (twk > 0.0)
    {
        float ang = tw * twk;
        float c = cos(ang);
        float s = sin(ang);
        pa = vec3(p.x * c - p.y * s, p.x * s + p.y * c, p.z);
        na = vec3(nn.x * c - nn.y * s, nn.x * s + nn.y * c, nn.z);
    }
    int ia = int(bA + 0.5);
    int ib = int(bB + 0.5);
    vec3 w0 = fpvBoneP(ia, pa);
    vec3 w1 = fpvBoneP(ib, p);
    vec3 m0 = fpvBoneN(ia, na);
    vec3 m1 = fpvBoneN(ib, nn);
    VERTEX = mix(w1, w0, wa);
    NORMAL = normalize(mix(m1, m0, wa));
    // (the left arm is the right one in a mirror: what is scattered over it is looked up somewhere else)
    v_bp = vec4(p0 + vec3(0.0, 0.41, 0.23) * left, 0.0);
    v_bn = vec4(n0, 0.0);
}

void fragment()
{
    vec4 mat = COLOR;
    vec4 uv = vec4(UV, UV2);
    float id = floor(mat.x + 0.5);
    vec3 wp = VERTEX;
    vec3 N = normalize(NORMAL);
    vec3 V = normalize(CAMERA_POSITION_WORLD - wp);
    float day = u_fpvSki.z;
    float nb = u_fpvSki.w;
    // metres to a pixel here: what the fine drawing below is softened by
    float px = (length(dFdx(wp)) + length(dFdy(wp))) * 0.5 + 0.00002;
    float fine = sat(1.7 - px / 0.0012);
    vec3 bp = v_bp.xyz;
    vec4 weave = texture(detail_map, bp.xy * 3.1 + bp.zz * vec2(2.3, 1.7));
    vec4 grain = texture(detail_map, bp.xy * 19.0 + bp.zz * vec2(13.0, 11.0));
    // (the same lumpy field seen from three sides and joined by which way the surface faces)
    vec3 bnn = normalize(v_bn.xyz + vec3(1e-6, 0.0, 0.0));
    vec3 b3 = abs(bnn) * abs(bnn) * abs(bnn);
    float bsum = b3.x + b3.y + b3.z + 1e-4;
    float lump = (texture(detail_map, bp.yz * 8.5 + vec2(0.37, 0.11)).z * b3.x + texture(detail_map, bp.zx * 8.5 + vec2(0.71, 0.43)).z * b3.y
        + texture(detail_map, bp.xy * 8.5).z * b3.z) / bsum;
    float lumpF = (texture(detail_map, bp.yz * 23.0 + vec2(0.13, 0.57)).z * b3.x + texture(detail_map, bp.zx * 23.0 + vec2(0.29, 0.83)).z * b3.y
        + texture(detail_map, bp.xy * 23.0 + vec2(0.61, 0.19)).z * b3.z) / bsum;
    // (the skis': the snow that streams back over them)
    float flw = texture(detail_map, vec2(uv.x * 6.0 + 0.3, (uv.y - u_fpvFx.w) * 2.6)).z;
    float bury = 0.0;        // how deep under that snow this bit of a ski is
    float flu = 0.0;         // fluorescent ink: how much of it
    vec3 alb = vec3(0.5);
    float specP = 20.0;
    float specS = 0.03;
    float sheen = 0.0;
    float gloss = 0.0;
    float cloth = 0.0;
    float envS = 0.0;        // how much of the sky and of the bright snow all round it throws back, blurred
    float dmw = length(vec2(dFdx(mat.w), dFdy(mat.w))) + 1e-5;
    float hgt = 0.0;         // small relief, metres: seams, stitches, ribs
    float gr = 0.0;          // how much the fine grain leans the normal
    float snowy = 0.0;       // how readily snow stays on it
    float dk = 0.5;          // how white the dusting of it gets
    float ao = mat.y;
    if (id < 1.5)
    {
        float s = uv.x;
        float th = uv.y;
        float r = max(uv.z, 0.02);
        float zone = mat.z;
        if (zone < 0.5)
        {
            // the shell: the jacket (new body: orange to the cuff, the pale band round the upper arm)
            float fore = smoothstep(0.335, 0.365, s) * (1.0 - nb);
            alb = mix(FPV_ORANGE * (1.0 - 0.2 * nb), FPV_NAVY, fore);
            alb = mix(alb, FPV_PALE, sstep(0.016, 0.011, abs(s - 0.150)) * (1.0 - fore));
            // ripstop: a heavier thread every few millimetres, both ways (new body: a faint grid, gone under three pixels)
            vec2 g = abs(fract(vec2(s, th * r) / 0.0042) - 0.5);
            float rip = smoothstep(0.38, 0.47, max(g.x, g.y)) * fine * mix(1.0, sstep(0.0014, 0.0007, px), nb);
            alb *= 1.0 - mix(0.14, 0.04, nb) * rip;
            hgt += mix(0.00012, 0.00005, nb) * rip;
            // the seam along the top of the arm, piped in the band's pale cloth, a row of stitches either side
            float sa = abs(fract((th - 1.25) / 6.28319 + 0.5) - 0.5) * 6.28319 * r;
            float along = smoothstep(0.02, 0.05, s) * sstep(0.534, 0.526, s);
            float pipg = sstep(0.0020 + px, 0.0020 - px, sa) * along;
            alb = mix(alb, FPV_PALE * 0.92, pipg);
            hgt += 0.0008 * pipg * sat(1.0 - sa * sa / 0.000004);
            float stt = sstep(0.0008 + px, 0.0008 - px, abs(sa - 0.0054)) * step(0.42, fract(s / 0.0034)) * along * fine;
            alb = mix(alb, alb * 0.45 + 0.02, stt);
            hgt -= 0.00010 * stt;
            // the cuff: a row of stitches round the hem, and the tab that draws it in
            float hst = sstep(0.0008 + px, 0.0008 - px, abs(s - 0.5305)) * step(0.42, fract(th * r / 0.0034)) * fine;
            alb = mix(alb, alb * 0.45 + 0.02, hst);
            float tab = smoothstep(0.25, 0.60, mat.w);
            float ta = fract((th - 1.95) / 6.28319 + 0.5) - 0.5;
            alb = mix(alb, mix(FPV_ORANGE * 0.80, FPV_PALE * 0.9, smoothstep(0.045, 0.052, ta)), tab);
            hgt *= 1.0 - tab;
            sheen = mix(0.5, 0.12, tab);
            cloth = 1.0 - tab;
            specS = mix(0.05, 0.30, tab);
            specP = mix(28.0, 45.0, tab);
            gr = 0.0;
            snowy = 0.55;
            envS = mix(0.22, 0.35, tab);
        }
        else if (zone < 1.5)
        {
            alb = FPV_NAVY * 0.5;
            cloth = 1.0;
        }
        else
        {
            // the storm cuff over the glove's own cuff: stretch knit, ribbed along the arm, its end bound in the pale
            // cloth (the ribs are dropped before they are finer than the picture can hold)
            float ribw = 6.28319 * r / 46.0;
            float rib = 0.5 + 0.5 * cos(th * 46.0);
            float rk = sat(2.2 - px / (ribw * 0.25));
            alb = (FPV_NAVY * 1.7 + vec3(0.008, 0.009, 0.011)) * (1.0 - 0.40 * (1.0 - rib) * rk);
            hgt += 0.00030 * rib * rk;
            alb = mix(alb, FPV_PALE * 0.8, smoothstep(0.5618, 0.5632, s));
            sheen = 0.35;
            cloth = 1.0;
            specS = 0.03;
            snowy = 0.8;
            envS = 0.06;
        }
    }
    else if (id < 2.5)
    {
        vec3 q = uv.xyz;
        float back = smoothstep(-0.10, 0.45, mat.w);
        float fing = smoothstep(0.3, 0.8, uv.w);
        float hu = (q.y + 0.030) * 0.34200 + (q.z - 0.082) * -0.94000;
        float hv = (q.y + 0.030) * 0.94000 + (q.z - 0.082) * 0.34200;
        // (round the grip: 0 at the knuckles, on round the front of it to the fingertips; and how far out from it)
        float a0 = atan(-q.z, q.x);
        float ang = a0 + step(a0, -1.2) * 6.28319;
        float rad = length(q.xz);
        // black leather round the palm, the thumb, the fingers' fronts and their tips; a woven charcoal shell over the back
        float tipk = fing * smoothstep(2.30, 2.62, ang);
        float shell = mix(back, smoothstep(0.0362, 0.0398, rad), fing) * (1.0 - tipk);
        alb = mix(vec3(0.020, 0.020, 0.022), vec3(0.046, 0.049, 0.057), shell) * (0.80 + 0.40 * grain.z);
        specS = mix(0.38, 0.06, shell);
        specP = mix(38.0, 24.0, shell);
        sheen = mix(0.10, 0.45, shell);
        cloth = shell * 0.8;
        gr = mix(0.55, 0.25, shell);
        snowy = mix(0.30, 0.75, shell);
        envS = mix(0.60, 0.12, shell);
        // the seam where the two meet, piped in the pale cloth: round the hand, and down both sides of every finger
        float sd0 = mix(abs(mat.w - 0.17) * px / dmw, abs(rad - 0.0380), fing);
        float pipe = sstep(0.0009 + px, 0.0009 - px, sd0) * (1.0 - tipk) * mix(smoothstep(-0.014, 0.002, hu), 1.0, fing);
        // the backs of the fingers are quilted across
        float qk = fing * shell;
        float roll = 0.5 + 0.5 * cos(ang * 14.0 - 0.6);
        hgt += 0.0008 * qk * roll;
        alb *= 1.0 - 0.30 * qk * sstep(0.30, 0.0, roll);
        // the leather creases across each finger where its joints fold
        float crs = fing * (1.0 - shell) * (sstep(0.075, 0.0, abs(ang - 1.90)) + sstep(0.075, 0.0, abs(ang - 2.80)));
        hgt -= 0.0006 * crs;
        alb *= 1.0 - 0.35 * crs;
        // a patch of tougher hide over the ball of the thumb, stitched all round
        float rp = length(vec3(q.x + 0.010, (q.y - 0.014) * 0.72, q.z - 0.034));
        float lth = (1.0 - shell) * (1.0 - fing);
        float tough = sstep(0.0272, 0.0252, rp) * lth;
        alb = mix(alb, vec3(0.056, 0.053, 0.050) * (0.72 + 0.56 * grain.z), tough);
        specS = mix(specS, 0.20, tough);
        envS = mix(envS, 0.30, tough);
        hgt += 0.00035 * tough;
        float pst = sstep(0.0008 + px, 0.0008 - px, abs(rp - 0.0234)) * step(0.42, fract(atan(q.y - 0.014, q.z - 0.034) * 7.0)) * lth * fine;
        alb = mix(alb, vec3(0.21, 0.21, 0.22), pst * 0.9);
        hgt -= 0.00010 * pst;
        // the soft patch along the top of the thumb (to wipe the goggles with)
        float wipe = smoothstep(0.0580, 0.0608, q.y) * sstep(0.056, 0.048, q.z) * (1.0 - fing);
        alb = mix(alb, vec3(0.088, 0.089, 0.094) * (0.85 + 0.3 * weave.z), wipe);
        specS = mix(specS, 0.02, wipe);
        envS *= 1.0 - wipe;
        sheen = mix(sheen, 0.65, wipe);
        cloth = max(cloth, wipe);
        gr *= 1.0 - wipe;
        // the moulded guard across the knuckles
        float kg = smoothstep(0.0405, 0.0425, q.x) * sstep(0.0165, 0.0135, abs(q.z + 0.0085)) * sstep(0.050, 0.046, abs(q.y - 0.0005));
        alb = mix(alb, vec3(0.066, 0.068, 0.074), kg);
        specS = mix(specS, 0.55, kg);
        specP = mix(specP, 60.0, kg);
        sheen *= 1.0 - kg;
        cloth *= 1.0 - kg;
        gr *= 1.0 - 0.7 * kg;
        envS = mix(envS, 0.85, kg);
        // the padded panel on the back of the hand: piped round its edge, the maker's two peaks printed on it in white
        vec2 pd = abs(vec2(hv - 0.002, hu - 0.056)) - vec2(0.027, 0.015);
        float pe = length(max(pd, vec2(0.0))) + min(max(pd.x, pd.y), 0.0);
        float onb = smoothstep(0.036, 0.040, q.x);
        float pipg = sstep(0.0012 + px, 0.0012 - px, abs(pe - 0.0028)) * onb;
        hgt += 0.0005 * pipg;
        float lu = hu - 0.056;
        float lv = hv - 0.002;
        float m1 = max(abs(lu - 0.0062 + 1.3 * abs(lv + 0.0040)) * 0.61, abs(lv + 0.0040) - 0.0088);
        float m2 = max(abs(lu - 0.0022 + 1.3 * abs(lv - 0.0062)) * 0.61, abs(lv - 0.0062) - 0.0060);
        float logo = sstep(0.0011 + px, 0.0011 - px, min(m1, m2)) * step(-0.0056, lu) * onb;
        alb = mix(alb, FPV_PALE * 0.85, max(pipg * 0.9, pipe * 0.85));
        alb = mix(alb, vec3(0.80, 0.81, 0.80), logo);
        specS = mix(specS, 0.25, logo);
        cloth *= 1.0 - logo;
        hgt += 0.0004 * pipe;
        // the fingers' panels: a row of pale stitches either side of each groove between them
        float d0 = min(min(abs(q.y - 0.0208), abs(q.y + 0.0008)), abs(q.y + 0.0218));
        float stt = sstep(0.0007 + px, 0.0007 - px, abs(d0 - 0.0044)) * fing * (1.0 - shell) * step(0.42, fract(ang * 9.0)) * fine;
        alb = mix(alb, vec3(0.17, 0.17, 0.18), stt * 0.85);
        hgt += 0.00012 * stt;
    }
    else if (id < 4.5)
    {
        // the leash: webbing, a herringbone weave with a stripe of the jacket's colour down its middle
        float hb = 0.5 + 0.5 * sin((uv.x * 520.0 + abs(uv.y) * 2.4) * 6.28319);
        alb = vec3(0.050, 0.051, 0.056) * (0.70 + 0.55 * hb * fine);
        hgt += 0.00010 * hb * fine;
        alb = mix(alb, FPV_ORANGE * 0.85, sstep(0.20, 0.14, abs(uv.y)) * step(0.0, uv.z));
        specS = 0.10;
        specP = 22.0;
        sheen = 0.25;
        cloth = 1.0;
        snowy = 0.8;
        envS = 0.10;
    }
    else if (id < 5.5)
    {
        float part = mat.z;
        float y = uv.x;
        float th = uv.y;
        float yy = -y;
        if (part < 0.5)
        {
            // the grip: moulded rubber in the jacket's colour under a dark cap
            alb = FPV_GRIP * (0.78 + 0.30 * grain.z);
            specS = 0.14;
            specP = 18.0;
            gr = 0.4;
            envS = 0.30;
            float cap = smoothstep(0.0735, 0.0755, y);
            alb = mix(alb, vec3(0.028, 0.029, 0.033), cap);
            specS = mix(specS, 0.55, cap);
            specP = mix(specP, 55.0, cap);
            gr *= 1.0 - cap;
            float low = sstep(-0.0535, -0.0555, y);
            alb = mix(alb, vec3(0.028, 0.029, 0.033), low);
            specS = mix(specS, 0.45, low);
        }
        else if (part < 1.5)
        {
            // the shaft: black and glossy, a printed band below the grip (pale, the jacket's colour through it,
            // hatched) and a few fine rings
            alb = FPV_SHAFT;
            specS = 0.6;
            specP = 80.0;
            gloss = 0.08;
            float bd = smoothstep(0.150 - px, 0.150 + px, yy) * sstep(0.340 + px, 0.340 - px, yy);
            vec3 bc = mix(FPV_PALE, FPV_ORANGE, smoothstep(0.214 - px, 0.214 + px, yy) * sstep(0.268 + px, 0.268 - px, yy));
            bc = mix(bc, FPV_SHAFT, step(0.62, fract(yy * 85.0 + th * 0.31831)) * smoothstep(0.285, 0.300, yy) * fine);
            alb = mix(alb, bc, bd);
            float rg = sstep(0.0012 + px, 0.0012 - px, abs(fract(yy / 0.012) - 0.5) * 0.012) * smoothstep(0.352, 0.356, yy) * sstep(0.392, 0.388, yy);
            alb = mix(alb, FPV_PALE, rg * 0.9);
            float rg2 = sstep(0.004 + px, 0.004 - px, abs(yy - 0.93));
            alb = mix(alb, FPV_ORANGE, rg2);
        }
        else if (part < 2.5)
        {
            // the basket: dark plastic, six holes (snow goes through it)
            alb = FPV_BASKET;
            specS = 0.25;
            specP = 40.0;
            if (uv.z > 0.0185 && uv.z < 0.0395 && cos(th * 6.0) > 0.28)
            {
                discard;
            }
        }
        else
        {
            alb = vec3(0.55, 0.56, 0.58);
            specS = 1.2;
            specP = 90.0;
            gloss = 0.25;
        }
        snowy = 0.3;
    }
    else
    {
        float zone = mat.z;
        float x = uv.x;
        float z = uv.y;
        float hw = max(uv.w, 0.004);
        if (zone > 2.5)
        {
            // the topsheet: fluorescent lemon running to lime over the shovel, nothing dark ahead of the binding but the
            // maker's two peaks, a thin double chevron behind them and a pinstripe inside each edge; one black band with
            // a carbon weave in it further back; all of it under a clear coat
            float fz = fract(z * 3.2 + 0.87);
            float e = px * 3.2;
            float rear = sstep(-0.20, -0.25, z) * smoothstep(-0.46, -0.44, z);
            float bd = sat(smoothstep(0.5 - e, 0.5 + e, fz) * (1.0 - smoothstep(1.0 - e, 1.0, fz)) + (1.0 - smoothstep(0.0, e, fz))) * rear;
            vec3 topc = mix(FPV_SKI_Y, FPV_SKI_L, sstep(-0.64, -0.93, z)) * (0.92 + 0.10 * (1.0 - abs(x) / hw));
            vec2 cw = step(vec2(0.5), fract(vec2(x + z, x - z) / 0.0056));
            float wv = abs(cw.x - cw.y);
            topc = mix(topc, FPV_SKI_K * (0.75 + 0.5 * wv * fine), bd);
            topc = mix(topc, vec3(0.85, 0.87, 0.86), sstep(0.03 + e, 0.02 - e, abs(fz - 0.5)) * rear);
            topc = mix(topc, FPV_ORANGE, smoothstep(0.55, 0.60, z));
            // (the two peaks, pointing the way the ski goes, and the chevron behind them)
            float lu = (-0.800 - z) / 3.0;
            float lv = x / 3.0;
            float lp = px / 3.0;
            float m1 = max(abs(lu - 0.0062 + 1.3 * abs(lv + 0.0040)) * 0.61, abs(lv + 0.0040) - 0.0088);
            float m2 = max(abs(lu - 0.0022 + 1.3 * abs(lv - 0.0062)) * 0.61, abs(lv - 0.0062) - 0.0060);
            float cz = z + 0.600 + 0.42 * (hw - abs(x));
            float logo = max(sstep(0.0009 + lp, 0.0009 - lp, min(m1, m2)) * step(-0.0056, lu),
                max(sstep(0.0042 + px, 0.0042 - px, abs(cz)), sstep(0.0020 + px, 0.0020 - px, abs(cz - 0.0150))));
            topc = mix(topc, FPV_SKI_K, logo);
            topc = mix(topc, FPV_SKI_K, sstep(0.0011 + px, 0.0011 - px, abs(hw - abs(x) - 0.0080)) * smoothstep(0.020, 0.030, hw) * sstep(0.50, 0.40, z) * (1.0 - bd));
            // (snow slides off a waxed topsheet: the shovel comes up out of the snow clean, a little lies further back and
            // along the edges)
            flu = (1.0 - bd) * (1.0 - logo) * (1.0 - smoothstep(0.50, 0.60, z));
            alb = topc;
            specS = 0.5;
            specP = 90.0;
            gloss = 0.10;
            envS = 0.30;
            dk = 0.12;
            snowy = 0.08 + 0.30 * smoothstep(-0.50, -0.15, z) + 0.45 * smoothstep(0.72, 0.98, abs(x) / hw);
        }
        else if (zone > 1.5)
        {
            // the bevel round the top: bright metal, the line that catches the sun
            alb = vec3(0.42, 0.43, 0.45);
            specS = 1.6;
            specP = 110.0;
            gloss = 0.35;
            snowy = 0.45;
            dk = 0.12;
        }
        else if (zone > 0.5)
        {
            // the sidewall, and along its foot the steel edge
            float steel = sstep(0.0026 + px, 0.0026 - px, uv.z);
            alb = mix(vec3(0.035, 0.037, 0.042), vec3(0.62, 0.63, 0.65), steel);
            specS = mix(1.2, 2.4, steel);
            specP = mix(90.0, 140.0, steel);
            gloss = mix(0.25, 0.55, steel);
        }
        else
        {
            // the base: black sintered, the topsheet's lemon in two thin bars by the tip and a block by the tail
            float bz = min(min(abs(z + 0.700), abs(z + 0.672)), abs(z - 0.400) * 0.35);
            alb = mix(vec3(0.030, 0.032, 0.036), FPV_SKI_Y * 0.75, sstep(0.0075 + px, 0.0055 - px, bz));
            specS = 0.7;
            specP = 90.0;
            gloss = 0.14;
        }
        // (in deep snow, and seen from down among them, the skis run under what their shovels push up: only the tips
        // ride clear of it; where it ends is ragged, and streams back along the ski)
        float zb = mix(-0.20, -0.70, u_fpvFx.z) + (flw - 0.5) * 0.14 - 0.04 * (x / hw) * (x / hw);
        bury = smoothstep(zb - 0.015, zb + 0.05, z) * sat(u_fpvFx.z * 3.0);
        hgt += 0.006 * bury * flw;
    }
    // ---- snow that has stuck: clumps on what faces up, single crystals that flash as they turn through the sun
    float upf = smoothstep(0.10, 0.75, N.y);
    float sn = sat(u_fpvFx.x * snowy * (0.30 + 0.70 * upf));
    float thr = 0.750 - 0.30 * sn;
    float facing = smoothstep(-0.05, 0.25, N.y) * step(0.001, sn);
    // (powder, not paint: the dusting is soft-edged and thin, the lumps few and small)
    float dust = 0.50 * smoothstep(thr - 0.08, thr + 0.22, lump * 0.52 + lumpF * 0.48) * facing;
    float lumps = 0.60 * smoothstep(thr + 0.085, thr + 0.150, lumpF * 0.80 + lump * 0.20) * facing;
    float clump = max(max(dust * dk, lumps), bury);
    alb = mix(alb, FPV_SNOW, clump);
    specS = mix(specS, 0.10, clump);
    specP = mix(specP, 24.0, clump);
    gloss *= 1.0 - clump;
    sheen = mix(sheen, 0.25, clump);
    cloth = mix(cloth, 1.0, clump);
    hgt += 0.0016 * lumps;
    ao = mix(ao, 1.0, clump * 0.7);
    // (the relief leans the normal: seams stand up, stitches sink, snow lies proud)
    vec3 dpx = dFdx(wp);
    vec3 dpy = dFdy(wp);
    float dhx = clamp(dFdx(hgt), -0.0006, 0.0006);
    float dhy = clamp(dFdy(hgt), -0.0006, 0.0006);
    vec3 r1 = cross(dpy, N);
    vec3 r2 = cross(N, dpx);
    float det = dot(dpx, r1);
    N = normalize(N * abs(det) - (r1 * dhx + r2 * dhy) * sign(det) + N * 1e-9);
    // (the weave and the grain lean it too: random directions of the original frame, z turned for the engine's)
    vec3 wl = (weave.xyz - 0.5) * 0.22 * cloth + (vec3(grain.x, grain.y, 0.5) - 0.5) * 0.5 * gr;
    N = normalize(N + vec3(wl.x, wl.y, -wl.z));
    vec3 cs = bp * 620.0;
    vec3 ch = hash33(cs + vec3(31.0, 57.0, 11.0));
    float cry = step(1.0 - 0.05 * u_fpvFx.x * snowy - 0.5 * clump, ch.x) * smoothstep(-0.2, 0.4, N.y);
    vec3 gq = (hash33(cs + vec3(5.0, 9.0, 73.0)) - 0.5) * 1.6;
    vec3 Ng = normalize(N + vec3(gq.x, gq.y, -gq.z));
    // ---- light: the figure's own; here everything but the sun (light() has that)
    // (new body: by moonlight the eye sees little colour; the headlamp keeps the colour where its cone falls)
    float nkF = (1.0 - day) * nb;
    vec3 albL = alb;
    alb = mix(alb, vec3(dot(alb, vec3(0.30, 0.55, 0.15))), 0.45 * nkF) * (1.0 - 0.35 * nkF);
    vec3 amb = u_ambSky.rgb * (0.5 + 0.5 * N.y) + u_ambGnd.rgb * (0.5 - 0.5 * N.y) * 1.25 + twiLight(N);
    vec3 col = alb * amb * ao;
    // (snow is lit all through; by day as bright as the slope it came from, by night no brighter than the slope)
    col = mix(col, FPV_SNOW * amb * mix(1.0, 1.25, day), clump);
    // (fluorescent ink is as bright as the snow it lies on, lit from all round, as long as there is daylight; new body:
    // only a little of it)
    float fluK = flu * (1.0 - clump) * day * mix(1.0, 0.35, nb);
    col = mix(col, alb * amb * 1.35, fluK);
    float ndv = sat(dot(N, V));
    float fr = pow(1.0 - ndv, 3.0);
    col += alb * u_ambSky.rgb * sheen * fr * 0.6 * ao;
    if (gloss > 0.0)
    {
        vec3 R = reflect(-V, N);
        vec3 env = max(skyLut(normalize(vec3(R.x, abs(R.y) * 0.9 + 0.02, R.z))), vec3(0.0));
        env = mix(env, vec3(0.75, 0.80, 0.90) * (u_ambSky.rgb + u_sunCol.rgb * 0.35), sstep(0.05, -0.25, R.y));
        float f0 = 0.04 + 0.96 * pow(1.0 - ndv, 5.0);
        col += env * gloss * f0 * (0.4 + 0.6 * ao);
    }
    {
        // leather, rubber and a coated shell throw back a soft picture of what is round them: sky above, lit snow below
        vec3 R2 = reflect(-V, N);
        vec3 er = u_ambSky.rgb * (0.5 + 0.5 * R2.y) + u_ambGnd.rgb * (0.5 - 0.5 * R2.y) * 1.25;
        col += er * (envS * (1.0 - clump) * (0.045 + 0.7 * fr) * (0.35 + 0.65 * ao));
    }
    {
        // the headlamp: its spot (aimed far ahead) and the wide spill that the hands held up in front of the chest
        // stand in (branch-free: lampLight's `if` and the original's `if (U.lamp.w > 0)` as factors; 0 with the lamp off)
        vec3 dl = wp - u_lamp.xyz;
        float r2l = max(dot(dl, dl), 1e-4);
        vec3 Ld = -dl / sqrt(r2l);
        float lw = max(u_lamp.w, 0.0);
        float cl = dot(-Ld, u_lampDir.xyz);
        vec3 ll = vec3(1.0, 0.85, 0.64) * (lw * lampCone(cl) / (r2l + 30.0)
            + lw * u_fpvFx.y * smoothstep(-0.35, 0.45, cl) * sstep(1.7, 0.6, r2l) / (r2l + 30.0));
        float nl2 = sat((dot(N, Ld) + 0.35) / 1.35);
        // (new body: the lamp is a cone: the hands out in front are in its edge, the upper arm beside the head outside it)
        float coneA = mix(1.0, 0.5 * smoothstep(0.35, 0.85, cl), nb);
        col += ll * coneA * (albL * nl2 * (0.6 + 0.4 * ao) + (specS * 1.5 + 0.2 * sheen * fr) * pow(max(dot(N, normalize(V + Ld)), 0.0), specP)
            + cry * 8.0 * pow(sat(dot(reflect(-V, Ng), Ld)), 50.0));
    }
    // (the upper arm close under the lens is in its own shade and half lost to the eye: darker and greyer)
    float nearL = sstep(0.36, 0.14, length(CAMERA_POSITION_WORLD - wp));
    col = mix(col, vec3(dot(col, vec3(0.30, 0.55, 0.15))) * 0.5 + col * 0.12, nearL * 0.8);
    EMISSION = col;
    FOG = fogOut(wp, CAMERA_POSITION_WORLD);
    ALBEDO = alb;
    NORMAL = N;
    METALLIC = 0.0;
    ROUGHNESS = 1.0;
    v_m1 = vec4(specP, specS, sheen, cloth);
    v_m2 = vec4(clump, fluK, nearL, cry);
}

// The sun's (or the moon's) share. ATTENUATION = the shadow, SKI_SUN_RADIANCE = sunCol.
void light()
{
    vec3 sun = SKI_SUN_RADIANCE;
    float sh = ATTENUATION;
    vec3 N = NORMAL;
    vec3 V = VIEW;
    vec3 L = LIGHT;
    vec3 alb = ALBEDO;
    float specP = v_m1.x;
    float specS = v_m1.y;
    float sheen = v_m1.z;
    float cloth = v_m1.w;
    float clump = v_m2.x;
    float fluK = v_m2.y;
    float nearL = v_m2.z;
    float cry = v_m2.w;
    float day = u_fpvSki.z;
    float ndl = dot(N, L);
    float ndv = sat(dot(N, V));
    float wrapD = sat((ndl + 0.25 * cloth) / (1.0 + 0.25 * cloth));
    vec3 col = alb * sun * (wrapD * sh);
    float snl = (0.25 + 0.75 * sat((ndl + 0.55) / 1.55)) * (0.35 + 0.65 * sh);
    col = mix(col, FPV_SNOW * sun * (snl * mix(0.30, 1.0, day)), clump);
    col = mix(col, alb * sun * (snl * 1.05), fluK);
    // (a crust of snow is thin: with the sun behind it, the sun comes through)
    col += FPV_SNOW * sun * (clump * 0.25 * sat(0.55 - 0.45 * ndl) * (0.3 + 0.7 * sh));
    float fr = pow(1.0 - ndv, 3.0);
    float back = sat(dot(-V, L) * 0.5 + 0.5);
    col += (alb * 0.6 + 0.08) * sun * (sheen * fr * (0.25 + 1.6 * back * back) * sh * sat(ndl * 2.0 + 0.9));
    float rim = pow(1.0 - ndv, 1.45) * back * back * sat(ndl * 1.6 + 0.8) * sh;
    col += (alb * 0.5 + 0.24) * sun * (rim * (0.75 + 1.1 * sheen));
    col += alb * sun * (0.24 * cloth * back * back * sat(0.6 - ndl) * (0.35 + 0.65 * sh));
    vec3 Hh = normalize(V + L);
    vec3 spec = sun * (sh * specS * pow(max(dot(N, Hh), 0.0), specP) * sat(ndl * 4.0));
    vec3 cs = v_bp.xyz * 620.0;
    vec3 gq = (hash33(cs + vec3(5.0, 9.0, 73.0)) - 0.5) * 1.6;
    vec3 Ng = normalize(N + vec3(gq.x, gq.y, -gq.z));
    spec += sun * (sh * cry * 26.0 * pow(sat(dot(reflect(-V, Ng), L)), 70.0));
    // (the same greying near the lens as fragment()'s)
    float k = nearL * 0.8;
    col = mix(col, vec3(dot(col, vec3(0.30, 0.55, 0.15))) * 0.5 + col * 0.12, k);
    spec = mix(spec, vec3(dot(spec, vec3(0.30, 0.55, 0.15))) * 0.5 + spec * 0.12, k);
    DIFFUSE_LIGHT += col;
    SPECULAR_LIGHT += spec;
}
