// The feather flags that mark a jump: port of Cold Smoke src/14b_gates.js FLAG_SSL (flagWave, flagVertex) and FLAG_FS
// (Variants 'flag' b). One StaticModel per flag (scripts/trees/Gates.lua), node at the flag's foot (engine render space,
// no turn, no scale); the original's 16-float instance record in instance uniforms. Model: tools/bake/bake_gates.js
// (original frame; NORMAL carries the sail's second tangent, TANGENT its first).
// Lighting split as the trees: E -> EMISSION, the sun term x shadow -> light() through ALBEDO (a carrier).
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled;

#include "res://Shaders/BLGL/Trees/GateCommon.shaderinc"

uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;
uniform vec4 u_ch = vec4(1.30, 0.22, 0.034, 0.36);   // the chevrons: first, step, half width, how steep (cut b)

instance uniform vec4 i0 = vec4(0.0, 0.0, 0.0, 1.0);   // foot (original render frame), scale (grows in)
instance uniform vec4 i1 = vec4(1.0, 0.0, 0.0, 0.0);   // cos, sin of the sail's yaw; the pole's bend (x, z)
instance uniform vec4 i2 = vec4(0.5, 1.0, 0.0, 2.0);   // own number, wind gain, lantern on, row (0 up the hill .. 2 lip)
instance uniform vec4 i3 = vec4(0.0);                  // the flame from the foot

varying vec4 v_mp;    // model position, own number

float flagWave(float a, float x, float y, float t, float ph, float gain)
{
    float g = gain * (0.72 + 0.28 * sin(t * 0.83 + ph) * sin(t * 0.37 + ph * 1.7));
    float e = a * (0.55 + 0.45 * a);
    float th = x * 9.5 + y * 2.6 - t * 14.0 + ph;
    return g * (e * (0.078 * sin(th - 0.45 * cos(th)) + 0.030 * sin(x * 15.0 - y * 4.3 - t * 23.0 + ph * 2.3))
              + a * (0.085 * a * sin(x * 4.2 + y * 1.3 - t * 6.4 + ph * 0.7) + 0.075 * sin(y * 1.9 - t * 2.6 + ph * 1.3))
              + 0.11 * sin(3.1416 * a) * (0.8 + 0.2 * sin(t * 1.1 + ph)));
}
vec3 turnAbout(vec3 p, vec3 k, float ang) { float c = cos(ang); return p * c + cross(k, p) * sin(ang) + k * (dot(k, p) * (1.0 - c)); }

void vertex()
{
    vec3 pos = VERTEX;
    vec4 uv = vec4(UV, UV2);
    vec3 nrm = NORMAL;
    vec4 tg = vec4(TANGENT.x, TANGENT.y, NORMAL.x, NORMAL.y);
    vec3 i0p = i0.xyz;
    // metres to a pixel where the flag stands (0 in the shadow pass: there the pole keeps 3 cm)
    float px = IN_SHADOW_PASS ? 0.0 : length(toEngine(CAMERA_POSITION_WORLD) - i0p) * 2.0 * u_camBasis.x * u_res.w;
    float rmin = IN_SHADOW_PASS ? 0.03 : 0.6 * px;
    vec3 p = pos;
    vec3 n = nrm;
    if (uv.z < 0.5)
    {
        float t = u_time.x;
        float ph = i2.x * 41.0;
        float e = 0.03;
        float gn = i2.y * (1.22 - 0.50 * uv.y);
        float w0 = flagWave(uv.x, pos.x, pos.y, t, ph, gn);
        float wa = flagWave(uv.x + e, pos.x + e * tg.x, pos.y + e * tg.y, t, ph, gn);
        float wb = flagWave(uv.x, pos.x + e * tg.z, pos.y + e * tg.w, t, ph, gn);
        p = vec3((pos.x - uv.x * (0.9 * w0 * w0 + 0.025 * i2.y)) * max(1.0, 2.6 * px), pos.y, w0);
        n = normalize(cross(vec3(tg.x, tg.y, (wa - w0) / e), vec3(tg.z, tg.w, (wb - w0) / e)));
    }
    else
    {
        p = pos + nrm * max(uv.w, rmin);
    }
    // the sail swivels on its pole and lies down the wind
    vec3 q = vec3(p.x * i1.x - p.z * i1.y, p.y, p.x * i1.y + p.z * i1.x);
    vec3 m = vec3(n.x * i1.x - n.z * i1.y, n.y, n.x * i1.y + n.z * i1.x);
    // the whippy pole leans with the gusts and goes right over when a shoulder takes it
    float bl = length(i1.zw);
    if (bl > 0.0004)
    {
        float h = sat(q.y / GATE_FH);
        float ang = bl * (1.5 * h - 0.5 * h * h);
        vec3 k = vec3(i1.w, 0.0, -i1.z) / bl;
        q = turnAbout(q, k, ang);
        m = turnAbout(m, k, ang);
    }
    vec3 rel = q * i0.w;
    VERTEX = vec3(rel.x, rel.y, -rel.z);
    NORMAL = vec3(m.x, m.y, -m.z);
    v_mp = vec4(pos, i2.x);
}

