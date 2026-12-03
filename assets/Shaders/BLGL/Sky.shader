// The sky of Cold Smoke: the atmosphere from the baked LUT, the milky horizon, the sky opposite the sun (earth shadow
// and Belt of Venus), the polariser, the stars, planets and meteors, the moon and its halo, the cirrus and a contrail,
// the sun disc with its wide glare, and the heavy snow's overcast over all of it. Port of src/05_sky.js pipeSky
// L57-L109 (+ ANTISOLAR_SSL L657-L679). Drawn by a Skybox (scripts/sky/SkyRenderer.lua); every parameter comes from
// Lua: Globals (sun, sky light, exposure, time, pixel size) and the m_* vec4s of SkyUniforms.shaderinc.
//
// Also the night's show (lib/SkyShow.shaderinc): the nebula (12_nebula.js, baked textures neb_a / neb_b) and the aurora.
// Not here: the far ranges / cloud sea / city / lightning bolt (Vista mesh drawn over the sky at the far plane), the
// cumulus (Cumulus.shader patches, scripts/sky/Clouds.lua).
shader_type sky;

#include "res://Shaders/lib/SkyUniforms.shaderinc"
#include "res://Shaders/lib/SkyNight.shaderinc"
#include "res://Shaders/lib/SkyClouds.shaderinc"
#include "res://Shaders/lib/SkyShow.shaderinc"

// ---- the half of the sky opposite the sun: the pale horizon carried up (multiple scattering), and with the sun on the
// skyline the earth's slate-blue shadow with the pink Belt of Venus over it. m_ab: (shadow edge height rad, belt
// strength, shadow strength, the table's light there before exposure)
vec3 antiSolar(vec3 d, vec3 c0, vec3 sun)
{
    vec3 col = c0;
    vec2 dh = normalize(d.xz + vec2(1e-5, 0.0));
    vec2 sh = normalize(sun.xz + vec2(1e-5, 0.0));
    float ca = dot(dh, sh);
    float w = 1.0 - smoothstep(-0.85, 0.35, ca);                  // how far round from the sun (1 opposite it)
    float el = asin(clamp(d.y, -1.0, 1.0));
    // the pale horizon, carried up (toward a pale clean blue of the horizon's brightness, not the table's greenish white)
    vec3 hzc = skyLutO(vec3(d.x, 0.035, d.z));
    vec3 hzb = vec3(0.80, 0.92, 1.12) * luma(hzc);
    col = mix(col, max(hzb, col), pow(1.0 - smoothstep(0.0, 1.2, el), 1.4) * mix(0.22, 0.66, w));
    float L = m_ab.w * u_skyP.x;
    // the earth's shadow: slate blue below its soft edge
    float r = el - m_ab.x;
    float shd = (1.0 - smoothstep(-0.012, 0.035, r)) * m_ab.z * w;
    col = mix(col, vec3(0.56, 0.68, 1.06) * (L * 0.62), shd);
    // the Belt of Venus over it, densest a few degrees above the edge, melting into the blue by 20 degrees
    float bel = smoothstep(-0.015, 0.07, r) * exp(-max(r - 0.08, 0.0) / 0.45) * m_ab.y * 0.8 * w;
    col = mix(col, vec3(1.34, 0.78, 0.92) * (L * 2.4), bel);
    return col;
}

void sky()
{
    vec3 d = normalize(oDir(EYEDIR_WORLD));
    vec3 sun = sunO();
    float milk = u_sunDir.w;
    vec3 col = skyLutO(vec3(d.x, max(d.y, 0.0), d.z));
    float mu = dot(d, sun);
    // the haze band at the horizon: milky and bright by day rather than yellow (at sunset it keeps all its colour)
    float hz = 1.0 - smoothstep(0.0, 0.16, d.y);
    col = mix(col, vec3(luma(col)) * vec3(1.03, 1.0, 1.0), mix(0.55, 0.24, sat(m_cs.w)) * hz * milk);
    col = antiSolar(d, col, sun);
    float ang = acos(clamp(mu, -1.0, 1.0));
    // polariser on the lens: the blue deepens at right angles to the sun
    col *= 1.0 - m_p.z * (1.0 - mu * mu) * smoothstep(-0.02, 0.32, d.y);
    float skyL = luma(col);
    // the nebula: by day a pale ghost riding on the blue (scaled with the sky behind it)
    vec4 nb = vec4(0.0);
    if (m_nu.w > 0.0)
    {
        nb = nebula(d, skyTime());
    }
    vec3 nbc = mix(vec3(luma(nb.rgb)), nb.rgb, m_p.w);
    // stars come out as the sky lets them; where the nebula glows they sink into it
    if (u_skyP.w > 0.003 && !AT_CUBEMAP_PASS)
    {
        col += stars(d) * (u_skyP.w * smoothstep(-0.01, 0.10, d.y) / (1.0 + 2.5 * luma(nb.rgb) * m_nu.w));
    }
    // the aurora: out when the stars are (a clear dark sky), behind everything that stands or floats in front of the sky
    if (m_au.x * u_skyP.w > 0.002)
    {
        col += aurora(d, m_au.y, m_au.z, m_au.w) * (m_au.x * u_skyP.w);
    }
    // the nebula: by day a pale ghost on the blue, lost in the horizon haze and in the sun's glare
    col += nbc * (m_p.x * skyL + m_p.y) * smoothstep(-0.01, 0.15, d.y) * smoothstep(0.04, mix(0.12, 0.26, milk), ang)
         * u_fx.z * m_nu.w;
    col += moonDisc(d);
    if (!AT_CUBEMAP_PASS)
    {
        col += meteor(d);
    }
    // high thin cloud in front of all that, and whatever is flying up there
    vec4 ci = cirrus(d, mu);
    col = col * (1.0 - ci.a) + ci.rgb;
    vec4 ct = contrail(d, mu);
    col = col * (1.0 - ct.a) + ct.rgb;
    // the sun disc with limb darkening, and its glare: the air spreads the light well out from the disc, so the sky
    // pales and whitens toward the sun over a good twenty degrees (round the moon far less of it)
    float disc = (1.0 - smoothstep(0.0048, 0.0062, ang)) * m_sd.w * smoothstep(-0.002, 0.003, d.y);
    if (AT_CUBEMAP_PASS)
    {
        disc = 0.0;   // the engine sun light already lights the scene; a hot spot would only add noise to reflections
    }
    col += m_sd.rgb * u_sunCol.w * disc * (0.55 + 0.45 * sqrt(sat(1.0 - sq(ang / 0.0062))));
    col += u_sunCol.rgb * (0.9 * exp(-ang * 55.0) + 0.12 * exp(-ang * 9.0)
                           + (0.20 * exp(-ang * 15.0) + m_pc.y * exp(-ang * 4.4)) * (0.2 + 0.8 * m_sd.w));
    // in heavy snow the overcast is drawn over all of that, the sun coming and going through its breaks
    col = overcast(d, mu, col);
    // (beyond the mountain - far ranges, cloud deck, city - and the lightning bolt: the Vista port draws them over the
    // sky as a far-plane mesh; this shader stays the background behind it)
    COLOR = col;
}
