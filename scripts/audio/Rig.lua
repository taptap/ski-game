-- Rig: the instrument of Cold Smoke's src/18_sound.js (A.build, L152-L325) on the engine's mixer buses: the
-- continuous voices (wind, mountain air, whistle, glide, edge, snow cut loose, snow sifting down, creak) and the
-- per-frame formulas of R.update (L265-L320), ported line for line. One-shots are in audio/OneShots.lua, the storm in
-- audio/Storm.lua, the score in audio/Music.lua; this file owns the output chain they all go through.
--
-- Output chain (L164-L169): every tap -> "Mix" [compressor -15 dB / knee 10 / ratio 3.5 / 4 ms / 160 ms -> out gain
-- (level, fades) -> soft ceiling at 0.7 (the original's waveshaper: linear to 0.7, then 0.7 + 0.29 tanh)] -> Master.
-- Variants frozen at their defaults (00-plan): wind 'b', tpass 'b'.
--
--   Rig.build(node)        make the graph (Mat.load() and Sched.init() first)
--   Rig.update(s, t)       one frame: s = the snapshot (Audio.lua), t = Sched.now()
--   Rig.tick(t)            write every parameter at audio time t (after update and the other modules)
--   Rig.fade(v, t, tau)    the master level (R.fade)
--   Rig.E                  how hard the edges move snow this frame (for the score)

local Bus = require("audio.Bus")
local Graph = require("audio.Graph")
local Mat = require("audio.Mat")

local abs, min, max, exp, tan = math.abs, math.min, math.max, math.exp, math.tan
local MU = require("core.MathUtil")
local clamp, sat, lerp, smooth, damp = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp

local SR = 44100   -- the original's sample rate for the lfo playback rates (they are written as samples / sr)

local Rig = { t = 0.0, E = 0.0 }
local H, set = Bus.H, Bus.set
local qdb = Bus.qdb
local h = {}
local V = {}
local st = { Islow = 0.0, Ifall = 0.0, con = 0.0, latPrev = 0.0, loadPrev = 1.0, loadS = 1.0 }
-- lfo positions (lfo samples) of the slow curves the original plays as BufferSources; WebAudio clamps their start
-- offsets (all far past the 4096-sample buffer) to its end, i.e. they all start at 0
local lfoPos = { m = 0.0, h = 0.0 }

---@param name string
---@param kind integer
local function bq(name, kind, f, q) return Bus.biquad(name, kind, f, q) end
local function gainH(name, v0)
    local e = Bus.gain(name, v0)
    return H(function(v) e.gain = max(v, 0) end, v0)
end
local function freqH(e, v0) return H(function(v) e.frequency = max(v, 10) end, v0) end

--- Build the voices and the output chain on `node` (the sources live there).
---@param node Node
function Rig.build(node)
    -- ---------------- the output chain
    local comp = AudioCompressorEffect()
    comp.threshold, comp.knee, comp.ratio, comp.attack, comp.release = -15, 10, 3.5, 0.004, 0.16
    audio:AddBusEffect("Mix", comp)
    local outE = Bus.gain("Mix", 0)
    h.out = H(function(v) outE.gain = max(v, 0) end, 0)
    audio:AddBusEffect("Mix", AudioSoftClipEffect(0.7))
    Bus.out("Mix", "Master")
    Rig.comp = comp

    -- ---------------- wind (L173-L182): pink -> HP 42 -> highshelf 230 -> LP fw -> LP 1.12 fw, each ear's own
    -- buffeting (the product material windB), level, balance
    V.wind = Graph.voice({ name = "wd", key = "pink", keyB = "windB", rate = 70 / Mat.info.windB.lfoPerSec, cross = true, node = node })
    Bus.out("wd.in", "")
    bq("wd.in", Bus.HP, 42, qdb(0.7))
    V.windShelf = Bus.shelfStage("wd.sh", "wd.in", "wd.lp", "highshelf")
    V.windShelf.set(230, -7)
    local wL1 = bq("wd.lp", Bus.LP, 260, qdb(0.6))
    local wL2 = bq("wd.lp", Bus.LP, 290, qdb(1.0))
    h.wG = gainH("wd.lp", 0)
    Bus.out("wd.lp", "Mix")
    h.wL1, h.wL2 = freqH(wL1, 260), freqH(wL2, 290)
    h.wSh = H(function(v) V.windShelf.set(230, v) end, -7)
    -- the balance, the buffeting depth and the lfo rate are read by Rig.tick (they set sends and rates)
    h.wBal = H(function() end, 0)
    h.wD = H(function() end, 0.3)
    h.wRate = H(function() end, 150 / SR)
    -- the mountain's own air (L184-L185): pink -> BP 620 -> LP 2400 -> x (1 + 0.42 lfo) -> level
    V.mtn = Graph.voice({ name = "mt", key = "pink", rate = 1, node = node })
    V.mtn:send("mt", function() return 1 end)
    bq("mt", Bus.BP, 620, 0.55)
    bq("mt", Bus.LP, 2400, qdb(0.6))
    local mGe = Bus.gain("mt", 0)
    Bus.out("mt", "Mix")
    h.mG = H(function() end, 0)
    Rig.mGe = mGe
    -- whistle (L186): white -> BP Q 18 at 760 + 950 u (+ 60 lfo) -> level
    V.whs = Graph.voice({ name = "wh", key = "white", rate = 1, node = node })
    V.whs:send("wh", function() return 1 end)
    local hBP = bq("wh", Bus.BP, 900, 18)
    h.hG = gainH("wh", 0)
    Bus.out("wh", "Mix")
    h.hF = H(function() end, 900)
    Rig.hBP = hBP

    -- ---------------- snow under the skis (L188-L196)
    -- `sand` (rate 0.8 + 0.5 vk) feeds the glide (unpanned) and the snow cut loose (panned)
    V.sand = Graph.voice({ name = "sd", key = "sand", rate = 1, cross = true, node = node })
    V.sand:send("gl", function(p) return (p.side == "L") == (p.ch == 0) and 1 or 0 end)
    local gHP = bq("gl", Bus.HP, 1300, qdb(0.6))
    -- (gTilt, a +0.5 dB high shelf at 8 kHz, is left out: half a decibel above 8 kHz)
    local gLP = bq("gl", Bus.LP, 13000, qdb(0.6))
    h.gG = gainH("gl", 0)
    Bus.out("gl", "Mix")
    h.gHP, h.gLP = freqH(gHP, 1300), freqH(gLP, 13000)
    h.gRate = H(function(v) V.sand:setRate(v) end, 1)
    -- air: HP 2600 -> peaking +5 dB (7000 -> 3800) -> level -> pan (the pan is in the sand's matrix sends)
    Bus.out("ai", "")
    bq("ai", Bus.HP, 2600, qdb(0.7))
    V.aPk = Bus.boost("ai.pk", "ai", "ai.g", 0.9)
    V.aPk.set(7000, 5)
    h.aG = gainH("ai.g", 0)
    Bus.out("ai.g", "Mix")
    h.aPk = H(function(v) V.aPk.set(v, 5) end, 7000)
    h.aPan = H(function() end, 0)
    -- edge: sand2 (rate 1.13) x (1 + rD chatter) -> [BP fe -> peaking 0.96 fe +3] + [HP 3400 -> peaking 10.5k +4 ->
    -- eAirG] + [BP 250 -> eLoG] -> LP -> level -> pan
    V.edge = Graph.voice({ name = "ed", key = "sand", keyB = "edgeB", rate = 1.13, cross = true, node = node })
    Bus.out("ed.in", "")
    local eBP = bq("ed.bp", Bus.BP, 1300, 0.6)
    Bus.send("ed.in", "ed.bp", 1)
    Bus.out("ed.bp", "")
    V.ePk = Bus.boost("ed.pk", "ed.bp", "ed.sum", 1.4)
    V.ePk.set(1250, 3)
    Bus.out("ed.air", "")
    bq("ed.air", Bus.HP, 3400, qdb(0.7))
    Bus.send("ed.in", "ed.air", 1)
    local eAir2 = bq("ed.air2", Bus.BP, 10500, 1.4 * 10 ^ (4 / 40))
    Bus.out("ed.air2", "ed.sum")
    Bus.out("ed.lo", "")
    bq("ed.lo", Bus.BP, 250, 1.3)
    Bus.send("ed.in", "ed.lo", 1)
    local eLP = bq("ed.sum", Bus.LP, 13000, qdb(0.6))
    h.eG = gainH("ed.sum", 0)
    Bus.out("ed.sum", "Mix")
    h.eBP, h.eLP = freqH(eBP, 1300), freqH(eLP, 13000)
    h.ePk = H(function(v) V.ePk.set(v, 3) end, 1250)
    -- eAirG and eLoG are send gains: the air branch's dry send plus its +4 dB peak, the low band's send
    h.eAirG = H(function(v)
        Bus.send("ed.air", "ed.sum", v)
        Bus.send("ed.air", "ed.air2", v * (10 ^ (4 / 20) - 1))
    end, 0.5)
    h.eLoG = H(function(v) Bus.send("ed.lo", "ed.sum", v) end, 0.5)
    h.rD = H(function() end, 0.1)
    h.ePan = H(function() end, 0)
    Rig.eAir2 = eAir2
    -- patter: HP 4200 -> LP 14000 -> level -> pan
    V.pat = Graph.voice({ name = "pt", key = "patter", rate = 1, cross = true, node = node })
    Bus.out("pt", "")
    bq("pt", Bus.HP, 4200, qdb(0.7))
    local pLP = bq("pt.lp", Bus.LP, 14000, qdb(0.6))
    Bus.send("pt", "pt.lp", 1)
    h.pG = gainH("pt.lp", 0)
    Bus.out("pt.lp", "Mix")
    h.pLP = freqH(pLP, 14000)
    h.pPan = H(function() end, 0)

    -- ---------------- creak (L198-L199): creak -> peaking +3 (1700..900) -> peaking 520 +9 -> highshelf 6500 +5 ->
    -- level -> pan (mono: the engine's panning)
    local q = node:CreateComponent("SoundSource")
    q:SetSoundType("cr")
    q:Play(Mat.mono("creak", 0, true))
    V.creakSrc = q
    Bus.out("cr", "")
    V.qPk = Bus.boost("cr.pk", "cr", "cr.2", 0.8)
    V.qPk.set(1100, 3)
    Bus.out("cr.2", "")
    V.qBody = Bus.boost("cr.body", "cr.2", "cr.3", 0.8)
    V.qBody.set(520, 9)
    Bus.out("cr.3", "")
    V.qSh = Bus.shelfStage("cr.sh", "cr.3", "cr.g", "highshelf")
    V.qSh.set(6500, 5)
    h.qG = gainH("cr.g", 0)
    Bus.out("cr.g", "Mix")
    h.qPk = H(function(v) V.qPk.set(v, 3) end, 1100)
    h.qRate = H(function(v) q.frequency = Mat.info.creak.rate * v end, 1)
    h.qPan = H(function(v) Graph.monoPan(q, v, Mat.info.creak.gain) end, 0)

    -- ---------------- one-shots and the score
    Bus.out("fx", "Mix")
    Rig.built = true
end

-- matrix sends of the panned voices at audio time t (pan and modulation depth come from their parameters)
local function matrix(t)
    -- wind: balance and each ear's buffeting depth
    local bal = Bus.value(h.wBal, t)
    local dep = Bus.value(h.wD, t)
    local a, b, c, d = Graph.panGains(bal)
    local function wsend(p)
        local g
        if p.side == "L" then g = (p.ch == 0) and a or b else g = (p.ch == 1) and c or d end
        return p.b and g * dep or g
    end
    V.wind:send("wd.in", wsend)
    -- the sand: the snow cut loose is panned (side * 0.68)
    a, b, c, d = Graph.panGains(Bus.value(h.aPan, t))
    V.sand:send("ai", function(p)
        if p.side == "L" then return (p.ch == 0) and a or b end
        return (p.ch == 1) and c or d
    end)
    -- edge: pan side * 0.5, chatter depth rD on the product paths
    a, b, c, d = Graph.panGains(Bus.value(h.ePan, t))
    local rD = Bus.value(h.rD, t)
    V.edge:send("ed.in", function(p)
        local g
        if p.side == "L" then g = (p.ch == 0) and a or b else g = (p.ch == 1) and c or d end
        return p.b and g * rD or g
    end)
    -- patter: pan side * 0.6
    a, b, c, d = Graph.panGains(Bus.value(h.pPan, t))
    V.pat:send("pt", function(p)
        if p.side == "L" then return (p.ch == 0) and a or b end
        return (p.ch == 1) and c or d
    end)
end

--- Write every parameter at audio time t: the effects (Bus.tick), the matrix sends, the slow lfo products.
---@param t number
function Rig.tick(t)
    Bus.tick(t)
    matrix(t)
    -- wind: the eddies' rate (lfo samples per output sample) -> the playback rate of pink + windB
    local r = Bus.value(h.wRate, t) * SR / Mat.info.windB.lfoPerSec
    if abs(r - V.wind.rate) > 0.003 * V.wind.rate then V.wind:setRate(r) end
    V.wind:checkSync()
    -- mountain air: level x (1 + 0.42 lfo) at 7 lfo samples a second; whistle: BP centre + 60 lfo at 5 a second
    Rig.mGe.gain = max(0, Bus.value(h.mG, t) * (1 + 0.42 * Mat.lfoMono(lfoPos.m)))
    Rig.hBP.frequency = max(10, Bus.value(h.hF, t) + 60 * Mat.lfoMono(lfoPos.h))
end

--- The master level (R.fade): always taken, whatever the dead band.
function Rig.fade(v, t, tau)
    h.out.v = nil
    set(h.out, v, t, tau or 0.25)
end

--- One frame of the instrument (R.update, L265-L320). s: the snapshot (see Audio.snapshot), t: audio time.
---@param s table
---@param t number
---@param weatherWind number
function Rig.update(s, t, weatherWind)
    local dt = clamp(t - Rig.t, 0, 0.1)
    local ts = clamp(s.ts or 1, 0.05, 1)
    Rig.t = t
    lfoPos.m = lfoPos.m + 7 * dt
    lfoPos.h = lfoPos.h + 5 * dt
    local v = s.run and s.speed or 0
    local vk = sat(v / 34)
    local al = abs(s.lat)
    local turn = s.lat >= 0 and 1 or -1
    local pw = s.powder
    st.con = damp(st.con, (s.run and s.contact) and 1 or 0, s.contact and 40 or 28, dt)
    local con = st.con
    -- ---- wind (variant b)
    local ww = clamp(weatherWind or 1, 0.2, 3)
    local expo = (1 + 1.4 * s.ridge - 0.55 * s.forest) * ww
    local va = s.wind == nil and v or s.wind
    local u = va / 34
    local uk = min(u, 1)
    local tk = s.tk == nil and s.tuck or s.tk
    local push = s.push or 0
    local fw = (300 + 830 * u ^ 1.1) * (1 + 0.12 * tk) * lerp(0.6, 1, ts) * exp(0.06 * push)
    local wt = 0.04
    set(h.wL1, fw, t, wt)
    set(h.wL2, fw * 1.12, t, wt)
    set(h.wSh, lerp(-7, -1.5, smooth(6, 28, va)) + 1.5 * push, t, 0.05)
    local wl = (0.14 * expo + 2.8 * (u < 1 and u ^ 2.05 or 1 + 1.2 * (u - 1))) * (1 - 0.22 * tk) *
        ((s.run and not s.contact) and 1.15 or 1)
    set(h.wG, wl * exp((0.38 - 0.1 * tk) * push), t, wt)
    local dep = (0.22 + 0.26 * uk) * (1 - 0.25 * tk)
    set(h.wD, dep, t, 0.2)
    set(h.wRate, (70 + 4.6 * va) / SR * lerp(0.4, 1, ts), t, 0.1)
    set(h.wBal, clamp(-s.lean * 0.22, -0.3, 0.3), t, 0.15)
    set(h.mG, 0.55 * expo * lerp(1, 0.5, uk), t, 0.4)
    set(h.hF, 760 + 950 * u, t, 0.2)
    set(h.hG, 1.5 * smooth(13, 30, va) * (1 - 0.5 * s.forest), t, 0.3)
    -- ---- how hard the edges move snow
    st.loadS = damp(st.loadS, (s.run and s.contact) and s.load or 0, 9, dt)
    local loadS = st.loadS
    local tl = tan(min(abs(s.edge or s.lean), 1.1))
    local sk = sat(s.skid / 0.45)
    local pwF = 0.6 + 0.6 * pw
    local hard = 1 - pw
    local E = smooth(1.5, 13, v) * (0.62 * tl ^ 1.3 + 1.25 * s.skid * (0.4 + 0.6 * sat(tl))) *
        lerp(0.35, 1.25, sat(loadS / 1.8)) * pwF
    local eL = sat(E * 0.85) ^ 0.8
    -- ---- glide
    set(h.gG, con * (0.02 + 0.30 * vk ^ 1.15) * smooth(0.3, 2.5, v) * lerp(1, 0.6, pw) * lerp(0.55, 1.1, sat(loadS / 1.3)), t, 0.05)
    set(h.gHP, lerp(900, 1700, vk) * lerp(1, 0.5, pw), t, 0.1)
    set(h.gLP, lerp(13000, 3600, pw * 0.9), t, 0.2)
    set(h.gRate, 0.8 + 0.5 * vk, t, 0.2)
    -- ---- edge
    local fe = lerp(1650, 1050, sk) * (0.82 + 0.4 * vk) * lerp(1, 0.6, pw)
    set(h.eG, con * 2.5 * eL * lerp(1, 0.8, pw), t, 0.04)
    set(h.eBP, fe, t, 0.06)
    set(h.ePk, fe * 0.96, t, 0.06)
    set(h.eLP, lerp(13000, 3000, pw * 0.85), t, 0.2)
    set(h.eLoG, 0.08 + 0.2 * sk * hard, t, 0.1)
    set(h.eAirG, lerp(0.52, 0.12, pw), t, 0.2)
    set(h.rD, 0.07 + 0.2 * sk * hard, t, 0.1)
    local side = -turn * sat(tl / 0.35) * sat(E * 3)
    set(h.ePan, side * 0.5, t, 0.08)
    set(h.aPan, side * 0.68, t, 0.08)
    set(h.pPan, side * 0.6, t, 0.2)
    set(h.qPan, side * 0.3, t, 0.1)
    -- the snow cut loose at the start of a turn, and the curtain coming back down after it
    st.Islow = damp(st.Islow, E, 3.0, dt)
    st.Ifall = max(E, damp(st.Ifall, 0, 1.5, dt))
    set(h.aG, con * (0.34 * sat((E - st.Islow) * 2.2) ^ 0.9 + 0.10 * sat(E * 0.8) ^ 1.2 * lerp(0.6, 1.3, pw)), t, 0.025)
    set(h.pG, (0.30 * sat((st.Ifall - E) * 1.6) + 0.06 * sat(E) * con) * lerp(1, 0.5, pw), t, 0.05)
    set(h.pLP, lerp(14000, 5200, pw), t, 0.2)
    set(h.aPk, lerp(7000, 3800, pw), t, 0.2)
    Rig.E = E
    Rig.side = side
    -- ---- creak: load on cold packed snow; clearest when slow
    local press = sat((s.load - 1.0) * 0.9) * 0.6 + sat(tl / 1.2) * 0.55 + sat((s.load - loadS) * 1.2) * 0.5
    local qv = con * sat(press) * smooth(0.4, 3, v) * lerp(1, 0.5, smooth(10, 30, v)) * (1 - 0.8 * pw)
    set(h.qG, 3.0 * qv + 0.16 * con * smooth(0.4, 3, v) * hard, t, 0.03)
    set(h.qRate, 0.85 + 0.55 * vk + 0.15 * sat(al), t, 0.1)
    set(h.qPk, lerp(1700, 900, sat(press)), t, 0.08)
    -- a sudden load is a creak of its own: setting an edge, dropping into a trough
    local chirp = nil
    if con > 0.6 and v > 1 and v < 24 and pw < 0.7 then
        local rise = (al - st.latPrev) / max(dt, 1e-3)
        local lr = (s.load - st.loadPrev) / max(dt, 1e-3)
        if (rise > 2.2 and al > 0.35) or lr > 16 then
            chirp = { amp = (0.36 + 0.5 * sat(press)) * lerp(1, 0.5, smooth(8, 24, v)), pan = side * 0.35, rate = 0.95 + 0.4 * vk }
        end
    end
    st.latPrev = al
    st.loadPrev = s.load
    return chirp
end

--- Parameter table (tests read the targets).
Rig.h = h
Rig.V = V
Rig.st = st

return Rig
