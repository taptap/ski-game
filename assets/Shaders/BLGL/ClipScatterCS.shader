// Terrain clipmap, step 1 of 2: copies texels the CPU worked out (scripts/terrain/Clipmap.lua) into the rgba32f clip
// atlas. The atlas holds the 8 clipmap levels side by side (level l in columns [256 l, 256 l + 255]), each level a
// 256 x 256 toroidal window addressed by (g & 255) as the original's per-level textures (04_terrain.js).
// Texel = (height minus the reference plane HREF_SLOPE z, tree density, mountain or -boulder rock, trunk AO).
shader_type compute;
workgroup_size(64, 1, 1);

readonly buffer vec4 src[];
uniform writeonly image2D dst : format_rgba32f;
// x: atlas column of the level (256 * level), y: first column gx0 & 255, z: first row gz0 & 255, w: rect width
uniform vec4 u_rect;

void compute() {
    uint i = GLOBAL_INVOCATION_ID.x;
    if (i < bufferLength(src)) {
        int w = int(u_rect.w);
        int k = int(i);
        int x = (int(u_rect.y) + k % w) & 255;
        int z = (int(u_rect.z) + k / w) & 255;
        imageStore(dst, ivec2(int(u_rect.x) + x, z), src[i]);
    }
}
