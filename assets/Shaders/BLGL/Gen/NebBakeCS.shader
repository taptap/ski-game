// Generator (offline, scripts/dev/sky/GenNebula.lua): the nebula's two textures. Port of Cold Smoke's src/12_nebula.js
// NEB_FIELD_SSL L56-L164 and the two bake passes L31-L33 (full-screen fragment passes there; here one thread per
// texel, the bytes packed R | G << 8 | B << 16 | A << 24 into a uint buffer for read-back into PNGs).
//   nb_m.x = 0: texture A (nb_m.y x nb_m.z, square): R glowing gas, G threads + shock fronts, B hue (0 hydrogen rose ..
//               1 oxygen teal), A the young stars at the heart (diffraction spikes, not folded)
//   nb_m.x = 1: texture B (1024 x 512): left tile = flow field (RG) + phase of the travelling light (B) + core (A);
//               right tile = dark dust lanes (R), the outer veil (G), cos / sin of the arms' phase (BA)
// neb_noise = the original's Tex.noise (256^2 white noise, G = R shifted by (37, 17)), made by the generator.
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/Common.shaderinc"

uniform vec4 nb_m;
uniform sampler2D neb_noise : filter_linear, repeat_enable;
writeonly buffer uint result[];

// texture-based 3D value noise (one bilinear fetch; SL.tnoise)
float tnoise3(vec3 p)
{
    vec3 i = floor(p);
    vec3 f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    vec2 uv = (i.xy + vec2(37.0, 17.0) * i.z) + f.xy;
    vec2 rg = textureLod(neb_noise, (uv + 0.5) / 256.0, 0.0).rg;
    return mix(rg.x, rg.y, f.z);
}

float nfb(vec2 p, float z)
{
    vec3 q = vec3(p, z);
    float s = 0.5 * vnoise3(q);
    q = vec3(q.xy * 2.03 + vec2(13.1, 7.7), q.z + 3.7);
    s += 0.25 * vnoise3(q);
    q = vec3(q.xy * 2.03 + vec2(13.1, 7.7), q.z + 3.7);
    s += 0.125 * tnoise3(q);
    q = vec3(q.xy * 2.03 + vec2(13.1, 7.7), q.z + 3.7);
    s += 0.0625 * tnoise3(q);
    q = vec3(q.xy * 2.03 + vec2(13.1, 7.7), q.z + 3.7);
    s += 0.03125 * tnoise3(q);
    return s / 0.96875;
}

const vec2 NEB_CORE = vec2(0.02, -0.04);

float nebThin(float n, float pw) { return pow(1.0 - abs(2.0 * n - 1.0), pw); }

vec2 nebRot(vec2 v, float a)
{
    float c = cos(a);
    float s = sin(a);
    return vec2(v.x * c - v.y * s, v.x * s + v.y * c);
}

float nebPotl(vec2 p, float z)
{
    return vnoise3(vec3(p, z)) + 0.5 * vnoise3(vec3(p * 2.1 + vec2(5.0, 3.0), z + 2.0));
}

vec2 nebCurl(vec2 p, float z)
{
    float e = 0.05;
    return vec2(nebPotl(p + vec2(0.0, e), z) - nebPotl(p - vec2(0.0, e), z),
                nebPotl(p - vec2(e, 0.0), z) - nebPotl(p + vec2(e, 0.0), z)) / (2.0 * e);
}

// the whole pattern folded by a curl field, the way ink folds in water (orderly near the stars, stirred further out)
vec2 nebFold(vec2 p)
{
    float k = 0.42 + 0.58 * smoothstep(0.04, 0.55, length(p - NEB_CORE));
    vec2 q = p;
    q += nebCurl(q * 0.75 + vec2(6.2, 3.3), 13.5) * (0.085 * k);
    q += nebCurl(q * 1.4 + vec2(1.7, 9.2), 1.5) * (0.10 * k);
    q += nebCurl(q * 3.1 + vec2(8.3, 2.8), 5.5) * (0.045 * k);
    q += nebCurl(q * 6.7 + vec2(4.1, 6.6), 9.5) * (0.020 * k);
    return q;
}

// how far the gas reaches in a given direction: one long wing, a shorter one opposite, a halo all round
float nebReach(vec2 dir)
{
    float a = pow(sat(dot(dir, vec2(-0.75, 0.66)) * 0.5 + 0.5), 3.4);
    float b = pow(sat(dot(dir, vec2(0.62, -0.78)) * 0.5 + 0.5), 4.0);
    return 0.20 + 0.86 * a + 0.52 * b;
}

// a front where starlight meets the gas: knife-sharp on the outside, glowing away inward
float nebFront(float d, float w) { return d > 0.0 ? exp(-d * d / (w * w)) : exp(d / (w * 5.0)); }

