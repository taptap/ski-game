-- Small vector / matrix helpers for the animals (Cold Smoke src/00_util.js v3 / m4, and the helpers 08b_deer.js and
-- 08c_fauna.js share: frame, ahead, above, turn, bump). Written as plain transcriptions of the original's array code
-- (1-based tables {x, y, z}; matrices 1-based column-major arrays of 16) so the animal solvers read line for line like
-- the original. The animals are few (at most three at a time) and each solve allocates a few hundred small tables;
-- that is cheap next to keeping the transcription exact.
-- TODO(port): measured 0.8-3.4 KB of garbage per frame while an animal is on screen (dev/fauna/TestFaunaGolden.lua);
-- if phones show GC hitches, reuse output tables in solve()/place() (the golden test guards the numbers).
--
-- Math.hypot is V8's algorithm (figures/Math3.lua hyp2 / hyp3), so lengths and normals agree with the original bit for
-- bit as far as the elementary functions (sin, cos, atan2, exp, pow) do.
-- Coordinates are the original's: right-handed, x right, y up, downhill = -z.

local M3 = require("figures.Math3")
-- (exact NaN test: this engine's Lua VM is built with fast floating point, `x ~= x` misses a NaN; verify-nan.md)
local isnan = require("core.MathUtil").isnan

local sqrt, sin, cos, pi = math.sqrt, math.sin, math.cos, math.pi
local hyp3, hyp2 = M3.hyp3, M3.hyp2

local V = {}
V.hyp2, V.hyp3 = hyp2, hyp3

-- ---------------------------------------------------------------- v3 (00_util.js L45-56)
function V.add(a, b) return { a[1] + b[1], a[2] + b[2], a[3] + b[3] } end
function V.sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
function V.mul(a, s) return { a[1] * s, a[2] * s, a[3] * s } end
function V.dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
function V.cross(a, b) return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] } end
function V.len(a) return hyp3(a[1], a[2], a[3]) end
--- v3.norm: (Math.hypot || 1): a zero (or NaN) length divides by 1
function V.norm(a)
    local l = hyp3(a[1], a[2], a[3])
    if l == 0 or isnan(l) then l = 1 end
    return { a[1] / l, a[2] / l, a[3] / l }
end
function V.lerp(a, b, t) return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t } end
function V.mad(a, b, s) return { a[1] + b[1] * s, a[2] + b[2] * s, a[3] + b[3] * s } end
function V.copy(a) return { a[1], a[2], a[3] } end

-- ---------------------------------------------------------------- m4 (00_util.js L58-86)
function V.fromBasis(x, y, z, t)
    return { x[1], x[2], x[3], 0.0, y[1], y[2], y[3], 0.0, z[1], z[2], z[3], 0.0, t[1], t[2], t[3], 1.0 }
end
--- m4.mul(a, b) (a new matrix)
function V.mmul(a, b) return M3.mul({}, a, b) end
--- m4.invert(m) (a new matrix)
function V.invert(m) return M3.invert({}, m) end
--- m4.tp(m, p): the point transformed (with the perspective divide, as the original)
function V.tp(m, p)
    local x, y, z = M3.tp(m, p[1], p[2], p[3])
    return { x, y, z }
end
--- m4.td(m, d): the direction transformed
function V.td(m, d)
    return { m[1] * d[1] + m[5] * d[2] + m[9] * d[3], m[2] * d[1] + m[6] * d[2] + m[10] * d[3], m[3] * d[1] + m[7] * d[2] + m[11] * d[3] }
end

-- ---------------------------------------------------------------- the animals' own helpers
--- frame(o, ydir, xh): a frame at o with Y along ydir and X as near xh as it can be (08b L38, 08c L29)
function V.frame(o, ydir, xh)
    return M3.frameXY({}, o[1], o[2], o[3], ydir[1], ydir[2], ydir[3], xh[1], xh[2], xh[3])
end
--- unit vectors of a body pitched nose-up by a: ahead, and up
function V.ahead(a) return { 0.0, sin(a), -cos(a) } end
function V.above(a) return { 0.0, cos(a), sin(a) } end
--- turned about the vertical: a > 0 swings 'ahead' toward the animal's right (08c L31)
function V.turn(d, a)
    local c, s = cos(a), sin(a)
    return { d[1] * c - d[3] * s, d[2], d[3] * c + d[1] * s }
end
-- (00_util.js sat: NaN stays NaN; the test sits in the clamping branches, where this VM's comparisons send a NaN)
local function sat(x)
    if x < 0 then
        if isnan(x) then return x end
        return 0
    elseif x > 1 then
        if isnan(x) then return x end
        return 1
    end
    return x
end
--- bump(x) = sin(PI * sat(x))
function V.bump(x) return sin(pi * sat(x)) end

--- JS `x || d` for a number that may be absent: 0, NaN and nil give d.
function V.orv(x, d)
    if x == nil or x == 0 or isnan(x) then return d end
    return x
end

--- JS `(p % 1 + 1) % 1` (the remainder keeps the dividend's sign in JS: math.fmod)
local fmod = math.fmod
function V.wrap01(p) return fmod(fmod(p, 1) + 1, 1) end

V.sqrt = sqrt
return V
