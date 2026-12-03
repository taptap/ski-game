-- Vector / matrix helpers for the figure solvers, ported from Cold Smoke's src/00_util.js (v3, m4) and the small
-- helpers of src/08_skier.js (basis, yawB, frameXY, quat), written for the hot path:
--   * vectors are passed and returned as scalars (x, y, z), never as new tables;
--   * matrices are 1-based column-major arrays of 16 (m[13..15] = translation), written into a caller's table;
--   * bases {X = {x,y,z}, Y = ..., Z = ...} are written into a caller's table.
-- Every formula keeps the original's order of operations, so the results are the original's bit for bit as far as the
-- elementary functions allow. v3.len / v3.norm are Math.hypot in the original; hyp3 is V8's algorithm (scaled, Kahan
-- compensated), which differs from sqrt(x*x+y*y+z*z) in the last bit. Set the global FIGURES_FAST_HYPOT = true before
-- the figures are first required to use the plain square root instead (about a third cheaper; results then agree with
-- the original only to ~1e-15 per call).

local M3 = {}

local sqrt, abs, exp, sin, cos = math.sqrt, math.abs, math.exp, math.sin, math.cos
local HUGE = math.huge
-- (exact NaN test: this engine's Lua VM compares NaN as equal to everything, so `x ~= x` misses it and `NaN == HUGE`
-- is true; docs/port/verify-nan.md)
local isnan = require("core.MathUtil").isnan

-- V8's Math.hypot when an argument is NaN or the sum is inf - inf: +inf if any argument is infinite, else NaN
local function hypNaN(a, b, c, d)
    for i = 1, 4 do
        local v = i == 1 and a or i == 2 and b or i == 3 and c or d
        if v ~= nil and not isnan(v) and (v == HUGE or v == -HUGE) then return HUGE end
    end
    return 0 / 0
end

--- V8's Math.hypot(x, y, z), bit-exact (NaN and infinities too).
---@return number
local function hyp3exact(x, y, z)
    if isnan(x + y + z) then return hypNaN(x, y, z) end
    if x < 0 then x = -x end
    if y < 0 then y = -y end
    if z < 0 then z = -z end
    local mx = x
    if y > mx then mx = y end
    if z > mx then mx = z end
    if mx == HUGE then return HUGE end
    if mx == 0 then return 0.0 end
    local n = x / mx
    local sum = n * n
    n = y / mx
    local summand = n * n
    local pre = sum + summand
    local comp = (pre - sum) - summand
    n = z / mx
    summand = n * n - comp
    return sqrt(pre + summand) * mx
end

--- V8's Math.hypot(x, y), bit-exact (NaN and infinities too).
---@return number
local function hyp2exact(x, y)
    if isnan(x + y) then return hypNaN(x, y) end
    if x < 0 then x = -x end
    if y < 0 then y = -y end
    local mx = x
    if y > mx then mx = y end
    if mx == HUGE then return HUGE end
    if mx == 0 then return 0.0 end
    local n = x / mx
    local sum = n * n
    n = y / mx
    return sqrt(sum + n * n) * mx
end

--- V8's Math.hypot of four numbers (the helper bones' quaternion norm), bit-exact (NaN and infinities too).
---@return number
local function hyp4exact(x, y, z, w)
    if isnan(x + y + z + w) then return hypNaN(x, y, z, w) end
    if x < 0 then x = -x end
    if y < 0 then y = -y end
    if z < 0 then z = -z end
    if w < 0 then w = -w end
    local mx = x
    if y > mx then mx = y end
    if z > mx then mx = z end
    if w > mx then mx = w end
    if mx == HUGE then return HUGE end
    if mx == 0 then return 0.0 end
    local sum, comp = 0.0, 0.0
    local n, summand, pre
    n = x / mx; summand = n * n - comp; pre = sum + summand; comp = (pre - sum) - summand; sum = pre
    n = y / mx; summand = n * n - comp; pre = sum + summand; comp = (pre - sum) - summand; sum = pre
    n = z / mx; summand = n * n - comp; pre = sum + summand; comp = (pre - sum) - summand; sum = pre
    n = w / mx; summand = n * n - comp; pre = sum + summand; sum = pre
    return sqrt(sum) * mx
