// The city's glow: the deck lit from below by the streets and by the towers standing in it, and the lit haze over each
// quarter. Port of Cold Smoke's 16_vista.js cityLightSSL glowVS / glowFS (L996-L1061).
// One quad over the patch of sky round the city (az 0.14 +- 0.60, el -0.20..0.13). c_p = (sun elevation, dk, level,
// time), c_q = (0, glowEnc / 1.2 * deck, dome, 0), c_r = (1 = sea_b holds the cloud sea's key, 0, 0, 0),
// c_d0..c_d4 = each quarter's dome colour.
shader_type spatial;
render_mode shading_model_unlit, blend_add, cull_disabled, depth_draw_never, fog_disabled;

#define REC_W 1024
#include "res://Shaders/lib/CityLights.shaderinc"

uniform sampler2D city_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D glow_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D sea_b : filter_linear;
uniform vec4 c_d0;
uniform vec4 c_d1;
uniform vec4 c_d2;
uniform vec4 c_d3;
uniform vec4 c_d4;

varying vec4 v_ray;   // the view ray * clip w (CityLights.shaderinc)

const float HP = 760.0;        // how far below the eye the billows' tops lie, on the whole (deck - 190)

void vertex()
{
    float az = CITY_AZ + mix(-0.6, 0.6, VERTEX.y);
    float el = mix(-0.2, 0.13, VERTEX.z);
    vec4 cf = farClip(cproj(PROJECTION_MATRIX * VIEW_MATRIX, CAMERA_POSITION_WORLD, vec3(sin(az) * cos(el), sin(el), -cos(az) * cos(el)) * 9000.0), PROJECTION_MATRIX);
    POSITION = cf;
    vec4 rq = INV_PROJECTION_MATRIX * vec4(cf.xy / cf.w, 0.5, 1.0);
    vec3 rw = (INV_VIEW_MATRIX * vec4(rq.xyz / rq.w, 0.0)).xyz;
    v_ray = vec4(vec3(rw.x, rw.y, -rw.z) * cf.w, 0.0);
}

float erfa(float x) { return sign(x) * sqrt(1.0 - exp(-1.2732 * x * x)); }

// the lit haze over one quarter of the city: its glow gathered along the line of sight, as far as the deck or the
// tower that ends it
float domeBlob(vec2 dh, float sl, vec2 c, float sg, float tb, float tw, float a)
{
    float t0 = dot(c, dh);
    float b2 = max(dot(c, c) - t0 * t0, 0.0);
    float h0 = max(t0 * sl + HP, 0.0);
    float k = exp(-b2 / (sg * sg)) * (exp(-h0 / 260.0) + 0.10 * exp(-h0 / 900.0));
    if (k < 0.003 || t0 < 0.0) { return 0.0; }
    return k * 0.5 * (sg / 1000.0) * mix(erfa((tb - t0) / sg) + 1.0, erfa((min(tb, tw) - t0) / sg) + 1.0, a);
}

// how far off (m) the cloud seen along d lies (the cloud sea's panorama of distances, or the stand-in deck)
float seaRangeG(vec3 d)
{
    if (c_r.x > 0.5)
    {
        return textureLod(sea_b, seaUV(d.xz, max(-d.y, 1e-4)), 0.0).a * 1000.0;
    }
    return min(HP / max(-d.y, 1e-4), 120000.0);
}

