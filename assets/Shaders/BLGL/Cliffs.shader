// The red-rock massifs of 丹崖谷: port of Cold Smoke src/14c_cliffs.js rrMountainMassif (fragment L298-407) and its
// shadow pipeline rrMountainShadow (cull none: set by scripts/terrain/Cliffs.lua on the material).
// Model data (tools/bake/bake_cliffs.js): POSITION / NORMAL in the engine frame, TEXCOORD0 = (ao, part tint); the
// node carries the original's makeMat (turn, uniform scale, foot). Everything below works in the ORIGINAL render
// frame (z uphill) as the original did: wp = (VERTEX.x, VERTEX.y, -VERTEX.z), world = wp + u_origin.
//
// Lighting split for the engine's sun (the shadow map's share comes as ATTENUATION in light()):
//   original  col = alb * (sunCol * directK * sh + amb) + sunCol * spec * sh,  sh = map x cloud x mix(microSh, 1, snow)
//   here      EMISSION = alb * amb;  ALBEDO = (alb * directK + spec) * mix(microSh, 1, snow) * cloud;
//             light(): DIFFUSE_LIGHT += u_sunCol * ALBEDO * ATTENUATION
// Haze: the original's own (1 - exp(-d * 0.00018)) x 0.35 toward a fixed colour, not applyFog -> FOG output.
shader_type spatial;
render_mode ambient_light_disabled;

#include "res://Shaders/lib/TerrainAtmo.shaderinc"

// the original's Tex.detail (512^2 fbm: RG slopes, B height, A white noise) and Tex.snowFine, trilinear, repeat
uniform sampler2D tDetail : filter_linear_mipmap, repeat_enable;
uniform sampler2D tSnowF : filter_linear_mipmap, repeat_enable;

// True-meter sandstone micro-relief: 1.9 m sedimentary beds, 3.8 / 1.9 m vertical fissures, chipped planes, grit.
// Returns (height, crevice AO, ledge top).
vec3 rockDetail(vec3 p, float dist)
{
    float u1 = p.x * 0.866 + p.z * 0.500;
    float u2 = p.z * 0.866 - p.x * 0.500;
    float macroN = texture(tDetail, vec2(u1 / 28.0 + 0.13, p.y / 16.0)).z;
    float wyW = p.y + (macroN - 0.5) * 1.6;
    float bedP = wyW / 1.9;
    float bedId = floor(bedP);
    float bedF = bedP - bedId;
    float bedStep = smoothstep(0.0, 0.16, bedF) * (1.0 - 0.25 * smoothstep(0.80, 1.0, bedF));
    float bedDepth = 0.52 + 0.48 * fract(sin(bedId * 19.31 + 2.7) * 43758.5453);
    float jShift = fract(sin(bedId * 73.17 + 1.1) * 43758.5453) * 0.65;
    float j1 = abs(fract((u1 + u2 * 0.22) / 3.8 + jShift + (macroN - 0.5) * 0.15) - 0.5) * 2.0;
    float j2 = abs(fract((u2 - u1 * 0.22) / 1.9 - jShift * 0.7) - 0.5) * 2.0;
    float vJoint = smoothstep(0.015, 0.12, j1) * (0.68 + 0.32 * smoothstep(0.015, 0.11, j2));
    float cA = texture(tDetail, vec2(u1 / 4.2 + 0.37, wyW / 3.4 + 0.19)).z;
    float cB = texture(tDetail, vec2(u2 / 1.8 + 0.61, wyW / 1.5 + 0.53)).z;
    float ridgeA = 1.0 - abs(cA * 2.0 - 1.0);
    float ridgeB = 1.0 - abs(cB * 2.0 - 1.0);
    float nearF = smoothstep(110.0, 8.0, dist);
    float grit = texture(tSnowF, vec2(u1 / 0.85 + 0.17, wyW / 0.75 + 0.41)).z;
    float h = (bedStep * 0.70 * bedDepth + ridgeA * 0.45 + ridgeB * 0.22 + (grit - 0.5) * 0.16 * nearF) * (0.34 + 0.66 * vJoint);
    float crevAO = sat((0.40 + 0.60 * smoothstep(0.0, 0.18, bedF)) * (0.34 + 0.66 * vJoint) * (0.68 + 0.32 * ridgeA));
    float ledgeTop = smoothstep(0.78, 0.94, bedF) * smoothstep(0.35, 0.65, bedDepth);
    return vec3(h, crevAO, ledgeTop);
}

