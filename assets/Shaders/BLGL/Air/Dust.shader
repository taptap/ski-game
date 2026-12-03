// Diamond dust: the fine snow that hangs in clear cold air. Port of Cold Smoke's src/11_dust.js `dust` pipeline
// (L30-L60). Nothing is simulated: every crystal is a pure function of (number, game time), a point in a box that wraps
// round the camera, drifting with the wind; three nested boxes (one material each, u_p) give density where it matters.
// Mesh: scripts/fx/Air.lua's shared quad mesh, VERTEX = (particle number in the layer, corner x, corner y).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_add, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"

uniform vec4 u_p;   // x box W, y power, z fall speed, w first particle number of the layer (0 / 4600 / 6300)
uniform vec4 u_o;   // how far the wind has carried the air (Weather.off, original frame)
uniform vec4 u_w;   // the same mod 1024 (the sheets)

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
    vec2 corner = VERTEX.yz;
    float W = u_p.x;
    uint id = uint(VERTEX.x + 0.5) + uint(u_p.w + 0.5);
    vec3 h = hashu3(id * 3u + 7u);
    vec3 h2 = hashu3(id * 3u + 1013u);
    float tm = u_time.x;
    // drift: wind + settling, each crystal a little different, with a slow sideways flutter (original frame)
    float wm = 0.55 + 0.5 * h2.x;
    float fall = u_p.z * (0.6 + 0.8 * h2.y);
    vec3 windO = oE(u_wind.xyz);
    vec3 vel = windO * wm + vec3(0.0, -fall, 0.0);
    vec3 fl = vec3(sin(tm * (0.7 + h2.z) + h.x * 40.0), 0.0, cos(tm * (0.6 + h2.x) + h.z * 40.0)) * 0.12;
    vec3 q = h * W + u_o.xyz * wm + vec3(0.0, -fall * tm, 0.0) + fl;
    // wrap into a box centred a little ahead of the camera
    vec3 ctr = oE(C.pos + C.fwd * (0.36 * W));
    vec3 rel = (fract((q - ctr - u_origin.xyz) / W + 0.5) - 0.5) * W;
    vec3 pos = ctr + rel;
    float edge = max(abs(rel.x), max(abs(rel.y), abs(rel.z))) / W;
    float fade = sstep(0.5, 0.40, edge);
    // sheets a few metres thick that drift with the wind (three plane waves, each repeating every 1024 m)
    vec3 pa = pos + u_origin.xyz - u_w.xyz;
    float kk = 0.0061359232;
    float sv = sin(kk * dot(pa, vec3(31.0, 9.0, 17.0))) + sin(kk * dot(pa, vec3(-13.0, 47.0, 41.0)) + 1.3)
             + 0.6 * sin(kk * dot(pa, vec3(57.0, -19.0, -71.0)) + 2.1);
    float veil = smoothstep(-0.5, 1.5, sv);
    float pw = u_p.y * u_fx.x * fade * (0.12 + 1.9 * h2.z * h2.z * h2.z) * (0.22 + 2.9 * veil * veil);
    vec3 posE = oE(pos);
    float vis = airSunVis(posE);
    GlintV g = glintQuad(corner, posE, oE(vel), h.y + h2.x * 0.37, pw, vis, 0.0, 1.0, C);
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