vec3 glowLight(vec3 d)
{
    float az = atan(d.x, -d.z) - CITY_AZ;
    float el = atan(d.y, length(d.xz));
    float edge = sstep(0.6, 0.54, abs(az)) * sstep(0.13, 0.08, el) * smoothstep(-0.2, -0.18, el);
    if (edge <= 0.0) { return vec3(0.0); }
    float pxa = pixAng();
    // the towers that stand in this direction, and how far off: they hide whatever glows behind them
    vec2 uv = cityUV(d);
    float twA = 0.0;
    float twD = 1e9;
    if (uv.x > 0.0 && uv.x < 1.0 && uv.y > 0.0 && uv.y < 1.0)
    {
        float lod = clamp(log2(pxa / CITY_TEXEL), 0.0, 3.0);
        vec4 A = textureLod(city_tex, cityUvA(uv), lod);
        if (A.a > 0.004)
        {
            vec4 B = textureLod(city_tex, cityUvB(uv), lod);
            twD = CITY_NEAR + B.z * CITY_SPAN;
            twA = A.a * smoothstep(0.0, 0.02, uv.x) * sstep(1.0, 0.98, uv.x) * cityFeet(d, twD, B.w * (CITY_TOP + 300.0) - 300.0).x;
        }
    }
    float hl = max(length(d.xz), 1e-4);
    vec2 dh = d.xz / hl;
    float sl = d.y / hl;
    // tb: how far off the line of sight ends in the deck (roughly, to begin with)
    vec3 col = vec3(0.0);
    float tb = 1e9;
    if (sl < -0.003) { tb = HP / -sl; }
    if (d.y < -0.034 && d.y > -0.185)
    {
        // the deck, lit from below and by the walls standing in it: the light lies where the line of sight meets the
        // cloud drawn there
        float dy = -d.y;
        float tt = seaRangeG(d);
        tb = tt * hl;
        float fh = 1.0 - sat((C_DECK - dy * tt) / SEA_TOP);
        vec2 rel = d.xz * tt - CITY_C;
        vec2 guv = vec2((dot(rel, CITY_U) + 6000.0) / 12000.0, (dot(rel, CITY_W2) + 6000.0) / 12000.0);
        if (guv.x > 0.0 && guv.x < 1.0 && guv.y > 0.0 && guv.y < 1.0)
        {
            // (the line of sight lies nearly flat along the deck: one pixel spans hundreds of metres; three samples)
            float fw = tb * pxa / max(dy, 0.01) * 0.33;
            vec2 gs = vec2(dot(dh, CITY_U) / 12000.0, dot(dh, CITY_W2) / 12000.0) * fw;
            float lg = log2(max(fw / 46.875, 1.0));
            vec3 g3 = (textureLod(glow_tex, guv - gs, lg).rgb + textureLod(glow_tex, guv, lg).rgb + textureLod(glow_tex, guv + gs, lg).rgb) * (1.0 / 3.0);
            g3 *= smoothstep(0.0, 0.06, guv.x) * sstep(1.0, 0.94, guv.x) * smoothstep(0.0, 0.06, guv.y) * sstep(1.0, 0.94, guv.y);
            // the light under the cloud is never quite still: it swells and sinks a little from place to place
            float br = 1.0 + 0.12 * sin(c_p.w * 0.23 + dot(rel, vec2(0.0011, 0.0007))) * sin(c_p.w * 0.11 + dot(rel, vec2(-0.0006, 0.0013)));
            // (what comes on first, while it is still day, is the street lamps: sodium)
            g3 = mix(g3, vec3(1.0, 0.52, 0.17) * (1.3 * max(g3.r, max(g3.g, g3.b))), 0.8 * c_p.y);
            // the billows' tops catch the most of it
            col = g3 * br * ((0.50 + 0.50 * (1.0 - fh)) * exp(-tt / 26000.0) * (1.0 - twA * sstep(tb + 250.0, tb - 150.0, twD)) * c_q.y);
        }
    }
    // the air over each quarter, lit by it
    vec3 dm = c_d0.rgb * domeBlob(dh, sl, vec2(1873.2312847, -11501.1305772), 902.5, tb, twD, twA)
            + c_d1.rgb * domeBlob(dh, sl, vec2(61.5924492, -12261.3704931), 722.0, tb, twD, twA)
            + c_d2.rgb * domeBlob(dh, sl, vec2(3288.7837217, -10796.7079071), 646.0, tb, twD, twA)
            + c_d3.rgb * domeBlob(dh, sl, vec2(1502.3706704, -13169.2020399), 779.0, tb, twD, twA)
            + c_d4.rgb * domeBlob(dh, sl, vec2(2314.534166, -9974.6143582), 494.0, tb, twD, twA);
    return (col + dm * c_q.z) * (edge * c_p.z);
}

void fragment()
{
    ALBEDO = glowLight(normalize(v_ray.xyz));
}
