-- Graph: looping noise voices on the engine's mixer, laid out so the original's per-voice StereoPanner and
-- audio-rate gain modulation survive (see docs/port/verify-audio.md "Design decisions").
--
-- A stereo material is played as mono channel sources, each panned hard to one side into its own small "matrix"
-- bus. A matrix bus has no effects and no output: it only sends into the voice's filter chain, and the send gains
-- (ramped by the engine over 128 frames) carry what the original did per channel:
--   * WebAudio StereoPanner on a stereo input at pan p:
--       p <= 0: L = inL + inR cos(x pi/2), R = inR sin(x pi/2), x = p + 1
--       p >  0: L = inL cos(p pi/2),       R = inR + inL sin(p pi/2)
--     so each channel needs a straight path (to its own side) and, when the voice moves, a cross path;
--   * x (1 + D m(t)) for the modulations the original runs at audio rate: the product x*m is baked (Mat "windB",
--     "edgeB") and played sample-locked with x; D is a factor on those paths' sends.
-- The filters come after the matrix (they are the same for both channels and time-invariant, so the order of a
-- slowly moving gain and a filter does not matter).
--
--   Graph.voice{ name, key, keyB, rate, cross, node } -> v
--     v.paths: list of { bus, side ("L"|"R"), ch (0|1), b (true for the product), src }
--     v:setRate(r)              playback rate of every source (1 = the material's own)
--     v:send(target, fn)        per path: Bus.send(path.bus, target, fn(path)) (cached: only when it changed)
--     v:checkSync()             (AM voices whose rate changes) re-lock the product to the carrier when they slipped

local Mat = require("audio.Mat")
local Bus = require("audio.Bus")

local abs, cos, sin, pi = math.abs, math.cos, math.sin, math.pi

local Graph = {}

--- StereoPanner gains for a stereo input: straight left, cross right->left, straight right, cross left->right.
---@param p number
---@return number, number, number, number
function Graph.panGains(p)
    if p <= 0 then
        local x = (p + 1) * pi / 2
        return 1, cos(x), sin(x), 0
    end
    local x = p * pi / 2
    return cos(x), 0, 1, sin(x)
end

--- The engine's linear panning (L = (1 - q) g, R = (1 + q) g) set to give a WebAudio equal-power pan of a mono
--- source at p, times gain k.
---@param src SoundSource
---@param p number
---@param k number
function Graph.monoPan(src, p, k)
    local x = (p + 1) * pi / 4
    local l, r = cos(x) * k, sin(x) * k
    if l + r <= 0 then src.gain = 0 return end
    src.panning = (r - l) / (r + l)
    src.gain = (l + r) / 2
end

local Voice = {}
Voice.__index = Voice

--- Create a looping matrix voice. o: name (prefix of its buses), key (material), keyB (product material or nil),
--- rate (initial playback rate), cross (true: cross paths for a moving pan), node (scene node for the sources).
---@param o table
function Graph.voice(o)
    local v = setmetatable({ name = o.name, paths = {}, rate = o.rate or 1, sent = {} }, Voice)
    local function add(key, isB, ch, side)
        local bus = string.format("%s.%s%d%s", o.name, isB and "B" or "A", ch, side)
        Bus.out(bus, "")
        local src = o.node:CreateComponent("SoundSource")
        src:SetSoundType(bus)
        src.panning = side == "L" and -1 or 1
        -- the engine's hard pan doubles the level: 0.5 makes it unity; the stored material's gain undoes its scaling
        src.gain = 0.5 * Mat.info[key].gain
        local p = { bus = bus, side = side, ch = ch, b = isB, src = src, key = key }
        v.paths[#v.paths + 1] = p
        return p
    end
    for _, isB in ipairs(o.keyB and { true, false } or { false }) do
        local key = isB and o.keyB or o.key
        add(key, isB, 0, "L")
        add(key, isB, 1, "R")
        if o.cross then
            add(key, isB, 1, "L")
            add(key, isB, 0, "R")
        end
    end
    -- start: the first path (the product's, the longest buffer, when there is one) plays, the rest lock to it
    local ref = v.paths[1]
    for i, p in ipairs(v.paths) do
        p.src.frequency = Mat.info[p.key].rate * v.rate
        local snd = Mat.mono(p.key, p.ch, true)
        if i == 1 then p.src:Play(snd) else p.src:PlayInSync(snd, ref.src) end
    end
    v.ref = ref
    v.slip = 0
    return v
end

---@param r number
function Voice:setRate(r)
    self.rate = r
    for _, p in ipairs(self.paths) do p.src.frequency = Mat.info[p.key].rate * r end
end

--- Send every path to `target` with gain fn(path).
---@param target string
---@param fn fun(p: table): number
function Voice:send(target, fn)
    for _, p in ipairs(self.paths) do
        local g = fn(p)
        local id = p.bus .. ">" .. target
        local old = self.sent[id]
        if not old or abs(g - old) > 1e-6 * (1 + abs(g)) then
            self.sent[id] = g
            Bus.send(p.bus, target, g)
        end
    end
end

--- For voices whose carrier and product change rate together: the mixer may run between two of the frequency
--- writes, leaving them a few samples apart. Compare the product's position (mod the carrier's length) with the
--- carrier's on two frames running; re-lock the product paths when they disagree both times.
function Voice:checkSync()
    local a, b
    for _, p in ipairs(self.paths) do
        if not p.b and not a then a = p end
        if p.b and not b then b = p end
    end
    if not (a and b) then return end
    local na = Mat.info[a.key].frames
    local fa = a.src.timePosition * Mat.info[a.key].rate
    local fb = (b.src.timePosition * Mat.info[b.key].rate) % na
    local d = abs(fa - fb)
    if d > na / 2 then d = na - d end
    if d > 1.5 then self.slip = self.slip + 1 else self.slip = 0 end
    if self.slip >= 2 then
        self.slip = 0
        self.resyncs = (self.resyncs or 0) + 1
        -- every path follows the first carrier path again
        for _, p in ipairs(self.paths) do
            if p ~= a then
                p.src:StopImmediate()
                p.src.frequency = Mat.info[p.key].rate * self.rate
                p.src:PlayInSync(Mat.mono(p.key, p.ch, true), a.src)
            end
        end
    end
end

return Graph
