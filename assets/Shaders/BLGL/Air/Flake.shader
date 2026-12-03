// A flake of heavy snow: a loose tuft of crystals two or three centimetres across (鹅毛大雪). Port of Cold Smoke's
// src/11_dust.js FLAKE_VS / FLAKE_FS (L98-L182). It rides the wind, settles at about a metre a second and sways in slow
// loops; it hides what is behind it as much as it covers (premultiplied), lit by the overcast all round, by the sun
// where that is out (a backlit snowfall glows), by the lamp after dark. Near the lens it is a big soft disc.
// Mesh: scripts/fx/Air.lua's shared quad mesh, VERTEX = (number in the layer, corner x, corner y).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Air/AirLib.shaderinc"

uniform vec4 u_p;   // box W, flake radius, fall speed, first number of the layer
uniform vec4 u_q;   // how much of the snowfall is falling now 0..1, streak, opacity, flakes in this box
uniform vec4 u_o;   // how far the wind has carried the air (original frame); w = day 0..1

varying vec2 v_uv;
varying vec4 v_shp;
varying vec4 v_col;

// a flake on screen: its own size (rp px) blurred by the lens, a streak along its motion over the shutter; a big soft
// one near the lens streaks no longer than twice its disc
GlintV flakeQuad(vec2 corner, vec3 pos, vec3 vel, float rphys, float shutK, vec2 rnd, AirCam C)
{
    GlintV g = glintCull();
    vec3 rel = pos - C.pos;
    float zv = dot(rel, C.fwd);
    vec4 cp = C.vp * vec4(pos, 1.0);
    vec2 ndc = cp.xy / max(cp.w, 1e-4);
    if (zv >= 0.12 && abs(ndc.x) <= 1.3 && abs(ndc.y) <= 1.3)
    {
        vec4 pp = C.pvp * vec4(pos - vel * u_misc.z, 1.0);
        vec2 mv = vec2(0.0);
        if (pp.w > 0.05)
        {
            mv = (ndc - pp.xy / pp.w) * vec2(0.5, -0.5) * u_res.xy * (u_dof.w * shutK / max(u_misc.z, 0.004));
        }
        // (each flake its own streak: tumbling and caught by eddies, the streaks differ in length and lean)
        mv = vec2(mv.x * cos(rnd.y) - mv.y * sin(rnd.y), mv.x * sin(rnd.y) + mv.y * cos(rnd.y)) * rnd.x;
        float ml = length(mv);
        vec2 ax = vec2(1.0, 0.0);
        if (ml > 0.25) { ax = mv / ml; }
        float sc = u_res.y / 1170.0;
        float coc = min(u_dof.y * abs(1.0 / u_dof.x - 1.0 / zv), u_dof.z) * sc;
        float rp = rphys * u_res.y / (2.0 * u_camBasis.x * zv);
        // (far flakes soft specks, seen through the falling snow)
        float rad = sqrt(coc * coc + rp * rp + sq(0.62 * sc) + sq(0.8 * sc * smoothstep(10.0, 28.0, zv)));
        ml = min(ml, 0.16 * u_res.y);
        // (short soft streaks: never pills or confetti)
        ml = mix(min(ml, 5.0 * rad), min(ml, 2.0 * rad), smoothstep(2.5 * sc, 7.0 * sc, rad));
        float hl = ml * 0.5;
        vec2 ext = vec2(hl + rad + 1.0, rad + 1.0);
        vec2 lp = corner * ext;
        vec2 opx = ax * lp.x + vec2(-ax.y, ax.x) * lp.y;
        g.clip = vec4((ndc + opx * vec2(2.0, -2.0) * u_res.zw) * cp.w, cp.z, cp.w);
        g.uv = lp;
        g.shp = vec4(hl, rad, rp, zv);
    }
    return g;
}

