-- Math, hashing, noise and seeded RNG ported from Cold Smoke's src/00_util.js.
--
-- The hashes and the RNG must match the original bit for bit, otherwise the same seed grows a different
-- mountain. JS does these in 32-bit integer arithmetic (Math.imul, >>>, |0); Lua 5.4 integers are 64-bit,
-- so every step is masked back to 32 bits. Values are kept as unsigned 32-bit integers in Lua: the low
-- 32 bits of every operation are the same as in JS, which is all that matters once a result is masked.

local M = {}

local floor, exp, sqrt, abs = math.floor, math.exp, math.sqrt, math.abs
local M32 = 0xffffffff
M.M32 = M32

M.PI = math.pi
M.TAU = math.pi * 2

-- ---------------------------------------------------------------- NaN and finiteness (exact)
-- This engine's Lua VM is built with fast floating point (docs/port/00-plan.md E12, docs/port/verify-nan.md):
-- comparisons with NaN are not IEEE, and what they give depends on the opcode and the operand types (here
-- `n ~= n` is false, `0.5 == n`, `n < 0.5`, `n > 0` are true, `n < 0` and `1 < n` are false). So `x ~= x` does not
-- find a NaN and "every comparison with NaN is false" cannot be relied on. Ported code that must behave like the
-- original's JS when a NaN turns up tests for it with these helpers.

local spack, sunpack, mtype, tointeger = string.pack, string.unpack, math.type, math.tointeger
local HUGE = math.huge

--- Exact NaN test by the bit pattern (exponent all ones, mantissa not zero); false for anything but a float NaN.
--- About 0.2 us a call: M.isnan is the same answer, faster where the fast form is proven.
local function isnanBits(x)
    if mtype(x) ~= "float" then return false end
    return (sunpack("<i8", spack("<d", x)) & 0x7fffffffffffffff) > 0x7ff0000000000000
end
M.isnanBits = isnanBits

-- The fast form is false for every value that is not a NaN, on any build: an ordered number is never unequal to
-- itself, and never equal to both 0.5 and 1.5 (non-numbers compare unequal to both). It is true for a NaN where
-- `~=` is IEEE (`n ~= n`) or where, as on this VM, a NaN compares equal to anything. It is used only if it reports
-- every kind of NaN below when this module loads (same function, same opcodes), otherwise the bits are read.
local function isnanCmp(x) return x ~= x or (x == 0.5 and x == 1.5) end
local NAN_FAST = true
do
    local q = 0 / 0
    local kinds = { q, -q, HUGE - HUGE, 0 * HUGE, math.sqrt(-1),
        (sunpack("<d", spack("<i8", 0x7ff8000000000001))), (sunpack("<d", spack("<i8", 0x7ff0000000000001))),
        (sunpack("<d", spack("<i8", -1))) }
    for i = 1, #kinds do
        if not isnanBits(kinds[i]) then error("MathUtil: NaN probe " .. i .. " is not a NaN") end
        if not isnanCmp(kinds[i]) then NAN_FAST = false end
    end
end
M.NAN_FAST = NAN_FAST

--- JS Number.isNaN: true only for a NaN (false for integers, non-NaN floats and non-numbers). ~15 ns.
local isnan = NAN_FAST and isnanCmp or isnanBits
M.isnan = isnan

--- JS Number.isFinite for a number: neither NaN nor +-infinity.
---@param x number
function M.isfinite(x) return not isnan(x) and x ~= HUGE and x ~= -HUGE end

--- JS `a === b` for two numbers (false when either is NaN).
function M.jseq(a, b) return a == b and not isnan(a) and not isnan(b) end

--- JS truthiness of a number / boolean / nil: nil, false, 0 and NaN are false.
function M.truthy(x) return x ~= nil and x ~= false and x ~= 0 and not isnan(x) end

--- JS `a || b` where a is a number that may be missing: 0, NaN and nil give b.
function M.orNum(a, b)
    if a == nil or a == 0 or isnan(a) then return b end
    return a
end

