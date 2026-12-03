// Ski tracks, the press (port of Cold Smoke 17_tracks.js TRACK_STAMP_VS/FS and TRACK_DEP_VS/FS): one thread per
// texel of the box the new records cover. The thread reads its texel of the map, lays every record's wall (the
// original's pass M.p.z = 0) in order, then every record's cut (M.p.z = 1), each blended as the original's 'alpha'
// blend (colour src.a * src + (1 - src.a) * dst, alpha src.a + (1 - src.a) * dst.a), then adds the deposits (the
// original's 'add' blend: colour src + dst, alpha kept), and writes the result into a scratch image at the texel's
// place in the box. TrackCopyCS writes it back (the engine has no read-write images). Lua: scripts/terrain/Tracks.lua.
//
// Record fields (17_tracks.js T.step): c = (sine of the edge angle, where the other ski's boot is (to the right; 99 =
// in the air), depth the ski rides at D, height of its centre line over the snow plane), d = (how far it turned this
// step, how high the other ski rides, the depth a ski going sideways scrapes to, kind: 0..0.45 a ski (its berm), 1 a
// pole's hole, 2 a furrow), e = (riding in the snow 0..1, how much of the way it came was sideways, powder, margin).
// Heights are written relative to untouched snow through u_e (offset, scale, detail level of this map).
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/Common.shaderinc"
#include "res://Shaders/lib/Tracks.shaderinc"

uniform readonly image2D src : format_rgba16f;
uniform writeonly image2D dst : format_rgba16f;
uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;
uniform vec4 u_e;      // the original's M.e: x offset, y scale (near 0 / 1, far 0.6 / 1.25), z tDetail level (3 / 5)

// ---------------------------------------------------------------- the shapes (TRACK_STAMP_FS helpers)

// a ski riding deep runs under the snow ahead of the boot; one riding IN the snow has it closed over the boots
float skiFront(float D, float dk) { return mix(u_ski.z, -0.12, smoothstep(0.4, 0.8, dk)); }

// a furrow stamp's outline for its depth: straight sides, a round front, open behind (centre c, half size h)
float frontU(vec2 p, vec2 c, vec2 h)
{
    float rr = h.x;
    float qx = abs(p.x - c.x) - (h.x - rr);
    float qy = p.y - (c.y + h.y - rr);
    return qy > 0.0 ? length(vec2(max(qx, 0.0), qy)) - rr : max(qx, qy) - rr;
}
float sdBox2(vec2 p, vec2 c, vec2 h)
{
    vec2 d = abs(p - c) - h;
    return length(max(d, vec2(0.0))) + min(max(d.x, d.y), 0.0);
}
// distance to all the ground a box (centre c, half size h) covered while it came the stretch d
float sweep(vec2 p, vec2 c, vec2 h, vec2 d)
{
    float s = sdBox2(p, c - 0.5 * d, h + 0.5 * abs(d));
    float l = length(d);
    if (l > 1e-5)
    {
        vec2 n = vec2(-d.y, d.x) / l;
        s = max(s, abs(dot(p - c, n)) - (h.x * abs(n.x) + h.y * abs(n.y)));
    }
    return s;
}
// for which part of the way (0 = now, 1 = a step ago) the coordinate x, changing by d a step, lay between lo and hi
vec2 slab(float x, float d, float lo, float hi)
{
    if (abs(d) < 1e-6)
    {
        if (x >= lo && x <= hi) { return vec2(-1e9, 1e9); }
        return vec2(1e9, -1e9);
    }
    float a = (lo - x) / d;
    float b = (hi - x) / d;
    return vec2(min(a, b), max(a, b));
}
// the ski's base over the snow plane: tilted by the edge angle, turned up at the shovel and (kt) a little at the tail
float skiBase(vec2 q, float sphi, float cphi, float lift, float kt)
{
    return lift - q.x / cphi * sphi + 0.10 * pow(smoothstep(0.62, 0.96, q.y), 1.7)
        + kt * sq(smoothstep(0.82 * u_ski.y, u_ski.y, -q.y));
}
// where a spot last lay under the strip c, h of the base (xy) and where it first came under it (zw)
vec4 under(vec2 p, vec2 dl, vec2 c, vec2 h)
{
    vec2 iu = slab(p.x, dl.x, c.x - h.x, c.x + h.x);
    vec2 iv = slab(p.y, dl.y, c.y - h.y, c.y + h.y);
    float sa = max(iu.x, iv.x);
    float sb = min(iu.y, iv.y);
    vec2 q = clamp(p + dl * clamp(sa > sb ? 0.5 * (sa + sb) : sa, 0.0, 1.0), c - h, c + h);
    float tu = 400.0;
    float tv = 400.0;
    if (dl.x > 1e-6) { tu = (c.x + h.x - q.x) / dl.x; } else if (dl.x < -1e-6) { tu = (c.x - h.x - q.x) / dl.x; }
    if (dl.y > 1e-6) { tv = (c.y + h.y - q.y) / dl.y; } else if (dl.y < -1e-6) { tv = (c.y - h.y - q.y) / dl.y; }
    return vec4(q, q + dl * min(min(tu, tv), 400.0));
}
// the lowest the base came over that spot on the way (xl, sm: a ski going sideways counts as its low edge at xl)
float lowest(vec4 g, float sphi, float cphi, float lift, float xl, float sm)
{
    float dy = g.w - g.y;
    vec2 qm = mix(g.xy, g.zw, sat(-g.y / (abs(dy) < 1e-6 ? 1e-6 : dy)));
    float kt = 0.015 * (1.0 - sm);
    return min(min(skiBase(vec2(mix(g.x, xl, sm), g.y), sphi, cphi, lift, kt),
        skiBase(vec2(mix(g.z, xl, sm), g.w), sphi, cphi, lift, kt)), skiBase(vec2(mix(qm.x, xl, sm), qm.y), sphi, cphi, lift, kt));
}
// the floor is pressed snow: a little of its lumps, fine lines along the way, a skid's comb; feathered where grazed
float floorAt(float R, float wq, float lz, float skid, float pw)
{
    float lines = (0.0006 * sin(wq * 105.0 + 5.0 * lz) + 0.0004 * sin(wq * 163.0 + 1.7)) * (1.0 - u_p.w) * (1.0 + 2.0 * skid);
    float comb = skid * 0.014 * (textureLod(tDetail, vec2(wq * 2.6 + 0.37, 0.61), u_e.z + 1.0).z - 0.5);
    return min(R + sat(-R / 0.012) * ((lz - 0.5) * min(0.010, -0.3 * R) * (0.5 + 2.0 * pw) + lines + comb), 0.0);
}

