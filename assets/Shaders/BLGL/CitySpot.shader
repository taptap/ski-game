// The city's points of light: red obstruction lamps, white strobes, steady lamps, and the sun caught in a pane of glass
// by day. Port of Cold Smoke's 16_vista.js cityLightSSL spotVS / spotFS (L931-L958).
// One quad per record (CitySpots.png, 16 floats: i0 = x, y, z, 0; i1 = colour, gain; i2 = kind, period, phase, thr;
// i3 = day gain, flash elevation, its spread, 0). c_p = (sun elevation, dk, ek, moon), c_q = (spot, glint, 0, 0).
shader_type spatial;
render_mode shading_model_unlit, blend_add, cull_disabled, depth_draw_never, fog_disabled;

#define REC_W 1024
#include "res://Shaders/lib/CityLights.shaderinc"

varying vec2 v_uv;
varying vec4 v_col;

void vertex()
{
    int b = int(VERTEX.x + 0.5) * 16;
    vec2 corner = vec2(VERTEX.y, VERTEX.z) * 2.0 - 1.0;
    vec4 i0 = rec4(b), i1 = rec4(b + 4), i2 = rec4(b + 8), i3 = rec4(b + 12);
    vec3 P = vec3(i0.x, i0.y - C_DECK, i0.z);
    vec4 c = cproj(PROJECTION_MATRIX * VIEW_MATRIX, CAMERA_POSITION_WORLD, P);
    vec3 d = normalize(P);
    float dist = length(P.xz);
    float tm = skyTime();
    float e = c_p.x;
    float kind = i2.x;
    float cyc = fract(tm / i2.y + i2.z);
    float bb = 1.0;
    vec3 tint = i1.rgb;
    float gain = i1.w * (1.0 + (i3.x - 1.0) * c_p.y);
    if (kind < 0.5) { bb = smoothstep(0.0, 0.12, cyc) * sstep(0.62, 0.42, cyc); }                      // a filament swelling and dying
    else if (kind < 1.5) { bb = exp(-sq((cyc - 0.04) / 0.02)) + exp(-sq((cyc - 0.16) / 0.02)); }      // a strobe: two flashes
    else if (kind < 2.5) { bb = 0.85 + 0.15 * sin(tm * 2.3 + i2.z * 40.0); }                          // a lamp that stays on
    else
    {
        // the sun in a pane of glass
        bb = exp(-sq((e + 0.012 * sin(tm * 0.4 + i2.z * 6.2832) - i3.y) / i3.z))
           * (0.55 + 0.45 * sin(tm * (3.0 + 4.0 * i2.z) + i2.z * 60.0) * sin(tm * 1.7 + i2.z * 23.0));
        tint = u_sunCol.rgb * (1.0 - c_p.w);
        gain = i1.w * c_q.y;
    }
    // the air between trembles
    bb *= 1.0 + 0.10 * sin(tm * (5.0 + 3.0 * i2.z) + i2.z * 90.0) * sin(tm * 3.1 + i2.z * 33.0);
    vec2 feet = cityFeet(d, dist, i0.y);
    float amt = bb * gain * sstep(i2.w + 0.004, i2.w - 0.004, e) * feet.x * (1.0 - feet.y) * exp(-dist / 15000.0)
              * step(dist - 45.0, cityZ(cityUV(d))) * c_q.x * c_p.z;
    // a point of light is as wide as the air and the lens make it: a core a little over a pixel across (never under
    // 0.6 mrad), and a faint halo
    float sg = max(0.62, 0.0006 / pixAng());
    if (amt < 0.0005 || c.w < 1.0)
    {
        POSITION = vec4(2.0, 2.0, 2.0, 1.0);
    }
    else
    {
        POSITION = vec4(c.xy + corner * (sg * 6.0 * 2.0) * u_res.zw * c.w, c.w * farZ(PROJECTION_MATRIX), c.w);
    }
    v_uv = corner * 6.0;
    v_col = vec4(tint * (amt * pow(0.62 / sg, 1.2)), 0.0);
}

void fragment()
{
    float r2 = dot(v_uv, v_uv);
    ALBEDO = mix(v_col.rgb, vec3(luma(v_col.rgb)), c_q.z) * (exp(-r2) + 0.06 * exp(-r2 / 9.0));
}
