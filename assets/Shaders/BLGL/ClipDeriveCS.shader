// Terrain clipmap, step 2 of 2: what the original's uploadRect (04_terrain.js:211-253) works out from the heights,
// for one rect of one level, on the GPU:
//   N (rows 0..255 of the rgba16f NS atlas):   slope x, slope z (+ HREF_SLOPE), ao (trunk AO + the 64 m / 192 m
//                                              hollow-or-rib measure of the walls), tree density
//   S (rows 256..511):                         tangent of the horizon toward the sun (clamped -1..6), 1 / distance
//                                              to the crest that makes it, height (minus the reference plane),
//                                              mountain (or -rock of a boulder)
// The horizon march is horizon() (04_terrain.js:114-131) step for step: 44 steps growing x1.3 from 1.5 cells to 9 km,
// each distance read from the finest level whose window (minus the rows still owed, u_pend) holds it.
// Heights come from the rgba32f clip atlas written by ClipScatterCS this frame or earlier.
shader_type compute;
workgroup_size(64, 1, 1);

uniform highp sampler2D clipH : filter_nearest, repeat_disable;
uniform writeonly image2D dst : format_rgba16f;
uniform vec4 u_win[8];    // per level: x cx, y cz (window centre in cells), z valid 0/1, w unused
uniform vec4 u_pend[8];   // per level: rows still owed at the -x, +x, -z, +z edges (nothing reads them)
uniform vec4 u_rect;      // x level, y gx0, z gz0 (absolute cells), w rect width
uniform vec4 u_sun;       // x sin(az), y -cos(az): horizontal direction toward the sun (original frame); z texel count

const float HREF = 0.36;

float cellOf(int l) { return 0.5 * float(1 << l); }
float H(int l, int gx, int gz) { return texelFetch(clipH, ivec2(l * 256 + (gx & 255), gz & 255), 0).x; }

// height of level m between its cells, indices clamped to its window (bil(), 04_terrain.js:133-137); f in cells of m
float bil(int m, vec2 f)
{
    int cx = int(u_win[m].x);
    int cz = int(u_win[m].y);
    vec2 i = floor(f);
    vec2 t = f - i;
    int ix = int(i.x);
    int iz = int(i.y);
    int x0 = clamp(ix, cx - 128, cx + 127);
    int x1 = clamp(ix + 1, cx - 128, cx + 127);
    int z0 = clamp(iz, cz - 128, cz + 127);
    int z1 = clamp(iz + 1, cz - 128, cz + 127);
    return mix(mix(H(m, x0, z0), H(m, x1, z0), t.x), mix(H(m, x0, z1), H(m, x1, z1), t.x), t.y);
}

