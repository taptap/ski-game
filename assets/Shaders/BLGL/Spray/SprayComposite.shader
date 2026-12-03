// The accumulated optical depth of the thrown snow, lit as a snow cloud (Cold Smoke src/10_spray.js SPRAY_COMP_FS).
// One full-screen quad in the alpha pass (renderorder 220: after the snow veil / shafts / wind, before the grains):
// depth-aware 2x2 upsample of the half-resolution buffer, soft knee, world-anchored tearing noise, specks, the cap
// round the skier, the night's erosion, relief from the near-face depth, then the four light terms (single scattering
// veil, white body, multiple scattering, sky / ground) and the headlamp; the night replaces them with moon wisps,
// lamp and town light. Output (col, T) through premultiplied alpha = the original's 'trans' (dst = col + dst * T).
// shading_model_particle_unlit keeps a material that reads the depth in the alpha pass (engine-depth-bug.md).
shader_type spatial;
render_mode shading_model_particle_unlit, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://Shaders/BLGL/Spray/SprayLib.shaderinc"

uniform highp sampler2D spray_acc : filter_linear, repeat_disable;
uniform sampler2D t_noise : filter_linear, repeat_enable;
uniform highp sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec4 u_p = vec4(640.0, 360.0, 1.0, 1.0);   // half-res width, height, bump, tear
uniform vec4 u_q;                                    // xyz origin * 3.1 mod 256, w speck
uniform vec4 u_r = vec4(1.0, 0.0, 0.0, 1.0);        // keyhole, night, moon mix, enabled
uniform vec4 u_c;                                    // city direction (sin az, -cos az)

varying vec4 v_pc;     // the skier's chest in clip space (the cap round the figure)

float tnoise3(vec3 p) {
    vec3 i = floor(p);
    vec3 f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    vec2 uv = (i.xy + vec2(37.0, 17.0) * i.z) + f.xy;
    vec2 rg = textureLod(t_noise, (uv + 0.5) / 256.0, 0.0).rg;
    return mix(rg.x, rg.y, f.z);
}

void vertex() {
    // (the mesh is SprayMesh.model(1): quad 0 and the spare quad 1 that stands in for the second, empty draw range.
    // The spare must be culled like the records' shaders cull it, or the cloud is composited twice: col (1 + T) +
    // dst T^2, a whiter, more opaque cloud than the original's col + dst T)
    POSITION = VERTEX.x > 0.5 ? vec4(2.0, 2.0, 2.0, 1.0) : vec4(VERTEX.yz, 0.5, 1.0);
    v_pc = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(u_player.xyz + vec3(0.0, 0.9, 0.0), 1.0));
}

vec4 accClamped(vec2 uv) {
    vec4 lim = vec4(30000.0);
    return clamp(textureLod(spray_acc, uv, 0.0), -lim, lim);
}

