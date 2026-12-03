// The city's searchlights: beams of xenon light swinging over the highest flat roofs after dark. Port of Cold Smoke's
// 16_vista.js cityLightSSL beamVS / beamFS (L959-L995).
// One quad per record (CityBeams.png, 16 floats: i0 = x, y, z, length; i1 = colour, gain; i2 = azimuth, tilt, swing,
// nod; i3 = period, phase, thr, width). c_p = (sun elevation, dk, ek, moon), c_q = (beam, saturation, the odd beams'
// share (night colour: 0 = half of them out), 0).
shader_type spatial;
render_mode shading_model_unlit, blend_add, cull_disabled, depth_draw_never, fog_disabled;

#define REC_W 1024
#include "res://Shaders/lib/CityLights.shaderinc"

varying vec4 v_ab;    // along 0..1, across (in widths), thinness, width at the lamp
varying vec4 v_pos;   // the point on the beam (m from the eye), its length
varying vec4 v_col;
varying vec4 v_ray;   // the view ray * clip w (CityLights.shaderinc)

void vertex()
{
    int rec = int(VERTEX.x + 0.5);
    int b = rec * 16;
    float cx = VERTEX.y;
    float side = VERTEX.z * 2.0 - 1.0;
    vec4 i0 = rec4(b), i1 = rec4(b + 4), i2 = rec4(b + 8), i3 = rec4(b + 12);
    // it swings from side to side and nods, slowly
    float tm = skyTime();
    float w = 6.2832 / i3.x;
    float az = i2.x + i2.z * sin(tm * w + i3.y);
    float tl = i2.y + i2.w * sin(tm * w * 0.73 + i3.y * 1.7 + 1.0);
    vec3 D = vec3(sin(tl) * sin(az), cos(tl), -sin(tl) * cos(az));
    vec3 O = vec3(i0.x, i0.y - C_DECK, i0.z);
    float Lb = i0.w;
    vec3 P = O + D * (Lb * cx);
    mat4 VP = PROJECTION_MATRIX * VIEW_MATRIX;
    vec3 EYE = CAMERA_POSITION_WORLD;
    vec4 c = cproj(VP, EYE, P);
    vec4 co = cproj(VP, EYE, O);
    vec4 ce = cproj(VP, EYE, O + D * Lb);
    vec2 hr = u_res.xy * 0.5;
    vec2 n = vec2(1.0, 0.0);
    if (min(co.w, ce.w) > 1.0)
    {
        vec2 dir = (ce.xy / ce.w - co.xy / co.w) * hr;
        n = vec2(-dir.y, dir.x) / max(length(dir), 1e-3);
    }
    // it widens as it goes; where it is thinner than a pixel it is drawn a pixel wide and fainter
    float rpx = (i3.w + Lb * cx * 0.016) / (length(P) * pixAng());
    float sg = max(rpx, 0.9);
    float hw = sg * 2.2 + 0.75;
    vec4 cf = vec4(c.xy + n * (side * hw) / hr * c.w, c.w * farZ(PROJECTION_MATRIX), c.w);
    POSITION = cf;
    vec4 rq = INV_PROJECTION_MATRIX * vec4(cf.xy / cf.w, 0.5, 1.0);
    vec3 rw = (INV_VIEW_MATRIX * vec4(rq.xyz / rq.w, 0.0)).xyz;
    v_ray = vec4(vec3(rw.x, rw.y, -rw.z) * cf.w, 0.0);
    // seen from near its own line a beam is a far longer path of lit air, and the air throws most of its light forward
    float cs = dot(D, -normalize(O));
    float sn = sqrt(max(1.0 - cs * cs, 0.0));
    float ph = (0.7 + 1.6 * pow(sat(cs), 3.0)) / max(sn, 0.35);
    v_ab = vec4(cx, side * hw / sg, pow(min(rpx / 0.9, 1.0), 0.7), i3.w);
    v_pos = vec4(P, Lb);
    // (the night's colour: the lights less saturated; every other searchlight fades out with c_q.z)
    float keep = (rec % 2 == 0) ? 1.0 : c_q.z;
    v_col = vec4(mix(vec3(luma(i1.rgb)), i1.rgb, c_q.y) * (keep * i1.w * ph * sstep(i3.z + 0.012, i3.z - 0.012, c_p.x) * c_q.x * c_p.z), 0.0);
}

vec3 beamLight(vec3 d, vec4 ab, vec4 pos, vec4 col)
{
    float s = ab.x;
    float x = ab.y;
    vec3 P = pos.xyz;
    float dist = length(P.xz);
    float along = s * pos.w;
    float h = P.y + C_DECK;
    // the beam thins as it spreads, and is used up by the air it lights (less of it the higher it climbs)
    float g = exp(-x * x) * ab.z * (ab.w / (ab.w + along * 0.016)) * exp(-along / 1500.0) * exp(-max(h, 0.0) / 2400.0)
            * smoothstep(0.0, 0.02, s) * sstep(1.0, 0.7, s);
    if (g * max(col.r, max(col.g, col.b)) < 0.0005) { return vec3(0.0); }
    vec2 uv = cityUV(d);
    g *= cityFeet(d, dist, h).x * exp(-dist / 15000.0) * 0.5
       * (step(dist - 30.0, cityZ(uv)) + step(dist - 30.0, cityZ(uv + vec2(0.0007, 0.0005))));
    return col.rgb * g;
}

void fragment()
{
    ALBEDO = beamLight(normalize(v_ray.xyz), v_ab, v_pos, v_col);
}