end

local function hyp3fast(x, y, z) return sqrt(x * x + y * y + z * z) end
local function hyp2fast(x, y) return sqrt(x * x + y * y) end
local function hyp4fast(x, y, z, w) return sqrt(x * x + y * y + z * z + w * w) end

M3.FAST = rawget(_G, "FIGURES_FAST_HYPOT") == true
local hyp3 = M3.FAST and hyp3fast or hyp3exact
local hyp2 = M3.FAST and hyp2fast or hyp2exact
M3.hyp3, M3.hyp2 = hyp3, hyp2
M3.hyp4 = M3.FAST and hyp4fast or hyp4exact
M3.hyp3exact, M3.hyp2exact = hyp3exact, hyp2exact

--- v3.norm: (x, y, z) / (hypot || 1).
local function norm3(x, y, z)
    local l = hyp3(x, y, z)
    if l == 0 or isnan(l) then l = 1 end
    return x / l, y / l, z / l
end
M3.norm3 = norm3

--- Math.tanh (Lua 5.4 has none). Accurate to an ulp or two. NaN in, NaN out (the NaN test sits in the saturating
--- branches, where this VM's comparisons send a NaN; elsewhere the arithmetic keeps it NaN).
function M3.tanh(x)
    if x > 20 then
        if isnan(x) then return x end
        return 1.0
    elseif x < -20 then
        if isnan(x) then return x end
        return -1.0
    end
    local ax = x < 0 and -x or x
    local r
    if ax < 0.55 then
        -- (series-free form that keeps relative accuracy near 0: tanh = expm1(2x) / (expm1(2x) + 2))
        local e = exp(2 * ax)
        local em1 = e - 1
        -- correct expm1 for cancellation (Kahan's trick)
        if e ~= 1 then em1 = em1 * (2 * ax) / math.log(e) else em1 = 2 * ax end
        r = em1 / (em1 + 2)
    else
        local e = exp(2 * ax)
        r = 1 - 2 / (e + 1)
    end
    if x < 0 then return -r end
    return r
end

-- ---------------------------------------------------------------- bases (08_skier.js basis / yawB)

-- pitch, then roll, then yaw, applied to (vx, vy, vz)
local function bf(vx, vy, vz, cp, sp, cr, sr, cy, sy)
    local x, y, z = vx, vy * cp + vz * sp, -vy * sp + vz * cp
    local x2, y2 = x * cr + y * sr, -x * sr + y * cr
    return x2 * cy - z * sy, y2, x2 * sy + z * cy
end

--- A new basis table {X = {}, Y = {}, Z = {}} (allocate once, reuse).
function M3.newBasis() return { X = { 1.0, 0.0, 0.0 }, Y = { 0.0, 1.0, 0.0 }, Z = { 0.0, 0.0, 1.0 } } end

--- basis(yaw, pitch, roll) written into o: yaw turns the facing toward +x, pitch tips forward (toward -z), roll tips
--- toward +x.
function M3.basis(o, yaw, pitch, roll)
    local cp, sp, cr, sr, cy, sy = cos(pitch), sin(pitch), cos(roll), sin(roll), cos(yaw), sin(yaw)
    local X, Y, Z = o.X, o.Y, o.Z
    X[1], X[2], X[3] = bf(1, 0, 0, cp, sp, cr, sr, cy, sy)
    Y[1], Y[2], Y[3] = bf(0, 1, 0, cp, sp, cr, sr, cy, sy)
    Z[1], Z[2], Z[3] = bf(0, 0, 1, cp, sp, cr, sr, cy, sy)
    return o
end

-- q turned about the upright (cos c, sin n), into w (w may be q)
local function yawV(q, w, c, n)
    local q1, q3 = q[1], q[3]
    w[1], w[2], w[3] = q1 * c - q3 * n, q[2], q1 * n + q3 * c
end

--- yawB(B, a): the basis turned about the upright by a, written into o (o may be B). Z is turned too (the original
--- turns it only when present; every basis here has one). a == 0 (or nil): o is a copy of B.
function M3.yawB(o, B, a)
    if not a or a == 0 then
        if o ~= B then M3.copyBasis(o, B) end
        return o
    end
    local c, n = cos(a), sin(a)
    yawV(B.X, o.X, c, n); yawV(B.Y, o.Y, c, n); yawV(B.Z, o.Z, c, n)
    return o
end

function M3.copyBasis(o, B)
    local X, Y, Z = o.X, o.Y, o.Z
    X[1], X[2], X[3] = B.X[1], B.X[2], B.X[3]
    Y[1], Y[2], Y[3] = B.Y[1], B.Y[2], B.Y[3]
    Z[1], Z[2], Z[3] = B.Z[1], B.Z[2], B.Z[3]
    return o
end

--- fr(b, x, y, z): a vector given in basis b, as scalars.
function M3.fr(b, x, y, z)
    local X, Y, Z = b.X, b.Y, b.Z
    return X[1] * x + Y[1] * y + Z[1] * z, X[2] * x + Y[2] * y + Z[2] * z, X[3] * x + Y[3] * y + Z[3] * z
end

-- ---------------------------------------------------------------- 4x4 matrices (1-based, column-major)

function M3.newMat()
    return { 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0 }
end

--- m4.fromBasis(x, y, z, t) into m.
function M3.fromBasis(m, xx, xy, xz, yx, yy, yz, zx, zy, zz, tx, ty, tz)
    m[1], m[2], m[3], m[4] = xx, xy, xz, 0
    m[5], m[6], m[7], m[8] = yx, yy, yz, 0
    m[9], m[10], m[11], m[12] = zx, zy, zz, 0
    m[13], m[14], m[15], m[16] = tx, ty, tz, 1
    return m
end

--- m4.fromBasis(b.X, b.Y, b.Z, t) into m.
function M3.fromB(m, b, tx, ty, tz)
    local X, Y, Z = b.X, b.Y, b.Z
    return M3.fromBasis(m, X[1], X[2], X[3], Y[1], Y[2], Y[3], Z[1], Z[2], Z[3], tx, ty, tz)
end

--- frameXY(o, ydir, xhint): a frame at o with Y along ydir and X as close as possible to xhint, into m.
function M3.frameXY(m, ox, oy, oz, ydx, ydy, ydz, xhx, xhy, xhz)
    local yx, yy, yz = norm3(ydx, ydy, ydz)
    local dd = xhx * yx + xhy * yy + xhz * yz
    local xx, xy, xz = xhx - yx * dd, xhy - yy * dd, xhz - yz * dd
    local xl = hyp3(xx, xy, xz)
    if xl < 1e-5 and not isnan(xl) then       -- (JS: NaN < 1e-5 is false; here it is true)
        -- v3.cross(y, [0, 0, 1])
        xx, xy, xz = yy * 1 - yz * 0, yz * 0 - yx * 1, yx * 0 - yy * 0
    end
    xx, xy, xz = norm3(xx, xy, xz)
    -- z = cross(x, y)
    local zx, zy, zz = xy * yz - xz * yy, xz * yx - xx * yz, xx * yy - xy * yx
    return M3.fromBasis(m, xx, xy, xz, yx, yy, yz, zx, zy, zz, ox, oy, oz)
end

--- m4.mul(a, b) into o (o must not be a or b).
function M3.mul(o, a, b)
    for c = 0, 3 do
        local b0, b1, b2, b3 = b[c * 4 + 1], b[c * 4 + 2], b[c * 4 + 3], b[c * 4 + 4]
        for r = 1, 4 do
            o[c * 4 + r] = a[r] * b0 + a[4 + r] * b1 + a[8 + r] * b2 + a[12 + r] * b3
        end
    end
    return o
end

--- m4.invert(m) into o (o may be m).
function M3.invert(o, m)
    local a00, a01, a02, a03 = m[1], m[2], m[3], m[4]
    local a10, a11, a12, a13 = m[5], m[6], m[7], m[8]
    local a20, a21, a22, a23 = m[9], m[10], m[11], m[12]
    local a30, a31, a32, a33 = m[13], m[14], m[15], m[16]
    local b00, b01, b02 = a00 * a11 - a01 * a10, a00 * a12 - a02 * a10, a00 * a13 - a03 * a10
    local b03, b04, b05 = a01 * a12 - a02 * a11, a01 * a13 - a03 * a11, a02 * a13 - a03 * a12
    local b06, b07, b08 = a20 * a31 - a21 * a30, a20 * a32 - a22 * a30, a20 * a33 - a23 * a30
    local b09, b10, b11 = a21 * a32 - a22 * a31, a21 * a33 - a23 * a31, a22 * a33 - a23 * a32
    local det = b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06
    det = 1 / det
    o[1] = (a11 * b11 - a12 * b10 + a13 * b09) * det
    o[2] = (a02 * b10 - a01 * b11 - a03 * b09) * det
    o[3] = (a31 * b05 - a32 * b04 + a33 * b03) * det
    o[4] = (a22 * b04 - a21 * b05 - a23 * b03) * det
    o[5] = (a12 * b08 - a10 * b11 - a13 * b07) * det
    o[6] = (a00 * b11 - a02 * b08 + a03 * b07) * det
    o[7] = (a32 * b02 - a30 * b05 - a33 * b01) * det
    o[8] = (a20 * b05 - a22 * b02 + a23 * b01) * det
    o[9] = (a10 * b10 - a11 * b08 + a13 * b06) * det
    o[10] = (a01 * b08 - a00 * b10 - a03 * b06) * det
    o[11] = (a30 * b04 - a31 * b02 + a33 * b00) * det
    o[12] = (a21 * b02 - a20 * b04 - a23 * b00) * det
    o[13] = (a11 * b07 - a10 * b09 - a12 * b06) * det
    o[14] = (a00 * b09 - a01 * b07 + a02 * b06) * det
    o[15] = (a31 * b01 - a30 * b03 - a32 * b00) * det
    o[16] = (a20 * b03 - a21 * b01 + a22 * b00) * det
    return o
end

--- m4.tp(m, p): the point transformed (with the perspective divide, as the original), as scalars.
function M3.tp(m, x, y, z)
    local w = m[4] * x + m[8] * y + m[12] * z + m[16]
    return (m[1] * x + m[5] * y + m[9] * z + m[13]) / w, (m[2] * x + m[6] * y + m[10] * z + m[14]) / w,
        (m[3] * x + m[7] * y + m[11] * z + m[15]) / w
end

--- 08_skier.js quat(m): the rotation of m as a quaternion (x, y, z, w).
function M3.quat(m)
    local m00, m10, m20, m01, m11, m21, m02, m12, m22 = m[1], m[2], m[3], m[5], m[6], m[7], m[9], m[10], m[11]
    local tr = m00 + m11 + m22
    if tr > 0 then
        local s = sqrt(tr + 1) * 2
        return (m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s, s / 4
    end
    if m00 > m11 and m00 > m22 then
        local s = sqrt(1 + m00 - m11 - m22) * 2
        return s / 4, (m01 + m10) / s, (m02 + m20) / s, (m21 - m12) / s
    end
    if m11 > m22 then
        local s = sqrt(1 + m11 - m00 - m22) * 2
        return (m01 + m10) / s, s / 4, (m12 + m21) / s, (m02 - m20) / s
    end
    local s = sqrt(1 + m22 - m00 - m11) * 2
    return (m02 + m20) / s, (m12 + m21) / s, s / 4, (m10 - m01) / s
end

--- Copy matrix b into a.
function M3.copyMat(a, b)
    for i = 1, 16 do a[i] = b[i] end
    return a
end

return M3
