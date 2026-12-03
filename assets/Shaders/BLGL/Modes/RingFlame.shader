// The flame a ring is before it opens: port of Cold Smoke src/92_rings.js FLAME_VS (L1534-L1566) + SPARK_FS.
// Quad 0 the wide glow of the air round it, 1 its white-hot heart, 2.. the 56 tongues rising off it and turning
// violet. Premultiplied, depth-tested. Mesh (scripts/modes/RingFx.lua): POSITION = (quad index, corner x, corner y).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Modes/RingCommon.shaderinc"

instance uniform vec4 fa = vec4(0.0);   // centre (original render frame), scale
instance uniform vec4 fb = vec4(0.0);   // strength, size, tint (0 near, 1 second, 2 third)
instance uniform vec4 fc = vec4(0.0);   // T (s), ring id, night

varying vec4 v_uv;
varying vec4 v_col;

void vertex()
{
    uint i = uint(VERTEX.x + 0.5);
    vec2 corner = VERTEX.yz;
    v_uv = vec4(0.0); v_col = vec4(0.0);
    POSITION = vec4(2.0, 2.0, 2.0, 1.0);
    vec3 C = fa.xyz; float sc = fa.w; float fs = fb.x; float sz = fb.y; float ti = fb.z;
    float T = fc.x; uint rid = uint(fc.y + 0.5); float n = fc.z;
    vec3 tint = vec3(0.061, 1.0, 0.753);
    if (ti > 1.5) { tint = mix(ringGrn(n), ringVio(n), 0.5); } else if (ti > 0.5) { tint = ringGrn(n); }
    vec3 p0 = C; float wsz = 0.1; float minPx = 1.0; vec3 col = tint; float b = 0.0; float shape = 0.0; float al = 0.0;
    if (i == 0u)
    {
        wsz = 3.2 * sz * min(sc, 1.6); minPx = 26.0 * u_res.y / 1170.0; b = 0.9 * mix(1.0, 0.8, n); shape = 1.0;
    }
    else if (i == 1u)
    {
        wsz = 0.38 * sz * sc; minPx = 4.0; col = vec3(0.9, 1.0, 0.97); b = 6.0; shape = 2.0;
    }
    else
    {
        float fr = 1.7 + 0.8 * hashu(i * 3u + rid * 77u);
        float ph = T * fr + hashu(i * 5u + rid * 77u); float u = fract(ph); uint gen = uint(floor(ph));
        vec3 h = hashu3(i * 11u + gen * 7717u + rid * 131u);
        float an = h.x * 6.2831853; float rr = 0.5 * sz * sc * sqrt(h.y);
        float hgt = 1.8 * sz * sc * (0.6 + 0.8 * hashu(i * 7u + rid * 3u));
        p0 = C + vec3(rr * cos(an), u * hgt - 0.25 * sz * sc, rr * sin(an));
        wsz = 0.26 * sz * sc * pow(1.0 - u, 0.7) * (0.7 + 0.6 * h.z); minPx = 2.0;
        if (u < 0.3) { col = mix(vec3(0.85, 1.0, 0.97), tint, u / 0.3); } else { col = mix(tint, ringVio(n), (u - 0.3) / 0.7); }
        b = 2.4 * pow(1.0 - u, 0.8) * (0.7 + 0.3 * sin(T * 23.0 + float(i)));
        al = mix(0.2, 0.0, n);
    }
    mat4 pv = PROJECTION_MATRIX * VIEW_MATRIX;
    RQ q = ringQuad(pv, corner, p0, p0, wsz, minPx);
    if (q.ok)
    {
        float fog = 1.0 - ringFog(p0, CAMERA_POSITION_WORLD);
        // (the glow keeps a share of its light when it is drawn larger than it is: it is the place's glow, not a point)
        float k = sqrt(q.k); if (i == 0u) { k = 1.0; }
        POSITION = q.clip;
        v_uv = vec4(q.uv, 0.0, shape);
        v_col = vec4(col * (b * fs * fog * k * ringE()), al * sat(b * fs) * k);
        // (a value that is not a number would blacken the whole quad through the blend: such a grain is left out)
        if (!(v_col.r + v_col.g + v_col.b + v_col.a >= 0.0)) { POSITION = vec4(2.0, 2.0, 2.0, 1.0); }
    }
}

void fragment()
{
    float pr = sparkProfile(v_uv.xy, v_uv.z, v_uv.w);
    if (pr < 0.0) { discard; }
    ALBEDO = v_col.rgb * pr;
    ALPHA = v_col.a * pr;
}
