-- MusicVoices: the score's instruments (src/18b_music.js) as the engine can play them.
--
--   MV.pluck(o)            a plucked / struck note (`voice` + `pluck`, L125-L133) rendered whole: a sine, and over
--                          its first instants a brighter tone (partial `ratio` and its octave, WebAudio-normalized)
--                          whose level falls from 0.65 idx to 0.05 idx; the note's envelope is the original's two
--                          setTargetAtTime curves. Returns an AudioBuffer at unit gain (22.05 kHz when its partials
--                          allow, else 44.1 kHz).
--   MV.table(kind, midi)   a band-limited single cycle (4096 samples, looped Sound) of 'saw' | 'tri' | 'sine' for a
--                          pitch: the pad's and the held tone's oscillators run as these, pitch by playback rate
--   MV.Param               an AudioParam timeline (setValueAtTime, setTargetAtTime, exponentialRampToValueAtTime,
--                          cancelScheduledValues) that can be evaluated, integrated and written into a buffer
--   MV.Stream              the bass and the kick: their one voice each rendered block by block, back to back,
--                          sample-aligned through Sched (no declick at the joins)

local Sched = require("audio.Sched")

local floor, ceil, max, min, exp, log, sin, pi, abs = math.floor, math.ceil, math.max, math.min, math.exp, math.log,
    math.sin, math.pi, math.abs

local MV = {}

-- the edge's PeriodicWave (imag 0, 1, 0.45) is normalized by WebAudio to a peak of 1
local EDGE_PEAK = (function()
    local m = 0
    for i = 0, 20000 do
        local x = i / 20000 * 2 * pi
        m = max(m, abs(sin(x) + 0.45 * sin(2 * x)))
    end
    return m
end)()
MV.EDGE_PEAK = EDGE_PEAK

local rng = require("core.MathUtil").RNG(4441)

--- The sample rate a pluck is rendered at and its length in frames.
function MV.pluckSize(o)
    local fm = o.f * o.ratio
    -- 22.05 kHz when every partial is below 4 kHz: the mixer's linear interpolation up to the output rate then costs
    -- at most 0.5 dB at the top partial (at 10 kHz it would be 6 dB, with images above)
    local sr = (max(2 * fm, o.f) <= 4000) and 22050 or 44100
    local t1 = (o.att or 0.003) * 4 + (o.hold or 0)
    return sr, ceil((t1 + 6.5 * o.ring) * sr)
end

