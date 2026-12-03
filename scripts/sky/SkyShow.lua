-- What the sky shows besides its light: the night's show (a nebula night, an aurora night or a night of stars alone),
-- the aurora's slow breathing, an airliner crossing far off now and then (its contrail), and the CPU side of the sky
-- shader's uniforms. Port of Cold Smoke's src/05_sky.js L203-L224 (the airliner), L226-L258 (nebula/aurora strengths,
-- show, nebShow, aurora) and L260-L291 (the uniforms Sky.draw computes; the nebula basis, cloud-sea and NSKY parts
-- belong to their own modules).
--
-- Variants: only the defaults are ported (docs/port/04 Q7): nebday a, nebnight a, moon b (a waxing gibbous moon),
-- aurora b (each night by chance: nebula 45 %, aurora 35 %, stars alone 20 %; the first night 55 / 45; never both).
--
-- Interface:
--   SkyShow.show()                      'nebula' | 'aurora' | 'none' for the night the clock is in (Clock.clock, Course.seed)
--   SkyShow.nebShow()                   the nebula's share of the sky: 1 on a nebula night, else 1 - nebNightK
--   SkyShow.aurora(t)                   the aurora's strength now (0 unless an aurora night); t = game time
--   SkyShow.plane                       the airliner's state { on, next, x, z, hx, hz, v, t0, n, len, wet, cut }
--   SkyShow.planes                      false switches the airliners off
--   SkyShow.updatePlane(t, dt, cam, fwd) once a frame after the clock moved (cam: camera position, fwd: its forward,
--                                       both {x, y, z} in the original frame)
--   SkyShow.uniforms(t, cam, out)       the sky shader's vec4s au, p, sd, mo, hi, fr, pa, pb, pc, ab (+ out.nebShow,
--                                       the factor on the nebula basis' nu.w)
--   SkyShow.reset()                     back to the load-time state (tests)
--
-- TODO(port): the rest of Sky.draw's uniforms come from modules not yet ported: nr/nu/nf (Nebula.basis()), cs (the
-- cloud sea's key blend), ns (NSKY's night-colour step, 12_nebula.js L10-L17).

local MU = require("core.MathUtil")
local Clock = require("core.Clock")
local Course = require("core.Course")
local SkyLight = require("sky.SkyLight")

local sin, cos, atan, floor, max, min = math.sin, math.cos, math.atan, math.floor, math.max, math.min
local fmod = math.fmod
local lerp = MU.lerp

local M = {
    nebDay = 0.55,       -- the nebula by day: a pale ghost on the blue, in proportion to the sky's brightness
    nebNight = 0.33,     -- by night
    nebSat = 0.45,       -- its saturation by day
    polar = 0.34,        -- the polariser: the sky 90 degrees from the sun deepens
    glare = 0.075,       -- the wide (~20 degree) glare round the sun, in the sky
    auroraK = 0.35,      -- how bright the aurora is at all
    moonB = true,        -- Variants moon b: a waxing gibbous moon (pc.z)
    planes = true,
}
local S = SkyLight.state
---@type table|nil
local Weather          -- sky/Weather.lua, looked up on first use (it requires this module)

-- the shader-style hash of the original's show/aurora (fract(sin(k * 127.1 + 311.7) * 43758.5453))
local function h(k)
    local q = sin(k * 127.1 + 311.7) * 43758.5453
    return q - floor(q)
end

--- The night's show for the night the clock is in. The pick is made per night (from the mountain's seed and which night
--- it is), so it changes only in the high afternoon (times.day), when the nebula is a pale ghost and the aurora is out.
---@return string 'nebula' | 'aurora' | 'none'
function M.show()
    local n = floor((Clock.clock - Clock.times.day) / Clock.cycle)
    local sd = Course.seed % 9973
    local r = h(n * 1.618 + sd * 0.731)
    if n == 0 then return r < 0.55 and "nebula" or "aurora" end     -- the first night always shows something
    return r < 0.45 and "nebula" or r < 0.80 and "aurora" or "none"
end

--- The nebula's share of the sky: all of it by day; at night only on a nebula night (it fades with the dusk otherwise).
---@return number
function M.nebShow()
    if M.show() == "nebula" then return 1 end
    return 1 - S.nebNightK
end

--- The aurora's strength: it breathes slowly. 0 unless tonight is an aurora night.
---@param t number game time (s)
---@return number
function M.aurora(t)
    if M.show() ~= "aurora" then return 0 end
    local x = t / 23
    local i = floor(x)
    local f = x - i
    local n = lerp(h(i), h(i + 1), f * f * (3 - 2 * f))
    local breathe = 0.7 + 0.3 * n + 0.15 * sin(t * 0.21)
    return M.auroraK * breathe
end

-- ---------------------------------------------------------------- the airliner (05_sky.js L203-L224)
-- straight and level far above, minutes apart, on its own business. It trails only while it crosses a layer of damp
-- air (half a minute of its flight); the trail it has laid thins away behind it within another minute.
local PL = {}
M.plane = PL

--- Back to the state the module loads in (tests, tools): no airliner yet, the first one due at 55 s.
function M.reset()
    PL.on, PL.next, PL.x, PL.z, PL.hx, PL.hz, PL.v = false, 55.0, 0.0, 0.0, 1.0, 0.0, 250.0
    PL.t0, PL.n, PL.len, PL.wet, PL.cut = 0.0, 0, 0.0, 90.0, 0.0
    M.planes = true
end
M.reset()

