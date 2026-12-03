// SunVis.shader - how much of the sun's disc reaches the lens, eased from frame to frame (Cold Smoke src/09_post.js
// pVis, L70-94): a 1x1 auxiliary view (assets/RenderPaths/PostVis.xml, fx/Lens.lua) draws this quad with blend_mix
// and alpha 0.3 over last frame's value. R: the disc's visibility (16 depth taps inside it; a sun outside the frame
// judged by the nearest edge; x the thrown snow and the cumulus in front), G: the share of open sky in a disc of
// r 0.075 round it (what makes beams). The depth is the main view's of the LAST frame (depth_q: a half-resolution
// copy of SceneDepthCopy made by fx/PostFx.lua), as the aux view renders before the main one.
shader_type spatial;
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/lib/Globals.shaderinc"
#include "res://Shaders/lib/Common.shaderinc"

uniform sampler2D depth_q : hint_default_black, filter_nearest, repeat_disable;
uniform sampler2D cloud_sun : hint_default_white, filter_nearest;
uniform sampler2D spray_tau : hint_default_black;

uniform vec4 m_p;         // x blend (0.3; 1 on the first frame / a cut), yz (A, B) of the main camera's depth mapping, w spare
uniform vec4 m_r;         // xy depth_q size (texels)

float skyAt(vec2 q)
{
    vec2 p = clamp(floor(q * m_r.xy), vec2(0.0), m_r.xy - vec2(1.0));
    float d = texelFetch(depth_q, ivec2(p), 0).r;
    float dd = d - m_p.y;
    float z = abs(dd) > 1e-12 ? m_p.z / dd : 1e9;
    return (z <= 0.0 || z > 0.98 * u_camBasis.w) ? 1.0 : 0.0;
}

void vertex()
{
    POSITION = vec4(VERTEX.x * 2.0, VERTEX.z * 2.0, 0.5, 1.0);
}

void fragment()
{
    vec2 c = u_sunScr.xy;
    float asp = u_camBasis.y;
    float s = 0.0;
    for (int i = 0; i < 16; i++)
    {
        float a = float(i) * 2.39996;
        float r = sqrt((float(i) + 0.5) / 16.0) * 0.007;
        s += skyAt(c + vec2(cos(a) / asp, sin(a)) * r);
    }
    float vis = s / 16.0 * u_sunScr.z;
    float e = min(min(c.x, 1.0 - c.x), min(c.y, 1.0 - c.y));
    vis *= smoothstep(-0.22, 0.03, e);
    vis *= exp(-textureLod(spray_tau, clamp(c, vec2(0.0), vec2(1.0)), 0.0).x * 0.9);
    vis *= textureLod(cloud_sun, vec2(0.5), 0.0).x;
    float w = 0.0;
    for (int i = 0; i < 24; i++)
    {
        float a = float(i) * 2.39996;
        float r = sqrt((float(i) + 0.5) / 24.0) * 0.075;
        vec2 q = c + vec2(cos(a) / asp, sin(a)) * r;
        if (q.x > 0.0 && q.x < 1.0 && q.y > 0.0 && q.y < 1.0) { w += skyAt(q); } else { w += 1.0; }
    }
    ALBEDO = vec3(vis, w / 24.0, 0.0);
    ALPHA = m_p.x;
}