float nebSpike(vec2 p, vec2 c, float r)
{
    vec2 d = (p - c) / r;
    return exp(-dot(d, d) * 6.0) + 0.5 * exp(-abs(d.x) * 2.2 - abs(d.y) * 22.0) + 0.5 * exp(-abs(d.y) * 2.2 - abs(d.x) * 22.0);
}

vec4 nebStructure(vec2 p)
{
    vec2 q = nebFold(p);
    vec2 rd = q - NEB_CORE;
    float r = length(rd);
    vec2 dir = rd / max(r, 1e-4);
    float x = r / nebReach(dir);                     // 0 at the stars, 1 where the gas gives out
    vec2 tw = nebRot(dir, 1.0 * r);                  // the arms trail round as they go out
    // glowing gas: fibres combed outward along the arms, over broad billows
    float g1 = nfb(tw * 2.3 + vec2(2.0, 7.0), r * 1.8 + 30.5);
    float g2 = nfb(q * 2.6 + vec2(6.0, 1.0), 34.5);
    float gf = g1 * 0.6 + g2 * 0.4 + 0.33 * (1.0 - x);
    float gas = smoothstep(0.42, 0.80, gf) * sstep(1.08, 0.30, x);
    // dark dust: a bay cutting in from one side toward the core, and lanes folded through the wings
    float bay = pow(sat(dot(dir, vec2(0.80, 0.60)) * 0.5 + 0.5), 5.0) * smoothstep(0.03, 0.14, r) * sstep(0.75, 0.2, r);
    float d1 = nfb(q * 2.4 + vec2(5.0, 5.0), 90.5) * 0.65 + nfb(tw * 3.0 + vec2(1.0, 8.0), r * 2.5 + 94.5) * 0.35 + 0.34 * bay;
    float dust = smoothstep(0.545, 0.60, d1) * smoothstep(0.04, 0.16, r);
    // threads: knife-thin, some combed along the arms, some loose and folded, gathered into braids
    float n1 = vnoise3(vec3(tw * 6.5 + vec2(1.0, 3.0), r * 2.4 + 60.5));
    float n2 = vnoise3(vec3(tw * 14.0 + vec2(7.0, 2.0), r * 4.5 + 70.5));
    float n3 = tnoise3(vec3(q * 8.5 + vec2(3.0, 9.0), 75.5));
    float n4 = tnoise3(vec3(q * 19.0 + vec2(13.0, 4.0), 78.5));
    float r1 = nebThin(n1, 10.0);
    float r2 = nebThin(n2, 8.0);
    float r3 = nebThin(n3, 9.0);
    float r4 = nebThin(n4, 7.0);
    float braid = smoothstep(0.36, 0.62, nfb(q * 1.9 + vec2(4.0, 9.0), 55.5));
    float fil = (r1 + 0.7 * r2 * (0.4 + 0.8 * r1 + 0.5 * braid) + 0.75 * r3 * braid + 0.35 * r4 * (0.3 + r3)) * (0.25 + 0.75 * braid);
    // shells: three broken arcs at different distances, and the lit rims of the dust
    float wob = nfb(q * 2.0 + vec2(11.0, 3.0), 40.5) - 0.5;
    float am = nfb(tw * 1.6 + vec2(3.0, 5.0), 44.5);
    float am2 = nfb(tw * 1.6 + vec2(9.0, 2.0), 47.5);
    float front = nebFront(x + 0.30 * wob - 0.26, 0.016) * smoothstep(0.40, 0.56, am)
                + nebFront(x + 0.42 * wob - 0.52, 0.018) * sstep(0.62, 0.46, am) * 0.8
                + nebFront(x + 0.55 * wob - 0.84, 0.022) * smoothstep(0.38, 0.55, am2) * 0.6;
    front += exp(-sq((d1 - 0.535) / 0.012)) * smoothstep(0.04, 0.16, r) * 0.8;
    gas *= 1.0 - 0.90 * dust;
    fil *= 1.0 - 0.95 * dust;
    front *= 1.0 - 0.6 * dust * (1.0 - exp(-sq((d1 - 0.535) / 0.012)));
    // which gas: 0 = hydrogen rose by the stars, 1 = oxygen teal out on the rim
    float hue = sat(1.15 * x - 0.22 + (nfb(q * 1.7 + vec2(9.0, 1.0), 80.5) - 0.5) * 1.3);
    // the hot young stars that light it all (diffraction spikes and all); they are not folded
    float str = nebSpike(p, NEB_CORE + vec2(0.004, 0.006), 0.030) + 0.85 * nebSpike(p, NEB_CORE + vec2(0.040, 0.027), 0.019)
              + 0.75 * nebSpike(p, NEB_CORE + vec2(-0.039, -0.014), 0.017) + 0.65 * nebSpike(p, NEB_CORE + vec2(0.012, -0.047), 0.015);
    str += 0.55 * nebSpike(p, vec2(-0.33, 0.21), 0.012) + 0.5 * nebSpike(p, vec2(-0.52, 0.52), 0.011)
         + 0.45 * nebSpike(p, vec2(0.30, -0.36), 0.011) + 0.4 * nebSpike(p, vec2(-0.20, -0.20), 0.010)
         + 0.4 * nebSpike(p, vec2(0.22, 0.30), 0.010);
    float edge = sstep(1.0, 0.86, max(abs(p.x), abs(p.y)));
    float near = 0.22 + 0.78 * exp(-x * 2.4);                                  // brightest by the stars
    float reach = sstep(1.30, 0.55, x) * (0.30 + 0.70 * exp(-x * 1.4));       // threads run on past the glow
    return vec4(sat(gas * near * 1.1) * edge, sat((fil * 0.75 + front * 0.8) * reach) * edge, hue, sat(str * edge));
}

