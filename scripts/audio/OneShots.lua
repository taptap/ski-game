-- OneShots: the original's short sounds (src/18_sound.js L222-L262, the thunder of src/05b_weather.js L307-L314,
-- the rings' beep of src/92_rings.js L708-L710), rendered on demand with AudioBuffer operations and started at their
-- exact time with Sched (lead-in silence + PlayInSync).
--
-- In the original most of them open a gain on a voice that runs all the time (`hit`: setTargetAtTime to the peak
-- with a 2..30 ms time constant, then to 0). A frame-rate gain cannot do that, so each one is rendered whole: a
-- stretch of the same material that voice runs on, through the same filter (with a 30 ms run-in so the filter is
-- settled, as it is on a running voice), times the same envelope, through the same pan. Buffers that the original
-- plays as they are (chirp, rustle, pole, thunder) are played from the baked material with the same rate, gain
-- and pan.

local Mat = require("audio.Mat")
local Bus = require("audio.Bus")
local Sched = require("audio.Sched")
local Graph = require("audio.Graph")
local MU = require("core.MathUtil")

local floor, max, min, log, exp, cos, sin, pi = math.floor, math.max, math.min, math.log, math.exp, math.cos, math.sin, math.pi
local sat, lerp, smooth, clamp, hash1 = MU.sat, MU.lerp, MU.smooth, MU.clamp, MU.hash1

local SR = 44100
local RUNIN = 0.03

local O = { chirpT = -1.0, nChirp = 0, nRus = 0, poles = 0, claps = 0, hoofs = 0, passes = 0, rustles = 0, chirps = 0,
    brPan = 0.0, spPan = 0.0, hfPan = 0.0, bus = "fx", wxBus = "fx", beepBus = "Beep" }
local rng = MU.RNG(18)
O.music = nil   -- set by Audio.lua: the score (crash, takeoff, down, ring)

-- ---------------------------------------------------------------- building blocks

--- hit(g, t, peak, att, hold, dec) of the original as a buffer starting at `delay` seconds (0 before it).
---@return AudioBuffer
local function hitEnv(sr, dur, peak, att, hold, dec, delay)
    delay = delay or 0
    local a = AudioBuffer(sr, dur):Time():Add(-delay):Clamp(0, hold):Multiply(-1 / att):Exp():Multiply(-peak):Add(peak)
    local d = AudioBuffer(sr, dur):Time():Add(-(delay + hold)):Clamp(0, 1e6):Multiply(-1 / dec):Exp()
    a:Multiply(d)
    d:Release()
    -- before the delay the attack term is 1 - e^0 = 0 already (Clamp keeps it at 0)
    return a
end

--- `len` seconds of a looping material channel through a biquad, with a run-in so the filter is settled.
local function filtered(key, c, len, kind, f, q, from)
    local n = floor((len + RUNIN) * SR + 0.5)
    local seg = Mat.segment(key, c, from, n)
    seg:Biquad(kind, f, q)
    local out = AudioBuffer(SR, len)
    out:Mix(seg, -RUNIN, 1)
    seg:Release()
    return out
end

local function randFrom(key) return floor(rng() * Mat.info[key].frames) end

--- A stereo pair through a WebAudio StereoPanner at p (stereo input): returns new left, right.
local function panStereo(L, R, p)
    local a, b, c, d = Graph.panGains(p)
    local oL = L:Clone():Multiply(a)
    if b ~= 0 then oL:Mix(R, 0, b) end
    local oR = R:Clone():Multiply(c)
    if d ~= 0 then oR:Mix(L, 0, d) end
    return oL, oR
end

-- ---------------------------------------------------------------- the sounds

--- A single creak (R.chirp, L223-L227): one of four, at most one every 0.3 s.
function O.chirp(t, amp, pn, rate)
    rate = rate or 1
    if t - O.chirpT < 0.3 then return end
    O.chirpT = t
    O.chirps = O.chirps + 1
    local i = O.nChirp % 4
    O.nChirp = O.nChirp + 1
    local r = rate * (0.92 + 0.16 * hash1(O.nChirp * 7 + 3))
    Sched.play({ L = Mat.buffer("chirp" .. (i + 1), 0), at = t, rate = r, gain = amp, pan = pn, bus = O.bus })
end

