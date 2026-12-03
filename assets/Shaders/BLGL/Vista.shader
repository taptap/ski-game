// What lies beyond the mountain, drawn over the sky at the far plane: the far ranges, the cloud deck below the horizon,
// the city standing in it, and a bolt of lightning far off. Port of Cold Smoke's sky-pass tail (05_sky.js pipeSky
// L103-L108) with farRanges / cityGlow3 / cityLayer / cityGlow / cityShadow (16_vista.js vistaSSL L678-L767),
// cloudSea (05_sky.js CLOUDSEA_SSL L480-L497) and bolt (05b_weather.js L384-L403).
//
// Drawn by scripts/sky/Vista.lua: a band mesh round the camera (its vertices are directions), every vertex pushed to the
// far plane, alpha pass right after the Skybox, depth-tested so the mountain hides it. The original composited these
// layers inside the sky shader over the sky colour `col`; here the sky colour is the destination, so the chain is
// carried as (C, T): what the layers add, and how much of the sky behind still shows. Each of the original's
// col = mix(col, c, a) becomes C = mix(C, c, a), T *= 1 - a, and the result is blended premultiplied
// (dst * T + C). This is exact, including the cloud sea's haze and the wisps round the towers' feet, which reuse the
// colour behind them.
shader_type spatial;
render_mode shading_model_unlit, blend_premul_alpha, cull_disabled, depth_draw_never, fog_disabled;

#include "res://Shaders/lib/SkyUniforms.shaderinc"
#include "res://Shaders/lib/CityAir.shaderinc"

// far ranges: A (normal xyz, coverage) over B (log10(dist / 20 km), sun horizon, rock, 1), stacked (CityAir layout)
uniform sampler2D far_tex : filter_linear_mipmap, repeat_disable;
// city: A (normal x, normal z, tone, coverage) over B (light, glass, distance, height), stacked
uniform sampler2D city_tex : filter_linear_mipmap, repeat_disable;
// the towers' shadows on the deck: 5 x 2 tiles of 512^2, four elevation slices a tile (one per channel)
uniform sampler2D city_sh : filter_linear, repeat_disable;
// the cloud sea's last and next key (Clouds.lua): R sun, G sky, B bounce, A distance (km)
uniform sampler2D sea_a : filter_linear;
uniform sampler2D sea_b : filter_linear;

uniform vec4 v_sea;    // x = 1: sea_a / sea_b hold the cloud sea's keys (else a static stand-in deck), yzw unused
uniform vec4 v_shT;    // tower shadow slices: atlas uv offset of the lower slice's tile (xy) and the upper one's (zw)
uniform vec4 v_shM0;   // channel weights of the lower slice (one-hot * (1 - f))
uniform vec4 v_shM1;   // channel weights of the upper slice (one-hot * f)

varying vec3 v_dir;

void vertex()
{
    // the mesh is a set of directions round the eye; it goes wherever the camera is and lies on the far plane
    vec3 wp = CAMERA_POSITION_WORLD + VERTEX;
    v_dir = VERTEX;
    vec4 c = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
    POSITION = vec4(c.xy, c.w * farZ(PROJECTION_MATRIX), c.w);
}

// ---------------------------------------------------------------- shared

// the clear sky toward d (original frame), greyed under heavy snow's overcast (SceneAtmo skyLut)
vec3 skyLutV(vec3 d) { return mix(skyLutO(d), u_ambSky.rgb * 2.4, u_twi.w * 0.85); }

// the air between: the horizon's light, milky by day; under heavy snow's overcast its grey (05b_weather.js)
vec3 vistaHaze(vec3 d)
{
    vec3 h = skyLutV(normalize(vec3(d.x, 0.022, d.z)));
    return mix(mix(h, vec3(luma(h)) * vec3(1.03, 1.0, 1.0), 0.55 * u_sunDir.w), m_wa.rgb * 1.3, m_wa.w);
}

// mip level for a panorama whose texels subtend `texel` radians
float vistaLod(float texel) { return clamp(log2(pixAng() / texel), 0.0, 3.0); }

// ---------------------------------------------------------------- far ranges