// ---------------------------------------------------------------- one record, one pass (phase 0 walls, 1 cuts)

const vec4 TRK_NONE = vec4(0.0, 0.0, 0.0, -1.0);   // discarded

vec4 stampSki(int i, float phase, vec2 uvt)
{
    vec4 a0 = trkRec(i, 0);
    vec4 a1 = trkRec(i, 1);
    vec4 c = trkRec(i, 2);
    vec4 dd = trkRec(i, 3);
    vec4 e = trkRec(i, 4);
    // the quad (TRACK_STAMP_VS): a pole's hole a hand's breadth round the tip; the furrow from just ahead of the boots
    float mU = mix(e.w, 0.03 + abs(dd.x), phase);
    float mV = mix(0.14, 0.03, phase) + 0.1 * abs(dd.x);
    if (dd.w > 0.5 && dd.w < 1.5) { mU = 0.09 - u_ski.x; mV = -0.68; }
    if (dd.w > 1.5) { mU = e.w; mV = -0.05; }
    TrkQ t = trackQuadAt(a0, a1, mU, mV, 0.0, uvt);
    if (!t.inside) { return TRK_NONE; }
    // a pole's hole: the tip's narrow hole and the basket's dish with a groove at its rim (cut pass only)
    if (dd.w > 0.5 && dd.w < 1.5)
    {
        if (phase < 0.5) { return TRK_NONE; }
        float r = length(t.q.xy);
        if (r > 0.062) { return TRK_NONE; }
        float R = -0.07 * sq(1.0 - smoothstep(0.004, 0.016, r)) - 0.009 * (1.0 - smoothstep(0.035, 0.058, r))
            - 0.011 * exp(-sq((r - 0.05) / 0.006));
        return vec4(u_e.x + R * u_e.y, 0.4, u_e.x + R * u_e.y, sstep(0.062, 0.05, r));
    }
    // the furrow of a skier riding in deep powder: a trough with slumped lumpy walls and a lip of loose snow
    if (dd.w > 1.5)
    {
        float Df = c.z;
        float W = 0.55 * Df + 0.03;
        float lipW = 0.45 * Df + 0.10;
        vec4 lump = textureLod(tDetail, t.w.zw / 1.6, u_e.z - 1.0);
        vec4 lmp2 = textureLod(tDetail, t.w.zw / 0.5 + vec2(0.31, 0.67), u_e.z);
        float rag = ((lump.z - 0.5) * 0.9 + (lmp2.z - 0.5) * 0.2) * (0.02 + 0.10 * Df);
        vec2 fc = vec2(0.0, -0.10);
        vec2 fh = vec2(c.w, 0.13);
        vec2 dl = t.q.zw;
        float ll = max(length(dl), 1e-4);
        float sd = sweep(t.q.xy, fc, fh, dl) + rag;
        float sdu = sweep(t.q.xy, fc, fh, dl * (3.0 / ll)) + rag;
        float ak = smoothstep(0.25, 0.6, e.x);
        if (phase > 0.5)
        {
            if (sd > 0.0) { return TRK_NONE; }
            float sdLF = 1e9;
            for (int k = 0; k < 6; k++) { sdLF = min(sdLF, frontU(t.q.xy + dl * (float(k) / 5.0), fc, fh)); }
            sdLF += rag;
            if (sdLF > 0.01) { return TRK_NONE; }
            float fs = sat(-sdLF / W);
            float f = 1.0 - sq(1.0 - fs);
            float R = -0.6 * Df * f + (lump.z - 0.5) * 0.02 * f;
            return vec4(u_e.x + R * u_e.y, 0.75, u_e.x + R * u_e.y, ak * smoothstep(0.0, 0.01, -max(sd, sdLF) + 0.01));
        }
        if (sd <= 0.0 || sdu <= 0.0) { return TRK_NONE; }
        float so = sd / lipW;
        float Hl = (0.10 * Df + 0.012) * smoothstep(0.0, 0.25, so) * sq(sat(1.0 - so)) * (0.6 + 0.8 * lmp2.z);
        float nr = 1.0 - smoothstep(0.0, 0.012, sd - sdu);
        float a = (1.0 - smoothstep(0.8, 1.0, so)) * nr * ak;
        if (a < 0.004) { return TRK_NONE; }
        return vec4(u_e.x + Hl * u_e.y, 0.9 * (1.0 - smoothstep(0.6, 1.0, so)), u_e.x + Hl * u_e.y, a);
    }
    // a ski riding IN deep powder leaves no slot of its own (the furrow does)
    if (e.x > 0.6) { return TRK_NONE; }
    // where this spot lay in the ski's frame a step ago: the ski came q.zw and turned by d.x
    vec2 p = t.q.xy;
    vec2 pe = p + t.q.zw;
    vec2 cs = vec2(cos(dd.x), sin(dd.x));
    vec2 dl = vec2(cs.x * pe.x - cs.y * pe.y, cs.y * pe.x + cs.x * pe.y) - p;
    float ll = max(length(dl), 1e-4);
    float sphi = c.x;
    float cphi = max(sqrt(max(1.0 - sphi * sphi, 0.0)), 0.2);
    float ldr = e.y;
    float skid = min(1.0, abs(ldr) / 0.45);
    float pw = e.z;
    float sm = smoothstep(0.04, 0.16, abs(ldr));
    // two skis going sideways scrape ONE floor: at the snow's own depth (d.z), at the height of the lower one
    float D = mix(c.z, dd.z, sm);
    float lift = mix(c.w, min(c.w, dd.y), sm);
    float soft = max(mix(0.007, 0.07, pw) + 0.01 * skid, mix(2.4, 2.0, u_p.w) * u_p.y);
    float softD = max(soft, e.x * (0.9 * D + 0.04));
    float tip = mix(skiFront(D, e.x), u_ski.z, skid * (1.0 - e.x));
    // the strip of the ski's width that is in the snow (of a ski going sideways only its low edge)
    float hw = u_ski.x * cphi;
    float sl = sphi >= 0.0 ? 1.0 : -1.0;
    float tTop = max(clamp(cphi * (lift - D) / max(abs(sphi), 1e-3), -hw, hw), mix(-hw, hw - 2.5 * u_p.y, sm));
    vec2 cc = vec2(sl * 0.5 * (tTop + hw), 0.5 * (tip - u_ski.y));
    vec2 h = vec2(0.5 * (hw - tTop), 0.5 * (tip + u_ski.y));
    // the line of a cut wanders a little, outward only, by the snow's own lumps at the map's texel size
    vec4 lump = textureLod(tDetail, t.w.zw / 1.6, u_e.z - 1.0);
    float rag = min(lump.z - 0.5, 0.0) * (0.008 + 0.04 * pw);
    vec2 dle = dl * (3.0 / ll);
    float sd = sweep(p, cc, h, dl) + rag;
    float sdu = sweep(p, cc, h, dle) + rag;
    vec4 g = under(p, dl, cc, h);
    vec2 q = g.xy;
    float wq = (q.x * dl.y - q.y * dl.x) / ll;
    float Rq = floorAt(skiBase(vec2(mix(q.x, sl * hw, sm), clamp(q.y, -0.3, tip)), sphi, cphi, lift, 0.0) - D, wq, lump.z, skid, pw);
    if (phase > 0.5)
    {
        // written whole, also where the base passed above the snow: what was piled there before is gone
        if (sd > 0.0) { return TRK_NONE; }
        float R = Rq;
        if (sd <= rag) { R = floorAt(lowest(g, sphi, cphi, lift, sl * hw, sm) - D, wq, lump.z, skid, pw); }
        return vec4(u_e.x + R * u_e.y, 0.6 * e.x, u_e.x + R * u_e.y, 1.0);
    }
    if (sd <= 0.0 || sdu <= 0.0) { return TRK_NONE; }
    // beside the cut: the wall up from the floor and the snow squeezed or pushed out, by the edge that came nearest
    float sg = q.x > cc.x ? 1.0 : -1.0;
    float hi = max(0.0, -sg * sphi);
    float sk = min(1.0, max(0.0, sg * ldr) / 0.45);
    float tr = min(1.0, max(0.0, -sg * ldr) / 0.10);
    float bk = dd.w < 0.45 ? dd.w * 2.5 : 0.0;
    float Hs = (D * mix(0.22, 0.10, pw) + D * 0.55 * hi * (1.0 - sk) + sk * (0.045 + 0.035 * pw) + bk * (0.45 * D + 0.004)) * (1.0 - tr);
    float Ws = max((mix(0.022 + 0.07 * pw, 0.085, hi) + 0.17 * sk) * (1.0 + 0.3 * bk), 2.0 * u_p.y);
    float so = max(sdu - softD, 0.0);
    float val = mix(Rq, Hs * sq(sat(1.0 - so / Ws)) * (0.7 + 0.6 * lump.z), smoothstep(0.0, softD, sdu));
    float bury = sat((u_ski.z - tip) / (u_ski.z - 0.30));
    float fol = (sg * c.y > 0.0 && abs(c.y) < 2.0) ? min(1.0, max(0.0, sg * ldr) / 0.12) : 0.0;
    float nr = 1.0 - smoothstep(0.0, 0.012, sd - sdu);
    float fw = mix(1.0, smoothstep(tip - 0.75, tip - 0.45, p.y), smoothstep(0.0, 0.03, -sg * ldr));
    float a = (1.0 - smoothstep(0.85, 1.0, so / Ws)) * max(bury, sat((tip - 0.12 - p.y) / 0.20)) * smoothstep(0.0, 0.004, h.x)
        * (1.0 - tr) * (1.0 - fol) * nr * fw;
    if (a < 0.004) { return TRK_NONE; }
    return vec4(u_e.x + val * u_e.y, smoothstep(0.0, soft, sdu) * (0.25 + 0.5 * pw + 0.3 * skid), u_e.x + val * u_e.y, a);
}