void vertex()
{
    AirCam C;
    C.vp = PROJECTION_MATRIX * VIEW_MATRIX;
    C.pvp = PROJECTION_MATRIX * u_prevView;
    C.pos = CAMERA_POSITION_WORLD;
    C.fwd = normalize(INV_VIEW_MATRIX[2].xyz);
    vec2 corner = VERTEX.yz;
    float W = u_p.x;
    float iid = floor(VERTEX.x + 0.5);
    uint id = uint(iid) + uint(u_p.w + 0.5);
    vec3 h = hashu3(id * 3u + 77u);
    vec3 h2 = hashu3(id * 3u + 4099u);
    float tm = u_time.x;
    float wm = 0.82 + 0.22 * h2.x;
    float fall = u_p.z * (0.7 + 0.6 * h2.y);
    float sw = 0.9 + 0.8 * h2.z;
    float sa = 0.10 + 0.14 * h2.y;
    float a1 = tm * sw + h.x * 40.0;
    float a2 = tm * sw * 0.83 + h.z * 40.0;
    vec3 fl = vec3(sin(a1), 0.0, cos(a2)) * sa;
    vec3 windO = oE(u_wind.xyz);
    vec3 vel = windO * wm + vec3(cos(a1) * sw * sa, -fall, -sin(a2) * sw * 0.83 * sa);
    vec3 q = h * W + u_o.xyz * wm + vec3(0.0, -fall * tm, 0.0) + fl;
    vec3 ctr = oE(C.pos + C.fwd * (0.36 * W));
    vec3 rel = (fract((q - ctr - u_origin.xyz) / W + 0.5) - 0.5) * W;
    vec3 pos = ctr + rel;
    float edge = max(abs(rel.x), max(abs(rel.y), abs(rel.z))) / W;
    // (as the snowfall comes on it thickens flake by flake, each fading in, none popping)
    float fade = sstep(0.5, 0.40, edge) * smoothstep(0.0, 0.04, u_q.x - iid / u_q.w);
    vec3 posE = oE(pos);
    float vis = airSunVis(posE);
    vec3 h3 = hashu3(id * 3u + 9001u);
    vec2 rnd = vec2(0.4 + 0.8 * h3.x, (h3.y - 0.5) * 0.52 + 0.16 * sin(tm * (0.8 + h3.z) + h3.x * 40.0));
    GlintV g = flakeQuad(corner, posE, oE(vel), u_p.y * (0.5 + 1.4 * h3.z * h3.z), u_q.y, rnd, C);
    POSITION = g.clip;
    v_uv = g.uv;
    v_shp = g.shp;
    // how much of what is drawn the flake really covers: its own area on screen against the soft disc (or streak)
    float rp = g.shp.z;
    float r = max(g.shp.y, 0.7);
    float cov = min(0.65, rp * rp / (0.333 * r * r + 0.68 * r * g.shp.x)) * fade * u_q.z;
    vec3 V = normalize(C.pos - posE);
    float mu = dot(-V, u_sunDir.xyz);
    // (ice scatters grey: the sun's colour taken 40% toward white, a soft forward lobe; half the sun reaches it
    // whichever way it faces, and the snow's own light from below)
    vec3 scol = mix(u_sunCol.rgb, vec3(luma(u_sunCol.rgb)), 0.4);
    vec3 lit = u_ambSky.rgb * 1.9 + u_ambGnd.rgb * 1.5 + scol * (vis * (0.45 + 1.0 * hg(mu, 0.55)));
    // (the lamp: flakes in its cone sparkle, those right at the lens take less of it)
    if (u_lamp.w > 0.0)
    {
        lit += lampLight(posE) * (1.2 * mix(0.35, 1.0, smoothstep(0.6, 3.5, length(posE - u_lamp.xyz))));
    }
    lit *= 1.0 + 0.6 * sstep(3.0, 0.5, g.shp.w);
    // by day a flake never reads darker than what lies behind it: it covers less than it adds
    v_col = vec4(lit * (0.88 * cov), cov * mix(1.0, 0.55, u_o.w));
}

// a soft disc that thins out from its middle to its rim, or a streak of it with round ends
void fragment()
{
    float d = length(vec2(max(abs(v_uv.x) - v_shp.x, 0.0), v_uv.y));
    float x = d / (max(v_shp.y, 0.7) + 0.6);
    float a = sat(1.0 - x * x);
    vec4 c = v_col * (a * a);
    ALBEDO = c.rgb;
    ALPHA = c.a;
}
