// Terrain: a copy of the sky-view LUT (scripts/sky/SkyRenderer.lua, 128 x 64 RGBA16F) in rows 512..575, columns
// 0..127 of the terrain's rgba16f NS atlas. The terrain material reads the LUT from there (SKI_SKY_LUT_FETCH in
// lib/SceneAtmo.shaderinc, skyLutFetch in Terrain.shader), which keeps one of its 8 samplers free for the sun's depth
// map (SKI_TERRAIN_SUNSHADOW). Same texels, same format: only the bilinear filter moves into the shader.
// Lua: scripts/terrain/Clipmap.lua (CM.copySky, called by Terrain.update every frame).
shader_type compute;
workgroup_size(8, 8, 1);

uniform highp sampler2D src : filter_nearest, repeat_disable;
uniform writeonly image2D dst : format_rgba16f;

void compute()
{
    ivec2 t = ivec2(GLOBAL_INVOCATION_ID.xy);
    if (t.x < 128 && t.y < 64)
    {
        imageStore(dst, t + ivec2(0, 512), texelFetch(src, t, 0));
    }
}