// what thrown snow leaves (TRACK_DEP_FS): c = kind (1 fan, 2 crescent, 3 pock, 4 roll), size, seed; e.xy margins
vec4 stampDep(int i, vec2 uvt)
{
    vec4 a0 = trkRec(i, 0);
    vec4 a1 = trkRec(i, 1);
    vec4 c = trkRec(i, 2);
    vec4 e = trkRec(i, 4);
    TrkQ t = trackQuadAt(a0, a1, e.x, e.y, 0.0, uvt);
    if (!t.inside) { return vec4(0.0); }
    vec2 p = t.q.xy;
    float k = c.x;
    float s = c.y;
    vec2 so = vec2(fract(c.z * 0.137), fract(c.z * 0.291));
    float lump = textureLod(tDetail, t.w.zw / 0.9 + so, u_e.z - 1.0).z;
    float grain = textureLod(tDetail, t.w.zw / 0.22 + so.yx, u_e.z).z;
    float dh = 0.0;
    float g = 0.0;
    if (k < 1.5)
    {
        // a fan of crumbs and small clumps, thick near the apex, thinning toward its ragged end
        float r = p.y / s;
        float ang = abs(p.x) / max(p.y, 0.02);
        float ed = sstep(0.80, 0.45, ang + (lump - 0.5) * 0.35) * smoothstep(0.0, 0.10, r) * sstep(1.0, 0.55, r + (lump - 0.5) * 0.5);
        float th = mix(1.0, 0.45, sat(r));
        g = ed * th * (0.55 + 0.45 * grain);
        dh = ed * th * (0.004 + 0.035 * smoothstep(0.62, 0.86, grain) * (0.5 + lump));
    }
    else if (k < 2.5)
    {
        // the pile at the end of a stop: an arc of pushed snow, its back to dir
        vec2 d = p - vec2(0.0, -0.35 * s);
        float rr = length(d);
        float th = abs(atan(d.x, d.y));
        float w = 0.10 * s + 0.03;
        float prof = exp(-sq((rr - 0.42 * s) / w)) * sstep(1.35, 0.7, th + (lump - 0.5) * 0.4);
        dh = prof * (0.07 * s + 0.02) * (0.75 + 0.5 * lump) * mix(1.0, 0.6, th / 1.35);
        g = prof * 0.95;
    }
    else if (k < 3.5)
    {
        // the pit a clump makes, with a rim of the crumbs it threw out
        float r = length(p) / s * (1.0 + (lump - 0.5) * 0.35);
        dh = -0.55 * s * sq(sat(1.0 - r * r)) + 0.10 * s * exp(-sq((r - 1.15) / 0.22)) * (0.6 + 0.8 * grain);
        g = sstep(1.6, 0.7, r) * 0.85;
    }
    else
    {
        // a snowball come to rest, half sunk, and the dotted line it rolled in
        float b = length(p) / s;
        dh = 1.2 * s * sqrt(sat(1.0 - b * b));
        float tw = 0.75 * s;
        float tr = exp(-sq(p.x / tw)) * step(p.y, 0.0) * smoothstep(-13.0 * s, -6.0 * s, p.y);
        dh += -0.18 * s * tr * (0.6 + 0.4 * sin(p.y / (s * 0.9)));
        g = max(sstep(1.4, 0.8, b), tr * 0.6);
    }
    if (abs(dh) < 1e-5 && g < 0.004) { return vec4(0.0); }
    // (the far map takes no pits)
    if (u_p.w > 0.5) { dh = max(dh, 0.0); }
    return vec4(dh * u_e.y, g, dh * u_e.y, 0.0);
}

