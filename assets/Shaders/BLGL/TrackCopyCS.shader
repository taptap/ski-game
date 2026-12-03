// Ski tracks: writes the box TrackStampCS made (scratch image, box-local) back into the toroidal map (the engine has
// no read-write images, so the press reads the map and writes the scratch, and this copies it home).
// Lua: scripts/terrain/Tracks.lua.
shader_type compute;
workgroup_size(8, 8, 1);

uniform readonly image2D src : format_rgba16f;
uniform writeonly image2D dst : format_rgba16f;
uniform vec4 u_box;    // xy first texel of the box in the map (0..1023), zw its size

void compute()
{
    if (float(GLOBAL_INVOCATION_ID.x) < u_box.z && float(GLOBAL_INVOCATION_ID.y) < u_box.w)
    {
        ivec2 g = ivec2(GLOBAL_INVOCATION_ID.xy);
        imageStore(dst, (ivec2(u_box.xy) + g) & ivec2(1023), imageLoad(src, g));
    }
}
