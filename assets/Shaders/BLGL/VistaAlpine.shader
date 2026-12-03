// The alpine mountains' far vista (天脊峰 Grand Crest, 丹崖谷 Red Rock Crest): a painted panorama lit by the frame's sun
// and sky, with a slow parallax as the rider descends and thin cloud wisps drifting over the slopes; on Grand Crest the
// panorama's depth map drives a 2.5D parallax and depth-occluded wisps. No cloud sea, no city.
// Port of Cold Smoke's 05_sky.js alpinePhoto (L550-L619, mode 2) and 16c_tianji_depth.js tianjiDepthPhoto (mode 3,
// Variants alpbg b). Drawn by scripts/sky/Vista.lua on the same band mesh as Vista.shader (far plane, premultiplied).
shader_type spatial;
render_mode shading_model_unlit, blend_premul_alpha, cull_disabled, depth_draw_never, fog_disabled;

#include "res://Shaders/lib/SkyUniforms.shaderinc"
#include "res://Shaders/lib/CityAir.shaderinc"

// the painting (sRGB bytes read raw: the shader decodes them itself, as the original), and Grand Crest's depth map
// (sky = 1, far 0.72..0.92, mid 0.41..0.68, near 0.12..0.37)
uniform sampler2D photo : filter_linear, repeat_disable;
uniform sampler2D depth : filter_linear, repeat_disable;
uniform vec4 v_photo;   // x mode (2 Red Rock, 3 Grand Crest + depth), y unused, zw 1 / painting size

varying vec3 v_dir;

void vertex()
{
    vec3 wp = CAMERA_POSITION_WORLD + VERTEX;
    v_dir = VERTEX;
    vec4 c = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
    POSITION = vec4(c.xy, c.w * farZ(PROJECTION_MATRIX), c.w);
}

vec3 skyLutV(vec3 d) { return mix(skyLutO(d), u_ambSky.rgb * 2.4, u_twi.w * 0.85); }
vec3 vistaHaze(vec3 d)
{
    vec3 h = skyLutV(normalize(vec3(d.x, 0.022, d.z)));
    return mix(mix(h, vec3(luma(h)) * vec3(1.03, 1.0, 1.0), 0.55 * u_sunDir.w), m_wa.rgb * 1.3, m_wa.w);
}

// the painting at uv, sharpened a little (unsharp mask), decoded, and lit with the frame's sun, sky and twilight
vec3 litPhoto(vec2 uv, out vec3 raw)
{
    vec3 rawC = textureLod(photo, uv, 0.0).rgb;
    vec2 ts = v_photo.zw;
    vec3 blur4 = 0.25 * (textureLod(photo, uv + vec2(ts.x, 0.0), 0.0).rgb + textureLod(photo, uv - vec2(ts.x, 0.0), 0.0).rgb
                       + textureLod(photo, uv + vec2(0.0, ts.y), 0.0).rgb + textureLod(photo, uv - vec2(0.0, ts.y), 0.0).rgb);
    raw = clamp(rawC + (rawC - blur4) * 0.25, vec3(0.0), vec3(1.0));
    vec3 c = pow(max(raw, vec3(0.0)), vec3(2.05));
    float dayK = u_sunDir.w;
    vec3 sunNorm = u_sunCol.rgb / max(luma(u_sunCol.rgb), 0.05);
    float dayExp = 0.62 + 0.56 * sat(luma(m_fr.rgb) * 0.28 + 0.44);
    vec3 litTint = mix(u_ambSky.rgb * 0.52 + vec3(0.012, 0.018, 0.036), mix(vec3(1.0), sunNorm, 0.28) * dayExp, dayK);
    vec3 twiTint = vec3(1.0) + u_twi.rgb * 0.35;
    return c * litTint * twiTint * 1.38;
}

