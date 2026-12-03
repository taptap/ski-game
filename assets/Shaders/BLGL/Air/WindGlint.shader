// The crystals in the smoke off a crest: single points of light where the sun catches them (the golden fountain
// against a low sun); only near enough to be seen as points. Port of Cold Smoke's src/11b_wind.js PLUME_GLINT_VS
// (L260-L275) + glintShade, additive. Quad number = j * PC + i. u_p = (crystals per streamer PC, plume variant, -, -).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_add, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"
#include "res://Shaders/BLGL/Air/AirWind.shaderinc"

uniform vec4 u_p;

varying vec2 v_uv;
varying vec4 v_shp;
varying vec4 v_col;

void vertex()
{
    AirCam C;
    C.vp = PROJECTION_MATRIX * VIEW_MATRIX;
    C.pvp = PROJECTION_MATRIX * u_prevView;
    C.pos = CAMERA_POSITION_WORLD;
    C.fwd = normalize(INV_VIEW_MATRIX[2].xyz);
    uint PC = uint(u_p.x + 0.5);
    uint iid = uint(VERTEX.x + 0.5);
    uint j = iid / PC;
    uint i = iid - j * PC;
    Plume P = plumeAt(j, i, 977u, u_p.y, u_time.x);
    GlintV g = glintCull();
    vec3 rel = P.pos - C.pos;
    float zv = dot(rel, C.fwd);
    float pw = P.cr * P.em * smoothstep(0.0, 0.05, P.s) * (1.0 - P.s) * sstep(320.0, 70.0, zv)
             * (0.25 + 1.6 * P.seed * P.seed * P.seed);
    if (P.ok > 0.5 && pw >= 0.01 && zv >= 0.5)
    {
        float vis = airSunVis(P.pos);
        g = glintQuad(VERTEX.yz, P.pos, P.dir * 6.0, fract(P.seed * 17.0 + float(i) * 0.013), pw, vis, 0.0, 1.0, C);
    }
    POSITION = g.clip;
    v_uv = g.uv;
    v_shp = g.shp;
    v_col = g.col;
}

void fragment()
{
    vec4 c = glintShade(v_uv, v_shp, v_col);
    ALBEDO = c.rgb;
    ALPHA = 1.0;
}
