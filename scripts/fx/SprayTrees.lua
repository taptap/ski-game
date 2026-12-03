-- SprayTrees: the thrown snow's side of the trees' snow (Cold Smoke src/14_trees.js bomb() and T.sift), handed to
-- scripts/trees/TreeLife.lua as `TreeLife.spray` by Spray.wire (fx/Spray.lua):
--   TreeLife.spray = require("fx.SprayTrees").adapter(Spray)
-- The adapter offers what 14_trees.js calls on Spray / Grains: puff, grain, clumps, emit (Spray.onEmit with the
-- trees' e = {kind, t, p, v, spread 1.2, rate, powder 1, r, f}), dropT / vsOf (14_trees.js helpers), sift (T.sift)
-- and bomb (a bough's load: lump, tier bursts, landing ring, hanging dust). In the original both draw from the TREES'
-- RNG(7717): TreeLife passes its generator as `rnd` (and its boughPoint / ground helpers and the tree's kind to bomb);
-- without it they fall back to a private RNG(7717).

local MU = require("core.MathUtil")

local sqrt, exp, max, min, cos, sin = math.sqrt, math.exp, math.max, math.min, math.cos, math.sin
local lerp, clamp, TAU = MU.lerp, MU.clamp, MU.TAU

local M = {}

-- how long something with the fall speed vs (air time constant vs/g) takes to drop d metres (14_trees.js dropT)
function M.dropT(d, vs)
    local ts = max(vs / 9.81, 0.03)
    local t = sqrt(2 * d / 9.81)
    for _ = 1, 6 do
        local e = exp(-t / ts)
        local y = vs * (t - ts * (1 - e)) - d
        local dy = vs * (1 - e)
        t = max(0.01, t - y / max(dy, 0.2))
    end
    return t
end
-- the fall speed of thrown snow of fineness f (10_spray.js P.puff a2.y)
function M.vsOf(f) return 0.28 + 6.9 * (1 - f) ^ 2.6 end

--- The adapter TreeLife expects (TreeLife.spray).
---@param Spray table fx/Spray
function M.adapter(Spray)
    local A = {}
    local own = MU.RNG(7717)
    A.puff = Spray.puff
    A.grain = Spray.grain
    A.clumps = function(...) if Spray.grains then return Spray.grains.clumps(...) end return 0 end
    A.dropT, A.vsOf = M.dropT, M.vsOf
    --- the trees' emissions: e = { kind, t, p, v, spread = 1.2, rate, powder = 1, r = {-oz, ox}, f = {ox, oz} }
    function A.emit(kind, t, p, v, rate, ox, oz)
        Spray.emit(kind, t, p, v, 1.2, rate, 1, { -(oz or 0), ox or 1 }, { ox or 1, oz or 0 })
    end
    --- Snow shaken off a bough onto the skier who brushes it (14_trees.js T.sift): six to twelve small loose clumps
    --- coming apart as they fall, a little of the finest hanging between them, the glittering grains.
    --- p: about head height beside the tree, v: the skier's velocity, power: 0.8 brush .. 1.6 crash (original frame).
    function A.sift(t, p, v, power, rnd)
        rnd = rnd or own
        local nc = MU.round(clamp(7.5 * power, 6, 12))
        local ng = MU.round(220 * power)
        for _ = 1, nc do
            local a = rnd() * TAU
            local rr = 0.25 + 0.75 * sqrt(rnd())
            local px, pz = p[1] + cos(a) * rr, p[3] + sin(a) * rr
            local py = p[2] + (rnd() - 0.2) * 1.2
            local vx = v[1] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.0
            local vz = v[3] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.0
            local vy = -0.4 - rnd() * 1.0
            local f = 0.25 + 0.4 * rnd()
            local t0 = t + 0.06 * rnd()
            Spray.puff(t0, px, py, pz, vx, vy, vz, f, lerp(0.05, 0.10, rnd()), lerp(4.5, 2.8, f), 1.8, 1.1, 0.6)
        end
        for _ = 1, 3 do
            local a = rnd() * TAU
            local rr = 0.4 * rnd()
            local t0 = t + 0.1 + 0.15 * rnd()
            local px = p[1] + cos(a) * rr
            local py = p[2] - 0.3 * rnd()
            local pz = p[3] + sin(a) * rr
            Spray.puff(t0, px, py, pz, v[1] * 0.2, -0.2, v[3] * 0.2, 0.92, lerp(0.10, 0.16, rnd()), 0.35, 1, 0.7, 1.0)
        end
        for _ = 1, ng do
            local a = rnd() * TAU
            local rr = sqrt(rnd()) * 0.9
            local px, pz = p[1] + cos(a) * rr, p[3] + sin(a) * rr
            local py = p[2] + (rnd() - 0.3) * 1.4
            local vx = v[1] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.2
            local vz = v[3] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.2
            local vy = -0.3 - rnd() * 1.2
            Spray.grain(t, px, py, pz, vx * 1.4, vy * 1.6 + 0.6, vz * 1.4, 0.35 + 0.65 * rnd(), 0.5 + 1.6 * rnd() * rnd(), 1.2)
        end
        A.clumps(t, p, { v[1] * 0.2, -0.8, v[3] * 0.2 }, MU.round(4 * power), 0.05, { from = "tree" })
        Spray.emit("sift", t, { p[1], p[2], p[3] }, { v[1] * 0.2, -0.8, v[3] * 0.2 }, 1.5, min(2, power), 1, { 1, 0 }, { 0, -1 })
    end

    --- A bough lets its load go (14_trees.js bomb): a lump the size of the pillow slides off the tip, drops, bursts
    --- on every tier below it that it hits, lands in a low ring of powder and leaves the finest dust hanging round
    --- the tree for three to six seconds. Every burst is written now with the moment it will happen.
    --- c, o: the tree record and its 1-based offset (TreeLife: port index = original index + 1); b: the bough;
    --- power: 1 a load, less for a bough only touched; boughPoint, ground: TreeLife's helpers; kind: TD kind of the
    --- tree (its boughs B); rnd: the trees' RNG(7717) (the original draws this from it).
    local bh, tiers = {}, {}
    function A.bomb(c, o, b, power, boughPoint, ground, kind, rnd)
        rnd = rnd or own
        local CO = package.loaded["camera.CameraOut"]
        local cp = CO and CO.R and CO.R.cam and CO.R.cam.pos
        if not cp then return end
        local dc = MU.hypot(c[o + 1] - cp[1], c[o + 3] - cp[3])
        if dc > 110 then return end                 -- (beyond that it is a speck: the tree's own glitter says it)
        local t = Spray.clock()
        local s, rr = c[o + 4] / 10, b.L * (0.62 + 0.25 * rnd())
        local P0 = boughPoint(c, o, b, rr, 0)
        local px, py, pz, ox, oz = P0[1], P0[2] + 0.08 * s, P0[3], P0[4], P0[5]
        local gy, G = c[o + 2] + 0.02, ground(c, o)
        local gnd = gy + G[1] * (px - c[o + 1]) + G[2] * (pz - c[o + 3])
        -- fewer and bigger far off (the same cover for less of the shared ring), all of it at full count close by
        local k = power * (dc < 30 and 1 or lerp(1, 0.45, MU.sat((dc - 30) / 80)))
        local big = 1 / sqrt(max(k / power, 0.3))
        local load = (b.cls == 0 and 1 or b.cls == 1 and 0.7 or 0.45) * c[o + 12]
        -- the tiers below that the load comes down on: lower boughs turned the same way, long enough to reach it
        for i = #bh, 1, -1 do bh[i] = nil end
        for _, e in ipairs(kind.B) do
            if not (e.y0 > b.y0 - 0.5 or e.L < rr * 0.7) then
                local da = e.a - b.a
                da = da - TAU * MU.round(da / TAU)
                if not (math.abs(da) > max(0.3, math.atan(e.W, rr))) then
                    bh[#bh + 1] = boughPoint(c, o, e, min(rr, e.L * 0.95), 0)[2] + 0.12 * s
                end
            end
        end
        table.sort(bh, function(x, y) return x > y end)
        for i = #tiers, 1, -1 do tiers[i] = nil end
        for _, y in ipairs(bh) do
            if y < py - 0.8 and y > gnd + 0.5 and (#tiers == 0 or tiers[#tiers] - y > 0.9) and #tiers < 3 then
                tiers[#tiers + 1] = y
            end
        end
        local function emit(kd, tt, p, v, rate) A.emit(kd, tt, p, v, rate, ox, oz) end
        local dropT, vsOf = M.dropT, M.vsOf
        -- 1. the lump: the solid core first and the loose rim after it over a third of a second, drawn into a column
        local fc = 0.12
        local vc = vsOf(fc)
        local nB = MU.round(34 * k * load + 6)
        for i = 0, nB - 1 do
            local f = i < nB * 0.45 and 0.04 + 0.16 * rnd() or 0.2 + 0.32 * rnd()
            local lag = 0.04 + 0.32 * rnd() ^ 1.4
            local a = rnd() * TAU
            local w = sqrt(rnd()) * 0.35 * s * load
            local life = (dropT(py - gnd, vsOf(f)) + 0.2) * 1.5
            local out = 0.25 + 0.5 * rnd()
            Spray.puff(t + lag, px + cos(a) * w, py - 0.1 * rnd(), pz + sin(a) * w, ox * out + (rnd() - 0.5) * 0.3,
                -0.3 - 0.6 * rnd(), oz * out + (rnd() - 0.5) * 0.3,
                f, lerp(0.10, 0.20, rnd()) * s * big * (0.6 + 0.5 * load), lerp(8.5, 4.5, f / 0.52), 1.3,
                life / lerp(0.8, 3.3, f), 0.5)
        end
        A.clumps(t + 0.08, { px, py, pz }, { ox * 0.5, -0.5, oz * 0.5 }, MU.round(10 * k * load + 2), 0.07 * s,
            { from = "tree" })
        emit("sift", t, { px, py, pz }, { ox * 0.5, -1, oz * 0.5 }, 1.2 * k)
        -- 2. every tier it comes down on: a burst out sideways and up a little, grains, and clumps that go on
        local function burst(y, tb, n, spd, dens, f0)
            local bx, bz = px + ox * 0.1, pz + oz * 0.1
            for _ = 1, n do
                local a = rnd() * TAU
                local sp = spd * (0.4 + 0.8 * rnd())
                local up = 0.2 + 0.9 * rnd()
                local f = f0 + (1 - f0) * rnd()
                local w = 0.25 * s * rnd()
                local dl = 0.06 * rnd()
                Spray.puff(t + tb + dl, bx + cos(a) * w, y + 0.1 * rnd(), bz + sin(a) * w, cos(a) * sp + ox * 0.6, up,
                    sin(a) * sp + oz * 0.6, f, lerp(0.10, 0.22, rnd()) * s * big, dens * (1.1 - 0.5 * f), 1.6,
                    f > 0.8 and 1.25 or 1, 0.6 + 0.6 * f)
            end
            for _ = 1, MU.round(n * 3) do
                local a = rnd() * TAU
                local sp = spd * (0.3 + 1.1 * rnd())
                Spray.grain(t + tb + 0.05 * rnd(), bx, y, bz, cos(a) * sp, 0.3 + 1.4 * rnd(), sin(a) * sp, rnd(),
                    0.5 + 1.5 * rnd() * rnd(), 1.4, 0.8)
            end
            emit("sift", t + tb, { bx, y, bz }, { 0, 0.4, 0 }, 0.8 * k)
        end
        for j = 1, #tiers do
            local y = tiers[j]
            local tt = dropT(py - y, vc) + 0.12
            burst(y, tt, MU.round(14 * k * load + 3), 1.4 + 0.5 * (j - 1), 3.6, 0.45)
            -- (what goes on down from here is looser: a second, smaller column, a little out from the first)
            for _ = 1, MU.round(8 * k * load + 2) do
                local f = 0.12 + 0.35 * rnd()
                local a = rnd() * TAU
                local w = 0.3 * s * sqrt(rnd())
                Spray.puff(t + tt + 0.05 * rnd(), px + cos(a) * w, y - 0.05, pz + sin(a) * w, ox * 0.4, -0.8 - rnd(),
                    oz * 0.4, f, lerp(0.09, 0.16, rnd()) * s * big, lerp(6.5, 4.0, f / 0.47), 1.3,
                    (dropT(y - gnd, vsOf(f)) + 0.2) * 1.5 / lerp(0.8, 3.3, f), 0.5)
            end
        end
        -- 3. it lands: a low ring of powder thrown out along the snow
        local tl = dropT(py - gnd, vc) + 0.1
        do
            local n = MU.round(18 * k * load + 4)
            for _ = 1, n do
                local a = rnd() * TAU
                local sp = 1.0 + 2.2 * rnd()
                local f = 0.5 + 0.5 * rnd()
                Spray.puff(t + tl + 0.08 * rnd(), px + cos(a) * 0.3 * s, gnd + 0.08, pz + sin(a) * 0.3 * s, cos(a) * sp,
                    0.3 + 0.9 * rnd(), sin(a) * sp, f, lerp(0.12, 0.24, rnd()) * s * big, 3.4 * (1.1 - 0.5 * f), 1.4,
                    1.2, 0.9)
            end
            emit("land", t + tl, { px, gnd, pz }, { 0, 0.6, 0 }, 0.7 * k)
        end
        -- 4. what is left in the air: the finest of it through the whole height it fell, thickest low down; it hangs
        -- three to six seconds and goes off with the wind (born small in the wake of what went past)
        do
            local n = MU.round(34 * k * load + 6)
            for i = 0, n - 1 do
                local q = rnd() ^ 1.6
                local y = gnd + 0.3 + (py - gnd) * q
                local tb = dropT(max(py - y, 0.01), vc) + 0.12 + 0.4 * rnd()
                local a = rnd() * TAU
                local w = (0.15 + 0.8 * rnd()) * s
                Spray.puff(t + tb, px + cos(a) * w, y, pz + sin(a) * w, cos(a) * 0.4, 0.15 * rnd(), sin(a) * 0.4,
                    0.9 + 0.1 * rnd(), lerp(0.10, 0.22, rnd()) * s * big, lerp(0.8, 1.4, rnd()), 1, lerp(1.15, 1.75, rnd()),
                    0.5)
                if i % 2 == 0 then
                    Spray.grain(t + tb + 0.3 * rnd(), px + cos(a) * w, y, pz + sin(a) * w, cos(a) * 0.3, 0.2 * rnd(),
                        sin(a) * 0.3, 1, 0.4 + 1.6 * rnd() * rnd(), 1.6, 0.6)
                end
            end
        end
    end
    return A
end

return M
