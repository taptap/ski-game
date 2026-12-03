// Ski tracks: the original's TRACK_WIPE_FS as a kernel over a whole map (or its light): every texel further than
// 'keep' metres from the skier (the short way round the tile) gets the clear value; nearer ones are left as they are.
// keep 0 clears the map. Lua: scripts/terrain/Tracks.lua.
shader_type compute;
workgroup_size(8, 8, 1);

uniform writeonly image2D dst : format_rgba16f;
uniform vec4 u_w;      // xy the skier's place in the tile (fract(x / span), fract(z / span)), z span (m), w keep (m)
uniform vec4 u_c;      // the clear value

void compute()
{
    ivec2 t = ivec2(GLOBAL_INVOCATION_ID.xy);
    vec2 uv = (vec2(t) + 0.5) / 1024.0;
    vec2 d = (fract(uv - u_w.xy + 0.5) - 0.5) * u_w.z;
    if (dot(d, d) >= u_w.w * u_w.w)
    {
        imageStore(dst, t, u_c);
    }
}
