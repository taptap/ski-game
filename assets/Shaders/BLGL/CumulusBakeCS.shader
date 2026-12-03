// A run of rows of one cumulus' tile in a key atlas: the line of sight through each texel turned into the cloud's
// upright space, marched (up to 100 steps, blue-noise jittered) through the stretch where a thermal can be, with five
// lengthening steps toward the sun and two looks up per sample: (light from the sun, from the sky, from below,
// coverage). Port of Cold Smoke's src/13_clouds.js CLOUD_BAKE_FS L332-L400 (+ CLOUD_RECT_VS: a fragment pass over a
// row rectangle there; here one thread per texel).
// Dispatched by scripts/sky/Clouds.lua per tile: DispatchThreads(res, rows) with cr = (tile x0, tile y0 in texels,
// first row in the tile, res) and the cloud's job in cu[] (lib/CloudCumulus.shaderinc).
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/CloudCumulus.shaderinc"

uniform vec4 cr;
uniform writeonly image2D key : format_rgba16f;

float nz(float x) { return abs(x) < 1e-5 ? 1e-5 : x; }

void compute()
{
    uvec2 g = GLOBAL_INVOCATION_ID.xy;
    int res = int(cr.w);
    int lx = int(g.x);
    int ly = int(g.y) + int(cr.z);
    if (lx < res && ly < res)
    {
        ivec2 pix = ivec2(int(cr.x) + lx, int(cr.y) + ly);
        vec2 uv = (vec2(float(lx), float(ly)) + 0.5) / cr.w;
        float yb = CU_A.y;
        float tw = CU_A.z;
        float yt = CU_B.w;
        float sg = CU_K.w;
        vec3 Ls = CU_L.xyz;
        // the line of sight through this texel, turned into the cloud's upright space: the eye is below it and looks up
        // at its base
        vec3 dv = normalize(vec3((uv.x * 2.0 - 1.0) * tw, (1.0 - uv.y * 2.0) * CU_B.z * tw, 1.0));
        float ce = cos(CU_A.w);
        float se = sin(CU_A.w);
        vec3 rd = vec3(nz(dv.x), nz(dv.y * ce + dv.z * se), nz(dv.z * ce - dv.y * se));
        vec3 ro = vec3(0.0, -CU_B.x * se, -CU_B.x * ce);
        // through the box the cloud lives in...
        vec3 ia = (vec3(-1.25, yb - 0.02, -CU_B.y) - ro) / rd;
        vec3 ib = (vec3(1.25, yt, CU_B.y) - ro) / rd;
        // ...and of that only the stretch where a thermal is
        vec3 rl = cuLean(ro);
        vec3 dl2 = vec3(rd.x - CU_C.x * rd.y, rd.y, rd.z);
        vec2 tr = vec2(1e9, -1e9);
        for (int i = 0; i < 7; i++)
        {
            tr = cuHit(rl, dl2, cu[9 + i], cu[16 + i], tr);
        }
        float t0 = max(max(max(min(ia.x, ib.x), min(ia.y, ib.y)), min(ia.z, ib.z)), tr.x);
        float t1 = min(min(min(max(ia.x, ib.x), max(ia.y, ib.y)), max(ia.z, ib.z)), tr.y);
        vec4 outc = vec4(0.0);
        if (t1 > t0)
        {
            // the angle between the sun and this line of sight (the silver lining is all about that angle)
            float c = dot(Ls, rd);
            float ph0 = cloudPhase(c, 0.80);
            float ph1 = cloudPhase(c, 0.40);
            float ph2 = cloudPhase(c, 0.20);
            float ds = 0.0185;
            // (the original's ign of the fragment position in the atlas)
            float jit = ign(vec2(pix) + 0.5);
            float T = 1.0;
            vec3 S = vec3(0.0);
            for (int i = 0; i < 100; i++)
            {
                float tt = t0 + (float(i) + jit) * ds;
                if (tt > t1)
                {
                    break;
                }
                vec3 p = ro + rd * tt;
                vec2 dn = cuDens(p);
                if (dn.x > 0.003)
                {
                    // how much cloud lies between here and the sun: five strides that lengthen as they go
                    float tl = 0.0;
                    float st = 0.028;
                    vec3 pl = p;
                    for (int j = 0; j < 5; j++)
                    {
                        pl += Ls * (st * 0.5);
                        // (the first with all the detail: the small bulges shade the seams between them)
                        float dl = 0.0;
                        if (j < 1)
                        {
                            dl = cuDens(pl).x;
                        }
                        else
                        {
                            dl = cuDensLo(pl);
                        }
                        tl += dl * st;
                        pl += Ls * (st * 0.5);
                        st *= 1.9;
                    }
                    float tau = tl * sg;
                    // ...and how much hangs overhead, between here and the open sky (two looks up)
                    float tu = (cuDensLo(p + vec3(0.0, 0.08, 0.0)) * 0.16 + cuDensLo(p + vec3(0.0, 0.26, 0.0)) * 0.30) * sg;
                    // light scattered many times needs cloud all round to be scattered in: a thin shred has next to
                    // none of it
                    float pw = (1.0 - 0.7 * dn.y) * (0.45 + 0.55 * sat(dn.x * 2.0));
                    float hN = sat((p.y - yb) / (yt - yb));
                    // powder: with the sun beside or behind you the outermost skin of each bulge is a touch darker
                    float pdr = 1.0 - 0.5 * exp(-4.0 * tau) * sat(0.6 - 0.8 * c);
                    float lsun = CU_L.w * mix(0.3, 1.0, smoothstep(0.0, 0.25, hN)) * SKI_PI
                                     * (ph0 * exp(-tau) * pdr + 0.6 * ph1 * exp(-0.6 * tau) + 0.3 * ph2 * exp(-0.3 * tau))
                               + CU_K.z * pw / (1.0 + 0.40 * tau + 0.025 * tau * tau);
                    // the sky fills in from above and the snowfields and the deck from below
                    float asky = exp(-0.45 * tu) * mix(1.0, 0.45 + 0.55 * hN, pw);
                    float agnd = mix(1.3, 0.55 * exp(-3.0 * hN) + 0.15, pw);
                    float dT = exp(-dn.x * sg * ds);
                    S += (T * (1.0 - dT)) * vec3(lsun, asky, agnd);
                    T *= dT;
                    // (what little would still get through is taken as stopped here)
                    if (T < 0.03)
                    {
                        S += T * vec3(lsun, asky, agnd);
                        T = 0.0;
                        break;
                    }
                }
            }
            outc = vec4(S, 1.0 - T);
        }
        imageStore(key, pix, outc);
    }
}