void farRanges(vec3 d, inout vec3 C, inout float T)
{
    float az = atan(d.x, -d.z);
    float el = atan(d.y, length(d.xz));
    vec2 uv = vec2(az / (2.0 * FAR_AZ) + 0.5, (FAR_EL1 - el) / (FAR_EL1 - FAR_EL0));
    if (uv.x <= 0.0 || uv.x >= 1.0 || uv.y <= 0.0 || uv.y >= 1.0) { return; }
    float lod = vistaLod(FAR_TEXEL);
    vec4 A = textureLod(far_tex, farUvA(uv), lod);
    if (A.a < 0.004) { return; }
    vec4 B = textureLod(far_tex, farUvB(uv), lod);
    vec3 N = normalize(A.xyz * 2.0 - 1.0);
    float dist = 20000.0 * exp(B.x * 2.302585);
    vec3 L = sunO();
    float tanE = L.y / max(length(L.xz), 1e-3);
    float sh = smoothstep(-0.03, 0.05, tanE - (B.y * 1.1 - 0.1));
    float ndl = dot(N, L);
    vec3 amb = u_ambSky.rgb * (1.2 + 0.8 * N.y) + u_ambGnd.rgb * (0.45 - 0.35 * N.y);
    // (the summits stand higher than the eye, and keep the sun after it has left the mountain: m_fr)
    vec3 snow = vec3(0.92, 0.95, 0.98) * (m_fr.rgb * sat((ndl + 0.18) / 1.18) * sh + amb);
    vec3 rock = vec3(0.17, 0.155, 0.15) * (m_fr.rgb * sat(ndl) * sh + amb);
    vec3 c = mix(snow, rock, B.z);
    // air: the further range is the paler one
    c = mix(vistaHaze(d), c, exp(-dist / 65000.0));
    // feet in the cloud deck
    float hc = dist * tan(el) + C_DECK;
    float a = A.a * smoothstep(-120.0, 260.0, hc) * smoothstep(0.0, 0.03, uv.x) * sstep(1.0, 0.97, uv.x);
    C = mix(C, c, a);
    T *= 1.0 - a;
}

// ---------------------------------------------------------------- the city's light on the deck and its shadows

// the light the town throws up at a point pp of the deck (m from the eye, horizontal), in its quarters' colours
vec3 cityGlow3(vec2 pp)
{
    vec2 rel = pp - CITY_C;
    float u = dot(rel, CITY_U);
    float w = dot(rel, CITY_W2);
    vec3 c = vec3(1.0, 0.54, 0.19) * (0.2166667 * exp(-sq((u + 200.0) / 3600.0) - sq(w / 3000.0)));
    c += vec3(1.0, 0.6, 0.26) * (0.2266667 * exp(-(sq(u - 250.0) + sq(w - 150.0)) / 1353750.0));
    c += vec3(1.0, 0.5, 0.16) * (0.1783333 * exp(-(sq(u + 1650.0) + sq(w - 650.0)) / 866400.0));
    c += vec3(1.0, 0.64, 0.32) * (0.16 * exp(-(sq(u - 1750.0) + sq(w + 350.0)) / 693600.0));
    c += vec3(1.0, 0.54, 0.2) * (0.14 * exp(-(sq(u + 350.0) + sq(w - 1750.0)) / 1008600.0));
    c += vec3(1.0, 0.47, 0.14) * (0.1216667 * exp(-(sq(u - 900.0) + sq(w + 1300.0)) / 405600.0));
    return c;
}

// the sodium light of the streets coming up through the deck at pp
float cityGlow(vec2 pp)
{
    float r = length(pp - CITY_C);
    return 0.26 * exp(-r / 1300.0) + 0.07 * exp(-r / 4200.0);
}

// shade of the towers on the deck at a point pp (m from the eye, horizontal): the two slices either side of the key
// light's elevation, blended (the original redrew one map whenever the light had moved 0.006 rad)
float cityShadow(vec2 pp)
{
    vec2 rel = pp - CITY_C;
    vec2 uv = vec2((dot(rel, CITY_U) + 3000.0) / 7600.0, (dot(rel, CITY_W2) + 7200.0) / 9800.0);
    // (outside the map the original's clamped edge texel is empty)
    uv = clamp(uv, vec2(0.5 / 512.0), vec2(1.0 - 0.5 / 512.0)) * vec2(0.2, 0.5);
    return dot(textureLod(city_sh, v_shT.xy + uv, 0.0), v_shM0) + dot(textureLod(city_sh, v_shT.zw + uv, 0.0), v_shM1);
}

// ---------------------------------------------------------------- the cloud sea