--- Move the airliner (and start the next one when its time has come).
---@param t number game time (s)
---@param dt number game frame time (s)
---@param cam number[] camera position {x, y, z} (original frame)
---@param fwd number[] camera forward {x, y, z}
function M.updatePlane(t, dt, cam, fwd)
    if not PL.on then
        if t < PL.next or M.planes == false then return end
        -- it crosses ahead of the mountain, 30-46 km off, from one side to the other on a slightly slanting course
        local rnd = MU.RNG(7001 + PL.n * 131)
        local side = (PL.n % 2 ~= 0) and 1 or -1
        local D = 30000 + 16000 * rnd()
        local a0 = atan(fwd[1], -fwd[3]) * 0.5 + (rnd() - 0.5) * 0.3
        local th = (rnd() - 0.5) * 0.7
        local cx, cz = cam[1] + D * sin(a0), cam[3] - D * cos(a0)
        PL.hx = -side * cos(th); PL.hz = sin(th)
        PL.v = 330 + 50 * rnd(); PL.wet = 26 + 12 * rnd()
        -- the damp layer starts well to one side of the valley, so the trail is drawn across the view
        local back = 9000 + D * 0.32
        PL.x = cx - PL.hx * back; PL.z = cz - PL.hz * back; PL.t0 = t; PL.len = 60; PL.cut = 0; PL.on = true
        PL.n = PL.n + 1
    end
    local age = t - PL.t0
    PL.x = PL.x + PL.hx * PL.v * dt; PL.z = PL.z + PL.hz * PL.v * dt
    PL.len = min(PL.len + PL.v * dt, 60000)
    if age > PL.wet then PL.cut = PL.cut + PL.v * dt end      -- out of the damp air: no new trail behind it
    -- gone when what it laid has thinned away
    if age > PL.wet + 62 then PL.on = false; PL.next = t + 240 + 160 * MU.hashU(PL.n * 977) * MU.U2F end
end

-- ---------------------------------------------------------------- the sky shader's own uniforms (05_sky.js L260-L291)

local function v4(out, k)
    local v = out[k]
    if not v then v = { 0.0, 0.0, 0.0, 0.0 }; out[k] = v end
    return v
end

--- The CPU part of Sky.draw's uniforms, by the original's names (vec4 each, 1-based): au (aurora strength, its lower
--- edge 0.12, drift, time), p (nebula day/night, polariser, nebula saturation), sd (sun disc rgb, 1 = sun / 0 = moon),
--- mo (moon direction, moonVis), hi (sunHi, night), fr (sunFar under the overcast, aircraft strobe), pa/pb (airliner
--- relative position, height, on / heading, trail length, speed), pc (trail cut, glare, gibbous moon * night, 0),
--- ab (anti-solar). Also out.nebShow (multiply the nebula basis' nu.w by it). Weather's wa..wg are Weather.sky.
---@param t number game time (s)
---@param cam number[] camera position {x, y, z} (original frame)
---@param out table|nil reused if given
---@return table
function M.uniforms(t, cam, out)
    out = out or {}
    -- strobes: two quick white flashes and a slow red beacon
    local ph = fmod(t * 0.9, 1)
    local strobe = (ph < 0.045 or (ph > 0.13 and ph < 0.175)) and 1 or 0
    local beacon = max(0, sin(t * 4.2)) ^ 8
    -- under the overcast the far summits lose the sun with everything else (Weather requires this module, so it is
    -- looked up on first use rather than at load)
    Weather = Weather or require("sky.Weather")
    local wk = Weather.sunK ~= nil and Weather.sunK or 1
    local a = v4(out, "au"); a[1], a[2], a[3], a[4] = M.aurora(t), 0.12, t * 0.0035, t
    a = v4(out, "p")
    a[1], a[2] = M.nebDay * 1, M.nebNight * S.nebNightK * 1                -- (nebday a, nebnight a: x 1)
    a[3], a[4] = M.polar * lerp(0.5, 1, S.milk), lerp(1.0, M.nebSat, S.milk)
    a = v4(out, "sd"); a[1], a[2], a[3], a[4] = S.disc[1], S.disc[2], S.disc[3], S.isMoon and 0 or 1
    a = v4(out, "mo"); a[1], a[2], a[3], a[4] = S.moonDir[1], S.moonDir[2], S.moonDir[3], S.moonVis
    a = v4(out, "hi"); a[1], a[2], a[3], a[4] = S.sunHi[1], S.sunHi[2], S.sunHi[3], S.night
    a = v4(out, "fr"); a[1], a[2], a[3], a[4] = S.sunFar[1] * wk, S.sunFar[2] * wk, S.sunFar[3] * wk, strobe + 0.5 * beacon
    a = v4(out, "pa")
    if PL.on then a[1], a[2], a[3], a[4] = PL.x - cam[1], PL.z - cam[3], S.hiAlt, 1
    else a[1], a[2], a[3], a[4] = 0, 0, S.hiAlt, 0 end
    a = v4(out, "pb"); a[1], a[2], a[3], a[4] = PL.hx, PL.hz, PL.len, PL.v
    a = v4(out, "pc"); a[1], a[2], a[3], a[4] = PL.cut, M.glare, (M.moonB and 1 or 0) * S.night, 0
    a = v4(out, "ab"); a[1], a[2], a[3], a[4] = S.anti[1], S.anti[2], S.anti[3], S.anti[4]
    out.nebShow = M.nebShow()
    return out
end

return M
