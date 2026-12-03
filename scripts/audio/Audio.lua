-- Audio: everything the skier hears, synthesised as in Cold Smoke (src/18_sound.js, 18b_music.js, the sound of
-- 05b_weather.js). The public face of the audio port; see docs/port/verify-audio.md for how it is built and checked.
--
-- main.lua:
--   Audio.init(scene)            once, after the scene exists (creates a child node "Audio" for its sources)
--   Audio.event(ev)              for every entry of G.events, before they are cleared (land, takeoff, pole, brush, crash,
--                                rustle, hoof; push / near / trick are silent, as in the original)
--   Audio.frame(dt, realDt)      once a frame, after the events (dt: game time, realDt: real time)
--   Audio.setMuted(on)           the settings' sound switch (the original's Sound.setOn(not on))
--   Audio.setVolume(v)           0..1 times the original's level 0.62
-- Also: Audio.ring(k, fin, side) (a ring passed, 92_rings.js), Audio.beep(f, d, g) (the rings' countdown beeps),
-- Audio.fade(level, tau) (UI hush / replay fade), Audio.setPaused(on) (the menu: G.mode 'hold' is picked up by itself).

local Mat = require("audio.Mat")
local Sched = require("audio.Sched")
local Bus = require("audio.Bus")
local Rig = require("audio.Rig")
local Storm = require("audio.Storm")
local Music = require("audio.Music")
local OneShots = require("audio.OneShots")
local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")

local function optional(name)
    local ok, mod = pcall(require, name)
    if ok then return mod end
    return nil
end
local Feel = optional("camera.Feel")
local Weather = optional("sky.Weather")
local SkyLight = optional("sky.SkyLight")

local abs, sqrt, sin, floor, max, min = math.abs, math.sqrt, math.sin, math.floor, math.max, math.min
local sat, smooth, sign = MU.sat, MU.smooth, MU.sign

local Audio = { level = 0.62, muted = false, volume = 1.0, paused = false, ready = false, row = 1e9, tn = {}, pc = {} }

---@type Node
local node_
local beepGain_

--- Build the instrument and the score. opts.lowLatency (default true): ask the device for ~23 ms callbacks, as the
--- original's 'interactive' AudioContext (the default 100 ms buffer would put every sound 0.1-0.2 s late).
---@param scene Scene
---@param opts table|nil
function Audio.init(scene, opts)
    if Audio.ready then return end
    opts = opts or {}
    if opts.lowLatency ~= false and audio.initialized then
        audio:SetMode(20, audio.mixRate > 0 and audio.mixRate or 44100, true, true)
    end
    node_ = scene:CreateChild("Audio")
    Mat.load()
    Sched.init(node_)
    Rig.build(node_)
    Storm.build(node_)
    Music.build(node_)
    OneShots.music = Music
    -- the rings' beeps go straight out (not through the compressor or the master level), muted with the rest
    beepGain_ = Bus.gain("Beep", 1)
    Bus.out("Beep", "Master")
    if Weather and Weather.on then
        Weather.on("thunder", function(ev)
            if Audio.ready then OneShots.thunder(Sched.now() + (ev.delay or 0), ev.dist or 2000, ev.pan or 0, ev.bolt, Weather.hush) end
        end)
    end
    Audio.ready = true
    Audio.want = nil
    print("[audio] ready: mix rate " .. tostring(audio.mixRate))
end

-- ---------------------------------------------------------------- what the sound listens to (A.snapshot)

local function snapshot()
    local S = G.s
    local s = -S.p[3]
    local c = Course.at(s, Audio.pc)
    local sg = Course.segAt(s)
    local wd = Feel and Feel.wind or nil
    local mode = G.mode
    local fl = G.flight
    local clear = 0
    if S.air and Course.height then clear = S.p[2] - Course.height(S.p[1], S.p[3], 0.5) end
    return {
        run = mode == "run" or mode == "replay", park = mode == "park", title = mode == "title",
        speed = sqrt(S.v[1] * S.v[1] + S.v[2] * S.v[2] + S.v[3] * S.v[3]), contact = S.contact,
        lat = S.aReac / 9.81, skid = abs(sin(S.beta)), load = S.load / 9.81, powder = S.powder, tuck = S.tuck,
        lean = S.lean, edge = S.edge or S.lean,
        ridge = c.ridge or 0, forest = max(c.forest or 0, c.glade or 0),
        wind = wd and wd.v or nil, push = wd and wd.b or 0, tk = max(S.tuck, S.tuckIn or 0),
        air = S.air, airT = S.airT, ts = G.timeScale or 1, kind = sg and sg.type, slope = sg and sg.p and sg.p.slope,
        sun = SkyLight and SkyLight.state and SkyLight.state.sunElev or nil,
        pred = (fl and fl.on) and fl.pred or 0, clear = clear,
    }
end
Audio.snapshot = snapshot

-- the flight that has just begun (A.flight): how long it will last and how high over the snow the body will go
local function flight()
    local S = G.s
    local p, v = S.p, S.v
    local k = Course.mogK
    local T, H = 3, 0
    Course.mogK = 0.34
    local t = 1 / 30
    while t < 3 do
        local e = p[2] + v[2] * t - 4.905 * t * t - Course.height(p[1] + v[1] * t, p[3] + v[3] * t, 0.5)
        if e < 0.22 then T = t break end
        H = max(H, e)
        t = t + 1 / 30
    end
    Course.mogK = k
    local fl = G.flight
    return (fl and fl.on and (fl.pred or 0) > 0) and fl.pred or T + S.airT, H
end

-- ---------------------------------------------------------------- events (A.event, L417-L430)

---@param ev table
function Audio.event(ev)
    if not Audio.ready then return end
    local t = Sched.now()
    local S = G.s
    local ty = ev.type
    if ty == "land" then
        Music.down(t, ev.v or 0, ev.airT or 0)
        if (ev.airT or 0) > 0.14 or (ev.v or 0) > 1.6 then OneShots.land((ev.v or 0) * ((ev.airT or 0) > 0.14 and 1 or 0.5), t) end
    elseif ty == "takeoff" then
        local T, H = flight()
        Music.takeoff(t, T, H)
    elseif ty == "pole" then
        OneShots.pole(t)
    elseif ty == "brush" or ty == "crash" or ty == "rustle" then
        local side = sign(((ev.x or 0) - S.p[1]) * S.r[1] + ((ev.z or 0) - S.p[3]) * S.r[3])
        if side == 0 then side = 1 end
        if ty ~= "rustle" then OneShots.brush(t, side, ty == "crash") end
        -- (Variants 'tpass' b: the boughs are heard for as long as they are against the body)
        local amp = ty == "rustle" and 0.22 + 0.25 * sat(1 - (ev.d or 1)) or (ty == "crash" and 0.6 or 0.5)
        OneShots.rustle(t, side, amp, S.speed)
    elseif ty == "hoof" then
        OneShots.hoof(t, (ev.k or 1) * sat(1 - (ev.d or 0) / 34) ^ 1.6, (ev.side or 0) * sat((ev.d or 0) / 6) * 0.75)
    end
end

--- Pushing off (A.kick): two strides; a start made with the poles is heard through its pole events instead. In the
--- original Game.s.dp is always defined, so this never sounds; kept for the UI to call all the same.
function Audio.kick()
    if not Audio.ready or G.s.dp ~= nil then return end
    local t = Sched.now() + 0.06
    OneShots.chirp(t, 0.5, -0.25, 0.9)
    OneShots.chirp(t + 0.37, 0.42, 0.25, 1.0)
end

--- A ring passed (92_rings.js ringNote): k rings in a row, fin = the finish ring, side = where it was (-1..1).
function Audio.ring(k, fin, side)
    if not Audio.ready or Audio.muted then return end
    Music.ring(Sched.now(), k, fin, side)
end

--- The rings' beep (92_rings.js beep): f Hz, d seconds, peak g.
function Audio.beep(f, d, g)
    if not Audio.ready or Audio.muted then return end
    OneShots.beep(Sched.now(), f, d, g)
end

-- ---------------------------------------------------------------- level, mute, pause (A.refresh / rig.fade)

local function wants() return not Audio.muted and not Audio.paused and G.mode ~= "hold" end

--- The master level now: v (0..1 of the set level) over time constant tau.
function Audio.fade(v, tau)
    if not Audio.ready then return end
    Rig.fade(v * Audio.level * Audio.volume, Sched.now(), tau or 0.12)
end

---@param on boolean
function Audio.setMuted(on)
    Audio.muted = on and true or false
    if beepGain_ then beepGain_.gain = Audio.muted and 0 or Audio.volume end
end

---@param v number
function Audio.setVolume(v)
    Audio.volume = MU.clamp(v or 1, 0, 1)
    if beepGain_ then beepGain_.gain = Audio.muted and 0 or Audio.volume end
    Audio.want = nil
end

--- The menu: the original fades out within 0.15 s when the run is held (19_ui.js holdOn) and back in on resume.
function Audio.setPaused(on) Audio.paused = on and true or false end

-- ---------------------------------------------------------------- per frame (A.frame, L399-L416)

local function treesGoBy(t)
    local S = G.s
    if not (G.mode == "run" or G.mode == "replay") or S.speed <= 7 or S.v[3] >= -3 or not Course.treeInCell then return end
    local CELL = Course.TREE_CELL
    local cj = floor(S.p[3] / CELL) - 1
    if cj == Audio.row then return end
    Audio.row = cj
    local ci = floor(S.p[1] / CELL)
    for sd = -1, 1, 2 do
        local best, bz = 1e9, 0
        for a = -2, 2 do
            local tr = Course.treeInCell(ci + a, cj, Audio.tn)
            if tr.ok then
                local dx = (tr.x - S.p[1]) * sd
                if dx > 0.2 and dx < best then best = dx; bz = tr.z end
            end
        end
        local lead = (S.p[3] - bz) / -S.v[3]
        if best < 7.5 and lead > 0 and lead < 0.7 then
            OneShots.pass(t + lead, sd, 0.5 * sat(1 - best / 7.5) * smooth(7, 22, S.speed), S.speed)
        end
    end
end

--- Once a frame, after Audio.event for this frame's events.
---@param dt number game time (slowed)
---@param realDt number real time
function Audio.frame(dt, realDt)
    if not Audio.ready then return end
    Sched.update(realDt or dt)
    local t = Sched.now()
    OneShots.pump()   -- (thunder rolls being made over the frames before they are heard)
    -- the master level follows what the sound is wanted at (A.refresh: 0.12 s; held: 0.05 s; the first time 0.5 s)
    local w = wants()
    if w ~= Audio.want then
        local first = Audio.want == nil
        Audio.want = w
        Rig.fade(w and Audio.level * Audio.volume or 0, t, first and 0.5 or (w and 0.12 or 0.05))
    end
    local s = snapshot()
    local chirp = Rig.update(s, t, Weather and Weather.wind or (Feel and Feel.weatherWind) or 1)
    if chirp then OneShots.chirp(t, chirp.amp, chirp.pan, chirp.rate) end
    Storm.update(s, t, Weather and Weather.ks or 0, Weather and Weather.hush or 0)
    Music.update(s, t, Rig.E, Rig.side)
    treesGoBy(t)
    Rig.tick(t)
    Storm.tick(t)
    Music.tick(t)
end

return Audio
