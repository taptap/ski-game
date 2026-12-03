// Copies a block of course data from a fresh source buffer into the chunk ring that CourseGpu.shaderinc reads
// (scripts/terrain/CourseGpu.lua): dst[u_off.x + i] = src[i].
shader_type compute;
workgroup_size(64, 1, 1);

readonly buffer vec4 src[];
writeonly buffer vec4 dst[];
uniform vec4 u_off;     // x first element of dst

void compute() {
    uint i = GLOBAL_INVOCATION_ID.x;
    if (i < bufferLength(src)) {
        dst[uint(u_off.x) + i] = src[i];
    }
}
