-- Small helpers shared by the camera modules: the original's springs and soft limits (07_game.js L678-694),
-- and the plain-array vec3 helpers of 00_util.js. Kept here, next to their only users, so the camera does not
-- depend on another group's module layout. Formulas are copied as written (same operation order), so a port
-- fed the same inputs gives the same numbers as the original to the last bit or so.

local MU = require("core.MathUtil")

local exp, sqrt, abs, max, min, floor = math.exp, math.sqrt, math.abs, math.max, math.min, math.floor
local clamp, lerp, smooth = MU.clamp, MU.lerp, MU.smooth
local hypot = MU.jshypot

local U = {}

-- (o[k .. "V"] and o[k .. "P"] without building a string on every call)
local KV = setmetatable({}, { __index = function(t, k) local v = k .. "V"; t[k] = v; return v end })
local KP = setmetatable({}, { __index = function(t, k) local v = k .. "P"; t[k] = v; return v end })
U.KV = KV

--- A critically damped spring stepped exactly (stable whatever the frame time): o[k] follows `to` at rate w,
--- o[k .. "V"] is its velocity. Returns the new o[k]. (07_game.js L678)
---@param o table
---@param k string
---@param to number
---@param w number
---@param dt number
---@return number
function U.spring(o, k, to, w, dt)
    local kv = KV[k]
    local x = (o[k] or 0) - to
    local v = o[kv] or 0
    local e = exp(-w * dt)
    local b = (v + w * x) * dt
    local r = to + (x + b) * e
    o[k] = r
    o[kv] = (v - w * b) * e
    return r
end

--- Up between a and b, held, down between c and d.
function U.bell(a, b, c, d, x) return smooth(a, b, x) * (1 - smooth(c, d, x)) end

--- Smooth maximum / minimum with a rounded corner r wide.
function U.smax(a, b, r) return 0.5 * (a + b + sqrt((a - b) * (a - b) + r * r)) end
function U.smin(a, b, r) return 0.5 * (a + b - sqrt((a - b) * (a - b) + r * r)) end

--- The greater of two with a corner that ends: more than r apart, the lesser has no say at all.
function U.cmax(a, b, r)
    local h = max(r - abs(a - b), 0)
    return max(a, b) + h * h / (4 * r)
end

--- A line that rides on the snow g and has weight (o[k], its rate o[k .. "V"], last snow o[k .. "P"]): up with
--- rising snow at once, down after falling snow like a dropped thing, braked onto it within a metre. (07_game.js L690)
---@param o table
---@param k string
---@param g number
---@param vRef number
---@param w number
---@param dt number
---@param lim number|nil
function U.weighted(o, k, g, vRef, w, dt, lim)
    lim = lim or 6
    local kV, kP = KV[k], KP[k]
    local gR = clamp((g - o[kP]) / dt, -40, 40)
    local gap = o[k] - g
    local near = smooth(1, 0.1, gap) * smooth(-0.3, 0.3, gR - o[kV])
    o[kP] = g
    o[kV] = o[kV] + lerp(-w * w * gap + 2 * w * (clamp(gR, vRef - lim, vRef + lim) - o[kV]), -144 * gap + 24 * (gR - o[kV]), near) * dt
    o[k] = o[k] + o[kV] * dt
    if o[k] <= g then
        o[k] = g
        o[kV] = max(o[kV], gR)
    end
end

--- An angle brought into [-PI, PI] (07b_views.js `wrap`; JS Math.round rounds half up).
function U.wrap(a)
    local TAU = 2 * math.pi
    return a - TAU * floor(a / TAU + 0.5)
end

--- JS `a || b` for numbers: 0 and NaN count as missing (exact NaN test: this VM's `a ~= a` misses a NaN).
U.orNum = MU.orNum

-- ---------------------------------------------------------------- vec3 on {x, y, z} arrays (00_util.js v3)

function U.add(a, b) return { a[1] + b[1], a[2] + b[2], a[3] + b[3] } end
function U.sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
function U.mul(a, s) return { a[1] * s, a[2] * s, a[3] * s } end
function U.dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
function U.cross(a, b) return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] } end
function U.norm(a)
    local l = hypot(a[1], a[2], a[3])
    if l == 0 or MU.isnan(l) then l = 1 end      -- (JS `|| 1`)
    return { a[1] / l, a[2] / l, a[3] / l }
end

return U
