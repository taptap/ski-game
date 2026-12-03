// The grains of thrown snow (Cold Smoke src/10_spray.js GRAIN_VS + the sprayGrain fragment): every record a crystal or
// a crumb flying in closed form (snowFly), drawn as a screen-space capsule with shutter streak and lens blur
// (glintQuad), its flash added and its small white body laid over the scene. Output through premultiplied alpha =
// the original's 'trans' blend. Alpha pass, renderorder 225 (after the spray composite).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D recs : filter_nearest, repeat_disable;
uniform vec4 u_gp = vec4(1.0, 4.0, 0.0, 0.0);    // crumb, grain shutter, night, moon mix
uniform vec4 u_ge = vec4(1.0, 16384.0, 0.0, 0.0); // enabled, ring size

varying vec2 v_uv;
varying vec4 v_shp;
varying vec4 v_col;
varying vec4 v_cc;

void vertex() {
    GlintV g = glintCull();
    vec4 cc = vec4(0.0);
    int idx = int(VERTEX.x + 0.5);
    if (float(idx) < u_ge.y && u_ge.x > 0.5) {
        vec4 a0 = recFetch(recs, idx, 0, 3);
        vec4 a1 = recFetch(recs, idx, 1, 3);
        vec4 a2 = recFetch(recs, idx, 2, 3);
        a0.xyz += u_recOff.xyz;
        float t = u_camPosO.w - a0.w;
        float life = a2.z;
        if (t > 0.0 && t < life) {
            mat4 vp = PROJECTION_MATRIX * VIEW_MATRIX;
            mat4 pvp = PROJECTION_MATRIX * u_prevView;
            vec2 corner = VERTEX.yz;
            // (a2 = how far the air lets its throw carry, the speed it falls at in the end, life, light)
            float seed = a1.w;
            float vs = a2.y;
            float wk = sat(1.2 - vs * 0.25);
            Fly fy = snowFly(a0.xyz, a1.xyz, t, a2.x, 0.65 + 0.2 * vs, vs, wk);
            vec3 pos = fy.pos;
            vec3 vel = fy.vel;
            // flutter of the light flakes
            float fl = wk * smoothstep(0.2, 1.5, t) * 0.10;
            pos += fl * vec3(sin(seed * 191.7 + t * 3.1), 0.5 * sin(seed * 77.3 + t * 2.3), cos(seed * 131.1 + t * 2.7));
            if (pos.y > groundH(pos) + 0.015) {
                float lf = t / life;
                // (right at the lens they would be discs and bars across the picture: they thin out before that)
                float zv = max(dot(pos - u_camPosO.xyz, u_camF.xyz), 0.3);
                float fade = smoothstep(0.0, 0.02, t) * (1.0 - lf * lf * lf) * smoothstep(0.7, 2.6, zv);
                float power = a2.w * fade;
                float ts = sprayTau(pos, 0.1);
                float visC = 0.58 * exp(-0.85 * ts) + 0.42 * exp(-0.16 * ts);
                float vis = spraySunVis(pos, 0.0015) * visC;
                // every one of them a crumb with a size of its own (most a few millimetres, a few a hazelnut)
                float rc = (0.0032 + 0.011 * pow(fract(seed * 7.77), 3.0)) * (0.5 * u_res.y / u_camR.w) / zv;
                // (by night the moon's sparks are fewer and fainter, the lamp's flashes carry it)
                float nt = u_gp.z;
                float pm = mix(1.0, 2.2, nt);
                g = glintQuad(corner, pos, vel, seed, power * pm, vis * mix(1.0, mix(0.40, 0.80, u_gp.w) / 2.2, nt),
                              min(rc, 0.006 * u_res.y), u_gp.y, vp, pvp);
                float foot = 3.14159 * g.shp.y * g.shp.y + 4.0 * g.shp.y * g.shp.x;
                // (one down in the shade of the cloud is lost in it; the ones within a few strides of the lens are a blur)
                cc = vec4(u_sunCol.rgb * (0.08 + 0.66 * vis) + u_ambSky.rgb * 1.5,
                          min(1.0, 3.14159 * rc * rc / max(foot, 1e-3)) * 0.92 * fade * smoothstep(0.30, 0.85, vis) * smoothstep(2.4, 5.2, zv) * u_gp.x);
                // (by night a crumb is as cold and faint as the veil it flies in, unless the lamp has it)
                if (nt > 0.0) {
                    vec3 ll = lampLightO(pos);
                    vec3 cn = u_sunCol.rgb * vec3(0.56, 0.78, 1.16) * ((0.05 + 0.36 * vis) * mix(1.0, 2.1, u_gp.w))
                              + (u_ambSky.rgb * 1.3 + u_ambGnd.rgb * 0.6) * 0.3 + ll * 1.2;
                    float an = min(1.0, 3.14159 * rc * rc / max(foot, 1e-3)) * 0.92 * fade * max(smoothstep(0.30, 0.85, vis), sat(ll.x * 6.0))
                               * smoothstep(2.4, 5.2, zv) * u_gp.x;
                    cc = mix(cc, vec4(cn, an), nt);
                }
            }
        }
    }
    POSITION = g.clip;
    v_uv = g.uv;
    v_shp = g.shp;
    v_col = g.col;
    v_cc = cc;
}

void fragment() {
    vec4 gl = glintShade(v_uv, v_shp, v_col);
    // the crumb itself: a small white body over whatever is behind it (its flash is light, and is added)
    float d = length(vec2(max(abs(v_uv.x) - v_shp.x, 0.0), v_uv.y));
    float r = v_shp.y;
    // out of focus a body is its own outline spread over the lens disc: a soft core that thins to nothing
    float cz = v_shp.z;
    float rt = sqrt(max(1.0 - cz * cz, 0.0));
    float rho = max(rt - cz, 0.0) / max(rt + cz, 1e-3);
    float a = sstep(r, min(r * rho, r - max(1.0, r * 0.3)), d) * min(1.0, v_cc.a / (0.3 + 0.7 * rho * rho));
    // (by night a crumb is light, not pepper: it takes little of what is behind it)
    ALBEDO = gl.rgb + v_cc.rgb * a;
    ALPHA = a * mix(1.0, 0.15, u_gp.z);
}
