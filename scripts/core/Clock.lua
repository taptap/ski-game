-- The day clock: one unit is one in-game minute and one second of GAME time (slowed by the slow motion), so a whole
-- day (cycle 1440) lasts 24 real minutes. It only moves during a run; the title page stays at the time it was set to.
-- Port of Cold Smoke's src/05_sky.js L4-L27 (clock, times, the DAY table of the sun's height and its easing,
-- setClock) and 99_main.js L200 (the clock moving on while skiing). The sun keeps its compass bearing (az = -0.2)
-- all day; only its height changes.
--
-- Interface:
--   Clock.clock            minutes from midnight (0..1440 while running; setClock accepts any value)
--   Clock.cycle            1440
--   Clock.times            { day = 619.7 (10:20, the run's start), golden, sunset, dusk, night, dawn, sunrise }
--   Clock.rate             nil = 1 clock minute per game second; 0 stops the clock (dev); any other number scales it
--   Clock.az               the sun's azimuth (rad), -0.2
--   Clock.elev             the LIGHT's elevation (sun, or the moon once the sun is down) - set by the sky port;
--                          nil until then, and sunDir() falls back to the true sun
--   Clock.elevAt(t)        the sun's elevation (rad) at clock time t
--   Clock.setClock(t)      set the time (also what replays restore)
--   Clock.sunElev()        the true sun's elevation now (rad)
--   Clock.trueSun(out)     unit vector to the true sun {x, y, z} (original frame: y up, downhill -z)
--   Clock.sunDir(out)      unit vector to the light (Clock.elev, else the true sun)
--   Clock.advance(dt)      call every frame from the main loop with the GAME dt: moves the clock only in a run

local G = require("core.Game")

local fmod, sin, cos = math.fmod, math.sin, math.cos

---@class SkiClock
---@field rate number|nil
---@field elev number|nil
local C = {
    clock = 0.0,
    cycle = 1440,
    az = -0.2,
    rate = nil,
    elev = nil,
    sunEl = 0.20,          -- the true sun's elevation at `clock` (the original's Sky.sunElev field)
}

-- the day, as { minutes from midnight, height of the sun (rad) }: the day fills 06:00-18:30 and the night the rest; a
-- long low afternoon (11 degrees up: the sun is in the picture and every ripple of the slope has a shadow), the hour
-- of gold, the sun held on the far skyline, then dusk, the dark, and the morning
local DE = 0.20
local DAY = {
    { 0, -0.22 }, { 230.1, -0.22 }, { 325.4, -0.03 }, { 376.6, 0.06 }, { 463.9, DE }, { 619.7, DE }, { 765.1, DE },
    { 1004, 0.075 }, { 1121.5, 0.034 }, { 1173.5, 0.012 }, { 1352.5, -0.22 }, { 1440, -0.22 },
}
local NDAY = #DAY
C.DAY = DAY

--- The sun's elevation (rad) at clock time t (minutes; wraps around the day).
---@param t number
---@return number
function C.elevAt(t)
    local cy = C.cycle
    t = fmod(fmod(t, cy) + cy, cy)
    for i = 2, NDAY do
        if t <= DAY[i][1] then
            local a, b = DAY[i - 1], DAY[i]
            local f = (t - a[1]) / (b[1] - a[1])
            -- ease out of and into the long holds
            if i > 2 and DAY[i - 2][2] == a[2] and a[2] ~= b[2] then
                f = f * f * (2 - f)
            elseif i < NDAY and DAY[i + 1][2] == b[2] and a[2] ~= b[2] then
                f = 1 - (1 - f) * (1 - f) * (1 + f)
            end
            return a[2] + (b[2] - a[2]) * f
        end
    end
    return DAY[1][2]
end

-- the run begins at `day`, 10:20, still the low afternoon sun; sunrise 06:00, sunset 18:30
C.times = { day = 619.7, golden = 968.7, sunset = 1110, dusk = 1219.7, night = 1424.7, dawn = 299.4, sunrise = 360 }

--- Set the clock (minutes from midnight).
---@param t number
function C.setClock(t)
    C.clock = t
    C.sunEl = C.elevAt(t)
end

--- The true sun's elevation now (rad).
---@return number
function C.sunElev() return C.sunEl end

local function dirOf(el, out)
    out = out or {}
    local ce = cos(el)
    out[1] = sin(C.az) * ce; out[2] = sin(el); out[3] = -cos(C.az) * ce
    return out
end

--- Unit vector toward the true sun (original frame).
---@param out number[]|nil reused if given
---@return number[]
function C.trueSun(out) return dirOf(C.sunEl, out) end

--- Unit vector toward the light that lights the scene: Clock.elev once the sky sets it (sun or moon), else the sun.
---@param out number[]|nil reused if given
---@return number[]
function C.sunDir(out) return dirOf(C.elev or C.sunEl, out) end

--- The day moves on while you ski (the title page stays put). dt: game time (s), slow motion included.
---@param dt number
function C.advance(dt)
    if G.mode == "run" and C.rate ~= 0 then C.setClock(C.clock + dt * (C.rate or 1)) end
end

C.setClock(C.times.day)      -- the picture opens in the afternoon

return C
