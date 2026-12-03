-- The light of the time of day: the sun's and moon's colours at the ground, the sky's fill light, the bright band low on
-- the sun's bearing, the anti-solar sky, the lens's exposure and the sky's graduated filter, all from the one atmosphere
-- model (sky/Atmo.lua). Port of Cold Smoke's src/05_sky.js L4-L5 (state), L112-L193 (sunDir/moonDir, moonStep,
-- computeLight, the constants, update), L194-L201 (the LUT re-bake decision) and the sky part of
-- 90_render.js computeGlobals L64-L85 (Post.exposure/flare/burst/ghosts and the sky's shader globals).
--
-- The clock and the true sun live in core/Clock.lua; this module reads them and writes Clock.elev (the elevation of the
-- light: the sun, or the moon once the sun is well under) so Clock.sunDir() follows.
--
-- Interface:
--   SkyLight.state            the SkyState (data only; see the field list below). The clear-sky values: the weather
--                             never writes here (it works on the frame's globals, as the original's Weather.globals
--                             works on the uniform buffer and leaves Sky's own fields alone).
--   SkyLight.G                the frame's sky globals (the original's G entries): built by SkyLight.frame, then
--                             overridden by Weather.globals. What the renderer uploads.
--   SkyLight.update(t)        moonStep + computeLight when the sun (or, at night, the moon) has moved enough. t = game time.
--   SkyLight.frame(t, dt)     update(t), then fill SkyLight.G (call Weather.globals(SkyLight.G, dt) right after).
--   SkyLight.computeLight(e)  recompute every light colour now; e overrides the sun's elevation (tests, tools).
--   SkyLight.sliceMs          nil (default: every recompute at once) or ms a frame: update's recomputes for the sun's
--                             and moon's own slow motion then run over a few frames and apply at once (the game's
--                             frame: SkyRenderer.init sets it); jumps are still computed at once.
--   SkyLight.moonStep(t)      the moon's height for this frame (called by update).
--   SkyLight.lutBake()        true when the sky LUT must be re-baked (then state.lutP / state.lutQ are its uniforms).
--   SkyLight.fog(camY, density, alpine, out)   the fogA vec4 (90_render.js L67-L68).
--   SkyLight.reset()          back to the load-time state (tests).
--
-- SkyState fields (original frame, vectors are 1-based {x, y, z} / {r, g, b}):
--   clock, sunElev (true sun), elev (the light), moonElev, isMoon, sunDir (to the light), trueSun, moonDir,
--   sunCol (key light at the ground, behind the far skyline at sunset), disc (sun disc colour, never hidden),
--   sunFar (900 m higher: far summits, cumulus), sunHi (8600 m higher: cirrus, contrails), ambSky, ambGnd, twi,
--   anti {earth-shadow edge, Venus belt, earth shadow, sky brightness 8 deg up}, exposure, nd, sceneL,
--   night, lights (city), stars, moonVis, milk, nebNightK, lampK (headlamp), moonSky (the moon's share of the sky light)

local MU = require("core.MathUtil")
local Clock = require("core.Clock")
local Atmo = require("sky.Atmo")

local sin, cos, asin, exp, abs, max, floor = math.sin, math.cos, math.asin, math.exp, math.abs, math.max, math.floor
local fmod = math.fmod
local smooth, clamp = MU.smooth, MU.clamp
local PI = math.pi

local M = {}

-- moonlight as film shows it: silver-blue; and the night sky's own faint light
local MT = { 0.635, 0.795, 1.128 }
local NIGHT = { 0.0041, 0.0052, 0.0087 }
M.MT, M.NIGHT = MT, NIGHT

---@class SkyState
local S = {
    alt = 3200,               -- the observer's height above sea level (m)
    E = 22,                   -- the sun's irradiance scale
    moonK = 0.034,            -- the moon's light relative to the sun's
    skyline = 0.027,          -- elevation of the far ranges' skyline on the sun's bearing (rad)
    hiAlt = 8600,             -- height of the cirrus and contrails above the observer (m)
    -- tuned constants (05_sky.js L191)
    sunsetStop = 0.30, nightStop = 0.20, nightGrey = 0.36, twiK = 0.5, expDay = 0.145, keyL = 2.46,
    expGamma = 0.65, ndGamma = 0.42,
    moonRate = 1,             -- 0: the moon stands still under a held clock
    -- live values
    clock = 0.0, sunElev = 0.20, elev = 0.20, moonElev = 0.27, isMoon = false,
    night = 0.0, lights = 0.0, stars = 0.0, moonVis = 0.0, milk = 1.0, nebNightK = 0.0, lampK = 0.0,
    moonSky = 0.0, exposure = 0.145, nd = 1.0, sceneL = 0.0,
    sunDir = { 0.0, 0.0, -1.0 }, trueSun = { 0.0, 0.0, -1.0 }, moonDir = { 0.0, 0.0, -1.0 },
    sunCol = { 0.0, 0.0, 0.0 }, disc = { 0.0, 0.0, 0.0 }, sunFar = { 0.0, 0.0, 0.0 }, sunHi = { 0.0, 0.0, 0.0 },
    ambSky = { 0.0, 0.0, 0.0 }, ambGnd = { 0.0, 0.0, 0.0 }, twi = { 0.0, 0.0, 0.0 }, anti = { 0.0, 0.0, 0.0, 0.0 },
    -- recompute book-keeping (05_sky.js S.update / moonStep / bakeLut)
    moonT = nil, moonIrr = nil, lightElev = nil, lightAz = nil, lightMoon = nil,
    lutSun = -99.0, lutMoon = -99.0,
    lutP = { 0.0, 0.0, 0.0, 0.0 },   -- the LUT bake's p uniform: sun elevation, alt, moon elevation, 0
    lutQ = { 0.0, 0.0, 0.0, 0.0 },   -- q: the moonlit air's colour (MT * moonSky), 1 when the moon adds to the table
}
M.state = S

-- the moon's journey (05_sky.js L118-L126): one smooth wave of a phase between lo and hi; `at` its height at nightfall
local MW = { lo = 0.105, hi = 0.42, v = 1.0e-3 * 600 / 1440, k = 0.985, at = 0.27, drift = 0.0, t = nil, clock = 0.0, lut = -9.0 }
S.moonWay = MW

local function fill(v, ...)
    local n = select("#", ...)
    for i = 1, n do v[i] = select(i, ...) end
end

--- Back to the state the module loads in (tests, tools): the live values, the moon's drift and the recompute
--- book-keeping. Tables keep their identity (other modules hold them). The tuned constants are left alone.
function M.reset()
    S.clock, S.sunElev, S.elev, S.moonElev, S.isMoon = 0.0, 0.20, 0.20, 0.27, false
    S.night, S.lights, S.stars, S.moonVis, S.milk, S.nebNightK, S.lampK = 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0
    S.moonSky, S.exposure, S.nd, S.sceneL = 0.0, 0.145, 1.0, 0.0
    fill(S.sunDir, 0.0, 0.0, -1.0); fill(S.trueSun, 0.0, 0.0, -1.0); fill(S.moonDir, 0.0, 0.0, -1.0)
    for _, k in ipairs({ "sunCol", "disc", "sunFar", "sunHi", "ambSky", "ambGnd", "twi" }) do fill(S[k], 0.0, 0.0, 0.0) end
    fill(S.anti, 0.0, 0.0, 0.0, 0.0); fill(S.lutP, 0.0, 0.0, 0.0, 0.0); fill(S.lutQ, 0.0, 0.0, 0.0, 0.0)
    S.moonT, S.moonIrr, S.lightElev, S.lightAz, S.lightMoon = nil, nil, nil, nil, nil
    S.lutSun, S.lutMoon = -99.0, -99.0
    S.moonRate = 1
    MW.drift, MW.t, MW.clock, MW.lut = 0.0, nil, 0.0, -9.0
    Clock.elev = nil
    if M._dropJob then M._dropJob() end
end

-- direction toward elevation el on the sun's bearing (azimuth from -z toward +x)
local function dirOf(el, out)
    local az, ce = Clock.az, cos(el)
    out[1] = sin(az) * ce; out[2] = sin(el); out[3] = -cos(az) * ce
    return out
end

local function lum3(r, g, b) return 0.2126 * r + 0.7152 * g + 0.0722 * b end
M.lum3 = lum3

local function setElev(el)
    S.elev = el
    Clock.elev = el
end

--- The moon's height this frame. Its phase moves with the day's clock; while the clock is held it drifts with game
--- time instead (so it is never nailed to the sky); a clock wound by hand melts the held drift away.
---@param t number game time (s)
function M.moonStep(t)
    local A = 0.5 * (MW.hi - MW.lo)
    local ak = asin(MW.k)
    local clk = Clock.clock
    local dC = MW.t == nil and 0 or clk - MW.clock
    local dT = MW.t == nil and 0 or t - MW.t
    MW.t = t; MW.clock = clk
    if Clock.sunEl > 0.115 then
        MW.drift = 0
    elseif abs(dC) > 3 * abs(dT) then
        MW.drift = MW.drift * exp(-abs(dC) / 30)
    elseif dC == 0 then
        MW.drift = MW.drift + dT * S.moonRate * (Clock.cycle / 600)
    end
    -- the wave is folded at the high afternoon (times.day), while the moon is lost in the glare
    local ph0 = PI - asin(sin(ak * (MW.at - MW.lo - A) / A) / MW.k)
    local cyc, seam = Clock.cycle, Clock.times.day
    local c = fmod(fmod(clk - seam, cyc) + cyc, cyc)
    local night0 = fmod(fmod(Clock.times.night - seam, cyc) + cyc, cyc)
    S.moonElev = MW.lo + A + A * asin(MW.k * sin(ph0 + (c - night0 + MW.drift) * MW.v * ak / (A * MW.k))) / ak
    dirOf(S.moonElev, S.moonDir)
    if S.isMoon then setElev(S.moonElev) end
    if Clock.sunEl < 0.06 and S.lightMoon ~= nil and abs(S.moonElev - S.lightMoon) > 0.0004 then S.lightElev = nil end
    if S.moonSky > 1e-5 and abs(S.moonElev - MW.lut) > 0.002 then MW.lut = S.moonElev; S.lutSun = -99 end
end

local sunV, moonV, tmpV = { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }
local ZERO3 = { 0.0, 0.0, 0.0 }

-- computeLight in two halves. integrals(): every atmosphere integral the light colours need, for the sun at elevation
-- e and, when its light is wanted and not known yet, the moon at elevation mElev, into R (the costly half: ~1.5 ms of
-- Lua on a desktop, ~3 ms with the moon; pause, when given, is called between integrals and after each of the 24
-- irradiance directions, ~0.1 ms apart). apply(): the colours from them, all written at once (so a sliced computation
-- never leaves the light half old, half new).
-- The moon's transmittance and irradiance are multiplied by exactly 0 while the sun is >= 0.05 rad up (moonSky and
-- the moon's key light are 0 there): they are not computed then (S.moonT stays unknown until they are wanted), which
-- leaves every value as it was and halves the daytime cost.
local function integrals(e, mElev, R, pause)
    local az = Clock.az
    local sx, sy, sz = table.unpack(dirOf(e, sunV))
    local alt = S.alt
    R.e, R.sx, R.sy, R.sz = e, sx, sy, sz
    R.tr0, R.tr1, R.tr2 = Atmo.transmit(alt, sx, sy, sz)
    R.ir0, R.ir1, R.ir2 = Atmo.irradiance(sx, sy, sz, alt, pause)
    R.mT, R.mI = nil, nil
    if not S.moonT and e < 0.05 then
        local mx, my, mz = table.unpack(dirOf(mElev, moonV))
        local a, b, c = Atmo.transmit(alt, mx, my, mz)
        R.mT = { a, b, c }
        a, b, c = Atmo.irradiance(mx, my, mz, alt, pause)
        R.mI = { a, b, c }
    end
    if not (e < -0.05) then
        R.f0, R.f1, R.f2 = Atmo.transmit(alt + 900, sx, sy, sz)
        R.h0, R.h1, R.h2 = Atmo.transmit(alt + S.hiAlt, sx, sy, sz)
    end
    if pause then pause() end
    local ax, ay, az2 = table.unpack(dirOf(0.02, tmpV))
    R.a0, R.a1, R.a2 = Atmo.scatter(ax, ay, az2, sx, sy, sz, alt)
    if pause then pause() end
    ax, ay, az2 = table.unpack(dirOf(0.06, tmpV))
    R.b0, R.b1, R.b2 = Atmo.scatter(ax, ay, az2, sx, sy, sz, alt)
    if pause then pause() end
    local ce = cos(0.14)
    R.n0, R.n1, R.n2 = Atmo.scatter(-sin(az) * ce, sin(0.14), cos(az) * ce, sx, sy, sz, alt)
end

local function apply(R)
    local e = R.e
    local k = S.E / PI
    local tr0, tr1, tr2 = R.tr0, R.tr1, R.tr2
    local ir0, ir1, ir2 = R.ir0, R.ir1, R.ir2
    if R.mT then S.moonT = R.mT; S.moonIrr = R.mI end
    S.night = smooth(0.0, -0.17, e); S.lights = smooth(0.035, -0.09, e); S.stars = smooth(-0.03, -0.16, e)
    S.moonVis = smooth(0.11, -0.03, e); S.milk = smooth(0.03, 0.22, e)
    S.nebNightK = smooth(0.02, -0.17, e)
    S.lampK = smooth(-0.015, -0.085, e)                       -- the skier's headlamp comes on at dusk
    -- the far ranges stand in front of the sun for the last of its descent
    local vis = smooth(S.skyline - 0.0075, S.skyline + 0.0075, e)
    -- the moon takes over as the key light when the sun is well under
    S.isMoon = e < -0.05
    setElev(S.isMoon and S.moonElev or e)
    S.moonSky = S.moonK * smooth(0.05, -0.12, e)              -- its share of the sky's own light
    local mk = S.moonK * smooth(-0.05, -0.15, e)
    local mT = S.moonT or ZERO3                               -- (unknown only where it is multiplied by 0)
    local mo0, mo1, mo2 = mT[1] * k * mk * MT[1], mT[2] * k * mk * MT[2], mT[3] * k * mk * MT[3]
    local d = S.disc
    d[1], d[2], d[3] = tr0 * k, tr1 * k, tr2 * k
    local sc = S.sunCol
    if S.isMoon then sc[1], sc[2], sc[3] = mo0, mo1, mo2
    else sc[1], sc[2], sc[3] = tr0 * k * vis, tr1 * k * vis, tr2 * k * vis end
    -- what stands higher keeps the sun longer: the far summits and the cumulus, higher still the cirrus and contrails
    local gone = smooth(-0.05, -0.022, e)
    local sf, sh = S.sunFar, S.sunHi
    if S.isMoon then
        sf[1], sf[2], sf[3] = mo0, mo1, mo2
        sh[1], sh[2], sh[3] = mo0, mo1, mo2
    else
        local a, b, c = R.f0, R.f1, R.f2
        sf[1], sf[2], sf[3] = a * k * gone, b * k * gone, c * k * gone
        a, b, c = R.h0, R.h1, R.h2
        sh[1], sh[2], sh[3] = a * k * gone, b * k * gone, c * k * gone
    end
    local mI, ms, nt = S.moonIrr or ZERO3, S.moonSky, S.night
    local as = S.ambSky
    as[1] = ir0 * k + mI[1] * k * ms * MT[1] + NIGHT[1] * nt
    as[2] = ir1 * k + mI[2] * k * ms * MT[2] + NIGHT[2] * nt
    as[3] = ir2 * k + mI[3] * k * ms * MT[3] + NIGHT[3] * nt
    -- by night the fill light is pulled a third of the way to grey (the moonlit air is too dim to be seen blue)
    do
        local g, q = lum3(as[1], as[2], as[3]), S.nightGrey * nt
        for i = 1, 3 do as[i] = as[i] + (g - as[i]) * q end
    end
    -- light bounced up from the surrounding snow
    local se = sin(S.elev)
    local up = max(0, se)
    local f = up * 0.9 + 0.2 * smooth(-0.05, 0.15, se)
    local ag = S.ambGnd
    for i = 1, 3 do ag[i] = 0.5 * (sc[i] * f + as[i] * 0.8) end
    -- the band of bright sky low on the sun's bearing: after sunset it lights the slope that faces it
    do
        local a0, a1, a2 = R.a0, R.a1, R.a2
        local b0, b1, b2 = R.b0, R.b1, R.b2
        local tw, E, tk = S.twi, S.E, S.twiK
        tw[1] = (a0 + b0) * 0.5 * E * tk; tw[2] = (a1 + b1) * 0.5 * E * tk; tw[3] = (a2 + b2) * 0.5 * E * tk
    end
    -- the sky opposite the sun: the earth's shadow edge, the Venus belt over it, the shadow's own blue band, and how
    -- bright the air is there 8 degrees up
    do
        local r, g, b = R.n0, R.n1, R.n2
        local an = S.anti
        an[1] = -2.2 * e - 0.02
        an[2] = smooth(0.115, 0.035, e) * smooth(-0.14, -0.045, e)
        an[3] = smooth(0.02, -0.025, e) * smooth(-0.22, -0.11, e)
        an[4] = lum3(r, g, b) + 0.004
    end
    -- the lens opens as the light goes, but not all the way: dusk should feel like dusk
    local tw = S.twi
    local L = lum3(sc[1], sc[2], sc[3]) * 0.33 + lum3(as[1], as[2], as[3]) * 1.9 + lum3(tw[1], tw[2], tw[3]) * 0.5
    S.sceneL = L
    local ex = clamp(S.expDay * (S.keyL / L) ^ S.expGamma, S.expDay, 2.6)
    -- with the sun on the skyline it is stopped down for the sky (the land goes toward silhouette)
    ex = ex * (1 - S.sunsetStop * smooth(0.10, 0.05, e) * smooth(-0.07, -0.02, e))
    -- night is shown as night: the moonlit snow sits well under middle grey
    ex = ex * (1 - S.nightStop * S.night)
    S.exposure = ex
    -- a graduated filter holds the sky back as the lens opens: the blue stays deep and the afterglow keeps its colour
    S.nd = (S.expDay / ex) ^ S.ndGamma
end

local syncR = {}
--- Recompute every light colour from the atmosphere now. e: the sun's elevation (defaults to the clock's sun).
--- (~1.5 ms of Lua on a desktop by day, ~3 ms when the moon's colours are redone too; the game's frame spreads it
--- over frames instead, see M.sliceMs.)
---@param e number|nil
function M.computeLight(e)
    e = e or Clock.sunEl
    S.sunElev = e
    integrals(e, S.moonElev, syncR, nil)
    apply(syncR)
