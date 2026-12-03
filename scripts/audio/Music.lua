-- Music: Cold Smoke's generative score (src/18b_music.js, MU.build L82-L276), ported line for line: the same chord
-- sets, figures, accents, phrases, thresholds, the same seeded random choices (RNG 4177, in the same order) and the
-- same reactions to the skiing (layers on bar lines, the dip and the held tone in the air, the landing on the downbeat
-- of the next chord, the flinch at a crash, slow motion pulling pitch and tempo).
--
-- What plays it (see audio/MusicVoices.lua and docs/port/verify-audio.md):
--   * every pluck (pulse, shimmer, stars, lead, landing chord, rings) is rendered as a whole note and started on its
--     exact time through Sched (sample-accurate, written a fifth of a second ahead like the original);
--   * the bed: two banks of nine band-limited wavetable loops (detuned saw pairs and the triangle root, the
--     original's cross-feed as fixed pans), bank levels and the low-pass following the original's automation;
--   * bass and kick: one voice each, its AudioParam automation rendered block by block back to back;
--   * the way out: sum -> LP -> duck -> peaking 1250 Hz (cut, three branches) -> level -> HP 48, the room (the engine's
--     FDN reverb in place of the 2.2 s convolution) and the dotted-eighth echo (three delayed, panned, darkened copies).
--
--   Music.build(node)                 make the buses and voices
--   Music.update(s, t, E, side)       S.update: once a frame after the instrument (t = Sched.now())
--   Music.tick(t)                     write the automation at audio time t
--   Music.takeoff(t, fly, hgt) / down(t, v, airT) / ring(t, k, fin, side) / crash(t)

local D = require("audio.MusicData")
local MV = require("audio.MusicVoices")
local Bus = require("audio.Bus")
local Sched = require("audio.Sched")
local MU = require("core.MathUtil")

local floor, ceil, max, min, abs, sin, log, exp = math.floor, math.ceil, math.max, math.min, math.abs, math.sin, math.log,
    math.exp
local clamp, sat, lerp, smooth, damp = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp
local TAU = math.pi * 2
local Param = MV.Param

local M = { log = nil }
local SPS = D.bpm / 15
local SETS, TONE, KIND, FIG, ACC, PHR = D.SETS, D.TONE, D.KIND, D.FIG, D.ACC, D.PHR
local SR = 44100
-- the score's random choices: RNG(4177), after the 4 draws per sample the original's impulse() (the room's 2.2 s
-- response at the context's rate, from 30 ms) takes from the same generator at build time
local rnd = MU.RNG(4177)
do
    local n = 4 * (floor(SR * 2.2 + 0.5) - floor(SR * 0.03 + 0.5))
    for _ = 1, n do rnd() end
end

local function hz(m) return 440 * 2 ^ ((m - 69) / 12) end
local function tier(x, k, up, dn)
    while k < #up and x > up[k + 1] do k = k + 1 end
    while k > 0 and x < dn[k] do k = k - 1 end
    return k
end
local function say(t, s) if M.log then M.log[#M.log + 1] = { t, s } end end

-- ---------------------------------------------------------------- parameters on timelines (exact future events)

local params = {}
--- A bus parameter: the original's `set()` (0.6 % dead band) onto a timeline; apply(v) writes it each frame.
local function P(v0, apply)
    local p = { tl = Param.new(v0), v = nil, apply = apply, last = nil }
    params[#params + 1] = p
    return p
end
local function set(p, v, t, tau)
    local hv = p.v
    if hv ~= nil and abs(v - hv) <= 0.006 * max(abs(v), abs(hv), 0.02) then return end
    p.v = v
    p.tl:setTarget(v, t, tau or 0.045)
end

local h = {}
local T = { t = 0, on = false, pos = 0, next = 0, last = 0, abs = 0, step = 0, bar = 0, chord = 0, round = 0, nBar = 0,
    set = "clear", want = "clear", ch = SETS.clear[1], tone = TONE.clear, kind = KIND.bowl, tierP = 0, tierB = 0,
    wantP = 0, wantB = 0, dwP = 0, dwB = 0, sag = 0, sp = 0, carve = 0, side = 0, night = 0, d = 0, full = false, fly = 0,
    H = 0, hush = 0, bl = 0, bloom = 0, tail = 0, np = 0, ns = 0, av = 0, sv = 0, lv = 0, ph = nil, phS = 0, lastPh = -1,
    rest = 0, rg = 0 }
M.T = T
local V = { banks = {}, nb = 0, air = {}, notes = {}, sagR = 1.0 }
M.V = V

-- ---------------------------------------------------------------- voices

local LAYER = { arp = "mu.arp", shim = "mu.shim", lead = "mu.lead", ring = "mu.ring" }

-- pluck(V, t, f, v, ratio, idx, ring, pn, att, hold): one note at t. Notes are written up to 0.2 s ahead; each is
-- rendered (0.7..10 ms) when its start draws near or when the frame has room, so a burst (the landing's chord) does
-- not land in one frame
local queue, tails = {}, {}
local HEAD = 13230      -- frames (0.3 s at 44.1 kHz) of a long note rendered at once; the rest follows in 1 s pieces
local PIECE = 44100
local function startNote(j)
    local sr, N = MV.pluckSize(j)
    -- a long note at the output rate (no resampling, so pieces join sample for sample) is cut into pieces
    if sr == 44100 and N > HEAD + 4410 and V.sagR == 1 and audio.mixRate == 44100 then
        local body = MV.pluck(j, 0, HEAD)
        local hnd = Sched.play({ L = body, at = j.t, gain = j.v, pan = j.pn, bus = LAYER[j.layer], declick = false })
        body:Release()
        hnd.nobend = true
        V.notes[#V.notes + 1] = hnd
        tails[#tails + 1] = { j = j, i0 = HEAD, N = N }
        return
    end
    local body = MV.pluck(j)
    local hnd = Sched.play({ L = body, at = j.t, gain = j.v, pan = j.pn, bus = LAYER[j.layer], rate = V.sagR })
    body:Release()
    V.notes[#V.notes + 1] = hnd
end
local function pluck(layer, t, f, v, ratio, idx, ring, pn, att, hold)
    M.plucks = (M.plucks or 0) + 1
    local j = { t = t, layer = layer, f = f, v = v, ratio = ratio, idx = idx, ring = ring, pn = pn, att = att or 0.003, hold = hold or 0 }
    local i = #queue
    while i >= 1 and queue[i].t > t do i = i - 1 end
    table.insert(queue, i + 1, j)
    if M.noteLog then M.noteLog[#M.noteLog + 1] = j end
end
-- render the notes that are due (their start is within the mixer's reach before the next frame or two), plus one
-- more; then the next piece of one long note. In a frame that had notes due (1-3 ms each) nothing is rendered ahead
-- of time: the next note waits for a later frame (or its own time), a tail piece too unless it starts within 0.3 s.
local function drainNotes()
    local due = Sched.mixed() + Sched.ahead() + 0.05
    local extra, forced = 1, 0
    while queue[1] and (queue[1].t <= due or extra > 0) do
        if queue[1].t > due then
            if forced > 0 then break end
            extra = extra - 1
        else
            forced = forced + 1
        end
        startNote(table.remove(queue, 1))
    end
    local tl = tails[1]
    if tl and forced > 0 and tl.j.t + tl.i0 / 44100 > due + 0.3 then tl = nil end
    if tl then
        local j = tl.j
        local n = math.min(PIECE, tl.N - tl.i0)
        local body = MV.pluck(j, tl.i0, n)
        local hnd = Sched.play({ L = body, at = j.t + tl.i0 / 44100, gain = j.v, pan = j.pn, bus = LAYER[j.layer], declick = false })
        body:Release()
        hnd.nobend = true
        V.notes[#V.notes + 1] = hnd
        tl.i0 = tl.i0 + n
        if tl.i0 >= tl.N then table.remove(tails, 1) end
    end
end


-- the bed (padTo, L118-L122): the other bank takes the new chord and comes up as this one goes
local PAD_SCALE = 0.074 / 0.7695
local function padTo(ch, t, att, rel)
    V.nb = V.nb ~ 1
    local bk, old = V.banks[V.nb + 1], V.banks[(V.nb ~ 1) + 1]
    for i = 1, 4 do
        local f = hz(ch.pad[i])
        bk.f[2 * i - 1], bk.f[2 * i] = f, f
    end
    bk.f[9] = hz(ch.b + 12)
    bk.retune = t
    bk.g:setTarget(1, t, att)
    old.g:setTarget(0, t, rel)
end

-- bass (L144-L147) and kick (L149)
local function bass(t, m, v, long)
    if M.bassLog then M.bassLog[#M.bassLog + 1] = { t = t, m = m, v = v, long = long and true or false } end
    local f = hz(m)
    V.bF:setTarget(f, t, 0.004)
    if long then V.bG:setTarget(v, t, 0.07); V.bG:setTarget(v * 0.55, t + 0.5, 0.9)
    else V.bG:setTarget(v, t, 0.006); V.bG:setTarget(v * 0.22, t + 0.03, 0.085) end
end
local function kick(t, v)
    if M.kickLog then M.kickLog[#M.kickLog + 1] = { t = t, v = v } end
    V.kF:cancel(t)
    V.kF:setValue(118, t)
    V.kF:expRamp(47, t + 0.085)
    V.kG:setTarget(v, t, 0.002)
    V.kG:setTarget(0, t + 0.03, 0.06)
end

-- ---------------------------------------------------------------- build

local function busOut(name, sends)
    Bus.out(name, "")
    for target, g in pairs(sends) do Bus.send(name, target, g) end
end

---@param node Node
function M.build(node)
    local MIX = D.MIX
    -- the way out: sum -> LP -> duck -> [eq] -> level -> HP 48 -> the instrument's mix
    local lp = Bus.biquad("mu.sum", Bus.LP, 9000, Bus.qdb(0.6))
    local duck = Bus.gain("mu.sum", 1)
    Bus.out("mu.sum", "mu.eq")
    Bus.out("mu.eq", "")
    local eq = Bus.peak3("mu.eqx", "mu.eq", "mu.out", 0.9)
    eq.set(1250, -2)
    local outG = Bus.gain("mu.out", 0)
    Bus.biquad("mu.out", Bus.HP, 48, Bus.qdb(0.7))
    Bus.out("mu.out", "Mix")
    h.lp = P(9000, function(v) lp.frequency = max(10, v) end)
    h.duck = P(1, function(v) duck.gain = max(0, v) end)
    h.eq = P(-2, function(v) eq.set(1250, v) end)
    h.out = P(0, function(v) outG.gain = max(0, v) end)
    -- the room: rvIn -> reverb -> LP 5200 -> rvG -> eq. The engine's FDN stands in for the 2.2 s convolution; fitted by
    -- tools/audio/reverb_fit.js to the original's normalized impulse (widened, per ear): energy within 0.5 dB from
    -- 125 Hz to 4 kHz (+2 dB at 8 kHz, under the 5.2 kHz low-pass), decay time within 0.1 s up to 2 kHz
    local rvIn = Bus.gain("mu.rv", 1)
    Bus.out("mu.rv", "mu.rvc")
    local rv = AudioReverbEffect()
    rv.preDelay, rv.decayTime, rv.damping, rv.roomSize, rv.width, rv.lateGain = 0.03, 3.15, 0.74, 1.0, 1.0, 0.4203
    audio:AddBusEffect("mu.rvc", rv)
    Bus.biquad("mu.rvc", Bus.LP, 5200, Bus.qdb(0.5))
    local rvG = Bus.gain("mu.rvc", 0.5)
    Bus.out("mu.rvc", "mu.eq")
    M.reverb = rv
    h.rvIn = P(1, function(v) rvIn.gain = max(0, v) end)
    h.rvG = P(0.5, function(v) rvG.gain = max(0, v) end)
    -- the echo: a dotted eighth (0.5 s) answering from the left, then the right (darker), then the left again
    Bus.out("mu.dly", "")
    for _, e in ipairs({ "mu.e1", "mu.e2", "mu.e3" }) do Bus.send("mu.dly", e, 1) end
    local function tapper(name, lps, times)
        Bus.out(name, "mu.dout")
        for _ = 1, lps do Bus.biquad(name, Bus.LP, 2400, Bus.qdb(0.5)) end
        local fx = {}
        for i, tm in ipairs(times) do
            local r = AudioReverbEffect()
            r.lateGain = 0
            r.preDelay = 0
            r:SetReflections({ { tm, 1, 0 } })
            audio:AddBusEffect(name, r)
            fx[i] = r
        end
        return fx
    end
    V.e1 = tapper("mu.e1", 0, { 0.5 })
    V.e2 = tapper("mu.e2", 1, { 1.0 })
    V.e3 = tapper("mu.e3", 1, { 1.0, 0.5 })
    Bus.gain("mu.dout", 0.55)
    Bus.out("mu.dout", "mu.sum")
    Bus.send("mu.dout", "mu.rv", 0.5)
    h.dA = P(0.5, function(v) M.echoGains(v) end)
    M.echoGains(0.5)
    -- layers: bus(name, dry, rev, dly) of L105
    local padLP = Bus.biquad("mu.pad", Bus.LP, 600, Bus.qdb(0.5))
    local padG = Bus.gain("mu.pad", 0)
    busOut("mu.pad", { ["mu.sum"] = 1, ["mu.rv"] = 0.45 })
    h.padLP = P(600, function(v) padLP.frequency = max(10, v) end)
    h.pad = P(0, function(v) padG.gain = max(0, v) * MIX.pad end)
    local arpLP = Bus.biquad("mu.arp", Bus.LP, 2200, Bus.qdb(0.5))
    local arpG = Bus.gain("mu.arp", 0)
    busOut("mu.arp", { ["mu.sum"] = 1, ["mu.rv"] = 0.3, ["mu.dly"] = 0.5 })
    h.arpLP = P(2200, function(v) arpLP.frequency = max(10, v) end)
    h.arp = P(0, function(v) arpG.gain = max(0, v) * MIX.arp end)
    Bus.gain("mu.shim", MIX.shim)
    busOut("mu.shim", { ["mu.sum"] = 0.7, ["mu.rv"] = 0.6, ["mu.dly"] = 0.6 })
    Bus.gain("mu.lead", MIX.lead)
    busOut("mu.lead", { ["mu.sum"] = 1, ["mu.rv"] = 0.5, ["mu.dly"] = 0.45 })
    Bus.gain("mu.ring", MIX.ring)
    busOut("mu.ring", { ["mu.sum"] = 1, ["mu.rv"] = 0.55, ["mu.dly"] = 0.45 })
    local basG = Bus.gain("mu.bass", 0)
    Bus.out("mu.bass", "mu.sum")
    local kikG = Bus.gain("mu.kick", 0)
    Bus.out("mu.kick", "mu.sum")
    h.bas = P(0, function(v) basG.gain = max(0, v) * MIX.bass end)
    h.kik = P(0, function(v) kikG.gain = max(0, v) * MIX.bass end)
    -- the tone held in the air: after the duck, half into the room, half straight to the eq
    local heldG = Bus.gain("mu.air", 0)
    busOut("mu.air", { ["mu.rvc"] = 0.5, ["mu.eq"] = 0.5 })
    h.held = P(0, function(v) heldG.gain = max(0, v) * MIX.air end)
    local sine = MV.table("sine", 1000)
    local airG = { 1, 0.5, 0.6, 0.3 }
    for i = 1, 4 do
        local src = node:CreateComponent("SoundSource")
        src:SetSoundType("mu.air")
        src.gain = airG[i]
        local f = i <= 2 and 1319 or 1976
        V.air[i] = { src = src, f = f, cents = (i % 2 == 0) and 3 or -3 }
        src.frequency = f * MV.TABLE_N
        src:Play(sine)
    end
    -- the bed: two banks of nine wavetable voices
    for b = 1, 2 do
        local bus = "mu.pad" .. b
        local g = Bus.gain(bus, 0)
        Bus.out(bus, "mu.pad")
        local bk = { g = Param.new(0), eff = g, src = {}, f = {}, cents = {}, tbl = {}, bus = bus }
        for i = 1, 9 do
            local src = node:CreateComponent("SoundSource")
            src:SetSoundType(bus)
            if i == 9 then
                src.panning, src.gain = 0, 1.6 * 0.074 * 1.3 / PAD_SCALE
                bk.cents[i] = 0
            else
                local k = floor((i - 1) / 2)          -- note 0..3
                local a = (i % 2 == 1)                -- a: -(7 + k) cents to the left ear; b: +(7 + k) to the right
                src.panning, src.gain = a and -0.5385 or 0.5385, 0.5
                bk.cents[i] = a and -(7 + k) or (7 + k)
            end
            bk.src[i] = src
            bk.f[i] = 220
        end
        V.banks[b] = bk
    end
    -- every wavetable the bed can ask for, made now (1.4 ms each) rather than at a chord change
    for _, set in pairs(SETS) do
        for _, ch in ipairs(set) do
            for i = 1, 4 do MV.table("saw", hz(ch.pad[i])) end
            MV.table("tri", hz(ch.b + 12))
        end
    end
    -- bass and kick: their automation, rendered block by block
    V.bF, V.bG, V.kF, V.kG = Param.new(73), Param.new(0), Param.new(50), Param.new(0)
    V.phB, V.phBt, V.phK, V.phKt = 0, 0, 0, 0
    V.bass = MV.Stream.new("mu.bass", M.renderBass)
    V.kick = MV.Stream.new("mu.kick", M.renderKick)
    M.built = true
end

--- The echo copies' gains for the feedback gain dA (0.5, or 0.6 in long-ringing kinds of run). A reflection is the
--- input's mono sum panned with equal power; 1.876 makes a centred input come out at the level the original's
--- StereoPanner (stereo input) gives it at +-0.55.
function M.echoGains(dA)
    local k = 1.876
    V.e1[1]:SetReflections({ { 0.5, k, -0.55 } })
    V.e2[1]:SetReflections({ { 1.0, k * dA, 0.55 } })
    V.e3[1]:SetReflections({ { 1.0, 1, 0 } })
    V.e3[2]:SetReflections({ { 0.5, k * dA * 0.42 / 0.7071, -0.55 } })
end

-- ---------------------------------------------------------------- bass / kick blocks

local PRE = 0.03
function M.renderBass(t0, n)
    local sagR = V.sagR
    local g = V.bG:fill(t0, n, SR)
    local t1 = t0 + n / SR
    if type(g) == "number" and abs(g) < 1e-5 then
        V.phB = V.phB + sagR * V.bF:integral(V.phBt, t1); V.phBt = t1
        return nil
    end
    local pre = floor(PRE * SR)
    local ta = t0 - pre / SR
    -- the phase at ta (the run-in), the first sample advanced by one step as AddOscillator does
    local phA = V.phB + sagR * V.bF:integral(V.phBt, t0) - sagR * V.bF:integral(ta, t0)
    local f = V.bF:fill(ta, n + pre, SR, sagR)
    local f0 = type(f) == "number" and f or f:GetSample(0)
    local tri = AudioBuffer(SR, (n + pre) / SR):AddOscillator(WAVE_TRIANGLE, f, phA - f0 / SR, 1)
    tri:Biquad(Bus.LP, 260, Bus.qdb(0.7))
    local out = AudioBuffer(SR, n / SR)
    out:Mix(tri, -pre / SR, 1)
    tri:Release()
    -- the octave sine (0.22): the same automation doubled, the phase doubled
    local f2 = V.bF:fill(t0, n, SR, 2 * sagR)
    local f20 = type(f2) == "number" and f2 or f2:GetSample(0)
    local ph0 = V.phB + sagR * V.bF:integral(V.phBt, t0)
    out:AddOscillator(WAVE_SINE, f2, 2 * ph0 - f20 / SR, 0.22)
    if type(f) ~= "number" then f:Release() end
    if type(f2) ~= "number" then f2:Release() end
    out:Multiply(g)
    if type(g) ~= "number" then g:Release() end
    V.phB = ph0 + sagR * V.bF:integral(t0, t1); V.phBt = t1
    return out
end

function M.renderKick(t0, n)
    local g = V.kG:fill(t0, n, SR)
    local t1 = t0 + n / SR
    if type(g) == "number" and abs(g) < 1e-5 then
        V.phK = V.phK + V.kF:integral(V.phKt, t1); V.phKt = t1
        return nil
    end
    local ph0 = V.phK + V.kF:integral(V.phKt, t0)
    local f = V.kF:fill(t0, n, SR)
    local f0 = type(f) == "number" and f or f:GetSample(0)
    local out = AudioBuffer(SR, n / SR):AddOscillator(WAVE_SINE, f, ph0 - f0 / SR, g)
    if type(f) ~= "number" then f:Release() end
    if type(g) ~= "number" then g:Release() end
    V.phK = ph0 + V.kF:integral(t0, t1); V.phKt = t1
    return out
end

-- ---------------------------------------------------------------- the score (chordIn, barIn, step: L160-L206)

local function chordIn(t)
    if T.chord == 0 then T.round = T.round + 1 end
    if T.set ~= T.want and not (T.want == "clear" and T.set == "clear2") then T.set = T.want end
    if T.chord == 0 and (T.set == "clear" or T.set == "clear2") then T.set = (T.round & 1) == 1 and "clear" or "clear2" end
    local ch = SETS[T.set][T.chord + 1]
    T.ch = ch
    local k = T.bl
    T.tone = TONE[T.set]
    T.bl = 0
    padTo(ch, t, k ~= 0 and 0.07 or 1.3, k ~= 0 and 0.45 or 1.6)
    say(t, "chord " .. T.set .. ":" .. T.chord .. (k ~= 0 and " landed" or ""))
    if k ~= 0 then
        T.bloom = k
        for i = 0, 4 do
            T.av = T.av + 1
            pluck("arp", t + 0.012 + i * 0.052, hz(ch.arp[i + 2]), (0.22 + 0.25 * k) * (0.75 + 0.06 * i), T.tone.ratio,
                T.tone.idx * 1.3, T.tone.ring * 1.6, (i - 2) * 0.22)
        end
        T.sv = T.sv + 1
        pluck("shim", t + 0.28, hz(ch.lead[5] + 12), 0.2 + 0.25 * k, 2, 0.3, 0.5, 0)
        if T.wantB == 0 then
            set(h.bas, 0.8, t, 0.02)
            bass(t, ch.b, 0.3 + 0.25 * k, true)
            V.bG:setTarget(0, t + 1.6, 0.5)
            T.tail = 2
        end
    end
end

local function barIn(t)
    T.nBar = T.nBar + 1; T.dwP = T.dwP + 1; T.dwB = T.dwB + 1
    local p = (T.wantP < T.tierP and T.dwP < 2) and T.tierP or T.wantP
    local b = (T.wantB < T.tierB and T.dwB < 2) and T.tierB or T.wantB
    if p ~= T.tierP then T.dwP = 0; say(t, "pulse " .. p) end
    if b ~= T.tierB then T.dwB = 0; say(t, "bass " .. b) end
    if b ~= 0 then T.tail = 0
    elseif T.tail == 2 then T.tail = 1
    elseif T.tierB ~= 0 or T.tail ~= 0 then V.bG:setTarget(0, t, 0.12); T.tail = 0 end
    T.tierP = p; T.tierB = b
    set(h.arp, ({ 0, 0.85, 1, 1 })[p + 1] * T.kind.a, t, p ~= 0 and 0.2 or 0.5)
    if b ~= 0 then set(h.bas, ({ 0, 0.8, 1 })[b + 1], t, 0.25) end
    set(h.kik, b == 2 and 1 or 0, t, 0.1)
    if (T.bar & 1) == 0 then
        local chance = ({ 0.2, 0.36, 0.32, 0.24 })[p + 1] * (T.rest > 1 and 1.6 or (T.rest ~= 0 and 1 or 0.5))
        if rnd() < chance then
            local k = floor(rnd() * #PHR)
            if k == T.lastPh then k = (k + 1) % #PHR end
            if k == 3 and p < 2 then k = 0 end
            T.lastPh = k; T.ph = PHR[k + 1]; T.phS = 0; T.rest = 0
            say(t, "lead " .. k)
        else
            T.ph = nil; T.rest = T.rest + 1
        end
    end
end

local function step(t)
    T.last = t
    if T.step == 0 then
        if T.bar == 0 then chordIn(t) end
        barIn(t)
    end
    local ch, s = T.ch, T.step
    local acc = ACC[s + 1]
    local Pt, B, tn, kd = T.tierP, T.tierB, T.tone, T.kind
    if Pt ~= 0 and ((Pt == 1 and T.abs % 6 == 0) or (Pt == 2 and (s & 1) == 0) or Pt == 3) then
        local fig = FIG[kd.z + 1]
        local k = fig[T.np % #fig + 1]
        T.np = T.np + 1
        local m = ch.arp[k + 1] + kd.o
        local v = ((Pt == 3 and (s & 1) == 1) and 0.55 or 1) * (0.5 + 0.5 * acc)
        if Pt == 3 and acc > 0.75 and rnd() < 0.5 then m = m + 12
        elseif Pt > 1 and rnd() < 0.07 then v = 0 end
        if v ~= 0 then
            T.av = T.av + 1
            local pn = (rnd() - 0.5) * 0.7
            pluck("arp", t, hz(m), v * 0.5, tn.ratio, tn.idx * (0.6 + 0.6 * acc), tn.ring * kd.d * (Pt == 1 and 1.6 or 1), pn)
        end
    end
    if B == 1 then
        if s == 0 then bass(t, ch.b, 0.45, true) end
    elseif B == 2 then
        if (s & 1) == 0 then
            bass(t, s == 14 and ch.b + 12 or (s == 10 and ch.alt or ch.b), s == 0 and 1 or ((s == 6 or s == 12) and 0.8 or 0.5), false)
        end
        if s == 0 then kick(t, 1.3) elseif s == 6 then kick(t, 0.7) elseif s == 12 then kick(t, 1) end
    end
    -- shimmer: the harder the carve the closer together the notes, climbing the chord
    if T.carve > 0.1 then
        if T.abs % (T.carve > 0.85 and 2 or (T.carve > 0.5 and 3 or 4)) == 0 then
            T.sv = T.sv + 1
            pluck("shim", t, hz(ch.lead[T.ns % 5 + 1] + 12), 0.2 + 0.4 * T.carve, 2, 0.3, 0.32, T.side * 0.6, 0.004)
            T.ns = T.ns + 1
        end
    else
        T.ns = 0
    end
    -- night: a star now and then
    if T.night > 0.3 and rnd() < 0.05 * T.night then
        T.sv = T.sv + 1
        local i = floor(rnd() * 5)
        local up = rnd() < 0.4 and 24 or 12
        local v = 0.1 + 0.08 * rnd()
        local pn = rnd() * 1.6 - 0.8
        pluck("shim", t, hz(ch.lead[i + 1] + up), v, 3.5, 0.25, 0.9, pn, 0.004)
    end
    if T.ph then
        for _, nt in ipairs(T.ph) do
            if nt[1] == T.phS then
                T.lv = T.lv + 1
                pluck("lead", t, hz(ch.lead[nt[2] + 1]), 0.3, 1, 0.3, 0.38, (T.lv & 1) == 1 and 0.18 or -0.18, 0.045, nt[3] / SPS * 0.7)
            end
        end
        T.phS = T.phS + 1
    end
    T.abs = T.abs + 1
    T.step = T.step + 1
    if T.step == 16 then
        T.step = 0
        T.bar = T.bar + 1
        if T.bar == 4 then T.bar = 0; T.chord = (T.chord + 1) & 3 end
    end
end

-- ---------------------------------------------------------------- events (L208-L236)

local FULL = 0.8
local function size(fly, hgt) return sat(0.5 * (smooth(0.8, 1.6, fly) + smooth(1.0, 5.0, hgt))) end

local function drop(d, t)
    if d <= T.d then return end
    T.d = d
    if d > FULL and not T.full then
        T.full = true
        for i = 1, 4 do V.air[i].f = hz(T.ch.lead[i <= 2 and 1 or 4] + 12) end
        say(t, "drop")
    end
end

--- Leaving the ground: fly = how long the flight will last (s), hgt = how high over the snow (m).
function M.takeoff(t, fly, hgt)
    if not T.on then return end
    T.fly = t
    T.H = hgt or 0
    local d = size(fly, T.H)
    if d > 0 then say(t, string.format("dip %.2f", d)) end
    drop(d, t)
end

--- Touching down: after a real flight the landing is the downbeat of the next chord.
function M.down(t, v, airT)
    local full = T.full
    T.fly = 0; T.d = 0; T.H = 0; T.full = false
    if not T.on or not full then return end
    T.bl = max(0.25, sat(airT / 1.3) * (0.55 + 0.45 * sat(v / 7)))
    T.step = 0; T.bar = 0; T.abs = 0; T.chord = (T.chord + 1) & 3
    T.pos = ceil(T.pos); T.next = T.pos
    T.ph = nil
    say(t, string.format("land %.2f", T.bl))
end

--- Through a ring (92_rings.js): k rings in a row (0 the first), fin the finish ring, side where it was (-1..1).
function M.ring(t, k, fin, side)
    local ch = T.ch
    local L5 = ch.lead
    local pn = clamp(side or 0, -0.6, 0.6)
    if fin then
        for i = 0, 4 do
            T.rg = (T.rg + 1) % 6
            pluck("ring", t + 0.01 + i * 0.07, hz(L5[i + 1] + 12), 0.34 - 0.03 * i, 2, 0.45, 0.7 + 0.1 * i, (i - 2) * 0.25, 0.003)
        end
        T.rg = (T.rg + 1) % 6
        pluck("ring", t + 0.4, hz(L5[1] + 24), 0.22, 3.5, 0.3, 1.4, 0, 0.004)
        return
    end
    local n = k % 5
    local o = 12 * (1 + min(1, floor(k / 5)))
    T.rg = (T.rg + 1) % 6
    pluck("ring", t + 0.01, hz(L5[n + 1] + o), 0.36, 2, 0.5, 0.55, pn, 0.003)
    T.rg = (T.rg + 1) % 6
    pluck("ring", t + 0.03, hz(L5[n + 1] + o + 7), 0.11, 3.5, 0.25, 0.8, -pn, 0.004)
    say(t, "ring " .. k)
end

--- Hitting a tree: the music flinches.
function M.crash(t)
    if not T.on then return end
    T.hush = t + 0.8
    T.wantP = min(T.wantP, 1); T.wantB = 0; T.tierP = min(T.tierP, 1); T.tierB = 0; T.tail = 0
    set(h.arp, ({ 0, 0.85 })[T.tierP + 1] * T.kind.a, t, 0.1)
    V.bG:setTarget(0, t, 0.08)
    set(h.kik, 0, t, 0.05)
    say(t, "crash")
end

-- ---------------------------------------------------------------- every frame (S.update, L239-L273)

---@param s table the snapshot
---@param t number audio time (Sched.now())
---@param E number how hard the edges move snow (Rig.E)
---@param side number which side the snow flies to
function M.update(s, t, E, side)
    local dt = clamp(t - T.t, 0, D.look)
    T.t = t
    local e = s.sun == nil and 0.2 or s.sun
    local tsR = clamp(s.ts or 1, 0.05, 1)
    T.night = smooth(0, -0.17, e)
    T.want = e < -0.1 and "nebula" or (e < 0.03 and "ember" or (e < 0.12 and "gold" or "clear"))
    local live = s.run or s.park or (s.title and D.titleOn)
    if live and not T.on then
        T.on = true
        T.pos, T.next, T.abs, T.step, T.bar, T.chord = 0, 0, 0, 0, 0, 0
        T.wantP, T.wantB, T.tierP, T.tierB, T.carve, T.bloom, T.hush, T.fly, T.tail = 0, 0, 0, 0, 0, 0, 0, 0, 0
        T.ph = nil
        T.set = T.want
        T.sp = s.speed
        h.out.v = nil
        say(t, "start")
    elseif not live and T.on then
        T.on = false; T.d = 0; T.full = false
        set(h.out, 0, t, 0.3)
        for _, b in ipairs(V.banks) do b.g:setTarget(0, t, 0.3) end
        V.bG:setTarget(0, t, 0.1)
        say(t, "stop")
    end
    if not T.on then return end
    local kd = KIND[s.kind] or KIND.bowl
    T.kind = kd
    T.sp = damp(T.sp, s.speed, 1.5, dt)
    local drive = max(smooth(24, 32, T.sp), 0.8 * smooth(0.46, 0.56, s.slope or 0) * smooth(12, 20, T.sp))
    T.wantP = tier(T.sp, T.wantP, D.PUP, D.PDN)
    T.wantB = t < T.hush and 0 or tier(drive, T.wantB, D.BUP, D.BDN)
    local c = sat(((E or 0) - 0.33) / 0.42)
    T.carve = damp(T.carve, c, c > T.carve and 9 or 1.1, dt)
    if c > 0.05 then T.side = side or 0 end
    if T.fly ~= 0 then
        if s.air then
            T.H = max(T.H, s.clear or 0)
            drop(size(max(s.airT, s.pred or 0), T.H), t)
        elseif t - T.fly > 0.3 then
            M.down(t, 0, 0)
        end
    end
    -- time running slow pulls every pitch flat and closes the sound
    local ts = lerp(1, tsR, smooth(0.15, 0.6, T.d))
    local sg = 1200 * log(ts) / log(2) * D.sag
    if abs(sg - T.sag) > 1.5 or (sg == 0 and T.sag ~= 0) then
        T.sag = sg
        V.sagP = V.sagP or Param.new(0)
        V.sagP:setTarget(sg, t, 0.04)
    end
    local hush = t < T.hush and 0.6 or 0
    local dk = max(T.d, hush)
    local vk = sat(T.sp / 34)
    local tn = T.tone
    set(h.duck, lerp(1, 0.17, dk), t, dk > 0 and 0.05 or 0.035)
    set(h.lp, 9000 * 0.04 ^ dk * ts ^ 0.7, t, dk > 0 and 0.07 or 0.04)
    set(h.rvIn, lerp(1, 0.1, T.d), t, 0.05)
    set(h.held, T.full and 0.07 or 0, t, T.full and 0.3 or 0.12)
    T.bloom = damp(T.bloom, 0, 1.3, dt)
    set(h.padLP, 500 * 2 ^ (1.5 * vk + tn.b + kd.b + 1.3 * T.bloom + (sin(t * TAU / 23) + sin(t * TAU / 37)) / 6), t, 0.3)
    set(h.arpLP, 1900 * 2 ^ (0.7 * vk + 0.5 * (tn.b + kd.b)), t, 0.3)
    set(h.pad, 1 - 0.08 * min(T.tierP, 2) - 0.07 * T.tierB + 0.25 * T.bloom, t, 0.5)
    set(h.eq, -2 - 7 * sat((E or 0) * 0.85), t, 0.08)
    set(h.rvG, 0.5 * kd.r * (1 + 0.3 * T.night), t, 0.8)
    set(h.dA, kd.r > 1.1 and 0.6 or 0.5, t, 0.8)
    set(h.out, D.level * D.levelV * ((s.run or s.park) and 1 or 0.5) * (1 - 0.15 * T.night), t, s.run and 0.8 or 1.6)
    -- the clock runs on the game's time; nothing is written while the skier is in the air on a real jump
    if not T.full then
        T.pos = T.pos + dt * ts * SPS
        local stop = T.pos + D.look * ts * SPS
        local n = 0
        while T.next <= stop and n < 6 do
            n = n + 1
            step(max(t, t + (T.next - T.pos) / (ts * SPS)))
            T.next = T.next + 1
        end
    end
end

--- Write the automation at audio time t and keep the voices fed.
function M.tick(t)
    for i = 1, #params do
        local p = params[i]
        local v = p.tl:value(t)
        if v ~= p.last then p.last = v; p.apply(v) end
        p.tl:prune(t - 2)
    end
    -- slow motion: every oscillator bent by the same few cents
    local sag = V.sagP and V.sagP:value(t) or 0
    local r = 2 ^ (sag / 1200)
    local moved = abs(r - V.sagR) > 1e-5
    V.sagR = r
    -- the bed: bank levels, pitches (a bank takes its new chord's pitches when it is asked to come up)
    for _, bk in ipairs(V.banks) do
        bk.eff.gain = max(0, bk.g:value(t)) * PAD_SCALE
        bk.g:prune(t - 2)
        if bk.retune or moved then
            for i = 1, 9 do
                local src = bk.src[i]
                local f = bk.f[i]
                local kind = i == 9 and "tri" or "saw"
                local snd = MV.table(kind, f)
                if bk.tbl[i] ~= snd then
                    bk.tbl[i] = snd
                    src.frequency = f * MV.TABLE_N * 2 ^ (bk.cents[i] / 1200) * r
                    src:Play(snd)
                else
                    src.frequency = f * MV.TABLE_N * 2 ^ (bk.cents[i] / 1200) * r
                end
            end
            bk.retune = nil
        end
    end
    -- the held tone's pitches (set while it is silent, at the take-off)
    for _, a in ipairs(V.air) do
        local fr = a.f * MV.TABLE_N * 2 ^ (a.cents / 1200) * r
        if abs(a.src.frequency - fr) > 0.01 then a.src.frequency = fr end
    end
    -- notes already sounding bend with the rest
    local mixed = Sched.mixed()
    for i = #V.notes, 1, -1 do
        local hnd = V.notes[i]
        if not hnd.src or mixed > hnd.t1 + 0.5 then
            table.remove(V.notes, i)
        elseif moved and hnd.t0 <= mixed and not hnd.nobend then
            Sched.setRate(hnd, r)
        end
    end
    V.bG:prune(t - 2); V.bF:prune(t - 2); V.kG:prune(t - 2); V.kF:prune(t - 2)
    drainNotes()
    V.bass:pump()
    V.kick:pump()
end

M.h = h
return M