vec3 airColor(vec3 d, float mu)
{
    vec3 hd = normalize(vec3(d.x, max(d.y, -0.02) * 0.4 + 0.03, d.z));
    return skyLutV(hd) + u_sunCol.rgb * (hg(mu, 0.72) * 0.55 + hg(mu, 0.2) * 0.15) * 0.25;
}

// ---------------------------------------------------------------- Red Rock Crest (alpinePhoto)

vec4 alpinePhoto(vec3 d, float mu, vec3 cam)
{
    float az = atan(d.x, -d.z);
    float el = atan(d.y, max(length(d.xz), 1e-4));
    // smooth parallax as the rider descends (s = -camPos.z, render space as the original): a gentle zoom and glide
    float s = max(-cam.z, 0.0);
    float zBreath = 0.5 - 0.5 * cos(s * 0.00042);
    float zoom = 1.0 + 0.14 * zBreath;
    float azDrift = 0.055 * sin(s * 0.00024);
    float elDrift = -0.024 * zBreath;
    float u = ((az - azDrift) / (1.88 / zoom)) + 0.5;
    float v = ((0.30 - (el - elDrift)) / (0.78 / zoom));
    float mask = smoothstep(-0.02, 0.10, u) * sstep(1.02, 0.90, u) * smoothstep(-0.04, 0.16, v);
    if (mask <= 0.001) { return vec4(0.0); }
    vec2 uv = clamp(vec2(u, v), vec2(0.002), vec2(0.998));
    vec3 raw;
    vec3 c = litPhoto(uv, raw);
    float dayK = u_sunDir.w;
    c = mix(c, airColor(d, mu), 0.03 * dayK);
    // small thin wisps on the mid slopes and peaks, passing behind the nearer spires
    float tm = skyTime();
    vec3 cloudSun = vec3(1.0, 0.99, 0.98) * (m_fr.rgb * (0.65 + 0.55 * hg(mu, 0.6)) + u_ambSky.rgb * 1.35);
    vec3 cloudBase = u_ambSky.rgb * vec3(0.82, 0.90, 1.08) * 1.05 + m_fr.rgb * 0.22;
    float skyBlue = smoothstep(0.08, 0.24, raw.b - raw.r) * sstep(0.55, 0.24, uv.y);
    float nearRock = sstep(0.52, 0.22, luma(raw)) * smoothstep(0.16, 0.36, uv.y) * sstep(0.86, 0.52, uv.y);
    float pFarA = fbm2(vec2(az * 3.8 - tm * 0.006, el * 22.0 + 1.3));
    float pFarB = vnoise2(vec2(az * 7.5 - tm * 0.009 + 4.1, el * 38.0 - 2.2));
    float farMask = smoothstep(0.58, 0.84, pFarA * 0.68 + pFarB * 0.32) * smoothstep(0.01, 0.08, el) * sstep(0.27, 0.12, el);
    float farCloud = farMask * (0.25 + 0.75 * skyBlue) * (1.0 - nearRock * 0.92) * 0.62;
    c = mix(c, mix(cloudBase, cloudSun, smoothstep(0.58, 0.82, pFarA)), farCloud);
    float pMidA = fbm2(vec2(az * 4.4 - tm * 0.012 + 9.2, el * 28.0 + 3.7));
    float pMidB = fbm2(vec2(az * 9.2 - tm * 0.017 + 1.8, el * 46.0 - 1.5));
    float pMidPatch = smoothstep(0.56, 0.82, pMidA * 0.65 + pMidB * 0.35);
    float midSlopeBand = smoothstep(-0.10, -0.02, el) * sstep(0.11, 0.02, el);
    float midCloud = pMidPatch * midSlopeBand * 0.58;
    vec3 midLit = mix(cloudBase, cloudSun, smoothstep(0.54, 0.80, pMidA + (el + 0.04) * 1.6));
    c = mix(c, midLit, midCloud);
    float pLowA = fbm2(vec2(az * 5.2 - tm * 0.018 + 5.4, el * 32.0 + 7.1));
    float pLowB = vnoise2(vec2(az * 11.0 - tm * 0.024, el * 52.0 + 2.3));
    float lowBand = smoothstep(-0.19, -0.10, el) * sstep(-0.02, -0.09, el);
    float lowCloud = smoothstep(0.62, 0.86, pLowA * 0.65 + pLowB * 0.35) * lowBand * 0.45;
    c = mix(c, mix(cloudBase, cloudSun, 0.72), lowCloud);
    // into the overcast only under heavy snow
    c = mix(c, vistaHaze(d), m_wa.w * 0.82);
    return vec4(c, mask);
}

