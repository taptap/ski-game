// The crystals in thrown snow (Cold Smoke src/10b_grains.js CRYSTAL_VS + glintShade): tiny tumbling plates flying in
// closed form, drawn as screen-space capsules; mostly a faint forward-scattered point, now and then a flash (a chance
// event per slice of time spanning two or three frames), a white speck in the sun, hidden by the cloud in front of
// them (the spray's camera accumulation). Additive. Alpha pass, renderorder 230.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D recs : filter_nearest, repeat_disable;
uniform highp sampler2D spray_acc : filter_nearest, repeat_disable;
uniform vec4 u_cp = vec4(0.16, 70.0, 1.0, 0.5);     // flashP, flashK, sun share, shutter
uniform vec4 u_cq = vec4(639.0, 359.0, 0.05, 9.0);  // half-res max x, y, glowK, lampK
uniform vec4 u_cr = vec4(0.6, 0.25, 0.75, 49152.0); // occK, gritK, rmin px, ring size
uniform vec4 u_ce = vec4(1.0, 0.0, 0.0, 0.0);       // enabled

varying vec2 v_uv;
varying vec4 v_shp;
varying vec4 v_col;

void vertex() {
    GlintV g = glintCull();
    int idx = int(VERTEX.x + 0.5);
    if (float(idx) < u_cr.w && u_ce.x > 0.5) {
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
            float seed = a1.w;
            float vs = a2.y;
            Fly fy = snowFly(a0.xyz, a1.xyz, t, a2.x, 0.55, vs, 0.95);
            vec3 pos = fy.pos;
            vec3 vel = fy.vel;
            // a plate does not settle straight down: once its throw is spent it rocks and glides to and fro
            float fq = 5.0 + 6.0 * fract(seed * 23.17);
            float fa = (0.02 + 0.05 * fract(seed * 5.71)) * smoothstep(0.15, 0.9, t);
            float ph = seed * 61.3 + t * fq;
            pos += vec3(cos(ph), 0.0, sin(ph * 0.77)) * fa;
            vel += vec3(-sin(ph), 0.0, 0.77 * cos(ph * 0.77)) * (fa * fq);
            if (pos.y > groundH(pos) + 0.01) {
                vec3 rel = pos - u_camPosO.xyz;
                float zv = dot(rel, u_camF.xyz);
                float lf = t / life;
                float fade = smoothstep(0.0, 0.05, t) * (1.0 - smoothstep(0.6, 1.0, lf)) * smoothstep(0.3, 0.9, zv) * a2.w;
                if (fade > 0.002) {
                    // (never smaller than about a pixel: a point of light between pixels would only flicker)
                    g = glintQuad(corner, pos, vel, seed, 1.0, 1.0, u_cr.z, u_cp.w, vp, pvp);
                    if (g.shp.y > 0.0) {
                        vec3 V = -rel / max(length(rel), 1e-3);
                        vec3 L = sunO();
                        float mu = dot(-V, L);
                        // seen through the cloud: inside the thick heart of a curtain no crystal shows
                        vec4 cp = vp * vec4(oE(pos), 1.0);
                        vec2 ndc = cp.xy / cp.w;
                        ivec2 hp = clamp(ivec2((vec2(ndc.x, -ndc.y) * 0.5 + 0.5) * u_res.xy * 0.5), ivec2(0, 0), ivec2(u_cq.xy));
                        vec4 oc = clamp(texelFetch(spray_acc, hp, 0), vec4(-30000.0), vec4(30000.0));
                        float Tv = 1.0;
                        if (oc.x > 0.001 && oc.w > 1e-7) {
                            float zn = oc.z / oc.w + u_dof.x;
                            Tv = exp(-u_cr.x * oc.x * smoothstep(zn - 0.4, zn + 1.2, zv));
                        }
                        // the sun reaching it: through the terrain, the trees, the skier, and the cloud on the sun's side
                        float ts = sprayTau(pos, 0.1);
                        float vis = spraySunVis(pos, 0.0015) * (0.58 * exp(-0.85 * ts) + 0.42 * exp(-0.16 * ts));
                        // the flash: a chance event drawn afresh in every slice of time a crystal takes to turn a few degrees
                        float tm = u_camPosO.w;
                        float sr = 14.0 + 22.0 * fract(seed * 7.31);
                        float sl = tm * sr + seed * 917.0;
                        float k = floor(sl);
                        float fr = sl - k;
                        uint hs = pcg(uint(seed * 16777215.0) ^ pcg(uint(k)));
                        float h1 = u2f(hs);
                        float h2 = u2f(pcg(hs + 7u));
                        float h3 = u2f(pcg(hs + 13u));
                        float back = smoothstep(-0.1, 0.92, mu);
                        float pf = u_cp.x * (0.33 + 0.67 * back);
                        float env = sin(3.14159 * fr);
                        vec3 Hh = normalize(V + L + vec3(0.0, 1e-4, 0.0));
                        float fres = 0.04 + 0.96 * pow(1.0 - sat(dot(Hh, L)), 5.0);
                        // (most flashes are a glint; a few blaze)
                        float str = 0.3 + 0.7 * h2 * h2;
                        float e = 0.0;
                        float fl = 0.0;
                        if (h1 < pf) { fl = str * env; e = u_cp.y * fl * (0.25 + 1.2 * fres + 1.5 * back); }
                        // between flashes: what a crystal scatters forward; and a speck of white lit on the sun's side
                        e += u_cq.z * min(hg(mu, 0.8) * 12.566, 12.0) * (0.3 + 0.7 * fract(seed * 3.37));
                        e += u_cr.y * (0.4 + 1.2 * fract(seed * 5.13)) * (0.45 + 0.55 * sat(-mu * 0.5 + 0.5));
                        vec3 gc = u_sunCol.rgb * (e * vis * u_cp.z);
                        // the headlamp: crystals in its beam flash back at it
                        if (u_lamp.w > 0.0) {
                            vec3 ll = lampLightO(pos);
                            if (ll.x > 0.00002) {
                                float el = 0.10;
                                if (h3 < u_cp.x * 0.9) { el += u_cq.w * str * env; fl = max(fl, str * env); }
                                gc += ll * el;
                            }
                        }
                        // the same light spread over the footprint it is drawn on
                        float sc = max(u_res.y / 1170.0, 0.75);
                        float area = 3.14159 * g.shp.y * g.shp.y + 4.0 * g.shp.y * g.shp.x;
                        float kA = (3.14159 * 0.85 * 0.85 * sc * sc) / pow(area, 0.78);
                        vec3 hue = mix(vec3(1.0, 0.86, 0.62), vec3(0.62, 0.86, 1.0), fract(seed * 11.0));
                        gc *= mix(vec3(1.0), hue, 0.22 * sat(fl * 3.0)) * (kA * Tv * fade);
                        if (max(gc.r, max(gc.g, gc.b)) < 2e-5) { g = glintCull(); } else { g.col = vec4(gc, fl); }
                    }
                }
            }
        }
    }
    POSITION = g.clip;
    v_uv = g.uv;
    v_shp = g.shp;
    v_col = g.col;
}

void fragment() {
    vec4 c = glintShade(v_uv, v_shp, v_col);
    ALBEDO = c.rgb;
    ALPHA = 0.0;
}