vec4 nebFlow(vec2 p)
{
    vec2 q = nebFold(p);
    vec2 rd = q - NEB_CORE;
    float r = length(rd);
    vec2 dir = rd / max(r, 1e-4);
    float x = r / nebReach(dir);
    // the gas streams outward along the trailing arms, with a slow swirl on top
    vec2 fl = nebRot(dir, 0.55) * (0.25 + 0.75 * smoothstep(0.0, 0.3, r)) * 0.7 + nebCurl(p * 1.6 + vec2(3.0, 8.0), 100.5) * 0.16;
    // phase of the travelling light: distance out from the stars, roughened so the bands are not rings
    float ph = sat(0.08 + 0.62 * x + 0.16 * (nfb(q * 2.2 + vec2(2.0, 6.0), 110.5) - 0.5));
    float dc = length(p - NEB_CORE);
    float core = 0.85 * exp(-sq(dc / 0.045)) + 0.30 * exp(-sq(dc / 0.16));
    return vec4(sat2(fl * 0.5 + 0.5), ph, sat(core * (0.55 + 0.9 * nfb(p * 6.0, 120.5))));
}

// what rides on the gas and is not the gas: R dust lanes, G the veil, BA cos / sin of a phase winding round the stars
// in three trailing arms
vec4 nebExtra(vec2 p)
{
    vec2 q = nebFold(p);
    vec2 rd = q - NEB_CORE;
    float r = length(rd);
    vec2 dir = rd / max(r, 1e-4);
    float x = r / nebReach(dir);
    vec2 tw = nebRot(dir, 1.0 * r);
    float l1 = nfb(q * 2.1 + vec2(15.0, 3.0), 140.5) * 0.6 + nfb(tw * 2.7 + vec2(4.0, 12.0), r * 2.3 + 144.5) * 0.4;
    float v1 = nebThin(vnoise3(vec3(tw * 4.3 + vec2(21.0, 5.0), r * 1.9 + 160.5)), 7.0);
    float v2 = nebThin(tnoise3(vec3(q * 6.1 + vec2(2.0, 17.0), 165.5)), 8.0);
    float vb = smoothstep(0.40, 0.66, nfb(q * 1.5 + vec2(12.0, 6.0), 170.5));
    float edge = sstep(1.0, 0.86, max(abs(p.x), abs(p.y)));
    float veil = sat((v1 * (0.5 + 0.5 * vb) + 0.8 * v2 * vb) * sstep(1.45, 0.45, x) * smoothstep(0.18, 0.50, x)
                     * (0.35 + 0.65 * exp(-x * 1.1))) * edge;
    float ph = 3.0 * atan(rd.y, rd.x) + 7.0 * r + 5.0 * (nfb(q * 1.4 + vec2(8.0, 2.0), 150.5) - 0.5);
    float amp = smoothstep(0.03, 0.14, r);       // (round the stars themselves the arms have not parted yet)
    return vec4(sat((l1 - 0.30) * 2.5) * smoothstep(0.05, 0.24, r), veil, 0.5 + 0.5 * amp * cos(ph), 0.5 + 0.5 * amp * sin(ph));
}

void compute()
{
    uvec2 g = GLOBAL_INVOCATION_ID.xy;
    int W = int(nb_m.y);
    int H = int(nb_m.z);
    if (int(g.x) < W && int(g.y) < H)
    {
        vec2 uv = (vec2(g) + 0.5) / vec2(nb_m.y, nb_m.z);
        vec4 c = vec4(0.0);
        if (nb_m.x < 0.5)
        {
            c = nebStructure(vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0));
        }
        else
        {
            vec2 p = vec2(fract(uv.x * 2.0) * 2.0 - 1.0, 1.0 - uv.y * 2.0);
            c = uv.x < 0.5 ? nebFlow(p) : nebExtra(p);
        }
        uvec4 b = uvec4(floor(clamp(c, vec4(0.0), vec4(1.0)) * 255.0 + 0.5));
        result[g.y * uint(W) + g.x] = b.x | (b.y << 8u) | (b.z << 16u) | (b.w << 24u);
    }
}
