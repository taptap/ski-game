// The 128 x 64 sky-view LUT: clear-sky single scattering plus a cheap multiple-scattering term, for the sun placed in
// the xy plane (only its elevation matters: everything is built round the sun's bearing), plus the same air lit by the
// moon when it adds to the sky's light. Port of Cold Smoke's src/05_sky.js pipeLut L34-L48 and SL.atmo
// (02_shaderlib.js L229-L258), 24 x 6 steps as the original GPU version.
// Dispatched by scripts/sky/SkyRenderer.lua when SkyLight.lutBake() says the sun or moon has moved enough.
// Layout (sampled through skyUV() in lib/SceneAtmo.shaderinc): u = azimuth from the sun 0..PI, v = 1 - packed elevation.
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/Common.shaderinc"

uniform vec4 p;   // x sun elevation, y observer altitude (m), z moon elevation, w unused
uniform vec4 q;   // rgb the moonlit air's colour (MT * moonSky), w 1 when the moon adds to the table
uniform writeonly image2D lut : format_rgba16f;

const float ATM_RE = 6360e3;
const float ATM_RA = 6460e3;

vec2 raySphere(vec3 o, vec3 d, float r)
{
    float b = dot(o, d);
    float c = dot(o, o) - r * r;
    float h = b * b - c;
    vec2 res = vec2(-1.0, -1.0);
    if (h >= 0.0)
    {
        float s = sqrt(h);
        res = vec2(-b - s, -b + s);
    }
    return res;
}

vec3 atmoDensity(float h)
{
    return vec3(exp(-h / 8000.0), exp(-h / 1200.0), max(0.0, 1.0 - abs(h - 25000.0) / 15000.0));
}

vec3 atmoScatter(vec3 o, vec3 d, vec3 sun, float alt)
{
    vec3 bR = vec3(5.802e-6, 13.558e-6, 33.1e-6);
    float bM = 3.996e-6 * 1.6;
    float bMe = 4.44e-6 * 1.6;
    vec3 bO = vec3(0.650e-6, 1.881e-6, 0.085e-6);
    vec3 ro = vec3(0.0, ATM_RE + alt, 0.0);
    vec2 ta = raySphere(ro, d, ATM_RA);
    vec2 tg = raySphere(ro, d, ATM_RE - 2500.0);
    float tmax = ta.y;
    if (tg.x > 0.0)
    {
        tmax = min(tmax, tg.x);
    }
    vec3 res = vec3(0.0);
    if (tmax > 0.0)
    {
        float mu = dot(d, sun);
        float pR = 3.0 / (16.0 * SKI_PI) * (1.0 + mu * mu);
        float pM = hg(mu, 0.78) * 0.85 + hg(mu, 0.35) * 0.15;
        vec3 od = vec3(0.0);
        vec3 sumR = vec3(0.0);
        vec3 sumM = vec3(0.0);
        vec3 sumMS = vec3(0.0);
        const int N = 24;
        float tPrev = 0.0;
        for (int i = 0; i < N; i++)
        {
            float fr = (float(i) + 0.5) / float(N);
            float t = tmax * fr * fr;
            float tn = tmax * sq((float(i) + 1.0) / float(N));
            float dt = tn - tPrev;
            tPrev = tn;
            vec3 pp = ro + d * t;
            float h = length(pp) - ATM_RE;
            vec3 dn = atmoDensity(h) * dt;
            od += dn;
            vec2 tl = raySphere(pp, sun, ATM_RA);
            vec2 tgl = raySphere(pp, sun, ATM_RE - 2500.0);
            vec3 odl = vec3(0.0);
            const int M = 6;
            float dl = tl.y / float(M);
            for (int j = 0; j < M; j++)
            {
                vec3 pl = pp + sun * (float(j) + 0.5) * dl;
                odl += atmoDensity(length(pl) - ATM_RE) * dl;
            }
            vec3 tau = bR * (od.x + odl.x) + vec3(bMe) * (od.y + odl.y) + bO * (od.z + odl.z);
            vec3 att = exp(-tau);
            if (tgl.x > 0.0)
            {
                att *= smoothstep(-0.02, 0.0, -tgl.x / ATM_RE - 0.01);   // planet shadow
            }
            sumR += att * dn.x;
            sumM += att * dn.y;
            // cheap multiple scattering: isotropic second bounce lit by an already-attenuated sun
            vec3 tau2 = bR * (od.x + odl.x * 0.35) + vec3(bMe) * (od.y + odl.y * 0.35) + bO * (od.z + odl.z);
            sumMS += exp(-tau2) * (dn.x * bR + dn.y * vec3(bM));
        }
        float sunUp = smoothstep(-0.12, 0.05, sun.y);
        res = sumR * bR * pR + sumM * bM * pM + sumMS * 0.045 * (0.5 + 0.5 * sunUp);
    }
    return res;
}

void compute()
{
    ivec2 px = ivec2(GLOBAL_INVOCATION_ID.xy);
    vec2 uv = (vec2(px) + vec2(0.5)) / vec2(128.0, 64.0);
    float az = sat((uv.x - 0.5 / 128.0) * (128.0 / 127.0)) * SKI_PI;
    float vv = sat(((1.0 - uv.y) - 0.5 / 64.0) * (64.0 / 63.0)) * 2.0 - 1.0;
    float el = sign(vv) * vv * vv * SKI_PI * 0.5;
    float se = p.x;
    vec3 sun = vec3(cos(se), sin(se), 0.0);
    vec3 d = vec3(cos(el) * cos(az), sin(el), cos(el) * sin(az));
    vec3 c = atmoScatter(vec3(0.0), d, sun, p.y);
    // the same air lit by the moon, which hangs on the sun's bearing
    if (q.w > 0.0)
    {
        c += atmoScatter(vec3(0.0), d, vec3(cos(p.z), sin(p.z), 0.0), p.y) * q.rgb;
    }
    imageStore(lut, px, vec4(c, 1.0));
}
