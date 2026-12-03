// The city's lit walls: windows, screens, LED strips, floodlit crowns and setbacks, signs. Port of Cold Smoke's
// 16_vista.js cityLightSSL faceVS / faceFS (L830-L930) with winTint / winCells (L808-L828).
// One quad per record (CityFaces.png, 24 floats: i0 = a.x, a.z, b.x, b.z; i1 = y0, y1, kind, seed; i2 = pA, pB, thr,
// spr; i3 = colour A, gain; i4 = colour B, pattern; i5 = m0, m1, R, 0). scripts/sky/CityLights.lua sets
// c_p = (sun elevation, dk, ek, moon), c_q = (win, screen, strip, flood), c_r = (sign, dayWin, dayLed, dayFlood),
// c_s = (night colour saturation, 0, 0, 0) - already dimmed by the weather's cityOut.
shader_type spatial;
render_mode shading_model_unlit, blend_add, cull_disabled, depth_draw_never, fog_disabled;

#define REC_W 1536
#include "res://Shaders/lib/CityLights.shaderinc"

varying vec4 v_st;   // s, t (pushed out by 3/4 px), kind + 8 * pattern, seed
varying vec4 v_ab;   // the wall's ends a.xz, b.xz (m from the eye)
varying vec4 v_py;   // pA, pB (metres round the tower), y0, y1 (m above the deck's floor)
varying vec4 v_ray;  // the view ray * clip w (CityLights.shaderinc), record index
// COLOR = colour A, gain; UV = colour B rg; UV2 = colour B b, round radius R

void vertex()
{
    int rec = int(VERTEX.x + 0.5);
    float cx = VERTEX.y;
    float cy = VERTEX.z;
    int b = rec * 24;
    vec4 i0 = rec4(b), i1 = rec4(b + 4), i2 = rec4(b + 8), i3 = rec4(b + 12), i4 = rec4(b + 16), i5 = rec4(b + 20);
    vec2 A = i0.xy;
    vec2 B = i0.zw;
    float y0 = i1.x - C_DECK;
    float y1 = i1.y - C_DECK;
    vec3 P = vec3(mix(A.x, B.x, cx), mix(y0, y1, cy), mix(A.y, B.y, cx));
    mat4 VP = PROJECTION_MATRIX * VIEW_MATRIX;
    vec3 EYE = CAMERA_POSITION_WORLD;
    vec4 c = cproj(VP, EYE, P);
    float s = cx;
    float t = cy;
    // every edge is pushed out by three quarters of a pixel: the fragment stage then weighs each pixel by how much of
    // it the wall really covers, so a wall a pixel and a half wide neither crawls nor drops out as the camera turns
    vec4 ca = cproj(VP, EYE, vec3(A.x, P.y, A.y));
    vec4 cb = cproj(VP, EYE, vec3(B.x, P.y, B.y));
    vec4 cl = cproj(VP, EYE, vec3(P.x, y0, P.z));
    vec4 ch = cproj(VP, EYE, vec3(P.x, y1, P.z));
    if (min(min(ca.w, cb.w), min(cl.w, ch.w)) > 1.0)
    {
        vec2 hr = u_res.xy * 0.5;
        vec2 ex = (cb.xy / cb.w - ca.xy / ca.w) * hr;
        vec2 ey = (ch.xy / ch.w - cl.xy / cl.w) * hr;
        float lx = max(length(ex), 1e-3);
        float ly = max(length(ey), 1e-3);
        float ox = (cx * 2.0 - 1.0) * 0.75;
        float oy = (cy * 2.0 - 1.0) * 0.75;
        c = vec4(c.xy + (ex * (ox / lx) + ey * (oy / ly)) / hr * c.w, c.zw);
        s = cx + ox / lx;
        t = cy + oy / ly;
    }
    vec4 cf = farClip(c, PROJECTION_MATRIX);
    POSITION = cf;
    vec4 rq = INV_PROJECTION_MATRIX * vec4(cf.xy / cf.w, 0.5, 1.0);
    vec3 rw = (INV_VIEW_MATRIX * vec4(rq.xyz / rq.w, 0.0)).xyz;
    v_ray = vec4(vec3(rw.x, rw.y, -rw.z) * cf.w, float(rec));
    v_st = vec4(s, t, i1.z + 8.0 * i4.w, i1.w);
    v_ab = i0;
    v_py = vec4(i2.x, i2.y, i1.x, i1.y);
    COLOR = i3;
    UV = i4.xy;
    UV2 = vec2(i4.z, i5.z);
}

