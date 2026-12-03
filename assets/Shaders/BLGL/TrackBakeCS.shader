// Ski tracks: the near map's light (port of 17_tracks.js TRACK_BAKE_VS/FS and TRACK_BAKE_DEP_VS), worked out again
// on the texels the new records' bake quads cover (their stamp plus a margin, and the snow down-sun of it as far as a
// shadow of it can fall). Per texel: R = how far it lies under the edge of the shadow of the snow toward the sun
// (0.5 = on it, +-2 cm), G = how much sky is left, BA = the snow's slopes along world x and z.
// Reads the near map (with its mips, made just before) through tT. Lua: scripts/terrain/Tracks.lua.
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(8, 8, 1);

#include "res://Shaders/lib/Common.shaderinc"
#include "res://Shaders/lib/Tracks.shaderinc"

uniform sampler2D tT : filter_linear_mipmap, repeat_enable;
uniform writeonly image2D dst : format_rgba16f;

bool covered(vec2 uvt)
{
    int nr = int(u_cnt.x);
    int nd = int(u_cnt.y);
    for (int i = 0; i < nr; i++)
    {
        if (trackQuadAt(trkRec(i, 0), trkRec(i, 1), trkRec(i, 4).w + 0.11, 0.25, 0.70, uvt).inside) { return true; }
    }
    for (int j = 0; j < nd; j++)
    {
        vec4 e = trkRec(nr + j, 4);
        if (trackQuadAt(trkRec(nr + j, 0), trkRec(nr + j, 1), e.x + 0.11, e.y + 0.25, 0.70, uvt).inside) { return true; }
    }
    return false;
}

vec4 bake(vec2 uv)
{
    float tx = u_p.x * u_p.y;
    float hx = 0.5 * tx;
    float h0 = textureLod(tT, uv, 0.0).x;
    // the snow here taken with its neighbours (four taps on its corners), and its slopes from the same four
    float ha = textureLod(tT, uv + vec2(hx, hx), 0.0).x;
    float hb = textureLod(tT, uv + vec2(-hx, hx), 0.0).x;
    float hc = textureLod(tT, uv + vec2(hx, -hx), 0.0).x;
    float hd = textureLod(tT, uv + vec2(-hx, -hx), 0.0).x;
    float hs = 0.25 * (ha + hb + hc + hd);
    vec2 sl = vec2((ha + hc) - (hb + hd), (ha + hb) - (hc + hd)) * (0.5 / u_p.y);
    // toward the sun in growing steps; the far ones read blurred levels
    float sdp = -1.0;
    float d = 0.75;
    vec2 st = u_s.xy * tx;
    float rise = u_s.z * u_p.y;
    for (int k = 0; k < 16; k++)
    {
        sdp = max(sdp, textureLod(tT, uv + st * d, clamp(log2(d) - 2.0, 0.0, 3.0)).x - h0 - rise * d);
        d = d * 1.2 + 0.5;
    }
    // the sky: how far this spot lies under the snow round it, over a hand's width and over a foot's
    float cav = max(textureLod(tT, uv, 3.0).x - hs, 0.0) + max(textureLod(tT, uv, 4.5).x - hs, 0.0);
    return vec4(sat(0.5 + sdp * 25.0), 1.0 / (1.0 + 5.0 * cav / (1.0 + 4.0 * cav)), sl.x, sl.y);
}

void compute()
{
    if (float(GLOBAL_INVOCATION_ID.x) < u_box.z && float(GLOBAL_INVOCATION_ID.y) < u_box.w)
    {
        ivec2 t = trkTexel(GLOBAL_INVOCATION_ID);
        vec2 uvt = (vec2(t) + 0.5) / float(TRK_N);
        if (covered(uvt))
        {
            imageStore(dst, t, bake(uvt));
        }
    }
}