-- the thump: the always-running sine swept from f0 to f1 over `sweep` seconds (exponential), under a hit
local function thump(t, f0, f1, sweep, peak, att, hold, dec)
    local dur = hold + dec * 7
    local f = AudioBuffer(SR, dur):Time():Clamp(0, sweep):Multiply(log(f1 / f0) / sweep):Exp():Multiply(f0)
    local g = hitEnv(SR, dur, peak, att, hold, dec)
    local out = AudioBuffer(SR, dur):AddOscillator(WAVE_SINE, f, rng(), g)
    f:Release(); g:Release()
    -- (a mono node into the stereo output: both ears at full level, no panner)
    Sched.play({ L = out, at = t, bus = O.bus })
end

-- the crunch: white noise, LP 1500 (Q 0.8 dB), under a hit (stereo, unpanned)
local function crunch(t, peak, att, hold, dec)
    local dur = hold + dec * 7
    local g = hitEnv(SR, dur, peak, att, hold, dec)
    local from = randFrom("white")
    local L = filtered("white", 0, dur, Bus.LP, 1500, Bus.qdb(0.8), from):Multiply(g)
    local R = filtered("white", 1, dur, Bus.LP, 1500, Bus.qdb(0.8), from):Multiply(g)
    g:Release()
    Sched.play({ L = L, R = R, at = t, bus = O.bus })
end

-- the spray: patter, HP 2800 (Q 0.7 dB), under a hit, through spPan
local function spray(t, peak, att, hold, dec)
    local dur = hold + dec * 7
    local g = hitEnv(SR, dur, peak, att, hold, dec)
    local from = randFrom("patter")
    local L = filtered("patter", 0, dur, Bus.HP, 2800, Bus.qdb(0.7), from):Multiply(g)
    local R = filtered("patter", 1, dur, Bus.HP, 2800, Bus.qdb(0.7), from):Multiply(g)
    g:Release()
    local pL, pR = panStereo(L, R, O.spPan)
    Sched.play({ L = pL, R = pR, at = t, bus = O.bus })
end

--- Touching down (R.land, L228-L233).
function O.land(v, t)
    local k = sat(v / 5.5)
    thump(t, lerp(92, 128, k), 42, 0.17, 0.12 + 0.3 * k, 0.003, 0.022, 0.075)
    crunch(t, 1.3 * (0.3 + 0.7 * k), 0.002, 0.03, 0.055)
    if k > 0 then spray(t + 0.015, 0.5 * k, 0.012, 0.09, 0.17) end
    O.chirp(t + 0.012, 0.35 + 0.5 * k, 0, 0.9)
end

--- Boughs (R.brush, L234-L238): a swish, twigs ticking, the snow they held sifting down; a crash adds the thump,
--- the crunch and the score's flinch.
function O.brush(t, side, hard)
    O.brPan = side * 0.6
    O.spPan = side * 0.5
    -- the swish: sand2 through BP 2300 (Q 0.7), through brPan
    local peak = hard and 0.6 or 0.25
    local dur = 0.07 + 0.11 * 7
    local g = hitEnv(SR, dur, peak, 0.012, 0.07, 0.11)
    local from = randFrom("sand")
    local L = filtered("sand", 0, dur, Bus.BP, 2300, 0.7, from):Multiply(g)
    local R = filtered("sand", 1, dur, Bus.BP, 2300, 0.7, from):Multiply(g)
    g:Release()
    local pL, pR = panStereo(L, R, O.brPan)
    Sched.play({ L = pL, R = pR, at = t, bus = O.bus })
    spray(t + 0.05, hard and 0.4 or 0.18, 0.03, 0.22, 0.32)
    if hard then
        thump(t, 70, 38, 0.2, 0.4, 0.004, 0.03, 0.09)
        crunch(t, 1.4, 0.002, 0.04, 0.08)
        if O.music then O.music.crash(t) end
    end
end

--- Boughs dragged along the body (R.rustle, L241-L245): one of four stereo rustles, faster at speed.
function O.rustle(t, side, amp, sp)
    O.rustles = O.rustles + 1
    local i = O.nRus % 4
    O.nRus = O.nRus + 1
    local r = (0.88 + 0.2 * sat((sp or 0) / 20)) * (0.94 + 0.12 * hash1(O.nRus * 11 + 5))
    local key = "rustle" .. (i + 1)
    local L, R = panStereo(Mat.buffer(key, 0), Mat.buffer(key, 1), side * 0.55)
    Sched.play({ L = L, R = R, at = t, rate = r, gain = amp, bus = O.bus })
end