// the key's texel along d at map position (p, drop): the cloud sea's keys (Clouds.seaKeys), or a still stand-in deck
// while it has none
vec4 seaKeyA(vec2 p, float drop) { return textureLod(sea_a, seaUV(p, drop), 0.0); }
vec4 seaKeyB(vec2 p, float drop) { return textureLod(sea_b, seaUV(p, drop), 0.0); }
float seaRange(vec3 d)
{
    if (v_sea.x > 0.5)
    {
        return seaKeyB(d.xz, max(-d.y, 1e-4)).a * 1000.0;
    }
    // (fallback while Clouds has no keys - before its first bake, or no compute: the billows' tops ~760 m below)
    return min((C_DECK - 190.0) / max(-d.y, 1e-4), 120000.0);
}

void cloudSea(vec3 d, float s, inout vec3 C, inout float T)
{
    float dy = max(-d.y, 1e-4);
    float r0 = seaRange(d);
    vec4 k;
    if (v_sea.x > 0.5)
    {
        vec2 w = vec2(42.0, 13.5);          // SEA.wind * SEA.K
        vec2 p0 = d.xz * r0;
        float dr = dy * r0;
        // the last key and the next one, each moved to where the wind has carried it by now
        vec4 a = seaKeyA(p0 - w * m_cs.y, dr);
        vec4 b = seaKeyB(p0 - w * m_cs.z, dr);
        k = mix(a, b, m_cs.x);
    }
    else
    {
        // (fallback key while Clouds has none: sun, sky, bounce, km from the deck's billows)
        vec2 pp = d.xz * r0 + vec2(u_skyP.y * 9000.0, u_skyP.y * 2500.0);
        float bl = textureLod(detail, pp / 17000.0, 0.0).z;
        k = vec4(0.16 + 0.16 * bl, 0.85 + 0.2 * bl, 0.30, r0 / 1000.0);
    }
    float t = k.a * 1000.0;
    vec2 pg = d.xz * t;
    // the frame's own light on it; the city's towers lay their shadows across it
    vec3 c = (u_sunCol.rgb + u_twi.rgb * 0.8) * (k.r * (1.0 - 0.6 * cityShadow(pg))) + u_ambSky.rgb * k.g + u_ambGnd.rgb * k.b;
    // after dark the city lights the cloud it stands in
    c += vec3(1.0, 0.60, 0.28) * (cityGlow(pg) * u_skyP.z * (0.30 + 0.70 * sat(k.g * 0.45)));
    // cloudSea() = mix(haze = colour behind, c, e), then mixed in by s: one layer of opacity s * e
    float a = s * exp(-t / SEA_AIR);
    C = mix(C, c, a);
    T *= 1.0 - a;
}

// ---------------------------------------------------------------- the city

void cityLayer(vec3 d, inout vec3 C, inout float T)
{
    float az = atan(d.x, -d.z) - CITY_AZ;
    float el = atan(d.y, length(d.xz));
    vec2 uv = vec2(az / (2.0 * CITY_HALF) + 0.5, (CITY_EL1 - el) / (CITY_EL1 - CITY_EL0));
    if (uv.x <= 0.0 || uv.x >= 1.0 || uv.y <= 0.0 || uv.y >= 1.0) { return; }
    float lod = vistaLod(CITY_TEXEL);
    vec4 A = textureLod(city_tex, cityUvA(uv), lod);
    if (A.a < 0.004) { return; }
    vec4 B = textureLod(city_tex, cityUvB(uv), lod);
    vec2 n2 = A.xy * 2.0 - 1.0;
    vec3 N = normalize(vec3(n2.x, 1e-3, n2.y));
    float tone = A.z;
    float glass = B.y;
    float dist = CITY_NEAR + B.z * CITY_SPAN;
    float h = B.w * (CITY_TOP + 300.0) - 300.0;
    vec3 L = sunO();
    float ndl = sat(dot(N, L));
    // the bright deck below throws a great deal of light back up the walls
    vec3 amb = u_ambSky.rgb * 0.85 + u_ambGnd.rgb * 0.5;
    vec3 alb = mix(vec3(0.030, 0.040, 0.055), vec3(0.60, 0.57, 0.52), tone);
    vec3 c = alb * (u_sunCol.rgb * ndl + amb);
    // glass: a mirror for the sky; where a wall lines up between the sun and the eye its panes flash
    vec3 R = reflect(d, N);
    float F = (0.045 + 0.955 * pow(1.0 - sat(dot(-d, N)), 5.0)) * glass;
    vec3 env = skyLutV(vec3(R.x, abs(R.y) + 0.04, R.z));
    float rsh = sat(dot(normalize(R.xz), normalize(L.xz)));
    // (no two panes of a curtain wall lie quite in one plane: the flash is a scatter of them, climbing as the light shifts)
    float pane = smoothstep(0.50, 0.82, textureLod(detail, uv * vec2(0.5714286, 0.2767857)
                 + vec2(0.37, -skyTime() * 0.0011), max(lod - 1.8, 0.0)).a);
    env += u_sunCol.rgb * (pow(rsh, 160.0) * 9.0 * exp(-sq((L.y - R.y) / 0.36)) * mix(1.0, 0.25 + 2.3 * pane, sat(2.8 - lod)));
    c = c * (1.0 - F) + env * F;
    // after dark: the light of the streets and of the lit cloud coming up the walls, in the colour of the quarter
    c += alb * (vec3(0.30, 0.17, 0.12) + cityGlow3(normalize(d.xz) * dist) * 2.0) * (u_skyP.z * exp(-max(h, 0.0) / 300.0));
    // a great deal of air lies between here and there: the towers stand in it as blue shapes, the farther ones paler
    c = mix(vistaHaze(d) * vec3(0.80, 0.93, 1.10), c, exp(-dist / 15000.0));
    // the deck swallows the lower floors; wisps veil the floors just above it (mix(c, colIn * 1.04, feet.y): the
    // colour behind is (C, T), so the wall's own colour becomes (cC, cT))
    vec2 feet = cityFeet(d, dist, h);
    vec3 cC = c * (1.0 - feet.y) + C * (1.04 * feet.y);
    float cT = T * (1.04 * feet.y);
    float a = A.a * feet.x * smoothstep(0.0, 0.02, uv.x) * sstep(1.0, 0.98, uv.x);
    C = mix(C, cC, a);
    T = mix(T, cT, a);
}

