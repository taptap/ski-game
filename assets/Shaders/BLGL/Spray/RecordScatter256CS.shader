// Scatter launch records from a Lua uniform array into a ring record texture (scripts/fx/SprayRing.lua).
// Record j of this dispatch is recs[j K .. j K + K - 1] (K = u_p.w vec4: the original's a0..a3 attributes) and goes to
// ring slot (u_p.x + j) mod u_p.z, texels ((slot % R) * K + k, slot / R), R = u_q.x.
// u_q.y = 1: clear mode, every thread writes a dead record (t0 = -1e9, life 0) to slot u_p.x + j.
// (A mat4[255] array read column by column made the D3D11 compiler hang; vec4[1020] compiles in ~0.3 s.)
shader_type compute;
workgroup_size(64, 1, 1);

uniform vec4 recs[256];               // the small variant (RecordScatterCS.shader holds 1020): the upload cost scales with the array size
uniform vec4 u_p = vec4(0.0);        // x first slot, y count, z ring size N, w K
uniform vec4 u_q = vec4(256.0, 0.0, 0.0, 0.0);
uniform writeonly image2D dst : format_rgba32f;

void compute() {
    uint j = GLOBAL_INVOCATION_ID.x;
    if (float(j) < u_p.y) {
        int N = int(u_p.z);
        int K = int(u_p.w);
        int R = int(u_q.x);
        int slot = (int(u_p.x) + int(j)) % N;
        ivec2 tc = ivec2((slot % R) * K, slot / R);
        if (u_q.y > 0.5) {
            imageStore(dst, tc, vec4(0.0, 0.0, 0.0, -1e9));
            imageStore(dst, tc + ivec2(1, 0), vec4(0.0));
            imageStore(dst, tc + ivec2(2, 0), vec4(0.0));
            if (K > 3) { imageStore(dst, tc + ivec2(3, 0), vec4(0.0)); }
        } else {
            int b = int(j) * K;
            imageStore(dst, tc, recs[b]);
            imageStore(dst, tc + ivec2(1, 0), recs[b + 1]);
            imageStore(dst, tc + ivec2(2, 0), recs[b + 2]);
            if (K > 3) { imageStore(dst, tc + ivec2(3, 0), recs[b + 3]); }
        }
    }
}