--- Both baskets into the snow (R.pole, L246-L249).
function O.pole(t)
    O.poles = O.poles + 1
    local lead = hash1(O.poles * 13 + 5) < 0.5 and -1 or 1
    local gap = 0.006 + 0.01 * hash1(O.poles * 29 + 1)
    for k = 0, 1 do
        local key = "pole" .. ((O.poles * 2 + k) % 4 + 1)
        Sched.play({ L = Mat.buffer(key, 0), at = t + k * gap, gain = k == 1 and 0.13 or 0.16,
            pan = (k == 1 and -lead or lead) * 0.34, bus = O.bus })
    end
end

--- Hooves in snow, off to one side (R.hoof, L254-L257).
function O.hoof(t, amp, pn)
    O.hfPan = pn
    O.hoofs = O.hoofs + 1
    local dur = 0.022 + 0.06 * 7 + 0.004
    -- a soft thump: pink through LP 340 (Q 0.9 dB); the crust: sand2 through BP 1500 (Q 0.8), 4 ms later
    local g1 = hitEnv(SR, dur, 1.5 * amp, 0.004, 0.018, 0.05)
    local g2 = hitEnv(SR, dur, 0.36 * amp, 0.004, 0.022, 0.06, 0.004)
    local fp, fs = randFrom("pink"), randFrom("sand")
    local L = filtered("pink", 0, dur, Bus.LP, 340, Bus.qdb(0.9), fp):Multiply(g1)
    local R = filtered("pink", 1, dur, Bus.LP, 340, Bus.qdb(0.9), fp):Multiply(g1)
    L:Mix(filtered("sand", 0, dur, Bus.BP, 1500, 0.8, fs):Multiply(g2), 0, 1)
    R:Mix(filtered("sand", 1, dur, Bus.BP, 1500, 0.8, fs):Multiply(g2), 0, 1)
    g1:Release(); g2:Release()
    local pL, pR = panStereo(L, R, pn)
    Sched.play({ L = pL, R = pR, at = t, bus = O.bus })
end

--- A trunk going by (R.pass, L258-L262): pink through a band-pass falling from 1.5 f0 to 0.7 f0 in 0.16 s,
--- f0 = 700 + 38 speed, from the tree's side (pan +-0.8).
function O.pass(t, side, amp, sp)
    O.passes = O.passes + 1
    local f0 = 700 + 38 * sp
    local dur = 0.035 + 0.06 * 7
    local n = floor((dur + RUNIN) * SR + 0.5)
    -- the band-pass frequency, per sample, from the start of the run-in (it sat at 0.7 f0 of the last pass before)
    local f = AudioBuffer(SR, n / SR):Time():Add(-RUNIN):Clamp(0, 0.16):Multiply(log(0.7 / 1.5) / 0.16):Exp():Multiply(1.5 * f0)
    local g = hitEnv(SR, dur, amp, 0.022, 0.035, 0.06)
    local from = randFrom("pink")
    local out = {}
    for c = 0, 1 do
        local seg = Mat.segment("pink", c, from, n)
        seg:Biquad(Bus.BP, f, 1.1, { interval = 16 })
        local o = AudioBuffer(SR, dur)
        o:Mix(seg, -RUNIN, 1)
        seg:Release()
        out[c + 1] = o:Multiply(g)
    end
    f:Release(); g:Release()
    local pL, pR = panStereo(out[1], out[2], side > 0 and 0.8 or -0.8)
    Sched.play({ L = pL, R = pR, at = t, bus = O.bus })
end

-- The roll's work (7.5 s of stereo through 4 biquads a channel, ~11 ms in all) with `pause()` between its buffer
-- operations (each 0.2..1 ms); the same operations in the same order whether it pauses or not.
local function thunderWork(pause, t, key, r, fl, f2, q2, cL, cB, cH, g, pn)
    local ch = {}
    for c = 0, 1 do
        -- (read fresh each time: 7.5 s rolls are not worth keeping as doubles)
        local x = AudioBuffer:FromSound(Mat.sound(key), c):Multiply(Mat.info[key].gain)
        pause()
        x:Biquad(Bus.LP, fl, Bus.qdb(0.6))
        pause()
        local y = x:Clone():Biquad(Bus.LP, f2, q2):Multiply(cL)
        pause()
        local z = x:Clone():Biquad(Bus.BP, f2, q2)
        y:Mix(z, 0, cB)
        z:Release()
        pause()
        z = x:Clone():Biquad(Bus.HP, f2, q2)
        y:Mix(z, 0, cH)
        z:Release()
        x:Release()
        ch[c + 1] = y
        pause()
    end
    local pL, pR = panStereo(ch[1], ch[2], pn)
    ch[1]:Release(); ch[2]:Release()
    pause()
    Sched.play({ L = pL, R = pR, at = t, rate = r, gain = g, bus = O.wxBus })
    pL:Release(); pR:Release()
