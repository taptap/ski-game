// How much of the sun's disc the cumulus let through (1 = all): one texel for the lens (09_post.js sunVis), so that a
// cloud in front of the sun hides its starburst, glare and ghosts the way it hides the disc. For each cloud whose tile
// the sun is in, five taps over the disc in its tile (laid out as Cumulus.shader lays the tile out), the coverage
// cross-faded between the two keys; the transmittances multiply. Port of Cold Smoke's src/13_clouds.js CLOUD_SUN_FS
// L401-L424 (one draw per cloud with multiply blending into a 1x1 target there; here all clouds in one thread).
// Also writes the value to `sun_out` for the CPU (scripts/sky/Clouds.lua reads it back: Clouds.sunVis).
shader_type compute;
workgroup_size(1, 1, 1);

#include "res://Shaders/lib/Common.shaderinc"

uniform vec4 sun_a[6];   // per cloud: azimuth, elevation, tan of half its width, aspect (original frame)
uniform vec4 sun_t[6];   // its tile in the atlas: x0, y0, w, h (uv)
uniform vec4 sun_f[6];   // fade, key blend p, billow rise since key A, since key B
uniform vec4 sun_s;      // toward the sun xyz (original frame), number of clouds in the arrays
uniform sampler2D key_a : filter_linear, repeat_disable;
uniform sampler2D key_b : filter_linear, repeat_disable;
uniform writeonly image2D sun : format_rgba8;
writeonly buffer vec4 sun_out[];

void compute()
{
    float T = 1.0;
    int n = int(sun_s.w + 0.5);
    for (int ci = 0; ci < 6; ci++)
    {
        if (ci < n)
        {
            vec4 A = sun_a[ci];
            vec4 R = sun_t[ci];
            vec4 F = sun_f[ci];
            float ce = cos(A.y);
            vec3 f = vec3(sin(A.x) * ce, sin(A.y), -cos(A.x) * ce);
            vec3 r = normalize(cross(f, vec3(0.0, 1.0, 0.0)));
            vec3 u = cross(r, f);
            float a = 0.0;
            for (int i = 0; i < 5; i++)
            {
                float an = float(i) * 1.2566;
                float rr = i == 0 ? 0.0 : 0.0045;
                vec3 s = normalize(sun_s.xyz + (r * cos(an) + u * sin(an)) * rr);
                float k = dot(s, f);
                if (k > 0.05)
                {
                    float x = dot(s, r) / (k * A.z);
                    float y = dot(s, u) / (k * A.z * A.w);
                    vec2 uv = vec2(x * 0.5 + 0.5, 0.5 - y * 0.5);
                    if (uv.x > 0.0 && uv.x < 1.0 && uv.y > 0.0 && uv.y < 1.0)
                    {
                        vec2 ua = R.xy + clamp(vec2(uv.x, uv.y + F.z), vec2(0.004), vec2(0.996)) * R.zw;
                        vec2 ub = R.xy + clamp(vec2(uv.x, uv.y + F.w), vec2(0.004), vec2(0.996)) * R.zw;
                        vec2 e = min(uv, 1.0 - uv);
                        a += mix(textureLod(key_a, ua, 0.0).a, textureLod(key_b, ub, 0.0).a, F.y)
                             * smoothstep(0.0, 0.03, min(e.x, e.y));
                    }
                }
            }
            T *= 1.0 - sat(a / 5.0 * F.x);
        }
    }
    imageStore(sun, ivec2(0, 0), vec4(T, T, T, 1.0));
    sun_out[0] = vec4(T, T, T, 1.0);
}