void compute() {
    uint tid = GLOBAL_INVOCATION_ID.x;
    if (float(tid) < u_sun.z) {
        int l = int(u_rect.x);
        int w = int(u_rect.w);
        int k = int(tid);
        int gx = int(u_rect.y) + k % w;
        int gz = int(u_rect.z) + k / w;
        float c = cellOf(l);
        int cx = int(u_win[l].x);
        int cz = int(u_win[l].y);
        int wx0 = cx - 128;
        int wx1 = cx + 127;
        int wz0 = cz - 128;
        int wz1 = cz + 127;

        vec4 raw = texelFetch(clipH, ivec2(l * 256 + (gx & 255), gz & 255), 0);
        float hc = raw.x;
        float xl = gx > wx0 ? H(l, gx - 1, gz) : hc;
        float xr = gx < wx1 ? H(l, gx + 1, gz) : hc;
        float zl = gz > wz0 ? H(l, gx, gz - 1) : hc;
        float zr = gz < wz1 ? H(l, gx, gz + 1) : hc;
        float nx = float(int(gx > wx0) + int(gx < wx1));
        float nz = float(int(gz > wz0) + int(gz < wz1));
        float sx = (xr - xl) / (nx > 0.0 ? nx * c : c);
        float sz = (zr - zl) / (nz > 0.0 ? nz * c : c) + HREF;

        // trunk AO (from the CPU, levels 0..2) and the walls' hollows and ribs across 64 m, less most of the 192 m bend
        float ao = raw.w;
        float mw = max(raw.z, 0.0);
        if (mw > 0.002) {
            float lap;
            if (l == 7) {
                lap = 0.6 * (xl + xr + zl + zr - 4.0 * hc) / 4096.0;
            } else if (l == 6) {
                float a = gx - 2 >= wx0 ? H(l, gx - 2, gz) : hc;
                float b = gx + 2 <= wx1 ? H(l, gx + 2, gz) : hc;
                float d = gz - 2 >= wz0 ? H(l, gx, gz - 2) : hc;
                float e = gz + 2 <= wz1 ? H(l, gx, gz + 2) : hc;
                lap = (a + b + d + e - 4.0 * hc) / 4096.0;
            } else {
                vec2 f6 = vec2(float(gx), float(gz)) * (c / 32.0);
                lap = (bil(6, f6 - vec2(2.0, 0.0)) + bil(6, f6 + vec2(2.0, 0.0)) + bil(6, f6 - vec2(0.0, 2.0))
                    + bil(6, f6 + vec2(0.0, 2.0)) - 4.0 * bil(6, f6)) / 4096.0;
            }
            float big = 0.0;
            if (l != 7) {
                vec2 f7 = vec2(float(gx), float(gz)) * (c / 64.0);
                big = (bil(7, f7 - vec2(3.0, 0.0)) + bil(7, f7 + vec2(3.0, 0.0)) + bil(7, f7 - vec2(0.0, 3.0))
                    + bil(7, f7 + vec2(0.0, 3.0)) - 4.0 * bil(7, f7)) / 36864.0;
            }
            ao -= 0.5 * clamp((lap - 0.75 * big) * 22.0, -0.5, 0.6) * min(1.0, mw * 4.0);
        }

        // the horizon toward the sun. Heights are compared relative to this texel; the reference-plane difference
        // HREF * (gzm * cm - gz * c) is taken in whole half-metres so that it stays exact far down the mountain
        float hz = -1.0;
        float inv = 0.0;
        float d = c * 1.5;
        for (int s = 0; s < 44; s++) {
            if (d >= 9000.0) { break; }
            int m0 = max(l, min(7, int(floor(log2(d / 3.0)))));
            bool found = false;
            for (int m = m0; m < 8; m++) {
                if (!found && u_win[m].z > 0.5) {
                    float cm = cellOf(m);
                    float gxm = floor(float(gx) * (c / cm) + u_sun.x * d / cm + 0.5);
                    float gzm = floor(float(gz) * (c / cm) + u_sun.y * d / cm + 0.5);
                    int ixm = int(gxm);
                    int izm = int(gzm);
                    int mcx = int(u_win[m].x);
                    int mcz = int(u_win[m].y);
                    vec4 pd = u_pend[m];
                    bool inside = !(ixm < mcx - 128 + int(pd.x) || ixm > mcx + 127 - int(pd.y)
                        || izm < mcz - 128 + int(pd.z) || izm > mcz + 127 - int(pd.w));
                    if (inside) {
                        int dzh = izm * (1 << m) - gz * (1 << l);       // half-metres
                        float t = (H(m, ixm, izm) - hc + HREF * 0.5 * float(dzh)) / d;
                        if (t > hz) { hz = t; inv = 1.0 / d; }
                        found = true;
                    }
                }
            }
            if (!found) { break; }
            d *= 1.3;
        }

        ivec2 p = ivec2(l * 256 + (gx & 255), gz & 255);
        imageStore(dst, p, vec4(sx, sz, ao, raw.y));
        imageStore(dst, p + ivec2(0, 256), vec4(clamp(hz, -1.0, 6.0), inv, hc, raw.z));
    }
}
