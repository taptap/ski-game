// Height ranges of the terrain's tiles for their bounding boxes (scripts/terrain/Clipmap.lua heightRange with CM.GPU,
// read back by Lua): for each level and each of its 4 x 4 tiles of 32 x 32 cells round the window centre (the tiles
// of TerrainMeshes / Terrain.lua placeTiles), the min and max of the clip heights over the tile plus u_tile.x cells
// all round, so the result still holds while the window moves on during the read-back.
// bounds[16 l + 4 tz + tx] = (min, max, window cx, window cz).
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(64, 1, 1);

uniform highp sampler2D clipH : filter_nearest, repeat_disable;
writeonly buffer vec4 bounds[];
uniform vec4 u_win[8];  // per level: x cx, y cz (window centre in cells)
uniform vec4 u_tile;    // x margin in cells

void compute() {
    uint id = GLOBAL_INVOCATION_ID.x;
    if (id < 128u) {
        int l = int(id) / 16;
        int t = int(id) - l * 16;
        int tz = t / 4;
        int tx = t - tz * 4;
        int M = int(u_tile.x);
        int cx = int(u_win[l].x);
        int cz = int(u_win[l].y);
        int gx0 = cx + tx * 32 - 64 - M;
        int gz0 = cz + tz * 32 - 64 - M;
        int nn = 33 + 2 * M;
        float lo = 1e30;
        float hi = -1e30;
        for (int j = 0; j < nn; j++) {
            for (int i = 0; i < nn; i++) {
                float v = texelFetch(clipH, ivec2(l * 256 + ((gx0 + i) & 255), (gz0 + j) & 255), 0).x;
                lo = min(lo, v);
                hi = max(hi, v);
            }
        }
        bounds[id] = vec4(lo, hi, float(cx), float(cz));
    }
}
