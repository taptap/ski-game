// One fair-weather cumulus: a patch hung in the cloud's direction from the eye and pushed to the far plane (behind
// everything that stands in front of the sky, never nearer), showing its tile of the last two keys cross-faded and
// lit with this frame's light: the sun on its far summits' light, the sky above, the snow and the deck below, the
// twilight band after sunset, the moon on its tops and the town's glow under its base at night; the air between eye
// and cloud; near the sun the cloud is taken as much thicker than it is so that the disc only shows through the
// last wisps. Premultiplied alpha. Port of Cold Smoke's src/13_clouds.js CLOUD_DRAW_VS / CLOUD_DRAW_FS L425-L469.
// Drawn by scripts/sky/Clouds.lua (one CustomGeometry quad and material per cloud; UV = the corner).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/lib/SceneAtmo.shaderinc"

uniform vec4 cl_a;    // azimuth, elevation (original frame), tan of half its width, tile aspect
uniform vec4 cl_t;    // its tile in the atlas: x0, y0, w, h (uv)
uniform vec4 cl_k;    // sun, sky, ground light gains, haze (air in front of it)
uniform vec4 cl_f;    // fade, key blend p, billow rise since key A, since key B
uniform vec4 cl_s;    // sunFar rgb (its summits keep the sun a little longer), twilight gain
uniform vec4 cl_g0;   // the town's glow under its base: left, middle, right of the tile
uniform vec4 cl_g1;
uniform vec4 cl_g2;
uniform vec4 cl_n;    // night, how strongly the moon lights the tops, thinning of the edges, 0
uniform sampler2D key_a : filter_linear, repeat_disable;
uniform sampler2D key_b : filter_linear, repeat_disable;

varying vec2 v_uv;
varying vec3 v_dir;   // original frame

void vertex()
{
    vec2 c = UV;
    float ce = cos(cl_a.y);
    vec3 f = vec3(sin(cl_a.x) * ce, sin(cl_a.y), -cos(cl_a.x) * ce);
    vec3 r = normalize(cross(f, vec3(0.0, 1.0, 0.0)));
    vec3 u = cross(r, f);
    vec3 d = f + r * ((c.x * 2.0 - 1.0) * cl_a.z) + u * ((c.y * 2.0 - 1.0) * cl_a.z * cl_a.w);
    // along d from the eye (engine frame: z negated), on the far layers' plane (view depth 0.98 x far, Common.shaderinc
    // farNdcZ, shared with the vista and the city lights): behind everything that stands in front of the sky whatever
    // the depth convention (the original writes clip z = w with depth lequal; a fixed z / w = 0.999999 drew over the
    // mountains here)
    vec3 vd = (VIEW_MATRIX * vec4(normalize(vec3(d.x, d.y, -d.z)) * (u_camBasis.w * 0.98), 0.0)).xyz;
    vec4 cp = PROJECTION_MATRIX * vec4(vd, 1.0);
    POSITION = vec4(cp.xy, cp.w * farNdcZ(PROJECTION_MATRIX, u_camBasis.w), cp.w);
    v_uv = vec2(c.x, 1.0 - c.y);
    v_dir = d;
}

void fragment()
{
    vec2 ua = cl_t.xy + clamp(vec2(v_uv.x, v_uv.y + cl_f.z), vec2(0.004), vec2(0.996)) * cl_t.zw;
    vec2 ub = cl_t.xy + clamp(vec2(v_uv.x, v_uv.y + cl_f.w), vec2(0.004), vec2(0.996)) * cl_t.zw;
    // between the last key and the next
    vec4 t = mix(textureLod(key_a, ua, 0.0), textureLod(key_b, ub, 0.0), cl_f.y);
    vec4 o = vec4(0.0);
    if (t.a >= 0.003)
    {
        // (what comes up from below is as much the blue shade of the snowfields and the deck as their sunlit side)
        vec3 col = cl_s.rgb * (t.x * cl_k.x) + u_ambSky.rgb * (t.y * cl_k.y + t.z * cl_k.z * 0.55)
                 + u_ambGnd.rgb * (t.z * cl_k.z * 0.45);
        // after sunset the bright band low on the sun's bearing goes on lighting them
        col += u_twi.rgb * ((t.x * 0.8 + t.z * 0.35) * cl_s.w);
        // at night: the moon catches the tops, the town's glow comes up under the bases
        col += cl_s.rgb * (t.x * cl_k.x * cl_n.x * (cl_n.y - 1.0));
        float gx = v_uv.x * 2.0;
        col += mix(mix(cl_g0.rgb, cl_g1.rgb, sat(gx)), cl_g2.rgb, sat(gx - 1.0))
             * ((t.z * 0.9 + t.y * 0.03) * smoothstep(0.35, 0.9, v_uv.y));
        // the air between here and the cloud (skyLut wants the engine frame: z negated)
        vec3 d = normalize(v_dir);
        vec3 sky = skyLut(vec3(d.x, max(d.y, 0.0), -d.z));
        col = mix(col, sky * t.a, cl_k.w);
        // (nothing may end at the edge of its tile)
        vec2 e = min(v_uv, 1.0 - v_uv);
        // at night the thin parts thin further, so the nebula and the stars show through the edges
        float ta = pow(t.a, 1.0 + cl_n.z * cl_n.x);
        // close to the sun the cloud is taken as much thicker than it is: the disc only shows through the last wisps
        float cs = dot(vec3(d.x, d.y, -d.z), u_sunDir.xyz);
        float kp = 1.0 + 14.0 * smoothstep(0.9975, 0.99995, cs);
        float ao = 1.0 - pow(1.0 - ta, kp);
        // (what is taken from the blaze behind a thin edge comes back as that edge's own glow: no dark seam)
        vec3 fill = sky * ((ao - ta) * 2.0);
        o = vec4(col * (ta / max(t.a, 1e-4)) + fill, ao) * (cl_f.x * smoothstep(0.0, 0.03, min(e.x, e.y)));
    }
    ALBEDO = o.rgb;
    ALPHA = o.a;
}
