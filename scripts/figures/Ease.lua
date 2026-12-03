-- The figure's easing primitives, ported from Cold Smoke's src/08_skier.js:
--   ez(sec, key, x, w)   (L67-72) a critically damped follower (exact exponential step) whose state is double-buffered
--                        by the frame number sec.pfN: every solve of the same frame starts from the same place, so a
--                        second solve (the camera's) gives the same answer and does not advance the state
--                        (motion rule 2, "one clock"). sec.pfDt is the frame's time step; with no positive step (a
--                        cut, or a stateless solve) the follower is reset to x.
--   spr(s, to, w, z, dt) (L1230) an implicit damped spring on s = {value, speed}.
--   damp(cur, to, rate, dt) (00_util.js) exponential approach.

local Ease = {}

local exp = math.exp
local isnan = require("core.MathUtil").isnan      -- (exact: this VM's `x ~= x` is false for a NaN)

--- ez: see above. State lives in sec.ez[key] = {n, b0, b1, o0, o1} (b: the state at the start of frame n, o: after
--- the last call in it). Returns the eased value.
---@param sec table
---@param key string
---@param x number
---@param w number
---@return number
function Ease.ez(sec, key, x, w)
    local E = sec.ez
    if not E then E = {}; sec.ez = E end
    local dt = sec.pfDt or 0
    local q = E[key]
    if not q or not (dt > 0) or isnan(x) then
        if q then
            q.n = sec.pfN; q.b0 = x; q.b1 = 0; q.o0 = x; q.o1 = 0
        else
            E[key] = { n = sec.pfN, b0 = x, b1 = 0, o0 = x, o1 = 0 }
        end
        return x
    end
    if q.n ~= sec.pfN then q.b0 = q.o0; q.b1 = q.o1; q.n = sec.pfN end
    local d = q.b0 - x
    local e = exp(-w * dt)
    local bb = (q.b1 + w * d) * dt
    q.o0 = x + (d + bb) * e
    q.o1 = (q.b1 - w * bb) * e
    return q.o0
end

--- spr: s[1] value, s[2] speed; returns the new value.
---@param s number[]
function Ease.spr(s, to, w, z, dt)
    s[2] = (s[2] + w * w * (to - s[1]) * dt) / (1 + 2 * z * w * dt + w * w * dt * dt)
    s[1] = s[1] + s[2] * dt
    return s[1]
end

function Ease.damp(cur, target, rate, dt) return target + (cur - target) * exp(-rate * dt) end

return Ease
