// Generator (offline, scripts/dev/sky/GenCloudVol.lua): the clouds' 64^3 tiling noise volume packed as 8 x 8 slices of
// 66 x 66 texels (one texel of rim per side copied from the far side) = 528 x 528 RGBA8. R billows (Worley, 3 octaves),
// G soft gradient noise (3 octaves), B finer billows, A very low soft noise. Port of Cold Smoke's src/13_clouds.js
// CLOUD_VOLNOISE_FS L208-L232 (a full-screen fragment pass there; here one thread per texel, the bytes packed into a
// uint buffer as R | G << 8 | B << 16 | A << 24 for read-back into assets/Textures/Sky/CloudVol.png).
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/Common.shaderinc"

writeonly buffer uint result[];

vec3 cvHash(vec3 c, float f, float sd)
{
    vec3 w = c - f * floor(c / f);
    return hash33(w + vec3(sd * 17.0, sd * 31.0 + 5.0, sd * 47.0 + 11.0));
}

float worleyP(vec3 p, float f, float sd)
{
    vec3 q = p * f;
    vec3 i = floor(q);
    vec3 fr = q - i;
    float d = 9.0;
    for (int z = -1; z <= 1; z++)
    {
        for (int y = -1; y <= 1; y++)
        {
            for (int x = -1; x <= 1; x++)
            {
                vec3 c = vec3(float(x), float(y), float(z));
                vec3 r = c + cvHash(i + c, f, sd) - fr;
                d = min(d, dot(r, r));
            }
        }
    }
    return 1.0 - min(d, 1.0);
}

float cvG(vec3 i, vec3 c, vec3 fr, float f, float sd)
{
    return dot(cvHash(i + c, f, sd) * 2.0 - 1.0, fr - c);
}

float gradP(vec3 p, float f, float sd)
{
    vec3 q = p * f;
    vec3 i = floor(q);
    vec3 fr = q - i;
    vec3 u = fr * fr * fr * (fr * (fr * 6.0 - 15.0) + 10.0);
    float a = mix(mix(cvG(i, vec3(0.0, 0.0, 0.0), fr, f, sd), cvG(i, vec3(1.0, 0.0, 0.0), fr, f, sd), u.x),
                  mix(cvG(i, vec3(0.0, 1.0, 0.0), fr, f, sd), cvG(i, vec3(1.0, 1.0, 0.0), fr, f, sd), u.x), u.y);
    float b = mix(mix(cvG(i, vec3(0.0, 0.0, 1.0), fr, f, sd), cvG(i, vec3(1.0, 0.0, 1.0), fr, f, sd), u.x),
                  mix(cvG(i, vec3(0.0, 1.0, 1.0), fr, f, sd), cvG(i, vec3(1.0, 1.0, 1.0), fr, f, sd), u.x), u.y);
    return mix(a, b, u.z);
}

void compute()
{
    uvec2 g = GLOBAL_INVOCATION_ID.xy;
    if (g.x < 528u && g.y < 528u)
    {
        // (the original's v.uv * 528: the texel's centre, rows from the top)
        vec2 px = vec2(g) + 0.5;
        vec2 tile = floor(px / 66.0);
        vec3 p = vec3(fract((px - tile * 66.0 - 1.0) / 64.0), (tile.y * 8.0 + tile.x + 0.5) / 64.0);
        float w1 = worleyP(p, 3.0, 1.0);
        float w2 = worleyP(p, 6.0, 2.0);
        float w3 = worleyP(p, 12.0, 3.0);
        float w4 = worleyP(p, 20.0, 7.0);
        float g0 = gradP(p, 2.0, 8.0);
        float g1 = gradP(p, 4.0, 4.0);
        float g2 = gradP(p, 8.0, 5.0);
        float g3 = gradP(p, 16.0, 6.0);
        // (stretched to use the whole range: each ends up about 0..1 with its middle near a half)
        vec4 c = vec4((w1 * 0.55 + w2 * 0.30 + w3 * 0.15 - 0.40) / 0.52, 0.5 + 1.7 * (g1 * 0.55 + g2 * 0.30 + g3 * 0.15),
                      (w2 * 0.50 + w3 * 0.30 + w4 * 0.20 - 0.40) / 0.52, 0.5 + 1.5 * (g0 * 0.65 + g1 * 0.35));
        // the render target's UNORM8 conversion: clamp, scale, round to nearest
        uvec4 b = uvec4(floor(clamp(c, vec4(0.0), vec4(1.0)) * 255.0 + 0.5));
        result[g.y * 528u + g.x] = b.x | (b.y << 8u) | (b.z << 16u) | (b.w << 24u);
    }
}
