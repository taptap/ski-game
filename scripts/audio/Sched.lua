-- Sched: the audio clock and sample-accurate starts on the engine's mixer, without an engine change.
--
-- The original writes every note and one-shot onto the WebAudio clock (`start(t)`, `setValueAtTime(v, t)`). The
-- engine has no "start at mixer frame N" (that would be engine change E5); a `SoundSource:Play` begins at the next
-- mixer callback (23..93 ms granularity). The only sample-accurate start is `PlayInSync(sound, ref)`: under the audio
-- mutex it starts `sound` at the frame `ref` is playing. So:
--   * a medium clock (a silent looped Sound of LM frames, gain 0) tells the absolute mixer position A (frames mixed
--     so far, unwrapped in Lua each frame);
--   * a short clock (LS = 4096 frames, started in sync with it) is the reference for every start: its position is
--     A mod LS;
--   * a sound to be heard from time T is prefixed with lead-in silence of (A mod LS) + (T - A) * rate * sr frames and
--     started with PlayInSync(sound, shortClock): its content begins exactly at T (to the rounding of a frame).
-- The mixer may run between reading A and PlayInSync; that is harmless unless the short clock wrapped meanwhile,
-- which is detected and the start redone. Times are seconds on the mixer's clock (A / 44100).
--
--   Sched.init(node)            create the clocks (node: any scene node that lives as long as the sound)
--   Sched.update(realDt)        once a frame: read the mixer position, advance `now`
--   Sched.now()                 the earliest time a sound can still start exactly ("now" for events), >= mixed()
--   Sched.mixed()               the mixer's position (s): everything before it is already mixed
--   Sched.ahead()               how far past mixed() a frame's worth of rendering must reach (s)
--   Sched.play(spec)            start a buffer at spec.at; returns a handle { src, t0, t1 }
--   Sched.stop(handle)          stop it (at once)

local floor, max, min, ceil, cos, sin, pi = math.floor, math.max, math.min, math.ceil, math.cos, math.sin, math.pi

local SR = 44100
local LS = 4096
local LM = LS * 86   -- 352256 frames, 7.99 s

local Sched = { SR = SR, LS = LS, frames = 0, A = 0.0, tau = 0.0, eps = 0.0015, adv = 0.05, races = 0, redone = 0 }

---@type Node
local node_
---@type SoundSource
local med_
---@type SoundSource
local short_
local mPrev = 0
local free, active = {}, {}

local function readMed()
    return floor(med_.timePosition * SR + 0.5)
end

--- Create the clocks on a node. Call once.
---@param node Node
function Sched.init(node)
    node_ = node
    local shortSound = AudioBuffer(SR, LS / SR):ToSound(nil, true)
    local medSound = AudioBuffer(SR, LM / SR):ToSound(nil, true)
    audio:SetBusOutput("Clock", "")
    med_ = node:CreateComponent("SoundSource")
    med_:SetSoundType("Clock")
    med_:Play(medSound, 0, 0)
    short_ = node:CreateComponent("SoundSource")
    short_:SetSoundType("Clock")
    short_.gain = 0
    short_:PlayInSync(shortSound, med_)
    Sched.shortSound, Sched.medSound = shortSound, medSound
    mPrev = readMed()
    Sched.frames = mPrev
    Sched.A = Sched.frames / SR
    Sched.tau = Sched.A + Sched.eps
end

