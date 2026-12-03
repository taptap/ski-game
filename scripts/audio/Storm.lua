-- Storm: the heavy snowfall's own wind (src/05b_weather.js W.build, L266-L281), on the same output as the rest:
--   air   pink (rate 0.91) -> HP 50 -> BP 360 Q 0.42 (+ 110 q lfo) -> LP lerp(1500, 950, hush) -> 0.30 q mask (+ 0.17 q mask lfo)
--   moan  white (rate 0.97) -> BP 480 Q 6 (+ 70 q lfo) -> LP 900 -> 0.05 q mask (+ 0.045 q mask lfo)
-- q = Weather.ks (how heavy the snowfall), mask = 1 - 0.35 smooth(10, 30, v) (at speed the air at the ears covers it).
-- The lfo (8 samples a second, both channels averaged as an AudioParam input hears them) is slow enough for a frame
-- rate control. The thunder rolls are in OneShots.thunder.

local Bus = require("audio.Bus")
local Graph = require("audio.Graph")
local Mat = require("audio.Mat")
local MU = require("core.MathUtil")

local max = math.max
local clamp, lerp, smooth = MU.clamp, MU.lerp, MU.smooth

local Storm = { t = 0.0, pos = 0.031 * 44100 }
local h = {}
local H, set = Bus.H, Bus.set

---@param node Node
function Storm.build(node)
    Storm.air = Graph.voice({ name = "sa", key = "pink", rate = 0.91, node = node })
    Storm.air:send("st.air", function() return 1 end)
    Bus.biquad("st.air", Bus.HP, 50, Bus.qdb(0.7))
    Storm.bp = Bus.biquad("st.air", Bus.BP, 360, 0.42)
    Storm.lp = Bus.biquad("st.air", Bus.LP, 1300, Bus.qdb(0.6))
    Storm.g = Bus.gain("st.air", 0)
    Bus.out("st.air", "Mix")
    Storm.moan = Graph.voice({ name = "sm", key = "white", rate = 0.97, node = node })
    Storm.moan:send("st.moan", function() return 1 end)
    Storm.mb = Bus.biquad("st.moan", Bus.BP, 480, 6)
    Bus.biquad("st.moan", Bus.LP, 900, Bus.qdb(0.7))
    Storm.mg = Bus.gain("st.moan", 0)
    Bus.out("st.moan", "Mix")
    local nop = function() end
    h.g, h.gd, h.gf, h.mg, h.md, h.mf = H(nop, 0), H(nop, 0), H(nop, 0), H(nop, 0), H(nop, 0), H(nop, 0)
    h.lp = H(function(v) Storm.lp.frequency = v end, 1300)
end

--- One frame (R.update of W.build). s: the snapshot; ks, hush: Weather.ks, Weather.hush.
function Storm.update(s, t, ks, hush)
    local dt = clamp(t - Storm.t, 0, 0.1)
    Storm.t = t
    Storm.pos = Storm.pos + 8 * dt
    local q = ks or 0
    local v = s.run and s.speed or 0
    local mask = 1 - 0.35 * smooth(10, 30, v)
    set(h.g, 0.30 * q * mask, t, 0.6)
    set(h.gd, 0.17 * q * mask, t, 0.6)
    set(h.gf, 110 * q, t, 0.5)
    set(h.lp, lerp(1500, 950, hush or 0), t, 0.5)
    set(h.mg, 0.05 * q * mask, t, 0.8)
    set(h.md, 0.045 * q * mask, t, 0.8)
    set(h.mf, 70 * q, t, 0.8)
end

--- Write the lfo-driven values at audio time t (after Bus.tick).
function Storm.tick(t)
    local l = Mat.lfoMono(Storm.pos)
    local V = Bus.value
    Storm.g.gain = max(0, V(h.g, t) + V(h.gd, t) * l)
    Storm.bp.frequency = max(10, 360 + V(h.gf, t) * l)
    Storm.mg.gain = max(0, V(h.mg, t) + V(h.md, t) * l)
    Storm.mb.frequency = max(10, 480 + V(h.mf, t) * l)
end

Storm.h = h
return Storm
