// The grains of a ring of the ring challenge: port of Cold Smoke src/92_rings.js DUST_SSL dustGrain (L1284-L1503,
// the variants players see: kind 0 the dense swarm along the ring, kind 1 the outer grains drifting off and turning
// violet, the 下一个圈提示 column of Variants rflow g over a flame still to open, the splash when the ring is passed)
// and DUST_VS (L1505-L1517) + SPARK_FS. One quad per grain, premultiplied, depth-tested against the scene.
// Mesh (scripts/modes/RingFx.lua): POSITION = (grain index, corner x, corner y); the instance uniforms are the
// original's per-draw M.a .. M.g (ringU, L398).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Modes/RingCommon.shaderinc"

instance uniform vec4 ra = vec4(0.0);   // centre (original render frame), radius
instance uniform vec4 rb = vec4(0.0);   // open, scattered, alpha A, near
instance uniform vec4 rc = vec4(0.0);   // T (s), ring id, hitK, size
instance uniform vec4 rd = vec4(0.0);   // night, finish, grown, cue mode (7 = column)
instance uniform vec4 re = vec4(0.0);   // grains along the ring, outer grains, threads, cue strength
instance uniform vec4 rf = vec4(0.0);   // the cue's ring: centre, radius
instance uniform vec4 rg = vec4(0.0);   // flow t, column drawn in, column only, yaw

varying vec4 v_uv;    // uv, streak, shape
varying vec4 v_col;   // premultiplied colour, coverage

// the ring's own frame turned to face the line through it (rg.w the yaw, 0 = square to the fall line)
vec3 ringRot(vec3 o) { float cy = cos(rg.w); float sy = sin(rg.w); return vec3(o.x * cy - o.z * sy, o.y, o.x * sy + o.z * cy); }

struct DG { vec3 p; float b; float wsz; float minPx; float up; vec3 col; vec3 st; };