// the colour of a room's lamps: sodium and tungsten at one end, daylight tubes at the other
vec3 winTint(float k)
{
    return mix(mix(vec3(1.0, 0.48, 0.14), vec3(1.0, 0.64, 0.28), sat(k * 3.0)),
               mix(vec3(1.0, 0.80, 0.50), vec3(0.88, 0.93, 1.0), sat(k * 3.0 - 2.0)), sat(k * 3.0 - 1.0));
}

// the lit windows of a wall, from so far that only blocks of them can be told apart: one number a block (c metres of
// floors, 2c of bays), blended to its neighbours; a block is lit when its number stands above th
vec3 winCells(vec2 q, float c, float sd, float th, float rw, float tm, float warm, vec3 acc)
{
    vec2 g = q / vec2(c * 2.0, c) + vec2(sd * 311.7, sd * 173.3);
    float n = textureLod(detail, (g + 0.5) / 512.0, 0.0).a;
    float m = textureLod(detail, (g + vec2(189.5, 97.5)) / 512.0, 0.0).a;
    // whole floors are lit, or dark, from end to end
    float fl = textureLod(detail, vec2(sd * 97.0 + 331.5, g.y + 61.5) / 512.0, 0.0).a;
    // every block has a slow clock of its own that carries it toward the line and back; one in ten goes right over it
    float fr = fract(fl * 57.31);
    float k = mix(n, fl, 0.6) + (0.045 + 0.40 * smoothstep(0.86, 0.92, m)) * clamp(2.5 * sin(tm * (0.14 + 0.5 * n) + m * 41.0 + n * 9.0), -1.0, 1.0)
            + 0.16 * smoothstep(0.80, 0.90, fr) * clamp(2.5 * sin(tm * (0.10 + 0.25 * fract(fl * 13.7)) + fl * 50.0), -1.0, 1.0);
    float lt = smoothstep(th - rw, th + rw, k);
    vec3 c3 = winTint(sat(warm + (fl - 0.5) * 0.7 + (m - 0.5) * 0.35));
    c3 = mix(c3, acc * 1.4, smoothstep(0.975, 0.99, m) * 0.6);       // (a coloured room is a rare thing)
    // (and the eleven kilometres of air between make every one of them tremble a little)
    return c3 * (lt * (0.45 + 1.1 * m * m) * (1.0 + 1.3 * smoothstep(0.86, 1.0, n)) * (0.91 + 0.09 * sin(tm * (4.0 + 6.0 * m) + n * 61.0)));
}