--- JS Math.max / Math.min of two numbers: NaN if either is NaN (Lua's math.max(1, NaN) gives 1).
function M.jsmax(a, b)
    if isnan(a) or isnan(b) then return 0 / 0 end
    if a < b then return b end
    return a
end
function M.jsmin(a, b)
    if isnan(a) or isnan(b) then return 0 / 0 end
    if b < a then return b end
    return a
end

-- ---------------------------------------------------------------- small math
-- (a NaN goes through clamp / sat / smooth / smoother as in the original's JS: NaN out, sign(NaN) = 0. The NaN
-- test sits inside the clamping branches, where this VM's NaN comparisons send it, so values in range pay nothing.)

function M.clamp(x, a, b)
    if x < a then
        if isnan(x) then return x end
        return a
    elseif x > b then
        if isnan(x) then return x end
        return b
    end
    return x
end

function M.sat(x)
    if x < 0 then
        if isnan(x) then return x end
        return 0
    elseif x > 1 then
        if isnan(x) then return x end
        return 1
    end
    return x
end

function M.lerp(a, b, t) return a + (b - a) * t end

function M.smooth(a, b, x)
    local t = (x - a) / (b - a)
    if t < 0 then
        if not isnan(t) then t = 0 end
    elseif t > 1 then
        if not isnan(t) then t = 1 end
    end
    return t * t * (3 - 2 * t)
end

function M.smoother(a, b, x)
    local t = (x - a) / (b - a)
    if t < 0 then
        if not isnan(t) then t = 0 end
    elseif t > 1 then
        if not isnan(t) then t = 1 end
    end
    return t * t * t * (t * (t * 6 - 15) + 10)
end

function M.fract(x) return x - floor(x) end

--- Frame-rate independent exponential approach towards target (rate in 1/s).
function M.damp(cur, target, rate, dt) return target + (cur - target) * exp(-rate * dt) end

function M.sign(x)
    if x < 0 then
        if isnan(x) then return 0 end
        return -1
    elseif x > 0 then
        if isnan(x) then return 0 end
        return 1
    end
    return 0
end

function M.hypot(x, y, z)
    if z then return sqrt(x * x + y * y + z * z) end
    return sqrt(x * x + y * y)
end

--- Bit-exact port of V8's Math.hypot for 2 or 3 arguments. V8 scales by the largest magnitude and sums with
--- Kahan compensation, so its result differs from sqrt(x*x + y*y) in the last bit for a large share of inputs.
--- Use this wherever a ported formula must reproduce the original's numbers (Course, trees, rocks).
function M.jshypot(x, y, z)
    -- (V8: any infinite argument gives +inf, else any NaN gives NaN. The sum is NaN only for a NaN argument or
    -- +inf + -inf, so one exact test keeps the plain path cheap: the comparisons below are not IEEE for NaN here.
    -- The test is isnan inlined (this is on hot paths): the same opcodes as isnanCmp, which NAN_FAST has proven on
    -- this build; on a build where it is not, the bits decide)
    local s = x + y
    if z ~= nil then s = s + z end
    if s ~= s or (s == 0.5 and s == 1.5) or (not NAN_FAST and isnanBits(s)) then
        local inf = false
        for _, v in ipairs({ x, y, z or 0 }) do
            if not isnan(v) and (v == HUGE or v == -HUGE) then inf = true end
        end
        if inf then return HUGE end
        return 0 / 0
    end
    if x < 0 then x = -x end
    if y < 0 then y = -y end
    local mx = 0.0
    if x > mx then mx = x end
    if y > mx then mx = y end
    if z ~= nil then
        if z < 0 then z = -z end
        if z > mx then mx = z end
    end
    if mx == HUGE then return HUGE end
    if mx == 0 then return 0 end
    local n = x / mx
    local sum = n * n                       -- first Kahan step: compensation stays 0
    n = y / mx
    local summand = n * n
    local pre = sum + summand
    if z ~= nil then
        local comp = (pre - sum) - summand
        sum = pre
        n = z / mx
        summand = n * n - comp
        pre = sum + summand
    end
    return sqrt(pre) * mx
end

--- JS `%`: truncated remainder (sign follows the dividend), unlike Lua's floored `%`.
M.jsmod = math.fmod

--- JS Math.round: rounds half up (towards +infinity).
function M.round(x) return floor(x + 0.5) end

-- ---------------------------------------------------------------- 32-bit integer helpers

--- JS ToInt32 / `x | 0` for a number, returned as an unsigned 32-bit Lua integer (same low bits).
local function u32(x)
    if mtype(x) == "integer" then return x & M32 end
    local i = x >= 0 and floor(x) or -floor(-x)
    if mtype(i) == "integer" then return i & M32 end
    -- still a float: NaN, +-inf (both 0 in JS) or beyond 2^63, which is taken modulo 2^32 first (JS does the same)
    -- (exact NaN test: this VM's `x ~= x` is false for a NaN)
    if isnan(i) or i == HUGE or i == -HUGE then return 0 end
    return tointeger(math.fmod(i, 4294967296.0)) & M32
end
M.u32 = u32

--- Math.imul on two 32-bit values, as unsigned 32 bits.
function M.imul(a, b) return (u32(a) * u32(b)) & M32 end

--- Convert an unsigned 32-bit value to JS's signed int32 view (only needed when a value leaves 32-bit land).
function M.toInt32(x)
    x = u32(x)
    if x >= 0x80000000 then return x - 0x100000000 end
    return x
end

-- ---------------------------------------------------------------- hashes (match the shader-side hash)

--- lowbias32-style integer hash; returns an unsigned 32-bit integer.
local function hashU(x)
    x = u32(x)
    x = x ~ (x >> 16)
    x = (x * 0x7feb352d) & M32
    x = x ~ (x >> 15)
    x = (x * 0x846ca68b) & M32
    x = x ~ (x >> 16)
    return x
end
M.hashU = hashU

local function hash2U(x, y)
    return hashU((u32(x) + ((hashU(u32(y)) * 0x9e3779b1) & M32)) & M32)
end
M.hash2U = hash2U

local function hash3U(x, y, z)
    return hashU((u32(x) + ((hash2U(y, z) * 0x9e3779b1) & M32)) & M32)
end
M.hash3U = hash3U

local U2F = 1 / 4294967296
M.U2F = U2F
function M.hash1(x) return hashU(x) * U2F end
local function hash2(x, y) return hash2U(x, y) * U2F end
M.hash2 = hash2
local function hash3(x, y, z) return hash3U(x, y, z) * U2F end
M.hash3 = hash3

-- ---------------------------------------------------------------- seeded RNG (mulberry32)

--- Returns a function giving numbers in [0, 1), identical to the original's RNG(seed).
function M.RNG(seed)
    local a = u32(seed)
    return function()
        a = (a + 0x6D2B79F5) & M32
        local t = a
        t = ((t ~ (t >> 15)) * (t | 1)) & M32
        t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
        return ((t ~ (t >> 14)) & M32) / 4294967296.0
    end
end

-- ---------------------------------------------------------------- value noise, range [-1, 1]

--- 1D value noise with quintic fade. `hash2fn` lets a caller supply a keyed hash (the course mixes its seed in).
local function vnoise1(x, seed, hash2fn)
    seed = seed or 0
    local h = hash2fn or hash2
    local i = floor(x)
    local f = x - i
    local u = f * f * f * (f * (f * 6 - 15) + 10)
    local a, b = h(i, seed), h(i + 1, seed)
    return (a + (b - a) * u) * 2 - 1
end
M.vnoise1 = vnoise1

--- 2D value noise with quintic fade.
local function vnoise2(x, y, seed, hash3fn)
    seed = seed or 0
    local h = hash3fn or hash3
    local ix, iy = floor(x), floor(y)
    local fx, fy = x - ix, y - iy
    local ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
    local uy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
    local a, b = h(ix, iy, seed), h(ix + 1, iy, seed)
    local c, d = h(ix, iy + 1, seed), h(ix + 1, iy + 1, seed)
    local ab = a + (b - a) * ux
    local cd = c + (d - c) * ux
    return (ab + (cd - ab) * uy) * 2 - 1
end
M.vnoise2 = vnoise2

--- 3D value noise with cubic fade.
function M.vnoise3(x, y, z, seed)
    seed = seed or 0
    local ix, iy, iz = floor(x), floor(y), floor(z)
    local fx, fy, fz = x - ix, y - iy, z - iz
    local ux, uy, uz = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy), fz * fz * (3 - 2 * fz)
    local s = seed * 7919
    local function h(a, b, c) return hash3(a, b, c + s) end
    local function l(p, q, t) return p + (q - p) * t end
    local x00 = l(h(ix, iy, iz), h(ix + 1, iy, iz), ux)
    local x10 = l(h(ix, iy + 1, iz), h(ix + 1, iy + 1, iz), ux)
    local x01 = l(h(ix, iy, iz + 1), h(ix + 1, iy, iz + 1), ux)
    local x11 = l(h(ix, iy + 1, iz + 1), h(ix + 1, iy + 1, iz + 1), ux)
    return l(l(x00, x10, uy), l(x01, x11, uy), uz) * 2 - 1
end

function M.fbm2(x, y, oct, seed, lac, gain)
    seed, lac, gain = seed or 0, lac or 2, gain or 0.5
    local a, s, n = 0.5, 0.0, 0.0
    for i = 0, oct - 1 do
        s = s + a * vnoise2(x, y, seed + i * 131)
        n = n + a
        x, y, a = x * lac, y * lac, a * gain
    end
    return s / n
end

function M.fbm3(x, y, z, oct, seed)
    seed = seed or 0
    local a, s, n = 0.5, 0.0, 0.0
    for i = 0, oct - 1 do
        s = s + a * M.vnoise3(x, y, z, seed + i * 17)
        n = n + a
        x, y, z, a = x * 2.03, y * 2.03, z * 2.03, a * 0.5
    end
    return s / n
end

-- ---------------------------------------------------------------- float32 rounding

--- Round a double to the nearest float32, as storing it in a Float32Array does.
local spack, sunpack = string.pack, string.unpack
function M.f32(v) return (sunpack("f", spack("f", v))) end

-- ---------------------------------------------------------------- small vector helpers on scalars

function M.len3(x, y, z) return sqrt(x * x + y * y + z * z) end

function M.norm3(x, y, z)
    local l = sqrt(x * x + y * y + z * z)
    if l == 0 or isnan(l) then l = 1 end          -- (JS `|| 1`)
    return x / l, y / l, z / l
end

M.abs = abs

return M