end

-- Time-sliced recomputes (the game's frame: SkyRenderer.init sets M.sliceMs). A recompute the sun or moon asks for
-- by its own slow motion runs as a coroutine, at most sliceMs of it a frame (2-5 frames on a desktop), and its colours
-- apply at once when it is done: the light then lags its sun by those frames, far less than the 0.0004 rad step the
-- original already allows. A jump (the clock set by hand, the first frame, the sun's bearing changed) is computed at
-- once, as the original. Without sliceMs (tests, tools) every recompute is immediate, as the original.
M.sliceMs = nil
local JUMP = 0.01                       -- rad of sun or moon since the last recompute that counts as a jump
local job, jobR = nil, {}
local jobE, lastE, lastMoon = 0.0, nil, nil
local jobDeadline = 0.0
local clock = os.clock
local function jobPause()
    if clock() > jobDeadline then coroutine.yield() end
end
local function lightJob(e, mElev)
    integrals(e, mElev, jobR, jobPause)
    apply(jobR)
end

-- (SkyLight.reset: no recompute in flight)
function M._dropJob() job = nil; lastE, lastMoon = nil, nil end

local function resumeJob()
    jobDeadline = clock() + M.sliceMs / 1000
    local ok, err = coroutine.resume(job, jobE, S.lightMoon)
    if not ok then
        print("[SkyLight] ERROR: light job: " .. tostring(err))
        job = nil
        S.lightElev = nil                   -- (recompute next frame)
    elseif coroutine.status(job) == "dead" then
        job = nil
    end
end

--- Once a frame before the globals are built: moves the moon, and refreshes the light colours when the sun has moved
--- more than 0.0004 rad (or, with the sun low, when the moon has).
---@param t number game time (s)
function M.update(t)
    M.moonStep(t)
    S.clock = Clock.clock
    local se = Clock.sunEl
    S.sunElev = se
    local ran = false
    if job then
        if abs(se - jobE) > JUMP or not M.sliceMs then
            job = nil                           -- (a jump while it ran: recomputed at once below)
            S.lightElev = nil
        else
            resumeJob()
            ran = true
        end
    end
    if not job and not ran and (S.lightElev == nil or abs(S.lightElev - se) > 0.0004 or S.lightAz ~= Clock.az) then
        local jump = lastE == nil or abs(lastE - se) > JUMP or S.lightAz ~= Clock.az
            or abs((lastMoon or S.moonElev) - S.moonElev) > JUMP
        S.lightElev = se; S.lightAz = Clock.az
        if S.lightMoon ~= S.moonElev then S.moonT = nil end
        S.lightMoon = S.moonElev
        lastE, lastMoon = se, S.moonElev
        if M.sliceMs and not jump then
            job = coroutine.create(lightJob)
            jobE = se
            resumeJob()
        else
            M.computeLight()
        end
    end
    dirOf(S.elev, S.sunDir)
    dirOf(se, S.trueSun)
end

--- Whether the sky LUT must be re-baked this frame (05_sky.js bakeLut): the sun moved > 0.002 rad or the moon's share of
--- the sky light changed > 0.0006 (moonStep also forces it when the moon itself has moved > 0.002). When true,
--- state.lutP / state.lutQ hold the bake's uniforms.
---@return boolean
function M.lutBake()
    if abs(S.lutSun - S.sunElev) < 0.002 and abs(S.lutMoon - S.moonSky) < 0.0006 then return false end
    S.lutSun = S.sunElev; S.lutMoon = S.moonSky
    local p, q, ms = S.lutP, S.lutQ, S.moonSky
    p[1], p[2], p[3], p[4] = S.sunElev, S.alt, S.moonElev, 0
    q[1], q[2], q[3], q[4] = MT[1] * ms, MT[2] * ms, MT[3] * ms, ms > 1e-5 and 1 or 0
    return true
end

-- ---------------------------------------------------------------- the frame's sky globals (90_render.js L63-L85)

M.R = {
    exposureBias = 1,                  -- Render.exposureBias
    lampPower = 37,                    -- Render.lampPower: headlamp strength = lampK * 37 (* the skier's own lamp switch)
    cloudWind = { -5.5, -2.5 },        -- drift of the ground's cloud shadows (m/s)
    cloudShade = 0.86,                 -- their darkness
    cloudCover = 0.60,                 -- their coverage threshold (heavy snow takes it to 0.46)
    discK = 260,                       -- sunCol.w: the disc's intensity
}

---@class SkyGlobals
local G = {
    sunDir = { 0.0, 0.0, -1.0 }, milk = 1.0,           -- U.sunDir xyz, w
    sunCol = { 0.0, 0.0, 0.0 }, discK = 260,           -- U.sunCol rgb, w
    ambSky = { 0.0, 0.0, 0.0 }, exposure = 0.145,      -- U.ambSky rgb, w (= Post.exposure)
    ambGnd = { 0.0, 0.0, 0.0 },                        -- U.ambGnd rgb (w is the spindrift, not the sky's)
    twi = { 0.0, 0.0, 0.0 }, overcast = 0.0,          -- U.twi rgb, w (kc: how overcast, for skyLut)
    skyP = { 0.0, 0.0, 0.0, 0.0 },                     -- U.skyP: E * nd, time * 0.004, lights, stars
    cloudP = { 0.0, 0.0, 0.86, 0.60 },                 -- U.cloudP: drift x, drift y, darkness, coverage
    flare = 1.0, burst = 1.0, ghosts = 1.0,            -- Post.flare / burst / ghosts (the lens)
    lamp = 0.0,                                        -- headlamp strength before the skier's own switch (lampK * 37)
    sunElev = 0.20,                                    -- U.sunScr.w: the light's elevation
}
M.G = G

--- update(t), then the frame's sky globals into SkyLight.G (then Weather.globals(SkyLight.G, dt) overrides them).
---@param t number game time (s)
---@param dt number game frame time (s)
---@return SkyGlobals
function M.frame(t, dt)
    M.update(t)
    local R = M.R
    G.exposure = S.exposure * R.exposureBias
    G.flare = S.isMoon and 0.55 or 1
    G.burst = S.isMoon and 0.0 or 1
    G.ghosts = S.isMoon and 0.25 or 1
    local d = G.sunDir
    d[1], d[2], d[3] = S.sunDir[1], S.sunDir[2], S.sunDir[3]
    G.milk = S.milk
    local a, b, c, w = G.sunCol, G.ambSky, G.ambGnd, G.twi
    for i = 1, 3 do
        a[i] = S.sunCol[i]; b[i] = S.ambSky[i]; c[i] = S.ambGnd[i]; w[i] = S.twi[i]
    end
    G.discK = R.discK
    G.overcast = 0
    local p = G.skyP
    p[1], p[2], p[3], p[4] = S.E * S.nd, t * 0.004, S.lights, S.stars
    local cp, cw = G.cloudP, R.cloudWind
    cp[1], cp[2], cp[3], cp[4] = fmod(t * cw[1], 1024), fmod(t * cw[2], 1024), R.cloudShade, R.cloudCover
    G.lamp = S.lampK * R.lampPower
    G.sunElev = S.elev
    return G
end

--- The fog vec4 U.fogA: density (the Feel's per-segment density, default 0.00016; x 0.22 on the alpine mountains),
--- height falloff 1/900, reference height 700 m under the camera, far fade 9000 m. camY in render space.
---@param camY number
---@param density number|nil
---@param alpine boolean|nil
---@param out number[]|nil
---@return number[]
function M.fog(camY, density, alpine, out)
    out = out or {}
    out[1] = (density or 0.00016) * (alpine and 0.22 or 1)
    out[2] = 1 / 900; out[3] = camY - 700; out[4] = 9000
    return out
end

--- The moon's direction now (a fresh or reused {x, y, z}).
---@param out number[]|nil
---@return number[]
function M.moonDir(out) return dirOf(S.moonElev, out or {}) end

return M
