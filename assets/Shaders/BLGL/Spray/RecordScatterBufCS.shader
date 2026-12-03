// Scatter launch records from a storage buffer into a ring record texture (scripts/fx/SprayRing.lua, the buffer
// route: the frame's rows written with VectorBuffer:WriteVector4 and handed over in one ComputeDispatch:CreateBuffer,
// ~0.3 us a row from Lua instead of ~0.7 for a uniform Vector4 table; any number of rows, one dispatch).
// Record j of this dispatch is recs[j K .. j K + K - 1] (K = u_p.w vec4) and goes to ring slot (u_p.x + j) mod u_p.z,
// texels ((slot % R) * K + k, slot / R), R = u_q.x. (Clearing stays on RecordScatter64CS.)
shader_type compute;
workgroup_size(64, 1, 1);

readonly buffer vec4 recs[];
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
        int b = int(j) * K;
        if (b + K <= int(bufferLength(recs))) {
            imageStore(dst, tc, recs[b]);
            imageStore(dst, tc + ivec2(1, 0), recs[b + 1]);
            imageStore(dst, tc + ivec2(2, 0), recs[b + 2]);
            if (K > 3) { imageStore(dst, tc + ivec2(3, 0), recs[b + 3]); }
        }
    }
}
