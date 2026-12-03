// Ski tracks: one level of a map's mip chain from the level above (2 x 2 box, as gl.generateMipmap on a power-of-two
// texture), over the box that changed (toroidal: wrapped into the level). Lua: scripts/terrain/Tracks.lua.
shader_type compute;
workgroup_size(8, 8, 1);

uniform readonly image2D src : format_rgba16f;
uniform writeonly image2D dst : format_rgba16f;
uniform vec4 u_box;    // xy first texel of the box at the target level (unwrapped), zw its size

void compute()
{
    if (float(GLOBAL_INVOCATION_ID.x) < u_box.z && float(GLOBAL_INVOCATION_ID.y) < u_box.w)
    {
        ivec2 n = imageSize(dst);
        ivec2 t = (ivec2(u_box.xy) + ivec2(GLOBAL_INVOCATION_ID.xy)) & (n - ivec2(1));
        ivec2 s = t * 2;
        vec4 sum = imageLoad(src, s) + imageLoad(src, s + ivec2(1, 0)) + imageLoad(src, s + ivec2(0, 1)) + imageLoad(src, s + ivec2(1, 1));
        imageStore(dst, t, sum * 0.25);
    }
}
