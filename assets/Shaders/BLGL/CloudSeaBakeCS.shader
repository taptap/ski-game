// A run of rows of one key of the sea of cloud: the panorama round the eye (layout: lib/CloudSeaMap.shaderinc seaUV,
// the other way round), each texel the line of sight marched down through the deck in level slices to where the eye
// comes to rest, then lit there: (light from the sun, from the sky, bounced up, distance in km). Port of Cold Smoke's
// src/13_clouds.js SEA_BAKE_FS L533-L586 (a fragment pass over a row rectangle there; here one thread per texel).
// Dispatched by scripts/sky/Clouds.lua: DispatchThreads(width, rows) with sea_r = (width, height, first row, 0).
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/CloudSeaField.shaderinc"

uniform vec4 sea_r;   // key width, height, first row of this run, 0
uniform vec4 sea_l;   // toward the sun (the key light, original frame), diffuse share
uniform vec4 sea_w;   // how far the wind has carried the deck (m, original x / z): -wind * phi
uniform writeonly image2D key : format_rgba16f;

void compute()
{
    uvec2 g = GLOBAL_INVOCATION_ID.xy;
    int W = int(sea_r.x);
    int H = int(sea_r.y);
    int px = int(g.x);
    int py = int(g.y) + int(sea_r.z);
    if (px < W && py < H)
    {
        vec2 uv = (vec2(float(px), float(py)) + 0.5) / vec2(sea_r.x, sea_r.y);
        // the line of sight this texel stands for
        float ma = (uv.x - 0.5) * 6.2831853;
        float az = ma;
        for (int i = 0; i < 6; i++)
        {
            az -= (az + 0.75 * sin(az) - ma) / (1.0 + 0.75 * cos(az));
        }
        float vv = uv.y;
        float th = 0.4 * vv + 0.9 * vv * vv * vv * vv;
        float sth = max(sin(th), 0.004);
        float cth = cos(th);
        vec2 dh = vec2(sin(az), -cos(az));
        float mu = dot(sea_l.xyz, vec3(dh.x * cth, -sth, dh.y * cth));
        float ph0 = cloudPhase(mu, 0.72);
        float ph1 = cloudPhase(mu, 0.40);
        float sg = sea_p.y;
        vec2 Lh = sea_l.xz;
        float Ly = sea_l.y;
        float lhl = max(length(Lh), 1e-3);
        // down through the layer in level slices seven metres apart (long strides while nothing can be there):
        // however flat the line of sight, no crest is stepped over. Between two slices the cloud is taken to thicken
        // evenly, so the slices leave no terraces
        float y = 376.0;
        float T = 1.0;
        float dnp = 0.0;
        float tp = 574.0 / sth;
        float ts = 0.0;
        float ws = 0.0;
        float thn = 0.0;
        for (int i = 0; i < 72; i++)
        {
            float t = (950.0 - y) / sth;
            vec2 q = dh * (cth * t) + sea_w.xy;
            vec2 d = seaDens(q, y, seaLod(t), t);
            if (d.x + dnp > 0.0)
            {
                float tau = sg * (t - tp) * 0.5 * (d.x + dnp);
                float dT = exp(-tau);
                float w = T * (1.0 - dT);
                ts += w * (tp + (t - tp) / (2.0 + 0.6 * tau));
                ws += w;
                thn += w * (1.0 - 0.5 * (d.x + dnp));
                T *= dT;
            }
            if (T < 0.015 || y <= 0.0)
            {
                break;
            }
            dnp = d.x;
            tp = t;
            y = max(y - max(7.0, 0.6 * d.y), 0.0);
        }
        // where the eye comes to rest: that spot is lit (what is left over is the deck itself, whole under its top)
        float thin = smoothstep(0.45, 0.92, thn / max(ws, 1e-3));
        float tm = (ts + T * (950.0 - y) / sth) / (ws + T);
        float ys = 950.0 - sth * tm;
        vec2 qs = dh * (cth * tm) + sea_w.xy;
        vec3 lods = seaLod(tm);
        vec4 s0 = seaTop(qs, lods);
        // the sun: is there cloud in its way? What is near soaks the light up and passes it on; what is far simply
        // throws a shadow
        float tn = 0.0;
        float tf = 0.0;
        float s = 0.0;
        float st = 24.0;
        float h1 = s0.x;
        for (int j = 0; j < 7; j++)
        {
            s += st * 0.5;
            vec4 tq = seaTop(qs + Lh * s, vec3(j > 4 ? 1.0 : lods.x, j > 1 ? 1.0 : lods.y, j > 3 ? 1.0 : lods.z));
            float dl = sat(0.5 + (tq.x - (ys + Ly * s)) / (j > 4 ? 130.0 : 36.0));
            if (j == 0)
            {
                h1 = tq.x;
            }
            if (j < 3)
            {
                tn += dl * st;
            }
            else
            {
                tf += dl * st;
            }
            s += st * 0.5;
            st *= 2.1;
        }
        // the lie of the top toward the sun: a flank turned to a low sun is bright, the level top only grazed
        float slope = (h1 - s0.x) / (12.0 * lhl);
        float lit = sat(((Ly - slope * lhl) / sqrt(1.0 + slope * slope) + 0.3) / 1.3);
        float taun = tn * sg;
        float vis = exp(-0.014 * tf);
        // (a shred has no body to scatter in: seen with the sun behind you it is greyer than the deck, against the sun
        // it gleams)
        float pw = 1.0 - 0.5 * thin;
        float open = smoothstep(-70.0, 50.0, ys - s0.y);
        // (light that went in on the sunlit side of a crown comes out again all round it)
        float lsun = vis * sea_p.z * SKI_PI * (ph0 * exp(-taun) + 0.5 * ph1 * exp(-0.5 * taun)) * (0.5 + 0.5 * thin)
                   + sea_l.w * pw * (vis * lit / (1.0 + 0.11 * taun) + (1.0 - vis) * 0.03);
        float asky = 2.2 * (0.6 + 0.4 * open) * s0.w;
        float abnc = 0.15 * (1.0 - open) + 0.10 * thin + 0.03;
        imageStore(key, ivec2(px, py), vec4(lsun, asky, abnc, tm * 0.001));
    }
}
