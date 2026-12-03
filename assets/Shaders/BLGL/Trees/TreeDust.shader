// Snow in the air from the trees (what a brushed tree or a shedding bough lets go): port of Cold Smoke
// src/14_trees.js pipeDust. One quad per speck, faced to the lens, never smaller than about a pixel, premultiplied.
// Data (scripts/trees/TreeLife.lua, a dynamic buffer of 4 equal vertices per speck, corner = VERTEX_ID % 4):
// POSITION = centre (engine render space), NORMAL = (radius, solidity, sort + own number), UV = (glint, fall smear).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled;

#include "res://Shaders/lib/SceneAtmo.shaderinc"
#include "res://Shaders/lib/SkiShadow.shaderinc"

uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;

varying vec4 v_uv;   // corner xy, sort
varying vec4 v_c;    // solidity, own number, glint, light through the crowns
varying vec4 v_wp;   // centre (engine)

void vertex()
{
    vec3 ctr = VERTEX;
    float idx = mod(float(VERTEX_ID), 4.0);
    vec2 c = vec2(mod(idx, 2.0), floor(idx * 0.5)) * 2.0 - 1.0;
    float size = NORMAL.x;
    float solid = NORMAL.y;
    float sortN = NORMAL.z;
    float glint = UV.x;
    float smear = UV.y;
    vec3 camR = INV_VIEW_MATRIX[0].xyz;
    vec3 camU = INV_VIEW_MATRIX[1].xyz;
    float px = length(CAMERA_POSITION_WORLD - ctr) * u_camBasis.x * 2.0 * u_res.w;
    float r = max(size, px * 0.8);
    float k = sq(size / r);
    VERTEX = ctr + camR * (c.x * r) + camU * (c.y * r) + vec3(0.0, c.y * smear, 0.0);
    float sort = floor(sortN);
    v_uv = vec4(c, sort, 0.0);
    // (under a tree a little of the sun still finds it: a crown is full of holes; the sun depth map, 14_trees.js L471)
    v_c = vec4(solid * k, sortN - sort, glint * mix(k, 1.0, 0.4), 0.12 + 0.88 * sunShadowE(ctr, 0.0004));
    v_wp = vec4(ctr, 0.0);
}

void fragment()
{
    float r2 = dot(v_uv.xy, v_uv.xy);
    vec4 nzT = texture(tDetail, v_uv.xy * 0.19 + vec2(v_c.y * 7.3, v_c.y * 3.1));
    if (r2 > 1.0) { discard; }
    vec3 wp = v_wp.xyz;
    vec3 cam = CAMERA_POSITION_WORLD;
    vec3 toC = cam - wp;
    float dist = length(toC);
    vec3 V = toC / dist;
    float mu = dot(-V, u_sunDir.xyz);
    float nz = nzT.z;
    // a grain is a speck with an edge; a clump is solid and ragged; a puff of dust or of the curtain has no edge
    float fo = smoothstep(1.0, 0.35, r2);
    if (v_uv.z < 0.5 || v_uv.z > 3.5) { fo = sq(1.0 - r2) * sat(0.25 + 1.5 * nz - 0.5 * r2); }
    if (abs(v_uv.z - 2.0) < 0.5) { fo = smoothstep(1.0, 0.3, r2 + (0.5 - nz) * 0.8); }
    float near = smoothstep(0.5, 1.8, dist);
    float a = v_c.x * fo * near;
    vec3 sun = u_sunCol.rgb * (v_c.w * cloudShade(wp));
    vec3 lamp = lampLight(wp);
    vec3 col = vec3(0.93, 0.955, 0.985) * (sun * (0.80 + 1.3 * hg(mu, 0.6)) + u_ambSky.rgb + u_ambGnd.rgb * 0.4 + lamp * 2.5);
    col = applyFog(col, wp, cam);
    // a crystal here and there turns a face to the sun for an instant
    float tw = hash11(v_c.y * 4096.0 + floor(u_time.x * 13.0 + v_c.y * 37.0) * 7.0);
    vec3 gl = (sun + lamp * 6.0) * (v_c.z * pow(tw, 24.0) * 9.0 * exp(-r2 * 7.0) * near);
    ALBEDO = col * a + gl;
    ALPHA = a;
}