// ---------------------------------------------------------------- Grand Crest (tianjiDepthPhoto, 16c)

float tjDepthNearness(float dp)
{
    float notSky = 1.0 - smoothstep(0.93, 0.985, dp);
    float n = sat((0.92 - dp) / 0.80);
    return n * n * notSky;
}

vec4 tjCloudLayer(vec2 uvBase, vec2 pVec, float dC, float panoDepth, float tm, float drift, vec2 scale, vec2 seed,
                  float vLo, float vHi, float peakV, float opacity, float mu, vec3 cloudSun, vec3 cloudBase)
{
    // soft depth test against the panorama: wisps pass behind nearer ridges and in front of distant peaks and sky
    float depthVis = smoothstep(dC - 0.06, dC + 0.08, panoDepth);
    if (depthVis <= 0.002) { return vec4(0.0); }
    float nC = tjDepthNearness(dC);
    vec2 cuv = uvBase + pVec * nC;
    float vBand = smoothstep(vLo, peakV, cuv.y) * (1.0 - smoothstep(peakV, vHi, cuv.y));
    if (vBand <= 0.002) { return vec4(0.0); }
    vec2 q = vec2(cuv.x * scale.x - tm * drift, cuv.y * scale.y) + seed;
    float w = vnoise2(q * 0.55 + vec2(tm * drift * 0.25, 1.7));
    float n1 = fbm2(q + vec2(w * 0.45, -w * 0.22));
    float n2 = vnoise2(q * 2.15 + vec2(-tm * drift * 0.40, 3.9));
    float rawD = n1 * 0.68 + n2 * 0.32;
    float dens = smoothstep(0.56, 0.84, rawD) * vBand;
    if (dens <= 0.002) { return vec4(0.0); }
    float rim = smoothstep(0.04, 0.40, dens) * (1.0 - smoothstep(0.40, 0.88, dens));
    float silver = rim * (0.35 + 1.45 * hg(mu, 0.72)) * u_sunDir.w;
    float litF = sat(smoothstep(0.52, 0.82, n1) + (peakV - cuv.y) * 2.2);
    vec3 col = mix(cloudBase, cloudSun, litF) + m_fr.rgb * (silver * 0.85);
    return vec4(col, sat(dens * depthVis * opacity));
}