void compute()
{
    if (float(GLOBAL_INVOCATION_ID.x) < u_box.z && float(GLOBAL_INVOCATION_ID.y) < u_box.w)
    {
        ivec2 tx = trkTexel(GLOBAL_INVOCATION_ID);
        vec2 uvt = (vec2(tx) + 0.5) / float(TRK_N);
        vec4 col = imageLoad(src, tx);
        int nr = int(u_cnt.x);
        int nd = int(u_cnt.y);
        // (the far map is eight bits in the original: every blend lands in 0..1)
        float lo = u_p.w > 0.5 ? 0.0 : -1e9;
        float hi = u_p.w > 0.5 ? 1.0 : 1e9;
        for (int ph = 0; ph < 2; ph++)
        {
            bool on = ph == 0 ? u_cnt.z > 0.5 : u_cnt.w > 0.5;
            if (on)
            {
                for (int i = 0; i < nr; i++)
                {
                    vec4 s = stampSki(i, float(ph), uvt);
                    if (s.w >= 0.0)
                    {
                        col = vec4(s.xyz * s.w + col.xyz * (1.0 - s.w), s.w + col.w * (1.0 - s.w));
                        col = clamp(col, vec4(lo), vec4(hi));
                    }
                }
            }
        }
        for (int j = 0; j < nd; j++)
        {
            vec4 s = stampDep(nr + j, uvt);
            col.xyz = clamp(col.xyz + s.xyz, vec3(lo), vec3(hi));
        }
        imageStore(dst, ivec2(GLOBAL_INVOCATION_ID.xy), col);
    }
}