vec3 faceLight(vec3 d, vec4 st, vec4 ab, vec4 py, vec4 mi, vec4 ca, vec4 cb, float R, float fs, float ft, vec2 du, vec2 dv)
{
    float s = st.x;
    float t = st.y;
    float kind = mod(st.z, 8.0);
    float pat = floor(st.z / 8.0 + 0.01);
    float seed = st.w;
    vec2 uv = cityUV(d);
    // how much of this pixel the wall covers
    float cov = sat((min(s + 0.5 * fs, 1.0) - max(s - 0.5 * fs, 0.0)) / max(fs, 1e-6))
              * sat((min(t + 0.5 * ft, 1.0) - max(t - 0.5 * ft, 0.0)) / max(ft, 1e-6));
    // its own hour: 0 until the sun is low enough for it, then up to 1
    float lvl = sstep(mi.x + mi.y, mi.x - mi.y, c_p.x);
    if (cov * lvl < 0.002) { return vec3(0.0); }
    float sc = sat(s);
    float tc = sat(t);
    float sr = clamp(sc * 2.0 - 1.0, -0.999, 0.999);
    float cr = sqrt(1.0 - sr * sr);
    float ra = length(ab.xy);
    float rb = length(ab.zw);
    float dist = length(mix(ab.xy, ab.zw, sc)) - R * cr;
    float y = mix(py.z, py.w, tc);
    vec2 feet = cityFeet(d, dist, y);
    // (a wall seen nearly edge on runs away from the eye quickly: allow for that when asking whether something nearer hides it)
    float lw = length(ab.zw - ab.xy);
    float slant = abs(rb - ra) / max(sqrt(max(lw * lw - sq(rb - ra), 0.0)), 1.0);
    float air = cov * feet.x * (1.0 - feet.y) * exp(-dist / 15000.0) * cityOpen(uv, du, dv, dist - min(22.0 + 6.0 * slant, 70.0) - R);
    if (air < 0.0015) { return vec3(0.0); }
    // where on the wall: metres round the tower and metres up, and what one pixel spans there
    float p = mix(py.x, py.y, sc);
    float fp = fs * abs(py.y - py.x);
    if (R > 0.0)
    {
        p = R * asin(sr);
        fp = fs * 2.0 * R / max(cr, 0.25);
    }
    float fy = ft * (py.w - py.z);
    float tm = skyTime();
    float dk = c_p.y;
    vec3 col = vec3(0.0);
    // a lit wall too narrow to fill its pixels still dazzles: it is shown a little brighter than its share of them
    float nb = pow(clamp(0.25 / max(fs, 1e-4), 0.25, 1.0), -0.35);
    if (kind < 0.5)
    {
        // windows: blocks of them at the size a pixel can show (two sizes blended); the share lit grows as the sun sinks
        float f = max(max(fp, fy), 0.5);
        float L = max(log2(f * 0.4), 0.0);
        float l0 = floor(L);
        float c0 = 4.0 * exp2(l0);
        float sh = mi.z * pow(lvl, 1.3);
        float th = 1.0 - sqrt(0.5 * sh);
        vec2 q = vec2(p, y);
        float rw = 0.09 + 0.05 * L;
        col = (mix(winCells(q, c0, seed, th, rw, tm, mi.w, cb.rgb), winCells(q, c0 * 2.0, seed + 0.37, th, rw, tm, mi.w, cb.rgb), L - l0)
               + winTint(mi.w) * (0.24 * sh))
            * ca.rgb * (ca.w * c_q.x * nb * (1.0 + (c_r.y - 1.0) * dk) * smoothstep(0.0, 0.06, lvl));
    }
    else if (kind < 1.5)
    {
        // a wall that is a screen: bands of colour climbing it, two colours chasing, or a bar of light sweeping it
        float lam = mi.z;
        float spd = mi.w;
        float aa = sat(lam / max(fy, 0.01) * 0.5 - 0.7);
        float b = 0.5 + 0.5 * sin(6.2832 * ((y - tm * spd) / lam + seed * 7.0));
        b = mix(0.5, b * b * (3.0 - 2.0 * b), aa);
        float drift = 0.5 + 0.5 * sin(tm * 0.19 + seed * 31.0 + y * 0.0035);
        if (pat < 0.5) { col = mix(ca.rgb, cb.rgb, smoothstep(0.2, 0.8, drift)) * (0.22 + 1.0 * b); }
        else if (pat < 1.5) { col = mix(ca.rgb, cb.rgb, b) * (0.8 + 0.2 * sin(tm * 0.45 + seed * 11.0)); }
        else if (pat < 2.5)
        {
            float sw = fract(tm * spd / 420.0 + seed * 3.0) * 1.5 - 0.25;
            col = ca.rgb * 0.45 + cb.rgb * (1.5 * exp(-sq((tc - sw) / max(0.09, 1.5 * ft))));
        }
        else
        {
            // a picture, too far off to make out: patches of its two colours that drift up the wall and change
            float nz = textureLod(detail, vec2(p * 0.0021 + seed * 3.7, y * 0.0021 - tm * 0.012), 0.0).z;
            col = mix(ca.rgb, cb.rgb, smoothstep(0.44, 0.56, nz + 0.10 * sin(tm * 0.6 + seed * 9.0)))
                * (0.55 + 0.75 * smoothstep(0.30, 0.70, fract(nz * 3.0 + tm * 0.05)));
        }
        col *= ca.w * c_q.y * nb * (1.0 + (c_r.z - 1.0) * dk) * lvl;
    }
    else if (kind < 2.5)
    {
        // a strip of LEDs up a corner, round a tier's top or up a mast: far thinner than a pixel; it breathes, or a
        // pulse runs along it
        bool upr = (py.w - py.z) > abs(py.y - py.x);
        float al = upr ? tc : sc;
        float fa = upr ? ft : fs;
        float wpx = 1.0 / max(upr ? fs : ft, 1e-4);
        float b = 0.8 + 0.2 * sin(tm * (0.5 + seed) + seed * 50.0);
        if (pat > 0.5)
        {
            float ph = fract(tm * mi.w + seed * 5.0) * 1.5 - 0.25;
            b = 0.5 + 2.4 * exp(-sq((al - ph) / max(0.08, 1.5 * fa)));
        }
        col = ca.rgb * (b * pow(min(wpx, 1.0), -0.45) * ca.w * c_q.z * (1.0 + (c_r.z - 1.0) * dk) * lvl);
    }
    else if (kind < 3.5)
    {
        // a floodlit crown or setback: brightest at its foot, where the lamps stand
        col = mix(ca.rgb, cb.rgb, 0.5 + 0.5 * sin(tm * mi.w + seed * 20.0)) * (exp(-tc * mi.z) * ca.w * c_q.w * (1.0 + (c_r.w - 1.0) * dk) * lvl);
    }
    else
    {
        // a sign: steady, changing between two colours, or blinking
        float wpx = min(1.0 / max(fs, 1e-4), 1.0) * min(1.0 / max(ft, 1e-4), 1.0);
        vec3 c3 = ca.rgb;
        float w2 = sin(tm * mi.w + seed * 40.0);
        if (pat > 1.5) { c3 *= 0.2 + 0.8 * smoothstep(-0.3, 0.1, w2); }
        else if (pat > 0.5) { c3 = mix(ca.rgb, cb.rgb, smoothstep(-0.2, 0.2, w2)); }
        col = c3 * (pow(wpx, -0.42) * ca.w * c_r.x * (1.0 + (c_r.z - 1.0) * dk) * lvl);
    }
    // (the night's colour setting calms the coloured light: screens, lines and signs; windows and floodlit stone keep
    // their warmth)
    float sx = (kind < 0.5 || (kind > 2.5 && kind < 3.5)) ? mix(1.0, c_s.x, 0.25) : c_s.x;
    return mix(vec3(luma(col)), col, sx) * (air * c_p.z);
}

void fragment()
{
    // derivatives first, in uniform control flow
    float fs = abs(dFdx(v_st.x)) + abs(dFdy(v_st.x));
    float ft = abs(dFdx(v_st.y)) + abs(dFdy(v_st.y));
    vec3 d = normalize(v_ray.xyz);
    // thr, spr, m0, m1 from the record (out of varyings)
    int rb = int(v_ray.w + 0.5) * 24;
    vec4 mi = vec4(recF(rb + 10), recF(rb + 11), recF(rb + 20), recF(rb + 21));
    vec2 uv = cityUV(d);
    vec2 du = dFdx(uv);
    vec2 dv = dFdy(uv);
    ALBEDO = faceLight(d, v_st, v_ab, v_py, mi, COLOR, vec4(UV, UV2.x, 0.0), UV2.y, fs, ft, du, dv);
}