--- Render a pluck at unit level: frames [i0, i0 + n) of it (default: all). o: f (Hz), ratio, idx, ring, att (default
--- 0.003), hold (default 0); o.ph1 / o.ph2 (the oscillators' phases, cycles) are drawn once and kept in o so that
--- pieces rendered separately join exactly.
---@param o table
---@param i0 integer|nil
---@param n integer|nil
---@return AudioBuffer
function MV.pluck(o, i0, n)
    local f, ratio, idx, ring = o.f, o.ratio, o.idx, o.ring
    local att, hold = o.att or 0.003, o.hold or 0
    local fm = f * ratio
    local sr, N = MV.pluckSize(o)
    i0 = i0 or 0
    n = n or (N - i0)
    o.ph1 = o.ph1 or rng()
    o.ph2 = o.ph2 or rng()
    local t1 = att * 4 + hold
    local dur = n / sr
    local T = AudioBuffer(sr, dur):Time():Add(i0 / sr)
    -- g: v (1 - e^(-t/att)) until t1, then toward 0 with time constant ring (from wherever it got)
    local g = T:Clone():Clamp(0, t1):Multiply(-1 / att):Exp():Multiply(-1):Add(1)
    local d = T:Clone():Add(-t1):Clamp(0, 1e6):Multiply(-1 / ring):Exp()
    g:Multiply(d)
    d:Release()
    -- mg: toward 0.65 idx (tau 1 ms) for 6 ms, then toward 0.05 idx (tau max(0.03, 0.35 ring))
    local tau2 = max(0.03, ring * 0.35)
    local hi, lo = idx * 0.65, idx * 0.05
    local mg = T:Clone():Clamp(0, 0.006):Multiply(-1000):Exp():Multiply(-hi):Add(hi - lo)
    local d2 = T:Clone():Add(-0.006):Clamp(0, 1e6):Multiply(-1 / tau2):Exp()
    mg:Multiply(d2):Add(lo):Multiply(g)
    d2:Release()
    T:Release()
    local out = AudioBuffer(sr, dur)
    out:AddOscillator(WAVE_SINE, f, o.ph1 + f * i0 / sr, g)
    local ph = o.ph2 + fm * i0 / sr
    if fm < 0.46 * sr then
        mg:Multiply(1 / EDGE_PEAK)
        out:AddOscillator(WAVE_SINE, fm, ph, mg)
        if 2 * fm < 0.46 * sr then
            mg:Multiply(0.45)
            out:AddOscillator(WAVE_SINE, 2 * fm, 2 * ph, mg)
        end
    end
    g:Release()
    mg:Release()
    return out
end

-- ---------------------------------------------------------------- wavetables

local TABLE_N = 4096
MV.TABLE_N = TABLE_N
local tables = {}

--- A looped single-cycle Sound (TABLE_N samples) of a band-limited waveform for notes around `hz`: harmonics
--- below 19 kHz (WebAudio's oscillators are band-limited at Nyquist), peak normalized to 1 as WebAudio does.
---@param kind string 'saw' | 'tri' | 'sine'
---@param hz number
---@return Sound
function MV.table(kind, hz)
    local H = kind == "sine" and 1 or max(1, min(TABLE_N / 2 - 1, floor(19000 / hz)))
    local key = kind .. ":" .. H
    local s = tables[key]
    if s then return s end
    local sr = 44100
    local ph = AudioBuffer(sr, TABLE_N / sr):Position():Multiply(2 * pi)
    local b = AudioBuffer(sr, TABLE_N / sr)
    for k = 1, H do
        local c
        if kind == "saw" then c = ((k % 2 == 1) and 1 or -1) * 2 / (pi * k)
        elseif kind == "tri" then
            if k % 2 == 1 then c = 8 / (pi * pi * k * k) * (((k - 1) / 2) % 2 == 0 and 1 or -1) else c = 0 end
        else c = 1 end
        if c ~= 0 then b:AddSin(ph, k, 0, c) end
    end
    b:Normalize(1)
    ph:Release()
    s = b:ToSound(nil, true)
    b:Release()
    tables[key] = s
    return s
end

-- ---------------------------------------------------------------- AudioParam timelines

local Param = {}
Param.__index = Param
MV.Param = Param

---@param v0 number
function Param.new(v0) return setmetatable({ v0 = v0, ev = {} }, Param) end

local function insert(p, e)
    local ev = p.ev
    local i = #ev
    while i >= 1 and ev[i].t > e.t do i = i - 1 end
    table.insert(ev, i + 1, e)
end

function Param:setValue(v, t) insert(self, { k = "v", t = t, v = v }) end
function Param:setTarget(v, t, tau) insert(self, { k = "s", t = t, v = v, tau = tau }) end
function Param:expRamp(v, t) insert(self, { k = "e", t = t, v = v }) end
function Param:cancel(t)
    local ev = self.ev
    for i = #ev, 1, -1 do if ev[i].t >= t then table.remove(ev, i) end end
end

-- Walk the timeline: calls fn(kind, a, b, A) for each segment overlapping [ta, tb).
-- Segment kinds: 'c' (constant A[1]), 's' (target: A = { v, start, ts, tau }), 'e' (exp ramp: A = { v0, t0, v1, t1 }).
-- An exponential ramp runs from the previous event's time and value to its own; after it the value holds.
local function segments(p, ta, tb, fn)
    local ev = p.ev
    local kind, A, ps = "c", { p.v0 }, -1e9
    local function val(t)
        if kind == "c" then return A[1] end
        if kind == "s" then return A[1] + (A[2] - A[1]) * exp(-(t - A[3]) / A[4]) end
        if t >= A[4] then return A[3] end
        return A[1] * (A[3] / A[1]) ^ ((t - A[2]) / (A[4] - A[2]))
    end
    for i = 1, #ev + 1 do
        local e = ev[i]
        local te = e and e.t or 1e18
        if e and e.k == "e" then
            local v0 = val(ps)
            if v0 <= 0 then v0 = 1e-9 end
            kind, A = "e", { v0, ps, e.v, te }
        end
        if te > ta and ps < tb then fn(kind, max(ps, ta), min(te, tb), A) end
        if not e or te >= tb then return end
        local v = val(te)
        if e.k == "s" then kind, A = "s", { e.v, v, te, e.tau } else kind, A = "c", { e.v } end
        ps = te
    end
end

-- val() of segments() with the segment's numbers as arguments
local function segVal(kind, A1, A2, A3, A4, t)
    if kind == "c" then return A1 end
    if kind == "s" then return A1 + (A2 - A1) * exp(-(t - A3) / A4) end
    if t >= A4 then return A3 end
    return A1 * (A3 / A1) ^ ((t - A2) / (A4 - A2))
end

--- The value at t. (segments() walked over [t, t + 1e-9) with the segment in locals instead of tables and a closure:
--- the same steps and sums, no garbage; the score asks ~30 of these a frame)
function Param:value(t)
    local ta, tb = t, t + 1e-9
    local ev = self.ev
    local out = self.v0
    local kind, A1, A2, A3, A4, ps = "c", self.v0, 0, 0, 0, -1e9
    for i = 1, #ev + 1 do
        local e = ev[i]
        local te = e and e.t or 1e18
        if e and e.k == "e" then
            local v0 = segVal(kind, A1, A2, A3, A4, ps)
            if v0 <= 0 then v0 = 1e-9 end
            kind, A1, A2, A3, A4 = "e", v0, ps, e.v, te
        end
        if te > ta and ps < tb then
            local a = max(ps, ta)
            if kind == "c" then out = A1
            elseif kind == "s" then out = A1 + (A2 - A1) * exp(-(a - A3) / A4)
            else out = A1 * (A3 / A1) ^ ((a - A2) / (A4 - A2)) end
        end
        if not e or te >= tb then return out end
        local v = segVal(kind, A1, A2, A3, A4, te)
        if e.k == "s" then kind, A1, A2, A3, A4 = "s", e.v, v, te, e.tau else kind, A1 = "c", e.v end
        ps = te
    end
    return out
end

--- The integral over [ta, tb) (for oscillator phases).
function Param:integral(ta, tb)
    local s = 0
    segments(self, ta, tb, function(kind, a, b, A)
        if kind == "c" then s = s + A[1] * (b - a)
        elseif kind == "s" then
            local v, st, te, tau = A[1], A[2], A[3], A[4]
            s = s + v * (b - a) + (st - v) * tau * (exp(-(a - te) / tau) - exp(-(b - te) / tau))
        else
            local v0, t0, v1, t1 = A[1], A[2], A[3], A[4]
            local T, lr = t1 - t0, log(v1 / v0)
            if abs(lr) < 1e-9 then s = s + v0 * (b - a)
            else s = s + v0 * T / lr * ((v1 / v0) ^ ((b - t0) / T) - (v1 / v0) ^ ((a - t0) / T)) end
        end
    end)
    return s
end

--- Write the values for the samples of [t0, t0 + n / sr) into a new buffer (times scale applied).
---@return AudioBuffer|number  a constant when the whole block is constant
function Param:fill(t0, n, sr, scale)
    scale = scale or 1
    local t1 = t0 + n / sr
    local parts = {}
    segments(self, t0, t1, function(kind, a, b, A) parts[#parts + 1] = { kind, a, b, A } end)
    if #parts == 1 and parts[1][1] == "c" then return parts[1][4][1] * scale end
    local buf = AudioBuffer(sr, n / sr)
    for _, pt in ipairs(parts) do
        local kind, a, b, A = pt[1], pt[2], pt[3], pt[4]
        local i0 = max(0, ceil((a - t0) * sr - 1e-6))
        local i1 = min(n, ceil((b - t0) * sr - 1e-6))
        if i1 > i0 then
            local len = i1 - i0
            local seg = AudioBuffer(sr, len / sr):Time():Add(t0 + i0 / sr)   -- absolute times
            if kind == "c" then
                seg:Fill(A[1] * scale)
            elseif kind == "s" then
                seg:Add(-A[3]):Multiply(-1 / A[4]):Exp():Multiply((A[2] - A[1]) * scale):Add(A[1] * scale)
            else
                local v0, ts, v1, te = A[1], A[2], A[3], A[4]
                seg:Add(-ts):Multiply(log(v1 / v0) / (te - ts)):Exp():Multiply(v0 * scale)
            end
            buf:Mix(seg, i0 / sr, 1)
            seg:Release()
        end
    end
    return buf
end

--- Forget events that can no longer matter (all before `t`, keeping the state).
function Param:prune(t)
    local ev = self.ev
    while #ev >= 2 and ev[2].t < t and ev[2].k ~= "e" do
        -- the value from the start of event 2 onwards does not depend on event 1 except through its start value,
        -- which a target or set event recomputes / ignores: drop event 1 and keep the value it led to as v0
        self.v0 = self:value(ev[2].t - 1e-9)
        table.remove(ev, 1)
    end
end

-- ---------------------------------------------------------------- the bass / kick stream

local Stream = {}
Stream.__index = Stream
MV.Stream = Stream

local SR = 44100

--- A voice rendered in blocks. render(t0, n) -> AudioBuffer|nil (nil: silent block) for n samples from t0 (s).
---@param bus string
---@param render fun(t0: number, n: integer): AudioBuffer|nil
function Stream.new(bus, render)
    return setmetatable({ bus = bus, render = render, done = nil, plays = 0 }, Stream)
end

--- Render and start what is needed to stay ahead of the mixer.
function Stream:pump()
    local A = Sched.frames
    local horizon = floor((Sched.mixed() + Sched.ahead() + 0.03) * SR)
    if not self.done or self.done < A + 64 then self.done = A + 256 end   -- (start, or the mixer overtook a stall)
    local n = horizon - self.done
    if n < 512 then return end
    local t0 = self.done / SR
    local buf = self.render(t0, n)
    if buf then
        local h = Sched.play({ L = buf, at = t0, bus = self.bus, declick = false })
        self.plays = self.plays + 1
        buf:Release()
        self.last = h
    end
    self.done = self.done + n
end

return MV
