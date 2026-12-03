// The light of a ring (a circle of light) or of a flame (a point) on the snow round it: the formula of Cold Smoke
// src/92_rings.js LIGHT_FS (L1591-L1604). The original read the surface back from the scene's depth; here (the depth
// texture reads 0 in the forward alpha pass on D3D11, verify-render V2) it is drawn on a small grid laid over the
// snow under the ring (scripts/modes/RingFx.lua), additive, depth-tested so what stands in front still hides it.
// TODO(port): the skier and the trees beside a ring are not lit (the original lit every surface by its depth).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

#include "res://Shaders/BLGL/Modes/RingCommon.shaderinc"

instance uniform vec4 la = vec4(0.0);   // centre (original render frame), ring radius (0: a point)
instance uniform vec4 lb = vec4(0.0);   // colour, strength
instance uniform vec4 lc = vec4(0.0);   // x reach (m)

void fragment()
{
    vec3 wp = VERTEX;
    vec3 q = vec3(wp.x, wp.y, -wp.z) - la.xyz;
    float d2 = dot(q, q);
    if (la.w > 0.0) { d2 = sq(length(q.xy) - la.w) + q.z * q.z; }
    float fall = 1.0 - smoothstep(lc.x * 0.5, lc.x, length(q));
    float lE = lb.w / (d2 + 0.35) * fall;
    float fogK = 1.0 - fogAmount(wp, CAMERA_POSITION_WORLD);
    float e = lE * ringE() * fogK;
    // (a sample that is not a number would blacken the pixel for good through the additive blend)
    if (!(e >= 0.0) || e > 1e4) { e = 0.0; }
    ALBEDO = lb.rgb * e;
    ALPHA = 0.0;
}