--- Once a frame, with the real (not slowed) frame time.
---@param realDt number
function Sched.update(realDt)
    local m = readMed()
    local d = (m - mPrev) % LM
    mPrev = m
    Sched.frames = Sched.frames + d
    Sched.A = Sched.frames / SR
    -- how far the mixer gets between two frames (a callback or two), remembered for a while
    Sched.adv = max(d / SR + 0.02, Sched.adv * 0.998, 0.03)
    -- `now` runs on real time, never behind the mixer, and drifts back slowly if it got too far ahead
    local tau = Sched.tau + realDt
    local lo = Sched.A + Sched.eps
    if tau < lo then tau = lo end
    local hi = lo + Sched.adv
    if tau > hi + 0.25 then tau = hi elseif tau > hi then tau = tau - min(tau - hi, 0.0005) end
    Sched.tau = tau
    -- sources that have finished go back to the pool
    for i = #active, 1, -1 do
        local h = active[i]
        if not h.src:IsPlaying() then
            free[#free + 1] = h.src
            h.src = nil
            table.remove(active, i)
        end
    end
end

function Sched.now() return Sched.tau end
function Sched.mixed() return Sched.A end
function Sched.ahead() return Sched.adv end

--- The mixer position right now (frames), unwrapped from the last update.
local function framesNow()
    return Sched.frames + (readMed() - mPrev) % LM
end

local function getSource()
    local s = free[#free]
    if s then free[#free] = nil return s end
    s = node_:CreateComponent("SoundSource")
    return s
end

-- Build the lead-in sound for a start at T (s) seen from mixer frame a.
local function build(spec, a)
    local body = spec.L
    local fn = body.sampleRate
    local rate = spec.rate or 1
    local p = (a % LS) * fn / SR
    local lead = p + max(0, spec.at * SR - a) / SR * rate * fn
    local n = ceil(lead) + body.frames + 1
    local g = spec.gain or 1
    local L = AudioBuffer(fn, n / fn)
    local R
    if spec.R then
        L:Mix(body, lead / fn, g * (spec.gL or 1))
        R = AudioBuffer(fn, n / fn)
        R:Mix(spec.R, lead / fn, g * (spec.gR or 1))
    else
        L:Mix(body, lead / fn, g)
    end
    local snd = L:ToSound(R, false)
    L:Release()
    if R then R:Release() end
    return snd, lead
end

--- Start a buffer so that its first sample is heard at spec.at (s, mixer clock).
--- spec: L (AudioBuffer: mono body, or the left channel), R (optional right channel; then gL/gR channel gains),
--- at (s), bus (sound type), rate (playback rate, default 1), gain (baked into the samples), pan (mono only:
--- WebAudio StereoPanner position -1..1, equal power, emulated with the engine's linear panning).
---@param spec table
---@return table handle { src, t0, t1 }
function Sched.play(spec)
    local src = getSource()
    src:SetSoundType(spec.bus or "Effect")
    local rate = spec.rate or 1
    local fn = spec.L.sampleRate
    if spec.pan and not spec.R then
        -- equal power (cos, sin of (p + 1) pi / 4) through the engine's linear law L = (1 - q) g, R = (1 + q) g
        local x = (max(-1, min(1, spec.pan)) + 1) * pi / 4
        local l, r = cos(x), sin(x)
        src.panning = (r - l) / (r + l)
        src.gain = (l + r) / 2
    else
        src.panning = 0
        src.gain = 1
    end
    src.frequency = fn * rate
    src.declickEnabled = spec.declick ~= false
    local a1 = framesNow()
    local snd, lead = build(spec, a1)
    local a2 = framesNow()
    if floor(a2 / LS) ~= floor(a1 / LS) then
        snd, lead = build(spec, a2)
        a1 = a2
        Sched.races = Sched.races + 1
    end
    src:PlayInSync(snd, short_)
    local a3 = framesNow()
    if floor(a3 / LS) ~= floor(a1 / LS) then
        -- the mixer ran around the call; if it ran before it, the short clock's wrap moved the start: redo it
        local want = ((a1 % LS) + (a3 - a1)) * fn / SR
        local got = src.timePosition * fn
        if math.abs(got - want) > 2 then
            src:StopImmediate()
            snd, lead = build(spec, a3)
            src:PlayInSync(snd, short_)
            Sched.redone = Sched.redone + 1
        end
    end
    local h = { src = src, t0 = spec.at, t1 = spec.at + spec.L.frames / (fn * rate), sound = snd, lead = floor(lead + 0.5),
        dbg = { a1 = a1, a3 = a3, p0 = src.timePosition * fn, pexp = (a1 % LS) * fn / SR, fresh = Sched.fresh } }
    active[#active + 1] = h
    return h
end

--- Stop a started sound at once.
---@param h table
function Sched.stop(h)
    if h and h.src then h.src:StopImmediate() end
end

--- Change the playback rate of a started sound (its lead-in, if not yet over, is shortened or stretched with it).
---@param h table
---@param rate number
function Sched.setRate(h, rate)
    if h and h.src then h.src.frequency = h.sound.frequency * rate end
end

--- Number of sounds playing or waiting to start.
function Sched.count() return #active end

return Sched