void fragment()
{
    if (IN_SHADOW_PASS)
    {
        ALBEDO = vec3(0.0);
    }
    else
    {
        vec3 wp = vec3(VERTEX.x, VERTEX.y, -VERTEX.z);
        vec3 camO = toEngine(CAMERA_POSITION_WORLD);
        vec3 toCam = camO - wp;
        float dist = length(toCam);
        vec3 V = toCam / max(dist, 1e-4);
        vec3 L = tSunDir();
        vec3 H = normalize(V + L);
        // (guarded: an interpolated normal through zero would give NaN, which the bloom turns into a black square)
        vec3 n0 = vec3(NORMAL.x, NORMAL.y, -NORMAL.z);
        float nl2 = dot(n0, n0);
        vec3 N0 = nl2 > 1e-12 ? n0 * inversesqrt(nl2) : vec3(0.0, 1.0, 0.0);
        vec3 p3 = wp + u_origin.xyz;
        float wy = p3.y;
        float vAo = UV.x;
        float partTint = UV.y;

        vec3 T = normalize(vec3(-N0.z, 0.0, N0.x + 1e-4));
        vec3 B = normalize(cross(N0, T));

        // finite-difference true-meter micro-normals + 2-tap directional micro self-shadowing
        float eps = clamp(dist * 0.0035, 0.05, 0.38);
        vec3 r0 = rockDetail(p3, dist);
        vec3 rT = rockDetail(p3 + T * eps, dist);
        vec3 rB = rockDetail(p3 + B * eps, dist);
        float dT = (rT.x - r0.x) / eps;
        float dB = (rB.x - r0.x) / eps;
        vec3 Nrock = normalize(N0 - T * clamp(dT * 0.95, -1.8, 1.8) - B * clamp(dB * 0.95, -1.8, 1.8));

        float lT = dot(L, T);
        float lB = dot(L, B);
        float lN = max(dot(L, N0), 0.12);
        vec3 sDir = T * lT + B * lB;
        float s1 = rockDetail(p3 + sDir * 0.35, dist).x - r0.x - lN * 0.30;
        float s2 = rockDetail(p3 + sDir * 0.90, dist).x - r0.x - lN * 0.75;
        float microSh = 1.0 - 0.68 * sat(max(s1 * 1.8, s2 * 1.2));

        float u1 = p3.x * 0.866 + p3.z * 0.500;
        vec4 sVar = texture(tDetail, vec2(u1 / 26.0 + 0.21, wy / 7.5));
        vec4 grit = texture(tSnowF, vec2(u1 / 1.1 + 0.11, wy / 0.9 + 0.37));
        float gritK = smoothstep(115.0, 8.0, dist);

        // luminous matte warm terracotta / apricot-ochre sandstone
        float bandH = sat(sVar.z * 0.55 + r0.x * 0.30);
        vec3 rockCol = mix(vec3(0.50, 0.205, 0.115), vec3(0.90, 0.46, 0.24), bandH) * partTint;
        rockCol = mix(rockCol, vec3(0.95, 0.64, 0.40), smoothstep(0.66, 0.88, sVar.w) * 0.32);
        float edgeWear = smoothstep(0.65, 1.15, r0.x);
        rockCol = mix(rockCol, vec3(0.98, 0.66, 0.44), edgeWear * 0.24);
        float combAO = vAo * (0.42 + 0.58 * r0.y);
        rockCol *= (1.0 + (grit.z - 0.5) * 0.24 * gritK) * (0.42 + 0.58 * combAO);

        // snow lying on upward-facing cut-plane shelves, inter-fin notches and the lips of the strata
        float snowNoise = (sVar.y - 0.5) * 0.18 + (grit.z - 0.5) * 0.08;
        float shelfSnow = smoothstep(0.48, 0.62, N0.y + snowNoise + (vAo - 0.5) * 0.10);
        float strataSnow = smoothstep(0.26, 0.44, Nrock.y) * r0.z * 0.82 * smoothstep(0.02, 0.25, N0.y + 0.14);
        float snowM = sat(max(shelfSnow, strataSnow));

        vec3 Nsnow = normalize(N0 + T * ((grit.x - 0.5) * 0.18 * gritK) + B * ((grit.y - 0.5) * 0.18 * gritK));
        vec3 N = normalize(mix(Nrock, Nsnow, snowM));
        vec3 alb = mix(rockCol, vec3(0.93, 0.955, 0.985), snowM);

        float microK = mix(microSh, 1.0, snowM);
        float ndl = max(dot(N, L), 0.0);
        float wrapSnow = sat((dot(N, L) + 0.12) / 1.12);
        float directK = mix(ndl, wrapSnow, snowM);

        vec3 rockAmb = (u_ambSky.rgb * (0.35 + 1.45 * sat(N.y)) * 0.42 + u_ambGnd.rgb * (0.55 + 0.55 * sat(-N.y)) * 0.48) * (0.42 + 0.58 * combAO)
                     + vec3(0.50, 0.24, 0.17) * (0.55 + 0.45 * u_sunDir.w) * (0.46 + 0.54 * combAO) + tTwiLight(N);
        vec3 snowAmb = u_ambSky.rgb * (1.3 + 0.8 * N.y) + u_ambGnd.rgb * (0.50 - 0.45 * N.y) + tTwiLight(N);
        vec3 amb = mix(rockAmb, snowAmb, snowM);

        float spec = pow(sat(dot(N, H)), mix(9.0, 56.0, snowM)) * mix(0.015 * combAO, 0.24, snowM);
        EMISSION = alb * amb;
        ALBEDO = (alb * directK + vec3(spec)) * (microK * tCloudShade(wp));

        // where the sun's shadow is looked up: the original's shadowAt(wp + N0 * 0.08, 0.0022), its depth bias being
        // 0.0022 of the map's 1..1200 m depth range = 2.64 m toward the light (without it the engine's small bias lets
        // the strata and cut planes shade the sunlit rims of the spires, which the original keeps lit)
        vec3 lookE = VERTEX + vec3(N0.x, N0.y, -N0.z) * 0.08 + u_sunDir.xyz * 2.64;
        LIGHT_VERTEX = (VIEW_MATRIX * vec4(lookE, 1.0)).xyz;

        float dHaze = 1.0 - exp(-dist * 0.00018);
        vec3 hazeCol = mix(vec3(0.54, 0.64, 0.78), vec3(0.76, 0.58, 0.50), 0.25) * (0.35 + 0.65 * u_sunDir.w);
        FOG = vec4(hazeCol, dHaze * 0.35);
    }
}

void light()
{
    if (LIGHT_IS_DIRECTIONAL && !IN_SHADOW_PASS)
    {
        DIFFUSE_LIGHT += u_sunCol.rgb * (ALBEDO * ATTENUATION);
    }
}