void fragment()
{
    vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
    vec3 camO = toEngine(CAMERA_POSITION_WORLD);
    vec3 toC = camO - wp;
    float dist = length(toC);
    vec3 V = toC / dist;
    vec3 L = tSunDir();
    vec3 N = normalize(vec3(NORMAL.x, NORMAL.y, -NORMAL.z));
    vec4 uv = vec4(UV, UV2);
    float px = dist * 2.0 * u_camBasis.x * u_res.w;
    float y = v_mp.y;
    vec4 wv = texture(tDetail, v_mp.xy * 3.3 + v_mp.w);
    vec4 cr = texture(tDetail, v_mp.xy * vec2(0.55, 0.31) + v_mp.w * 3.0);
    float kL = i2.z * flameK(i2.x);
    vec3 lp = i0.xyz + i3.xyz;
    vec3 lv = lp - wp;
    float l2 = dot(lv, lv);
    vec3 Ll = lv * inversesqrt(max(l2, 1e-4));
    vec3 El = lantCol() * (kL * GATE_LI / (l2 + 0.03));
    vec3 Eh = tLampLight(wp);
    vec3 Lh = normalize(tLampPos() - wp);
    vec3 eT = vec3(0.0);
    vec3 a1 = vec3(0.0);
    if (uv.z < 0.5)
    {
        if (dot(N, V) < 0.0) { N = -N; }
        float a = uv.x;
        float b = uv.y;
        float fwv = (a * 1.0 - y * 0.55) * 14.0 + 1.6 * cr.z + u_time.x * 1.7 + v_mp.w * 13.0;
        float fwf = fwidth(fwv);
        float fold = cos(fwv) * (0.30 + 0.70 * a) * (1.0 - a * 0.5) * smoothstep(0.02, 0.15, a);
        N = normalize(N + (vec3(cr.x, cr.y, 0.5) - 0.5) * 0.30 + (vec3(wv.x, wv.y, 0.5) - 0.5) * 0.10 + vec3(0.55, -0.30, 0.0) * (fold * 0.60 * (1.0 - smoothstep(0.8, 2.5, fwf))));
        // the banner: an orange field, a dark sleeve round the pole, white chevrons pointing down, a doubled hem
        float ew = max(0.006, 0.6 * px);
        float sleeve = 1.0 - smoothstep(0.060 - ew * 1.4, 0.060 + ew * 1.4, a);
        float ac = abs(a - 0.54);
        float chev = 0.0;
        float nch = 3.0 - floor(i2.w + 0.5);
        for (int i = 0; i < 3; i++)
        {
            float dq = abs(y - u_ch.x - 0.5 * u_ch.y * (3.0 - nch) - u_ch.y * float(i) - ac * u_ch.w);
            chev = max(chev, (1.0 - smoothstep(u_ch.z - ew, u_ch.z + ew, dq)) * step(float(i) + 0.5, nch));
        }
        chev *= (1.0 - smoothstep(0.40, 0.44, ac)) * (1.0 - sleeve);
        float hw = max(0.035, 1.2 * ew);
        float hem = max(smoothstep(1.0 - hw - 0.012, 1.0 - hw, a), 1.0 - smoothstep(0.010, 0.022, b)) * (1.0 - sleeve);
        float trough = (1.0 - 0.45 * sat(-fold) * (1.0 - smoothstep(0.8, 2.5, fwf))) * (0.80 + 0.20 * smoothstep(0.05, 0.35, a));
        vec3 alb = mix(vec3(0.58, 0.21, 0.09), vec3(0.78, 0.77, 0.73), chev) * (1.0 - 0.22 * hem) * trough;
        vec3 thr = mix(vec3(0.56, 0.18, 0.04), vec3(0.50, 0.47, 0.41), chev) * (1.0 - 0.62 * hem) * (0.86 + 0.28 * wv.w);
        alb = mix(alb, vec3(0.016, 0.018, 0.022), sleeve);
        thr *= 1.0 - sleeve;
        // snow blown onto the foot of the sail
        float dusty = (1.0 - smoothstep(0.52, 1.05, y)) * smoothstep(0.50, 0.68, wv.z * 0.6 + cr.w * 0.4 + 0.22 * (1.0 - smoothstep(0.5, 0.8, y)));
        alb = mix(alb, vec3(0.90, 0.92, 0.95), dusty * 0.85);
        thr = mix(thr, vec3(0.30, 0.31, 0.33), dusty * 0.85);
        float ndl = dot(N, L);
        vec3 amb = u_ambSky.rgb * (0.5 + 0.5 * N.y) + u_ambGnd.rgb * (0.5 - 0.5 * N.y) * 1.25 + tTwiLight(N);
        vec3 ambB = u_ambSky.rgb * (0.5 - 0.5 * N.y) + u_ambGnd.rgb * (0.5 + 0.5 * N.y) * 1.25 + tTwiLight(-N);
        float fwd = pow(sat(dot(-V, L)), 5.0);
        float tk = sat(0.06 - ndl * 1.06);
        float thru = tk * tk * (0.6 + 0.4 * tk) * (0.30 + 2.4 * fwd);
        float sheen = 0.20 * pow(sat(dot(N, normalize(V + L))), 22.0) * sat(ndl * 3.0) * (1.0 - sleeve);
        eT = alb * amb + thr * ambB * 0.9;
        a1 = alb * sat((ndl + 0.12) / 1.12) + thr * thru + vec3(sheen);
        float nl = dot(N, Ll);
        float nh = dot(N, Lh);
        eT += El * (alb * sat((nl + 0.2) / 1.2) + thr * sat((0.2 - nl) / 1.2));
        eT += Eh * (alb * sat((nh + 0.2) / 1.2) + thr * sat((0.2 - nh) / 1.2));
    }
    else
    {
        // the pole: black glass fibre, snow plastered on its foot
        float ndv = sat(dot(N, V));
        float snowy = (1.0 - smoothstep(0.10, 0.55, y)) * smoothstep(0.34, 0.58, wv.z + 0.25 * (1.0 - smoothstep(0.0, 0.2, y)));
        vec3 alb = mix(vec3(0.030, 0.032, 0.038), vec3(0.90, 0.92, 0.95), snowy);
        float ndl = dot(N, L);
        vec3 amb = u_ambSky.rgb * (0.5 + 0.5 * N.y) + u_ambGnd.rgb * (0.5 - 0.5 * N.y) * 1.25 + tTwiLight(N);
        eT = alb * amb + alb * (El * sat(dot(N, Ll) * 0.7 + 0.3) + Eh * sat(dot(N, Lh) * 0.7 + 0.3));
        a1 = alb * sat(ndl) + vec3(0.35 * (1.0 - snowy) * pow(max(dot(N, normalize(V + L)), 0.0), 48.0) * sat(ndl * 4.0))
           + vec3(0.10 * pow(1.0 - ndv, 2.0) * sat(dot(-V, L)));
    }
    EMISSION = eT;
    ALBEDO = a1 * tCloudShade(wp);
    FOG = tFog(wp, camO);
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS)
    {
        DIFFUSE_LIGHT += u_sunCol.rgb * (ALBEDO * ATTENUATION);
    }
}
