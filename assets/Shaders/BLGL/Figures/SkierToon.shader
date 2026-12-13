// SkierToon.shader - the anime body (Models/Figures/SkierAnime.mdl) in the engine's built-in toon shading
// (shading_model_toon: banded main light from the scene's sun, shadow hue / saturation, skin and face handling, rim) and
// the engine's per-model outline (SkierView turns it on). An alternative to Skier.shader's port of the original's
// lighting for this body: the original's night tint, sheen and headlamp are not in this path.
// Light: the sun (SkierView lifts the zone's toon main-light cap: this game's sun is ~10x the cap, exposed down in
// post) plus, as EMISSION, a flat share of the game's sky and ground light (render/Globals.lua; the scene's zone ambient
// is black, the game's own materials light themselves).
//
// Vertex colour (tools/bake/bake_skier_fbx.js): r = 1 (no AO), g = toon area / 3 (0 clothes, 1 hair, 2 skin, 3 face).
// First person: the same u_skier (lens cut) and u_skierGone (bones left out) as Skier.shader, set by SkierView.
// Samplers: albedo_map 0, normal_map 1 (unit 3 belongs to the skinning matrices; nothing here reaches it).

shader_type spatial;
render_mode shading_model_toon, outline, cull_back;

uniform sampler2D albedo_map : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap, repeat_enable;

#include "res://Shaders/lib/Globals.shaderinc"

// the share of the sky / ground / twilight light on the figure (flat, without the hemisphere's turn with the normal: a
// toon fill)
const vec3 TOON_FILL = vec3(0.55, 0.25, 0.4);

// x: night (unused here), y / z: first-person lens cut from / to (m; z = 0 off), w: unused (Skier.shader's layout)
uniform vec4 u_skier = vec4(0.0, 0.0, 0.0, 0.0);
// first person: x / y engine bone-index bit masks (bits 0..15, 16..) of the bones left out of the colour pass, z 1 = on,
// w 1 = the whole figure left out (as Skier.shader)
uniform vec4 u_skierGone = vec4(0.0, 0.0, 0.0, 0.0);

varying float v_gone;
varying float v_area;

// how much of a vertex's skin weight is on the bones u_skierGone leaves out (Skier.shader's skierGoneW)
float skierGoneW(uvec4 bi, vec4 bw)
{
    float g = 0.0;
    for (int i = 0; i < 4; i++)
    {
        uint b = bi[i];
        float m = b < 16u ? u_skierGone.x : u_skierGone.y;
        float s = float(b < 16u ? b : b - 16u);
        g += bw[i] * mod(floor(m / exp2(s) + 1e-3), 2.0);
    }
    return g;
}

void vertex()
{
    v_gone = u_skierGone.z > 0.5 ? skierGoneW(BONE_INDICES, BONE_WEIGHTS) : 0.0;
    v_area = COLOR.g * 3.0;
}

void fragment()
{
    // the first-person lens cut (SkierCommon.shaderinc skierLensCut): a fixed screen-door pattern near the lens
    if (u_skier.z > 0.0)
    {
        float dc = distance(VERTEX, CAMERA_POSITION_WORLD);
        if (dc < u_skier.z)
        {
            float dz = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
            if (dc < mix(u_skier.y, u_skier.z, dz)) discard;
        }
    }
    if (v_gone > 0.5 || u_skierGone.w > 0.5) discard;

    ALBEDO = texture(albedo_map, UV).rgb;
    EMISSION = ALBEDO * (u_ambSky.rgb * TOON_FILL.x + u_ambGnd.rgb * TOON_FILL.y + u_twi.rgb * TOON_FILL.z);
    NORMAL_MAP = texture(normal_map, UV).rgb;
    NORMAL_MAP_DEPTH = 0.6;
    ROUGHNESS = 0.85;
    METALLIC = 0.0;
    SPECULAR = 0.25;
    TOON_AREA_TYPE = floor(v_area + 0.5);
}
