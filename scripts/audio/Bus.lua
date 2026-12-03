-- Bus: the engine's mixer buses used as the original's WebAudio graph.
--
-- * Parameters: `Bus.H(apply, initial)` + `Bus.set(h, v, t, tau)` are the original's `H`/`set` (18_sound.js L160-161):
--   a target is only taken when it moved by more than 0.6 %, and the value then follows setTargetAtTime from wherever
--   it was. `Bus.tick(t)` evaluates every parameter at audio time t and writes it to the engine (once a frame).
-- * EQ the engine lacks (peaking, shelves) is built from LP/BP/HP biquads that share one denominator, summed with
--   positive send gains. These identities are exact for the RBJ (= WebAudio) digital filters:
--     peaking(A, Q):  H = LP' + HP' + A^2 BP'      (f0, Q' = Q A);   boost only: H = 1 + (A^2 - 1) BP'
--     shelves:        H = cL LP' + cB BP' + cH HP'  (f', Q' solved from the shelf's own denominator)
--   (LP' + BP' + HP' = 1 exactly for one f, Q, so any second-order numerator over that denominator is such a sum.)
-- * WebAudio's lowpass / highpass Q is in dB: the engine's linear q = 10^(Q / 20) (`Bus.qdb`).

local exp, sqrt, sin, cos, acos, abs, max, pi = math.exp, math.sqrt, math.sin, math.cos, math.acos, math.abs, math.max,
    math.pi

local Bus = { params = {} }

Bus.LP, Bus.HP, Bus.BP = BIQUAD_LOWPASS, BIQUAD_HIGHPASS, BIQUAD_BANDPASS

--- WebAudio lowpass/highpass Q (dB) to the engine's linear q.
---@param QdB number
function Bus.qdb(QdB) return 10 ^ (QdB / 20) end

--- The mix rate the bus effects run at (their coefficients are computed for it).
function Bus.rate()
    local r = audio.mixRate
    if not r or r <= 0 then r = 44100 end
    return r
end

---@param name string
---@param target string|nil  nil or "" for no direct output
function Bus.out(name, target) audio:SetBusOutput(name, target or "") end

---@param name string
---@param kind integer BIQUAD_*
---@param f number
---@param q number linear
---@return AudioBiquadEffect
function Bus.biquad(name, kind, f, q)
    local e = AudioBiquadEffect()
    e.type = kind
    e.frequency = f
    e.q = q
    audio:AddBusEffect(name, e)
    return e
end

---@param name string
---@param g number
---@return AudioGainEffect
function Bus.gain(name, g)
    local e = AudioGainEffect(g)
    audio:AddBusEffect(name, e)
    return e
end

local SEND_MIN = 1e-6
--- Set (or create) a send; a gain of 0 would remove it, so it is kept at a floor of -120 dB.
---@param from string
---@param to string
---@param g number
function Bus.send(from, to, g)
    audio:SetBusSend(from, to, max(g, SEND_MIN))
end

-- ---------------------------------------------------------------- parameters (the original's H / set)

--- A parameter: apply(v) writes it to the engine. v0: its value before the first set (the node's default).
---@param apply fun(v: number)
---@param v0 number
---@return table
function Bus.H(apply, v0)
    -- (nil, not NaN, for "never set": the runtime may be built with fast floating point, where NaN compares true)
    local h = { v = nil, from = v0, to = v0, t0 = 0.0, tau = 1.0, apply = apply, last = nil }
    Bus.params[#Bus.params + 1] = h
    return h
end

--- The value of a parameter at audio time t.
---@param h table
---@param t number
function Bus.value(h, t)
    if t <= h.t0 then return h.from end
    return h.to + (h.from - h.to) * exp(-(t - h.t0) / h.tau)
end

--- setTargetAtTime(v, t, tau) when the target moved by more than 0.6 % (18_sound.js L161).
---@param h table
---@param v number
---@param t number
---@param tau number|nil
function Bus.set(h, v, t, tau)
    local hv = h.v
    if hv ~= nil and abs(v - hv) <= 0.006 * max(abs(v), abs(hv), 0.02) then return end
    h.v = v
    Bus.target(h, v, t, tau or 0.045)
end

--- setTargetAtTime without the dead band (the original's direct AudioParam calls).
function Bus.target(h, v, t, tau)
    h.from = Bus.value(h, t)
    h.t0 = t
    h.to = v
    h.tau = tau
end

--- setValueAtTime: jump.
function Bus.jump(h, v, t)
    h.from, h.to, h.t0, h.tau = v, v, t, 1.0
end

--- Write every parameter's value at audio time t to the engine (skipped when it has not moved).
---@param t number
function Bus.tick(t)
    local P = Bus.params
    for i = 1, #P do
        local h = P[i]
        local v = Bus.value(h, t)
        if v ~= h.last then
            h.last = v
            h.apply(v)
        end
    end
end

-- ---------------------------------------------------------------- EQ as sums of biquads

-- Standard biquad (RBJ LP/BP/HP) for a normalized denominator 1 + a1 z^-1 + a2 z^-2: its w and alpha.
local function denomToWA(a1, a2)
    local al = (1 - a2) / (1 + a2)
    local c = -a1 * (1 + al) / 2
    if c > 1 then c = 1 elseif c < -1 then c = -1 end
    return acos(c), al, c
end

-- Express a numerator (b0, b1, b2) over the same normalized denominator in the LP/BP/HP basis of (w, al).
local function basis(b0, b1, b2, al, c)
    local n0, n1, n2 = b0 * (1 + al), b1 * (1 + al), b2 * (1 + al)
    local cL = (n0 + n2 + n1) / (2 * (1 - c))
    local cH = (n0 + n2 - n1) / (2 * (1 + c))
    local cB = (n0 - n2) / (2 * al)
    return cL, cB, cH
end

--- WebAudio highshelf / lowshelf (S = 1, Q unused) at f (Hz), gain dB, sample rate sr: the LP/BP/HP sum.
--- Returns f', q' (for the three biquads) and the gains cL, cB, cH.
---@param kind string "highshelf"|"lowshelf"
function Bus.shelf(kind, f, dB, sr)
    local A = 10 ^ (dB / 40)
    local w = 2 * pi * f / sr
    local cs, sn = cos(w), sin(w)
    local al = sn / 2 * sqrt(2)          -- alpha_S with S = 1
    local sA = 2 * sqrt(A) * al
    local b0, b1, b2, a0, a1, a2
    if kind == "highshelf" then
        b0 = A * ((A + 1) + (A - 1) * cs + sA); b1 = -2 * A * ((A - 1) + (A + 1) * cs); b2 = A * ((A + 1) + (A - 1) * cs - sA)
        a0 = (A + 1) - (A - 1) * cs + sA; a1 = 2 * ((A - 1) - (A + 1) * cs); a2 = (A + 1) - (A - 1) * cs - sA
    else
        b0 = A * ((A + 1) - (A - 1) * cs + sA); b1 = 2 * A * ((A - 1) - (A + 1) * cs); b2 = A * ((A + 1) - (A - 1) * cs - sA)
        a0 = (A + 1) + (A - 1) * cs + sA; a1 = -2 * ((A - 1) + (A + 1) * cs); a2 = (A + 1) + (A - 1) * cs - sA
    end
    local w2, al2, c2 = denomToWA(a1 / a0, a2 / a0)
    local cL, cB, cH = basis(b0 / a0, b1 / a0, b2 / a0, al2, c2)
    return w2 * sr / (2 * pi), sin(w2) / (2 * al2), cL, cB, cH
end

--- WebAudio peaking at f, linear Q, gain dB: the three-branch form LP' + HP' + A^2 BP' (any sign of gain).
--- Returns q' and the BP gain (LP and HP gains are 1; f is unchanged).
function Bus.peaking(Q, dB)
    local A = 10 ^ (dB / 40)
    return Q * A, A * A
end

-- ---------------------------------------------------------------- wiring helpers

--- A three-branch EQ stage between two buses: `from` sends to `name..L/B/H` (biquads) which output to `to`.
--- Returns { set = function(f, q, gL, gB, gH) } to move it (all from Lua each frame if needed).
---@param name string
---@param from string
---@param to string
---@return table
function Bus.tri(name, from, to)
    local s = { from = from }
    s.lp = Bus.biquad(name .. "L", Bus.LP, 1000, 0.7071)
    s.bp = Bus.biquad(name .. "B", Bus.BP, 1000, 0.7071)
    s.hp = Bus.biquad(name .. "H", Bus.HP, 1000, 0.7071)
    for _, k in ipairs({ "L", "B", "H" }) do Bus.out(name .. k, to) end
    s.names = { name .. "L", name .. "B", name .. "H" }
    s.g = { -1, -1, -1 }
    function s.set(f, q, gL, gB, gH)
        s.lp.frequency, s.bp.frequency, s.hp.frequency = f, f, f
        s.lp.q, s.bp.q, s.hp.q = q, q, q
        local g = { gL, gB, gH }
        for i = 1, 3 do
            if abs(g[i] - s.g[i]) > 1e-7 then s.g[i] = g[i]; Bus.send(from, s.names[i], g[i]) end
        end
    end
    return s
end

--- A peaking stage between two buses, boost only: `from` -> `to` directly plus a BP branch of gain A^2 - 1.
--- Returns { set = function(f, dB) }. Q is the original's (linear).
---@param name string
---@param from string
---@param to string
---@param Q number
function Bus.boost(name, from, to, Q)
    local s = {}
    Bus.send(from, to, 1)
    s.bp = Bus.biquad(name, Bus.BP, 1000, Q)
    Bus.out(name, to)
    s.k = -1
    function s.set(f, dB)
        local q, a2 = Bus.peaking(Q, dB)
        s.bp.frequency = f
        s.bp.q = q
        if abs(a2 - 1 - s.k) > 1e-7 then s.k = a2 - 1; Bus.send(from, name, s.k) end
    end
    return s
end

--- A cut (or any) peaking stage with three branches. Returns { set = function(f, dB) }.
function Bus.peak3(name, from, to, Q)
    local t = Bus.tri(name, from, to)
    local s = {}
    function s.set(f, dB)
        local q, a2 = Bus.peaking(Q, dB)
        t.set(f, q, 1, a2, 1)
    end
    return s
end

--- A shelf stage (three branches). Returns { set = function(f, dB) }.
---@param kind string "highshelf"|"lowshelf"
function Bus.shelfStage(name, from, to, kind)
    local t = Bus.tri(name, from, to)
    local s = {}
    function s.set(f, dB)
        local f2, q2, cL, cB, cH = Bus.shelf(kind, f, dB, Bus.rate())
        t.set(f2, q2, cL, cB, cH)
    end
    return s
end

return Bus