vec4 tianjiDepthPhoto(vec3 d, float mu, vec3 cam, float lean)
{
    float az = atan(d.x, -d.z);
    float el = atan(d.y, max(length(d.xz), 1e-4));
    // world position from the floating origin mod 1024 (u_origin) + render-space camera: frequencies in multiples of
    // 2 pi / 1024 stay continuous across origin shifts
    float TAU_1024 = 0.006135923;
    float wx = u_origin.x + cam.x;
    float wy = u_origin.y + cam.y;
    float wz = u_origin.z + cam.z;
    float descZ = 0.5 - 0.5 * cos((-wz) * TAU_1024);
    float descY = 0.5 - 0.5 * cos((-wy) * TAU_1024 * 2.0);
    float desc = 0.65 * descZ + 0.35 * descY;
    float carve = sin(wx * TAU_1024 * 3.0) * 0.85 + clamp(lean, -1.0, 1.0) * 0.15;
    float zoom = 1.06 + 0.09 * desc;
    float azDrift = 0.018 * sin((-wz) * TAU_1024 * 0.5);
    float u0 = ((az - azDrift) / (1.84 / zoom)) + 0.5;
    float v0 = ((0.295 - el) / (0.76 / zoom));
    float mask = smoothstep(-0.02, 0.10, u0) * (1.0 - smoothstep(0.90, 1.02, u0)) * smoothstep(-0.04, 0.16, v0);
    if (mask <= 0.001) { return vec4(0.0); }
    vec2 uv0 = clamp(vec2(u0, v0), vec2(0.004), vec2(0.996));
    // 2.5D parallax: nearer ridges shift faster while carving and rise as the rider descends; sky never moves
    vec2 pVec = vec2(0.036 * carve + (uv0.x - 0.5) * (0.055 * desc), -0.028 * desc + (uv0.y - 0.32) * (0.042 * desc));
    float d0 = textureLod(depth, uv0, 0.0).r;
    float n0 = tjDepthNearness(d0);
    vec2 uv1 = clamp(uv0 + pVec * (n0 * 0.5), vec2(0.003), vec2(0.997));
    float d1 = textureLod(depth, uv1, 0.0).r;
    float isSky0 = smoothstep(0.93, 0.985, d0);
    float dRef = mix(min(d0, d1), d0, isSky0);
    float n1 = tjDepthNearness(dRef);
    vec2 uvP = clamp(uv0 + pVec * n1, vec2(0.003), vec2(0.997));
    float panoDepth = textureLod(depth, uvP, 0.0).r;
    vec3 raw;
    vec3 c = litPhoto(uvP, raw);
    float dayK = u_sunDir.w;
    // a crisp blue lift on the distant peaks only
    float farAir = smoothstep(0.45, 0.92, panoDepth) * (1.0 - smoothstep(0.93, 0.985, panoDepth));
    c = mix(c, airColor(d, mu), (0.02 + 0.05 * farAir) * dayK);
    // wisps at three depths, back to front
    float tm = skyTime();
    vec3 cloudSun = vec3(1.0, 0.99, 0.97) * (m_fr.rgb * (0.68 + 0.65 * hg(mu, 0.62)) + u_ambSky.rgb * 1.32);
    vec3 cloudBase = u_ambSky.rgb * vec3(0.82, 0.90, 1.08) * 1.04 + m_fr.rgb * 0.22;
    vec4 cFar = tjCloudLayer(uv0, pVec, 0.78, panoDepth, tm, 0.0055, vec2(6.5, 16.0), vec2(1.3, 2.7), 0.16, 0.48, 0.31, 0.66, mu, cloudSun, cloudBase);
    c = mix(c, cFar.rgb, cFar.a);
    vec4 cMid = tjCloudLayer(uv0, pVec, 0.58, panoDepth, tm, 0.0105, vec2(7.8, 19.0), vec2(9.2, 5.4), 0.34, 0.64, 0.49, 0.62, mu, cloudSun, cloudBase);
    c = mix(c, cMid.rgb, cMid.a);
    vec4 cNear = tjCloudLayer(uv0, pVec, 0.38, panoDepth, tm, 0.0160, vec2(9.5, 22.0), vec2(4.8, 8.1), 0.52, 0.76, 0.64, 0.46, mu, cloudSun, cloudBase);
    c = mix(c, cNear.rgb, cNear.a);
    c = mix(c, vistaHaze(d), m_wa.w * 0.82);
    return vec4(c, mask);
}

// ---------------------------------------------------------------- the bolt (as Vista.shader)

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
    float mu = dot(d, sunO());
    // render-space camera in the original frame (the original's U.camPos.xyz)
    vec3 cam = oDir(CAMERA_POSITION_WORLD);
    vec4 r = v_photo.x > 2.5 ? tianjiDepthPhoto(d, mu, cam, u_misc.y) : alpinePhoto(d, mu, cam);
    ALBEDO = r.rgb * r.a + bolt(d);
    ALPHA = r.a;
}