DG dustGrain(uint i)
{
    DG g;
    vec3 C = ra.xyz; float R0 = ra.w; float open = rb.x; float dis = rb.y;
    float A = rb.z; float T = rc.x; uint rid = uint(rc.y + 0.5); float hitK = rc.z; float sz = rc.w;
    float n = rd.x; float grown = rd.z;
    uint NI = uint(re.x + 0.5);
    uint kind = 0u; if (i >= NI) { kind = 1u; }
    vec3 hs = hashu3(i * 7u + rid * 7919u + 11u);
    float L = mix(1.2, 2.2, hs.x); if (kind == 1u) { L = mix(1.0, 1.8, hs.x); }
    float ph = (T + hs.y * L) / L; float u = fract(ph); uint gen = uint(floor(ph));
    vec3 h = hashu3(i * 13u + gen * 104729u + rid * 7919u + 3u);
    vec3 h2 = hashu3(i * 17u + gen * 15485863u + rid * 31u + 5u);
    float ang = h.x * 6.2831853; float rr = R0; float dz = 0.0; float dy = 0.0;
    float b = 0.0; float wsz = 0.02; float minPx = 1.3; vec3 col = vec3(0.0); float up = 0.0;
    if (kind == 0u)
    {
        // the grains crowd toward the ring's middle line, each running along the ring at its own pace and jittering fast
        float rad = 0.36 * sz * h.y * h.y; float th = h.z * 6.2831853;
        float fin = rd.y; float jf = (3.0 + 4.0 * h2.x) * (1.0 + 0.6 * fin);
        rr = R0 + rad * cos(th) + 0.035 * (1.0 + 1.8 * fin) * sz * sin(T * jf + h.x * 40.0);
        dz = rad * sin(th) + 0.035 * (1.0 + 1.8 * fin) * sz * cos(T * jf * 0.83 + h.y * 40.0);
        float flow = (0.5 + 1.4 * h2.y) * (1.0 + 1.2 * fin) * (h2.z > 0.5 ? 1.0 : (-1.0)) / max(R0, 1.0);
        ang = ang + flow * u * L + 0.02 * sin(T * jf * 1.3 + h.z * 40.0);
        float fade = min(1.0, min(u / 0.12, (1.0 - u) / 0.2));
        float blink = 0.45 + 0.55 * pow(0.5 + 0.5 * sin(T * (4.0 + 6.0 * h2.x) + h.y * 30.0), 3.0);
        float qn = sat((grown - (0.3 + 0.45 * h2.y)) / 0.25);
        b = fade * blink * qn * (1.0 - 0.5 * h.y);
        wsz = 0.032 * sz * (0.6 + 0.9 * h2.z); minPx = 1.8;
        col = mix(ringHue(ang, 0.0, n), vec3(0.9, 1.0, 0.97), 0.4 * h2.x * h2.x);
    }
    else
    {
        float ou = 0.15 + 0.85 * h2.x;
        rr = R0 + (h.y - 0.5) * 0.3 * sz + ou * 2.0 * sz * u;
        dz = (h.z - 0.5) * 0.6 * sz * (0.3 + u);
        dy = 0.5 * u * sz;
        ang = ang + 0.05 * sin(T + h.y * 30.0);
        b = min(1.0, u / 0.2) * (1.0 - u) * 0.6;
        wsz = 0.08 * sz * (0.9 + 0.8 * h2.y); minPx = 2.2;
        col = ringHue(ang, 0.4 * u, n);
    }
    vec3 flowP = vec3(0.0); vec3 flowSt = vec3(0.0); float useFlow = 0.0;
    vec3 hsel = hashu3(i * 37u + rid * 613u + 21u);
    float md = rd.w; float apr = re.w;
    vec3 N = rf.xyz; float RN = rf.w;
    if (md > 6.5 && md < 7.5 && kind == 0u && (hsel.x < 0.035 || rg.z > 0.5) && apr > 0.0)
    {
        // 细高光柱: a thin tall column over the flame still to open, 35 m, densest at the bottom, grains streaming
        // upward; as the flame opens the column fades from the top down, each grain at its own moment
        float ph2 = fract(T / 4.5 + hsel.y * 11.0); float hh = pow(ph2, 0.8) * 35.0; float a0 = hsel.z * 6.2831853 + T * 0.6;
        float rj = RN * 0.18 * sqrt(fract(hsel.y * 37.0)) * (1.0 - 0.5 * ph2);
        float sw = sin(T * 0.45 + float(rid) * 0.37) * 0.04 * hh;
        vec3 colP = N + vec3(cos(a0) * rj + sw, RN * 0.4 + hh, sin(a0) * rj);
        float ab = rg.y; float st0 = min(0.72, 0.5 * (1.0 - ph2) + 0.4 * fract(hsel.y * 71.0 + hsel.z * 13.0)); float kk = sat((ab - st0) / 0.28);
        flowP = colP;
        flowSt = vec3(0.0, -0.5, 0.0);
        b = 0.45 * apr * min(1.0, ph2 * 10.0) * pow(1.0 - ph2, 1.3) * (1.0 - sat(dis * 2.0));
        if (ab > 0.0) { b = 0.45 * apr * min(1.0, ph2 * 10.0) * pow(1.0 - ph2, 1.3) * (1.0 - kk); }
        useFlow = 1.0;
    }
    else if (dis > 0.0)
    {
        vec3 hd = hashu3(i * 23u + rid * 101u + 9u);
        // a splash: a quick burst out of the ring, then a slow drift and a slow fade, carried on along the line
        float d = sat(dis * (1.0 + 0.5 * hd.x) - 0.06 * hd.y); float e = 1.0 - pow(1.0 - d, 4.0);
        float th2 = hd.y * 6.2831853; float sp = (0.5 + 1.3 * hd.z) * sz;
        rr = rr + e * (sp * cos(th2) + R0 * 0.25 * hd.x);
        dz = dz + e * (sp * sin(th2) - (0.6 + 2.6 * hd.z));
        dy = dy + e * (0.3 + 0.9 * hd.x);
        ang = ang + e * (hd.z - 0.5) * 0.25;
        b = b * (1.0 + 2.2 * exp(-d * 10.0)) * pow(1.0 - d, 1.3) * hitK;
    }
    float ro = rr * open;
    g.p = C + ringRot(vec3(cos(ang) * ro, sin(ang) * ro + dy, dz));
    if (useFlow > 0.5) { g.p = flowP; }
    g.b = b * ((useFlow > 0.5 && md > 6.5 && md < 7.5) ? 1.0 : A);
    g.wsz = wsz; g.minPx = minPx; g.up = up; g.col = col; g.st = flowSt;
    return g;
}

void vertex()
{
    uint i = uint(VERTEX.x + 0.5);
    vec2 corner = VERTEX.yz;
    v_uv = vec4(0.0); v_col = vec4(0.0);
    POSITION = vec4(2.0, 2.0, 2.0, 1.0);
    DG g = dustGrain(i);
    if (g.b >= 0.003)
    {
        mat4 pv = PROJECTION_MATRIX * VIEW_MATRIX;
        RQ q = ringQuad(pv, corner, g.p, g.p + vec3(0.0, g.up, 0.0) + g.st, g.wsz, g.minPx);
        if (q.ok)
        {
            float fog = 1.0 - ringFog(g.p, CAMERA_POSITION_WORLD);
            float bright = g.b * rb.w * mix(1.0, 1.2, rd.x) * (1.0 + 0.7 * rd.y) * fog;
            POSITION = q.clip;
            v_uv = vec4(q.uv, q.hl, 0.0);
            v_col = vec4(g.col * (bright * sqrt(q.k) * 11.0 * ringE()), mix(0.18, 0.0, rd.x) * sat(bright) * sqrt(q.k));
            // (a value that is not a number would blacken the whole quad through the blend: such a grain is left out)
            if (!(v_col.r + v_col.g + v_col.b + v_col.a >= 0.0)) { POSITION = vec4(2.0, 2.0, 2.0, 1.0); }
        }
    }
}

void fragment()
{
    float pr = sparkProfile(v_uv.xy, v_uv.z, v_uv.w);
    if (pr < 0.0) { discard; }
    ALBEDO = v_col.rgb * pr;
    ALPHA = v_col.a * pr;
}