end

-- rolls being made a piece a frame: { coroutine, t (when it is heard) }
local rolls = {}
--- How close (s) to the time a roll is heard it is finished at once (the frame's mixer reach + room for a hitch).
O.rollMargin = 0.35
local pumped = -1           -- engine frame of the last O.pump

-- every roll being made, finished now
local function finishRolls()
    for i = #rolls, 1, -1 do
        local co = rolls[i][1]
        while coroutine.status(co) ~= "dead" do
            local ok, err = coroutine.resume(co)
            if not ok then print("[audio] thunder: " .. tostring(err)) break end
        end
        table.remove(rolls, i)
    end
end

-- A frame in which Audio.frame did not run (the photo mode has its own update) would leave a roll unmade past its
-- time: a receiver of its own finishes them at the end of such a frame (a still picture: the cost does not matter).
local guardNode_
local function guard()
    if guardNode_ or not (Node and time) then return end
    guardNode_ = Node()
    local r = guardNode_:CreateScriptObject("LuaScriptObject")
    r:SubscribeToEvent("EndFrame", function()
        if #rolls > 0 and time.frameNumber ~= pumped then finishRolls() end
    end)
end

--- Thunder (05b_weather.js R.thunder, L307-L314): a near roll opens with the crack. hush: Weather.hush.
--- Heard at t (Sched clock): a strike's thunder comes dist / 343 s after the flash, so the roll is made over the
--- next frames (O.pump, one buffer operation a frame) and started on its exact time; at once when t is close.
function O.thunder(t, dist, pn, bolt, hush)
    O.claps = O.claps + 1
    local near = dist < 1600
    local key = near and "thunder1" or ("thunder" .. (2 + O.claps % 2))
    local r = 0.86 + 0.2 * hash1(O.claps * 11 + 1)
    local sr = Mat.info[key].rate
    -- the filters act after the rate change in the original: in the buffer's own time they sit at f / r
    local fl = lerp(1100, 260, smooth(800, 4500, dist)) * (1 - 0.35 * (hush or 0)) / r
    local f2, q2, cL, cB, cH = Bus.shelf("lowshelf", 120 / r, 4, sr)
    local g = clamp(1500 / dist, 0.28, 1) * (bolt and 0.95 or 0.75)
    if t - Sched.now() < O.rollMargin + 0.3 then
        thunderWork(function() end, t, key, r, fl, f2, q2, cL, cB, cH, g, pn)
        return
    end
    local co = coroutine.create(thunderWork)
    local ok, err = coroutine.resume(co, coroutine.yield, t, key, r, fl, f2, q2, cL, cB, cH, g, pn)
    if not ok then print("[audio] thunder: " .. tostring(err)) return end
    rolls[#rolls + 1] = { co, t }
    guard()
end

--- Once a frame (Audio.frame): the next piece of each roll being made; the whole rest of one whose time is close.
function O.pump()
    if time then pumped = time.frameNumber end
    if #rolls == 0 then return end
    local now = Sched.now()
    for i = #rolls, 1, -1 do
        local job = rolls[i]
        local co = job[1]
        local rush = job[2] - now < O.rollMargin
        repeat
            local ok, err = coroutine.resume(co)
            if not ok then print("[audio] thunder: " .. tostring(err)) break end
        until not rush or coroutine.status(co) == "dead"
        if coroutine.status(co) == "dead" then table.remove(rolls, i) end
    end
end

--- Rolls still being made (tests).
function O.pending() return #rolls end

--- The rings' beep (92_rings.js beep): a sine, 12 ms linear rise to g, exponential fall to 1e-4 at d; it goes straight
--- to the output (not through the compressor or the master level), as in the original.
function O.beep(t, f, d, g)
    local dur = d + 0.05
    local env = AudioBuffer(SR, dur):Time()
    -- linear 0 -> g over 12 ms, then g * (1e-4 / g)^((x - 0.012) / (d - 0.012)) until d, then held (stopped at d + 0.05)
    local a = env:Clone():Clamp(0, 0.012):Multiply(g / 0.012)
    local k = log(1e-4 / g) / (d - 0.012)
    local b = env:Clone():Add(-0.012):Clamp(0, d - 0.012):Multiply(k):Exp()
    a:Multiply(b)
    b:Release(); env:Release()
    local out = AudioBuffer(SR, dur):AddOscillator(WAVE_SINE, f, 0, a)
    a:Release()
    Sched.play({ L = out, at = t, bus = O.beepBus })
end

return O
