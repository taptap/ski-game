// Terrain clipmap, step 1 of 2 on the GPU (scripts/terrain/Clipmap.lua with CM.GPU): works out the texels of one rect
// of one level from the course data (lib/CourseGpu.shaderinc: Course.height minus the reference plane, tree density,
// mountain or -boulder rock, trunk AO for levels 0..2) and writes them into the rgba32f clip atlas, level l in
// columns [256 l, 256 l + 255], each level a 256 x 256 toroidal window addressed by (g & 255). ClipDeriveCS follows.
shader_type compute;
render_mode flow_control_prefer;
workgroup_size(64, 1, 1);

#include "res://Shaders/lib/CourseGpu.shaderinc"

uniform writeonly image2D dst : format_rgba32f;
uniform vec4 u_rect;    // x level, y gx0, z gz0 (absolute cells), w rect width
uniform vec4 u_cnt;     // x texel count

void compute() {
    uint tid = GLOBAL_INVOCATION_ID.x;
    if (float(tid) < u_cnt.x) {
        int l = int(u_rect.x);
        int w = int(u_rect.w);
        int k = int(tid);
        int gx = int(u_rect.y) + k % w;
        int gz = int(u_rect.z) + k / w;
        int sc = 1 << l;
        // a cell of level l is 2^l half-metres: the texel's point in exact half-metres
        vec4 v = cgTexel(ivec2(gx * sc, gz * sc), vec2(0.0, 0.0), 0.5 * float(sc), l);
        imageStore(dst, ivec2(l * 256 + (gx & 255), gz & 255), v);
    }
}
