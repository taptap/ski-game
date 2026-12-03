-- The original's CSS transitions, on the interface's own (real-time) clock: opacity and translate eased with the
-- CSS curves, each with its own delay (transition-delay), so the title's lines come in one after another, a layer
-- fades in over 0.9 s and out over 0.7 s, and so on.
--
-- Values are written straight into the widget's render props (opacity / translateX / translateY / scale), which the
-- UI renderer reads every frame, so an animation never re-runs the Yoga layout (Widget:SetStyle would, each call).
--
--   A.to(w, { opacity = 1, translateY = 0 }, dur, ease, delay)   animate from the current value
--   A.set(w, { opacity = 0 })                                     jump there (cancels what is running on w)
--   A.update(dt)                                                  once a frame
--   A.EASE, A.OUT, A.SMOOTH                                       CSS ease, cubic-bezier(.2,.6,.2,1), cubic-bezier(.3,0,.2,1)

local A = {}

-- ---------------------------------------------------------------- cubic-bezier easing (as CSS)
local function bezier(x1, y1, x2, y2)
    local function bx(t) local u = 1 - t; return 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t end
    local function by(t) local u = 1 - t; return 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t end
    local function dbx(t) local u = 1 - t; return 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2) end
    return function(x)
        if x <= 0 then return 0 end
        if x >= 1 then return 1 end
        local t = x
        for _ = 1, 8 do
            local d = dbx(t)
            if math.abs(d) < 1e-6 then break end
            t = t - (bx(t) - x) / d
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        -- (bisection polish where Newton wandered)
        local lo, hi = 0, 1
        for _ = 1, 12 do
            if math.abs(bx(t) - x) < 1e-5 then break end
            if bx(t) < x then lo = t else hi = t end
            t = (lo + hi) / 2
        end
        return by(t)
    end
end
A.bezier = bezier
A.EASE = bezier(0.25, 0.1, 0.25, 1)          -- CSS `ease`
A.OUT = bezier(0.2, 0.6, 0.2, 1)             -- the original's cubic-bezier(.2, .6, .2, 1)
A.SMOOTH = bezier(0.3, 0, 0.2, 1)            -- the veil's cubic-bezier(.3, 0, .2, 1)
A.INOUT = bezier(0.42, 0, 0.58, 1)           -- CSS ease-in-out
A.LINEAR = function(x) return x end

local running = {}          -- widget -> { prop -> { from, to, t, dur, delay, ease } }

local DEFAULT = { opacity = 1, translateX = 0, translateY = 0, scale = 1 }

local function cur(w, k)
    local v = w.props[k]
    if v == nil then v = DEFAULT[k] or 0 end
    return v
end

-- (the UI renderer SETS nvgGlobalAlpha per widget instead of multiplying it into the parent's: a child with an
-- opacity of its own would show through a faded-out parent. So a widget faded to 0 is also skipped altogether,
-- visibility = "hidden", and given back its visibility as soon as it fades in again)
local function write(w, k, v)
    w.props[k] = v
    if w.renderProps_ then w.renderProps_[k] = nil end
    if k == "opacity" then
        if v <= 0.001 then w.props.visibility = "hidden" elseif w.props.visibility == "hidden" then w.props.visibility = nil end
    end
end

--- Animate props of w from where they are now to `to` (dur s, ease fn, after delay s).
---@param w Widget
---@param to table
---@param dur number
---@param ease function|nil
---@param delay number|nil
function A.to(w, to, dur, ease, delay)
    if not w then return end
    local r = running[w]
    if not r then r = {}; running[w] = r end
    for k, v in pairs(to) do
        local from = cur(w, k)
        if from == v and not (r[k] and r[k].to ~= v) then
            r[k] = nil
        else
            r[k] = { from = from, to = v, t = 0, dur = math.max(dur or 0, 1e-4), delay = delay or 0, ease = ease or A.EASE }
            if k == "opacity" and v > 0 and from <= 0.001 and (delay or 0) <= 0 then w.props.visibility = nil end
        end
    end
end

--- Set props now (and stop any animation of them).
---@param w Widget
---@param vals table
function A.set(w, vals)
    if not w then return end
    local r = running[w]
    for k, v in pairs(vals) do
        if r then r[k] = nil end
        write(w, k, v)
    end
end

--- Whether anything is still moving on w.
---@param w Widget
---@return boolean
function A.busy(w)
    local r = running[w]
    return r ~= nil and next(r) ~= nil
end

--- Advance every animation by dt (real seconds).
---@param dt number
function A.update(dt)
    for w, r in pairs(running) do
        for k, a in pairs(r) do
            if a.delay > 0 then
                a.delay = a.delay - dt
                if a.delay < 0 then a.t = -a.delay; a.delay = 0 end
            else
                a.t = a.t + dt
            end
            if a.delay <= 0 then
                local x = a.t / a.dur
                if x >= 1 then
                    write(w, k, a.to); r[k] = nil
                else
                    write(w, k, a.from + (a.to - a.from) * a.ease(x))
                end
            end
        end
        if next(r) == nil then running[w] = nil end
    end
end

--- Forget every animation (the tree is being rebuilt).
function A.clear()
    for w in pairs(running) do running[w] = nil end
end

return A