// (col, T): light added and what of the scene behind it shows through
vec4 sprayComposite(vec2 fc, vec2 uv, vec4 pc, vec4 lz) {
    vec4 o = vec4(0.0, 0.0, 0.0, 1.0);
    if (u_r.w < 0.5) { return o; }
    vec4 a = textureLod(spray_acc, uv, 0.0);
    if (a.x < 0.0006) { return o; }
    // depth-aware upsample from half res so the cloud doesn't halo around the skier
    float zf = linDepthFrom(texelFetch(depth_tex, ivec2(fc), 0).r, lz);
    vec2 hp = fc * 0.5 - 0.5;
    vec2 h0 = floor(hp);
    vec2 hf = hp - h0;
    ivec2 mx = ivec2(u_p.xy) - ivec2(1, 1);
    vec4 acc = vec4(0.0);
    float wsum = 0.0;
    for (int j = 0; j < 4; j++) {
        int dx = j & 1;
        int dy = j >> 1;
        ivec2 tc = clamp(ivec2(h0) + ivec2(dx, dy), ivec2(0, 0), mx);
        float zj = linDepthFrom(texelFetch(depth_tex, tc * 2, 0).r, lz);
        float wb = mix(1.0 - hf.x, hf.x, float(dx)) * mix(1.0 - hf.y, hf.y, float(dy));
        float wz = 1.0 / (1.0 + sq((zj - zf) / (0.03 * zf + 0.03)));
        float w = (wb + 0.02) * wz;
        acc += texelFetch(spray_acc, tc, 0) * w;
        wsum += w;
    }
    a = clamp(acc / max(wsum, 1e-4), vec4(-30000.0), vec4(30000.0));
    if (a.x < 0.0005) { return o; }
    // (a soft knee, not a threshold: seen against the sun the faintest veil is bright)
    a.x = a.x * a.x / (a.x + 0.01);
    float vis = sat(a.y / max(a.w, 1e-7));
    float zr = a.z / max(a.w, 1e-7);
    float zm = zr + u_dof.x;
    vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    vec3 d = normalize(screenRayO(ndc));
    vec3 L = sunO();
    float mu = dot(d, L);
    // --- powder is not smoke: it tears into veils and strands (a noise field anchored in the world, sinking with the
    // snow, read on the cloud's near face), and where it is thin it breaks up into single winking specks
    float tm = u_camPosO.w;
    vec3 wnd = windO();
    vec3 P1 = u_camPosO.xyz + d * (zm / max(dot(d, u_camF.xyz), 0.2));
    vec3 wq0 = P1 * 2.3 + u_q.xyz + vec3(-wnd.x, 0.9, -wnd.z) * (tm * 0.9 - 256.0 * floor(tm * 0.9 / 256.0));
    vec3 wwp = vec3(tnoise3(wq0 * 0.37 + vec3(3.1, 0.0, 1.7)), tnoise3(wq0 * 0.37 + vec3(8.3, 5.2, 0.4)), tnoise3(wq0 * 0.37 + vec3(1.9, 9.6, 6.1))) - 0.5;
    vec3 wq = wq0 + wwp * 2.4;
    float w1 = tnoise3(wq);
    float w2 = tnoise3(wq * 2.9 + vec3(7.3, 1.9, 4.4));
    float w3 = tnoise3(wq * vec3(7.1, 2.3, 7.1) + vec3(2.1, 8.4, 5.7));
    float wn = w1 * 0.50 + w2 * 0.30 + w3 * 0.20;
    float thin = 1.0 - smoothstep(0.25, 2.6, a.x);
    // (what hangs within a few strides of the lens is far out of focus: no strands and no specks there)
    float sharp = smoothstep(1.8, 3.4, zm);
    float tau = a.x * mix(1.0, (0.35 + 1.3 * smoothstep(0.25, 0.75, wn)), (0.12 + 0.45 * thin) * u_p.w * sharp);
    float gs = 1170.0 / u_res.y;
    vec2 gp = fc * (gs / 1.35);
    float s1 = textureLod(t_noise, (gp + vec2(tm * 11.0, -tm * 37.0)) / 256.0, 0.0).x;
    float s2 = textureLod(t_noise, (gp * 0.57 + vec2(-tm * 6.0, -tm * 17.0)) / 256.0 + vec2(0.37, 0.61), 0.0).z;
    float spk = s1 * s2 * 4.0;
    tau *= mix(1.0, spk, 0.34 * (1.0 - smoothstep(0.08, 1.3, tau)) * u_q.w * sharp * u_r.y);
    // the figure is never lost in it: round the skier the cloud in front is only ever so thick
    {
        vec2 dp = (ndc - pc.xy / max(pc.w, 0.1)) * vec2(u_camU.w, 0.8);
        float hole = (1.0 - smoothstep(0.20, 0.62, length(dp))) * step(0.1, pc.w) * (1.0 - smoothstep(-0.5, 0.3, zr)) * u_r.x;
        float cap = mix(40.0, mix(1.05, 0.6, u_r.y), hole);
        tau = cap * (1.0 - exp(-tau / cap));
    }
    // by night it is grains in a beam, not a sheet: the edge eaten away from outside in by a lumpy mask
    if (u_r.y > 0.0) {
        float ra = w1 * 6.2832;
        float cs = 0.0;
        float cw = 0.0;
        float ax = u_p.y / u_p.x;
        float rs = (6.0 + 5.0 * w2) / u_p.y;
        float rw = 0.035 + 0.035 * w3;
        for (int j = 0; j < 8; j++) {
            float an = ra + float(j) * 0.7854;
            vec2 dv = vec2(cos(an) * ax, sin(an));
            cs += 1.0 - exp(-1.5 * textureLod(spray_acc, uv + dv * (rs * (1.0 + 0.6 * float(j & 1))), 0.0).x);
            cw += 1.0 - exp(-1.2 * textureLod(spray_acc, uv + vec2(0.0, -0.7 * rw) + dv * rw, 0.0).x);
        }
        float cov = min(cs / 8.0, 0.25 + cw / 8.0);
        float em = smoothstep(0.50, 1.0, cov + (wn - 0.5) * 0.6);
        float tuft = mix(0.25, 1.6, smoothstep(0.30, 0.66, wn)) * mix(0.55, 1.35, smoothstep(0.35, 0.75, w3));
        float grit = mix(1.0, spk, 0.45);
        float tq = min(tau * em * tuft * grit, 0.05 + 4.0 * em * em);
        tau = mix(tau, tq, u_r.y);
    }
    if (tau < 0.00002) { return o; }
    float T = exp(-tau);
    // --- a little relief: the slope of the cloud's near face gives a normal
    vec2 e = 2.5 / u_p.xy;
    vec4 x0 = accClamped(uv - vec2(e.x, 0.0));
    vec4 x1 = accClamped(uv + vec2(e.x, 0.0));
    vec4 y0 = accClamped(uv - vec2(0.0, e.y));
    vec4 y1 = accClamped(uv + vec2(0.0, e.y));
    float zx0 = mix(zr, x0.z / max(x0.w, 1e-7), sat(x0.x * 3.0));
    float zx1 = mix(zr, x1.z / max(x1.w, 1e-7), sat(x1.x * 3.0));
    float zy0 = mix(zr, y0.z / max(y0.w, 1e-7), sat(y0.x * 3.0));
    float zy1 = mix(zr, y1.z / max(y1.w, 1e-7), sat(y1.x * 3.0));
    vec2 mpu = vec2(2.0 * zm * u_camR.w * u_camU.w, 2.0 * zm * u_camR.w);
    vec2 gr = vec2(zx1 - zx0, zy1 - zy0) / (2.0 * e * mpu) * u_p.z;
    gr = (gr + vec2(w2 - 0.5, w1 - 0.5) * 0.9) * sharp;
    float body = smoothstep(0.25, 1.8, tau);
    gr *= mix(body * smoothstep(5.0, 14.0, zm) + 0.15, 1.0, u_r.y);
    float gl = length(gr);
    gr = gr * (min(gl, 3.0) / max(gl, 1e-4));
    vec3 nv = normalize(vec3(gr.x, -gr.y, 1.0));
    vec3 Nw = u_camR.xyz * nv.x + u_camU.xyz * nv.y - u_camF.xyz * nv.z;
    float ndl = dot(Nw, L);
    vec3 sun = u_sunCol.rgb * vis;
    // (1) the veil: light scattered once on its way through. Thin and against the sun = blazing
    float wbk = sq(sat(mu));
    float wfr = sq(sat(-mu));
    float wsd = 1.0 - wbk - wfr;
    float S1 = wbk * tau * T + (wsd * (1.0 - T) + wfr * 0.5 * (1.0 - T * T)) * 0.5;
    float ph = (0.50 * hg(mu, 0.86) + 0.38 * hg(mu, 0.40) + 0.12 * hg(mu, -0.30)) * 12.566;
    vec3 col = sun * ph * S1 * 1.1;
    // (2) the body: where it is thick, a white solid with a lit side and a shaded side
    float wrapD = mix(0.92, pow(sat((ndl + 0.45) / 1.45), 1.25), body * smoothstep(5.0, 14.0, zm));
    vec3 sunN = mix(sun, vec3(luma(sun)), 0.3);
    col += sunN * (1.0 - T) * 0.95 * wrapD * mix(0.70, 1.0, body);
    // (3) light scattered again (Wrenninge's octaves): a backlit core stays a soft grey, the shaded side sky-blue
    float ph2 = (0.5 * hg(mu, 0.43) + 0.5 * hg(mu, 0.20)) * 12.566;
    float ph3 = (0.5 * hg(mu, 0.21) + 0.5 * hg(mu, 0.10)) * 12.566;
    vec3 skyT = u_ambSky.rgb / max(luma(u_ambSky.rgb), 1e-5);
    vec3 msC = mix(u_sunCol.rgb, vec3(luma(u_sunCol.rgb)), 0.3) * mix(vec3(1.0), mix(vec3(1.0), skyT, 0.6), 1.0 - vis);
    col += msC * ((1.0 - T) * (0.50 * mix(ph2, 1.2, body) * pow(vis, 0.5) + 0.30 * mix(ph3, 1.2, body) * pow(vis, 0.25)));
    // (4) the sky: from above blue, from below the white of the snow under it
    float up = Nw.y * 0.5 + 0.5;
    float occ = mix(1.0, 0.72, body);
    vec3 amb = (u_ambSky.rgb * (1.9 + 1.3 * up) + (u_ambGnd.rgb * 0.8 + u_sunCol.rgb * 0.035) * (1.0 - 0.6 * up)) * occ;
    col += amb * (1.0 - T);
    float deep = pow(vis, 0.35);
    float wrapN = pow(sat((ndl + 0.45) / 1.45), 1.25);
    // (and whatever of it hangs in the beam of the headlamp)
    if (u_lamp.w > 0.0) { col += lampLightO(P1) * ((1.0 - T) * 0.55); }
    float To = T;
    // ---- by night: moon wisps, the lamp's glow and glints, a trace of the town; it absorbs at most a tenth
    if (u_r.y > 0.0) {
        float tn = tau * mix(0.55, 0.75, u_r.z);
        float Tn = exp(-tn);
        vec3 moon = u_sunCol.rgb * vec3(0.56, 0.78, 1.16) * (vis * mix(1.0, 2.1, u_r.z));
        float S1n = wbk * tn * Tn + (wsd * (1.0 - Tn) + wfr * 0.5 * (1.0 - Tn * Tn)) * 0.5;
        float wisp = smoothstep(0.42, 0.78, wn) * smoothstep(0.30, 0.70, w3);
        vec3 cn = moon * ((min(ph, 1.4) * S1n * 0.8 + (1.0 - Tn) * mix(0.16, 0.55 * wrapN, smoothstep(0.25, 1.8, tn))) * (0.30 + 1.40 * wisp));
        vec3 ambN = u_ambSky.rgb * (1.1 + 0.6 * up) + u_ambGnd.rgb * 0.95;
        cn += (mix(ambN, vec3(luma(ambN)), 0.6) * 0.18 + moon * (0.05 * deep)) * ((1.0 - Tn) * (0.25 + 0.75 * wisp));
        cn += vec3(1.0, 0.50, 0.42) * (0.0045 * u_skyP.z * (0.35 + 0.65 * sq(sat(dot(d.xz, u_c.xy)))) * (1.0 - Tn));
        if (u_lamp.w > 0.0) {
            vec3 lpO = oE(u_lamp.xyz);
            vec3 dl = P1 - lpO;
            float r2 = dot(dl, dl);
            float cl = dot(dl, oE(u_lampDir.xyz)) / sqrt(max(r2, 1e-4));
            vec3 El = lampLightO(P1) + vec3(1.0, 0.85, 0.64) * (u_lamp.w * 0.004 * smoothstep(-0.6, 0.3, cl) / (r2 + 6.0));
            float ml = dot(d, -dl) / sqrt(max(r2, 1e-4));
            float phl = min((0.50 * hg(ml, 0.86) + 0.38 * hg(ml, 0.40) + 0.12 * hg(ml, -0.30)) * 12.566, 3.5);
            float glit = smoothstep(0.70, 1.0, s1) * smoothstep(0.40, 1.0, s2) * 14.0 * max(sharp, 0.6) * (1.0 - 0.6 * smoothstep(0.6, 2.5, tau));
            float tl = mix(0.15, 1.6, smoothstep(0.30, 0.70, wn));
            cn += El * ((phl * tau * T + (1.0 - T) * mix(0.30, 0.60, sat(0.5 - 0.5 * ml))) * (tl + glit));
        }
        col = mix(col, cn, u_r.y);
        To = mix(T, 1.0 - 0.10 * (1.0 - Tn), u_r.y);
    }
    o = vec4(col, To);
    return o;
}

void fragment() {
    vec4 lz = linDepthCoef(INV_PROJECTION_MATRIX * vec4(0.0, 0.0, 0.0, 1.0), INV_PROJECTION_MATRIX * vec4(0.0, 0.0, 1.0, 1.0));
    vec4 o = sprayComposite(FRAGCOORD.xy, SCREEN_UV, v_pc, lz);
    ALBEDO = max(o.rgb, vec3(0.0));
    ALPHA = 1.0 - o.a;
}