// ---------------------------------------------------------------- the bolt

float boltWalk(float x, float s)
{
    float i = floor(x);
    float fr = x - i;
    return mix(hash21(vec2(i, s)), hash21(vec2(i + 1.0, s)), fr) * 2.0 - 1.0;
}
float boltLine(float w, float px) { return exp(-sq(w / (0.75 * px))) + 0.07 * exp(-abs(w) / (5.0 * px)); }
vec3 bolt(vec3 d)
{
    if (m_we.w <= 0.0) { return vec3(0.0); }
    float el = asin(clamp(d.y, -1.0, 1.0));
    float top = m_we.y;
    float bot = -0.035;
    if (el > top + 0.01 || el < bot) { return vec3(0.0); }
    // the channel, down from the cloud base: kinked every half degree or so, and again on a finer scale, with a branch
    float s = m_we.z;
    float u = (top - el) / (top - bot);
    float x = boltWalk(u * 13.0, s) * 0.026 + boltWalk(u * 41.0, s + 7.0) * 0.009 + boltWalk(u * 130.0, s + 3.0) * 0.0028;
    float da = atan(d.x, -d.z) - m_we.x - x;
    da = atan(sin(da), cos(da));
    float px = pixAng();
    float b = boltLine(da * cos(el), px);
    float u0 = 0.22 + 0.25 * hash21(vec2(s, 5.0));
    if (u > u0 && u < u0 + 0.35)
    {
        float bx = (u - u0) * (0.10 * sign(hash21(vec2(s, 9.0)) - 0.5)) + boltWalk(u * 47.0, s + 11.0) * 0.008 * (u - u0) * 4.0;
        b += 0.45 * boltLine((da - bx) * cos(el), px) * sstep(u0 + 0.35, u0 + 0.1, u);
    }
    return vec3(0.80, 0.88, 1.0) * (b * m_we.w * sstep(top + 0.01, top - 0.01, el));
}

void fragment()
{
    vec3 d = normalize(oDir(v_dir));
    vec3 C = vec3(0.0);
    float T = 1.0;
    // beyond the mountain, nearest last: ranges on the horizon, the cloud deck, the city standing in it
    farRanges(d, C, T);
    if (d.y < 0.0)
    {
        cloudSea(d, sstep(0.0, -0.006, d.y), C, T);
    }
    // (behind heavy snow only a shape of the city: m_wf.w = cityOut)
    vec3 Cb = C;
    float Tb = T;
    cityLayer(d, C, T);
    C = mix(C, Cb, m_wf.w);
    T = mix(T, Tb, m_wf.w);
    // ...and nearer than all of it, a bolt of lightning
    C += bolt(d);
    ALBEDO = C;
    ALPHA = 1.0 - T;
}
