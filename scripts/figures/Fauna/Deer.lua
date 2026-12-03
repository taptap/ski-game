-- The deer (Cold Smoke src/08b_deer.js): now and then one or two come out of the trees and run with you a while.
-- Port of the gait solve (L13-L120) and the herd's behaviour (L288-L420); the mesh is baked offline
-- (tools/bake/bake_fauna.js) and drawn by FaunaView. Original coordinates throughout (right-handed, downhill = -z).
-- Model space: origin on the snow under the middle of the trunk, +y up, -z ahead, +x the animal's right.
-- Bones (original indices, engine = original + 1): hips 0, spine 1, chest 2, neck1 3, neck2 4, head 5, earL 6, earR 7,
-- tail 8, fore left 9..12, fore right 13..16, hind left 17..20, hind right 21..24 (upper, middle, cannon, hoof).
--
-- Each herd member carries what FaunaView reads (see Fauna.lua): kind 'deer', R (model -> world, absolute original
-- coordinates, scale and the 0.045 m drop included), F (F[i + 1] = bone i's model-space frame), fade 1, snow, powder 0,
-- antlers (1 the stag, 0 the hind), shadow, gone.
--
-- Differences from the original: none in behaviour. Deer.pull (the lens's lean toward the animals) is not ported: the
-- original game sets it to 0 every frame (07_game.js L1603), it is dead code. The deer's own spawn timer (D.next,
-- D.gap) is not ported either: with the other animals present the original never uses it (the scheduler sends the
-- deer, Scheduler.lua).

local V = require("figures.Fauna.FaunaMath")
local IO = require("figures.Fauna.IO")
local MU = require("core.MathUtil")
local Course = require("core.Course")
local G = require("core.Game")

local sin, cos, atan, acos, sqrt, abs, min, max, exp = math.sin, math.cos, math.atan, math.acos, math.sqrt, math.abs, math.min, math.max, math.exp
local PI, TAU = math.pi, math.pi * 2
local clamp, lerp, sat, smooth, damp, sign = MU.clamp, MU.lerp, MU.sat, MU.smooth, MU.damp, MU.sign
local hyp2 = V.hyp2
local ahead, above, bump, frame, orv = V.ahead, V.above, V.bump, V.frame, V.orv

local D = { NB = 25, herd = {}, count = 0, enabled = true }
local B = { hips = 0, spine = 1, chest = 2, neck1 = 3, neck2 = 4, head = 5, earL = 6, earR = 7, tail = 8,
    fUpL = 9, fMidL = 10, fCanL = 11, fHoofL = 12, fUpR = 13, fMidR = 14, fCanR = 15, fHoofR = 16,
    hUpL = 17, hMidL = 18, hCanL = 19, hHoofL = 20, hUpR = 21, hMidR = 22, hCanR = 23, hHoofR = 24 }
D.B = B

-- ---- the standing animal: where its joints are (right side; the left mirrors in x)
local MID, HALF = { 0.0, 1.05, 0.02 }, 0.42          -- middle of the back; how far shoulders and hips lie from it
local SH, EL, CA, FF = { 0.125, 1.00, -0.42 }, { 0.125, 0.78, -0.32 }, { 0.115, 0.42, -0.38 }, { 0.115, 0.105, -0.37 }
local HP, ST, HK, HF = { 0.115, 1.04, 0.46 }, { 0.125, 0.76, 0.34 }, { 0.115, 0.47, 0.56 }, { 0.115, 0.105, 0.50 }
local TOE = { 0.0, -0.105, -0.055 }                     -- from fetlock to the tip of the hoof

-- a leg of three bones folds like a Z; the top bone and the cannon keep a fixed angle, which leaves a two-bone problem
local function legSpec(a, b, c, d)
    local function ang(p, q) return atan(q[2] - p[2], q[3] - p[3]) end
    local function len(p, q) return hyp2(q[2] - p[2], q[3] - p[3]) end
    local l1, l2, l3, a1, a3 = len(a, b), len(b, c), len(c, d), ang(a, b), ang(c, d)
    local del = a3 - a1
    del = atan(sin(del), cos(del))
    local A = sqrt(l1 * l1 + l3 * l3 + 2 * l1 * l3 * cos(del))
    local al = atan(l3 * sin(del), l1 + l3 * cos(del))
    local bd = (a1 + al) - ang(a, d)
    bd = atan(sin(bd), cos(bd))
    return { l1 = l1, l2 = l2, l3 = l3, del = del, A = A, al = al, bend = bd >= 0 and 1 or -1 }
end
local LF, LH = legSpec(SH, EL, CA, FF), legSpec(HP, ST, HK, HF)

local function leg(H, T, L, o)
    local dz, dy = T[3] - H[3], T[2] - H[2]
    local Dd = hyp2(dz, dy)
    local Dc = clamp(Dd, abs(L.A - L.l2) + 0.03, L.A + L.l2 - 0.004)
    local base = atan(dy, dz)
    local g = acos(clamp((L.A * L.A + Dc * Dc - L.l2 * L.l2) / (2 * L.A * Dc), -1, 1))
    local eA = base + L.bend * g
    local aA = eA - L.al
    local cA = aA + L.del
    local k1 = { lerp(H[1], T[1], 0.3), H[2] + L.l1 * sin(aA), H[3] + L.l1 * cos(aA) }
    local k2 = { lerp(H[1], T[1], 0.7), k1[2] + Dc * sin(base) - L.A * sin(eA), k1[3] + Dc * cos(base) - L.A * cos(eA) }
    local k3 = { T[1], k2[2] + L.l3 * sin(cA), k2[3] + L.l3 * cos(cA) }
    o.k1 = k1; o.k2 = k2; o.k3 = k3
    return o
end

-- ---- the stride. Each foot's own clock starts when it meets the snow: how far ahead of where it stands at rest (f),
-- how high (u), how far the hoof trails (c)
local OFF = { hL = 0.0, hR = 0.05, fL = 0.52, fR = 0.57 }
local function footPath(p, beta, Ls, fore, o)
    if p < beta then
        o.f = Ls * (0.5 - p / beta) + (fore and 0.06 or 0.20); o.u = 0; o.c = 0
        return o
    end
    local s = (p - beta) / (1 - beta)
    local lo, hi = -Ls * 0.5 + (fore and 0.06 or 0.20), Ls * 0.5 + (fore and 0.06 or 0.20)
    if fore then
        -- folds up under the chest, hangs there, then reaches out and comes back a little to meet the snow
        o.f = lerp(lo, hi + 0.14, smooth(0.40, 0.90, s)) - 0.14 * smooth(0.90, 1.0, s) - 0.16 * bump(s / 0.36)
        o.u = 0.50 * smooth(0.0, 0.24, s) * (1 - smooth(0.58, 1.0, s)) + 0.05 * bump(s)
        o.c = smooth(0.0, 0.14, s) * (1 - smooth(0.72, 0.98, s))
    else
        -- trails out behind through the long leap, then is thrown forward under the belly
        o.f = lerp(lo - 0.22 * bump(s / 0.42), hi, smooth(0.36, 0.97, s))
        o.u = 0.36 * bump(s * 0.92 + 0.04) ^ 1.15 + 0.10 * bump(s / 0.4)
        o.c = smooth(0.0, 0.18, s) * (1 - smooth(0.74, 0.99, s))
    end
    return o
end
local _fp, _lg = { f = 0, u = 0, c = 0 }, {}
local X1 = { 1.0, 0.0, 0.0 }
local LEGS = { { "f", -1, OFF.fL, B.fUpL }, { "f", 1, OFF.fR, B.fUpR }, { "h", -1, OFF.hL, B.hUpL }, { "h", 1, OFF.hR, B.hUpR } }

-- g: { ph: where in the stride (0..1), run: 0 standing .. 1 full gallop, speed (m/s), freq (strides/s), yaw: head turned
-- (rad), lean, ear }
D.G0 = { ph = 0.0, run = 0.0, speed = 0.0, freq = 2.0, yaw = 0.0, lean = 0.0, ear = 0.0 }
local function solve(g)
    local J, F = {}, {}
    local run = g.run
    local w = TAU * g.ph
    local Ls = run * min(0.92, g.speed / max(g.freq, 0.5) * 0.2)
    local beta = run > 0.01 and clamp(Ls / max(g.speed / max(g.freq, 0.5), 1e-3), 0.06, 0.3) or 1
    -- the trunk: the long leap after the hind legs drive, the short one after the fore legs
    local bob = run * (0.040 * sin(w - 0.72) + 0.060 * cos(2 * (w - 2.29)) - 0.05)
    local pit = run * (0.135 * sin(w + 0.19) + 0.02)
    local flex = run * 0.21 * cos(w - 5.84)
    local aC, aH = pit - 0.42 * flex, pit + 0.70 * flex
    local M = { 0.0, MID[2] + bob + 0.05 * abs(flex) * run, MID[3] }
    local fc, uc, fh, uh = ahead(aC), above(aC), ahead(aH), above(aH)
    local Oc, Oh = V.mad(M, fc, HALF), V.mad(M, fh, -HALF)
    J.M = M; J.Oc = Oc; J.Oh = Oh
    local function inC(x, y, z) return { Oc[1] + x, Oc[2] + uc[2] * y - fc[2] * z, Oc[3] + uc[3] * y - fc[3] * z } end
    local function inH(x, y, z) return { Oh[1] + x, Oh[2] + uh[2] * y - fh[2] * z, Oh[3] + uh[3] * y - fh[3] * z } end
    F[B.chest + 1] = V.fromBasis(X1, uc, V.mul(fc, -1), Oc)
    F[B.hips + 1] = V.fromBasis(X1, uh, V.mul(fh, -1), Oh)
    do
        local am = (aC + aH) / 2
        F[B.spine + 1] = V.fromBasis(X1, above(am), V.mul(ahead(am), -1), M)
    end
    -- legs
    J.feet = {}
    for li = 1, 4 do
        local L4 = LEGS[li]
        local kind, sx, off, b0 = L4[1], L4[2], L4[3], L4[4]
        local fore = kind == "f"
        local p = V.wrap01(g.ph - off)
        local fp
        if run > 0.01 then fp = footPath(p, beta, Ls, fore, _fp)
        else _fp.f = 0; _fp.u = 0; _fp.c = 0; fp = _fp end
        local rest, top = fore and FF or HF, fore and SH or HP
        -- the joint the leg hangs from rides on the chest (the shoulder blade slides with the reach) or on the pelvis
        local Hj
        if fore then Hj = inC(sx * top[1], top[2] - MID[2] + 0.0, top[3] - (MID[3] - HALF) - 0.07 * fp.f * run)
        else Hj = inH(sx * top[1], top[2] - MID[2], top[3] - (MID[3] + HALF)) end
        local T = { sx * rest[1] * (1 - 0.25 * fp.u), rest[2] + fp.u * run, rest[3] - fp.f * run }
        local k = leg(Hj, T, fore and LF or LH, _lg)
        local k1, k2, k3 = k.k1, k.k2, k.k3
        F[b0 + 1] = frame(Hj, V.sub(k1, Hj), X1)
        F[b0 + 2] = frame(k1, V.sub(k2, k1), X1)
        F[b0 + 3] = frame(k2, V.sub(k3, k2), X1)
        -- the hoof: flat to the snow while it bears weight, trailing when the leg is carried
        local ha = atan(TOE[2], TOE[3]) + fp.c * run * 1.05
        local tip = { k3[1], k3[2] + 0.119 * sin(ha), k3[3] + 0.119 * cos(ha) }
        F[b0 + 4] = frame(k3, V.sub(tip, k3), X1)
        J[kind .. (sx < 0 and "L" or "R")] = { Hj, V.copy(k1), V.copy(k2), V.copy(k3), tip }
        local down = true
        if run > 0.01 then down = p < beta end
        J.feet[li] = { tip = tip, down = down, p = p, fore = fore, sx = sx }
    end
    -- neck and head: the head is carried level, the neck takes up what the chest does
    local nA = 0.91 - 0.11 * run + run * 0.08 * sin(w - 1.9) - aC * 0.35
    local nB = nA + 0.14 - 0.02 * run
    local NB0 = inC(0, 0.10, -0.14)
    local NM = V.mad(NB0, ahead(nA), 0.30)
    local HB = V.mad(NM, ahead(nB), 0.28)
    J.NB = NB0; J.NM = NM; J.HB = HB
    F[B.neck1 + 1] = frame(NB0, V.sub(NM, NB0), X1)
    F[B.neck2 + 1] = frame(NM, V.sub(HB, NM), X1)
    local hA = -0.31 + 0.07 * run + run * 0.04 * sin(w - 0.6)
    local cy, sy = cos(g.yaw), sin(g.yaw)
    local hf0, hu0 = ahead(hA), above(hA)
    -- turned about its own up axis: yaw > 0 looks to the animal's right
    local hf = { sy, hf0[2] * cy, hf0[3] * cy }
    local hb = { X = { cy, -hf0[2] * sy, -hf0[3] * sy }, Y = hu0, Z = V.mul(hf, -1) }
    J.hb = hb
    F[B.head + 1] = V.fromBasis(hb.X, hb.Y, hb.Z, HB)
    local X, Y, Z = hb.X, hb.Y, hb.Z
    local function inHd(x, y, z)
        return { HB[1] + X[1] * x + Y[1] * y + Z[1] * z, HB[2] + X[2] * x + Y[2] * y + Z[2] * z, HB[3] + X[3] * x + Y[3] * y + Z[3] * z }
    end
    J.inHd = inHd
    -- ears: pricked when it stands, laid back along the neck when it runs
    for sx = -1, 1, 2 do
        local eb = inHd(sx * 0.055, 0.062, -0.045)
        local back = 0.95 * run + g.ear
        local out = 0.62 - 0.2 * run
        local dl = { sx * sin(out), cos(out) * cos(back), cos(out) * sin(back) }
        local dir = { X[1] * dl[1] + Y[1] * dl[2] + Z[1] * dl[3], X[2] * dl[1] + Y[2] * dl[2] + Z[2] * dl[3], X[3] * dl[1] + Y[3] * dl[2] + Z[3] * dl[3] }
        J[sx < 0 and "earL" or "earR"] = { eb, dir }
        F[(sx < 0 and B.earL or B.earR) + 1] = frame(eb, dir, X)
    end
    -- tail
    do
        local tb = inH(0, 0.115, 0.215)
        local ta = -0.75 + 0.55 * run + run * 0.2 * sin(2 * w)
        local td = { 0.0, uh[2] * sin(ta) - fh[2] * cos(ta), uh[3] * sin(ta) - fh[3] * cos(ta) }
        J.tail = { tb, V.mad(tb, td, 0.15) }
        F[B.tail + 1] = frame(tb, td, X1)
    end
    J.aC = aC; J.aH = aH
    return { J = J, F = F, inC = inC, inH = inH }
end
D.solve = solve
D.bind = solve(D.G0)          -- the bind pose (08b L241 bind = solve(G0))

-- ---- the animals themselves. They come out of the trees ahead and run down the mountain a few metres off to one
-- side, a little slower than the skier; level with the skier they run flat out beside a few seconds, looking across,
-- then break away into the forest
local pc, tn = {}, {}
local rnd = MU.RNG(90210)
--- (tests: the same chances again)
function D.seed(n) rnd = MU.RNG(n) end
local function open(s)
    local c = Course.at(s, pc)
    return c.hw > 13 and orv(c.glade, 0) < 0.25 and orv(c.gul, 0) < 0.3 and orv(c.ridge, 0) < 0.5
end
D.vMax = 17          -- (a deer bounds at 13-17 m/s at most, never as fast as a racing skier)
D.lead = 6.0

function D.spawn(opt)
    opt = opt or {}
    local S = G.s
    local s0 = -S.p[3]
    local c = Course.at(s0, pc)
    local u = S.p[1] - c.cx
    local vs = max(-S.v[3], 4)
    local side = orv(opt.side, nil)
    if side == nil then
        if abs(u) > 2 then side = -sign(u) else side = rnd() < 0.5 and -1 or 1 end
    end
    local v = clamp(vs - 4.2, 9.5, D.vMax)
    local rel = v - vs
    local ds = opt.ds ~= nil and opt.ds or clamp(-rel * 8.5, 30, 72)
    local n = orv(opt.n, nil)
    if n == nil then n = rnd() < 0.55 and 2 or 1 end
    local herd = {}
    D.herd = herd
    D.side = side; D.pk = u * side; D.stage = 0; D.tSide = 0; D.sideFor = 4.4 + 2.0 * rnd(); D.crowd = 0
    -- the stag, and sometimes a hind running a few strides ahead of him and further out
    for i = 0, n - 1 do
        local a = { kind = "deer", i = i, row = i * 32, antlers = i ~= 0 and 0 or 1, scale = i ~= 0 and 1.0 or 1.2, side = side,
            s = s0 + ds + i * D.lead, v = v, vf = v }
        a.ph = rnd()
        a.t = 0; a.gapT = 6.4 + i * 0.9
        a.off = side * (Course.at(s0 + ds, pc).hw + 4)
        a.yaw = 0.0; a.look = 0.0; a.lean = 0.0; a.pos = { 0.0, 0.0, 0.0 }; a.fwd = { 0.0, 0.0, -1.0 }; a.nrm = { 0.0, 1.0, 0.0 }
        a.init = false; a.gone = false; a.freq = 2; a.dodge = 0.0
        a.snow = 0.5 + 0.5 * rnd()
        a.fade = 1; a.powder = 0; a.shadow = true
        herd[#herd + 1] = a
    end
    D.count = D.count + 1
    return herd
end

-- where its bones are this frame (R in absolute coordinates: the original's place with Render.origin = 0)
local function place(a)
    local g = { ph = a.ph, run = a.run ~= nil and a.run or 1, speed = a.v, freq = a.freq, yaw = a.look, lean = a.lean, ear = 0 }
    local s = solve(g)
    local Y = V.norm(a.nrm)
    local Z0 = V.mul(a.fwd, -1)
    local X = V.norm(V.cross(Y, Z0))
    local Z = V.cross(X, Y)
    local k = a.scale
    -- leaning into its turns, about the line of travel
    local cl, sl = cos(a.lean), sin(a.lean)
    local Xr = { X[1] * cl + Y[1] * sl, X[2] * cl + Y[2] * sl, X[3] * cl + Y[3] * sl }
    local Yr = { Y[1] * cl - X[1] * sl, Y[2] * cl - X[2] * sl, Y[3] * cl - X[3] * sl }
    a.R = V.fromBasis(V.mul(Xr, k), V.mul(Yr, k), V.mul(Z, k), { a.pos[1], a.pos[2] - 0.045 * k, a.pos[3] })
    a.J = s.J; a.F = s.F
    return s
end
D.place = place

function D.room(s) return open(s) and open(s + 60) and open(s + 140) end
function D.leave()
    if #D.herd > 0 and D.stage < 2 then D.stage = 2; D.tGo = 0 end
end

local function crossed(ph0, ph1, p) return (ph0 < p and ph1 >= p) or (ph0 > ph1 and (p > ph0 or p <= ph1)) end
local HOOVES = { { 0.03, 0 }, { 0.55, 1 } }

--- The herd's step (08b herd()). The original Deer.update runs this and then Fauna.update (the scheduler).
function D.herdStep(dt, t)
    local S = G.s
    local sS = -S.p[3]
    local herd = D.herd
    if #herd == 0 then return end
    if not D.enabled then D.leave() end         -- switched off while they are here: they go
    local cS = Course.at(sS, pc)
    local uS = S.p[1] - cS.cx
    local vs = max(-S.v[3], 4)
    local lead = herd[1]
    local alive = false
    -- how far toward their side the skier has lately come (taken up at once, let go slowly)
    D.pk = max(uS * D.side, D.pk - (D.stage == 1 and 6.0 or 3.0) * dt)
    -- the three parts of the meeting, told by where the stag is: coming up on them, level, and their going
    do
        local ds = lead.s - sS
        if D.stage == 0 and (ds < 11 or lead.t > 14) then D.stage = 1 end
        if D.stage == 1 then
            D.tSide = D.tSide + dt
            if D.tSide > D.sideFor or ds < -7 or ds > 30 or D.crowd > 0.5 then D.stage = 2; D.tGo = 0 end
        elseif D.stage == 2 then D.tGo = D.tGo + dt end
    end
    local riders = IO.riders
    for hi = 1, #herd do
        local a = herd[hi]
        if a.frozen then
            place(a); alive = true
        else
            a.t = a.t + dt
            local c = Course.at(a.s, pc)
            local ds = a.s - sS
            local leaving = D.stage == 2
            -- pace: the skier gains on them; level, they match the skier as long as a deer can; then they bolt
            local vT
            if D.stage == 0 then vT = vs - 4.2
            elseif D.stage == 1 then vT = vs + clamp((lerp(9.0, 2.5, sat(D.tSide / D.sideFor)) - ds) * 0.6, -2.5, 1.5)
            else vT = vs + 5 end
            if a.i ~= 0 then vT = lead.vf + 0.9 * (lead.s + D.lead - a.s) end
            local cap = D.vMax + (leaving and 4 or 0)
            a.vf = damp(a.vf, clamp(vT, 9, cap), leaving and 2.4 or 1.6, dt)
            -- where across the slope: a few strides outside the skier's reach, as far as the trees allow
            local want, room = D.pk + a.gapT, c.hw + 1.5 + a.i * 0.8
            if a.i == 0 and not leaving then D.crowd = want > room + 0.5 and D.crowd + dt or max(0, D.crowd - dt) end
            local offT = a.side * min(want, room)
            local tv = (a.init and not leaving and a.offT ~= nil and dt > 0) and (offT - a.offT) / dt or 0
            a.offT = offT
            a.tV = damp(orv(a.tV, 0), clamp(tv, -12, 12), 8, dt)
            -- (it cannot cross the slope faster than it can run.) Going, they sprint ahead and swing into the trees
            local lat
            if not a.init then lat = 0
            elseif leaving then lat = a.side * 0.5 * a.v * smooth(0.6, 1.7, D.tGo + 0.25 * a.i)
            else lat = clamp((offT - a.off) * lerp(0.7, 1.4, sat(a.t / 4)) + a.tV, -0.56 * a.vf, 0.56 * a.vf) end
            a.latV = damp(orv(a.latV, 0), lat, leaving and 3.5 or 6, dt)
            if a.init then a.off = a.off + a.latV * dt else a.off = a.side * (c.hw + 4) end
            local vfe = min(a.vf, sqrt(max(cap * cap - a.latV * a.latV, 1)))
            a.v = hyp2(vfe, a.latV)
            -- and whatever else happens, never within a few strides
            do
                local gap = (a.off - uS) * a.side
                if abs(ds) < 14 and gap < 5.2 then a.off = a.off + a.side * min(5.2 - gap, 7 * dt) end
                a.gap = (a.off - uS) * a.side
            end
            -- round the trunks, not through them
            local x = c.cx + a.off + a.dodge
            local z = -a.s
            Course.nearTree(x, z, tn)
            local push = (tn.ok and tn.d < 2.6) and (x >= tn.x and 1 or -1) * (2.6 - tn.d) * 1.3 or 0
            a.dodge = damp(a.dodge, push, push ~= 0 and 7 or 1.5, dt)
            x = c.cx + a.off + a.dodge
            local y = Course.height(x, z, 0.5)
            local px, pz = a.pos[1], a.pos[3]
            a.pos[1] = x; a.pos[2] = a.init and damp(a.pos[2], y, 30, dt) or y; a.pos[3] = z
            if not a.init then
                a.yaw = 0; a.init = true
            elseif dt > 0 then
                local vx, vz = (x - px) / dt, (z - pz) / dt
                local sp = orv(hyp2(vx, vz), 1)
                local tx, tz = vx / sp, vz / sp
                local yawT = atan(tx, -tz)
                local dy = atan(sin(yawT - a.yaw), cos(yawT - a.yaw))
                a.lean = damp(a.lean, clamp(-dy * 2.2, -0.3, 0.3), 5, dt)
                a.yaw = a.yaw + dy * (1 - exp(-9 * dt))
            end
            local nx, ny, nz = Course.normal(x, z, 1.1)
            local fx, fz = sin(a.yaw), -cos(a.yaw)
            -- the body follows the fall of the ground along its path, and half of the tilt across it
            a.nrm = V.norm({ nx * 0.5, ny, nz * 0.85 })
            local f0 = { fx, 0.0, fz }
            local fl = V.norm(V.sub(f0, V.mul(a.nrm, V.dot(f0, a.nrm))))
            a.fwd = fl
            a.freq = lerp(1.75, 2.6, sat((a.v - 9) / 19))
            local ph0 = a.ph
            a.ph = math.fmod(a.ph + a.freq * dt, 1)
            a.s = a.s + vfe * dt
            -- a look across at whoever is coming down beside it
            local lookT = 0
            if not leaving and abs(ds) < 24 then
                lookT = clamp(atan((S.p[1] - x) * cos(a.yaw) + (S.p[3] - z) * sin(a.yaw), 5 + abs(ds)) * 1.6, -0.85, 0.85) * smooth(24, 9, abs(ds))
            end
            a.look = damp(a.look, lookT, 2.5, dt)
            place(a)
            -- hooves: a kick of snow where each pair lands and drives, and the sound of it if close enough to hear
            for hk = 1, 2 do
                local p, fore = HOOVES[hk][1], HOOVES[hk][2] ~= 0
                if crossed(ph0, a.ph, p) then
                    local w0 = V.tp(a.R, { 0, 0.02, fore and -0.40 or 0.36 })
                    local vel = { fl[1] * a.v * (fore and 0.5 or -0.25), 0.6, fl[3] * a.v * (fore and 0.5 or -0.25) }
                    local dist = hyp2(w0[1] - S.p[1], w0[3] - S.p[3])
                    if dist < 90 then IO.kick(t, w0, vel, (fore and 0.8 or 1.1) * a.scale * (0.7 + 0.8 * orv(c.powder, 0.3))) end
                    if dist < 34 then
                        local sd = sign((w0[1] - S.p[1]) * S.r[1] + (w0[3] - S.p[3]) * S.r[3])
                        IO.sound({ type = "hoof", d = dist, side = sd ~= 0 and sd or 1, k = fore and 0.75 or 1 })
                    end
                end
            end
            -- gone when it is far behind, or deep among the trees and far enough off not to be missed
            local e = abs(a.off) - c.hw
            a.gone = ds < -36 or ds > 170 or (leaving and e > 16 and (ds < -5 or e > 26))
            if not a.gone then
                alive = true
                local r = riders[a.i + 1]
                r[1] = a.pos[1]; r[2] = a.pos[2] + 1.0 * a.scale; r[3] = a.pos[3]; r[4] = a.scale
            end
        end
    end
    if not alive then D.herd = {} end
end

-- tests: stand one somewhere, in a given moment of its stride (08b D.pose)
function D.pose(i, o)
    local herd = D.herd
    while #herd <= i do
        local n = #herd
        herd[n + 1] = { kind = "deer", i = n, row = n * 32, antlers = n ~= 0 and 0 or 1, scale = n ~= 0 and 0.87 or 1, side = 1, s = 0, v = 14, vf = 14,
            ph = 0, t = 0, off = 0, yaw = 0, look = 0, lean = 0, pos = { 0.0, 0.0, 0.0 }, fwd = { 0.0, 0.0, -1.0 }, nrm = { 0.0, 1.0, 0.0 },
            init = true, freq = 2, dodge = 0, snow = 0.7, frozen = true, fade = 1, powder = 0, shadow = true, gone = false }
    end
    local a = herd[i + 1]
    for k, v in pairs(o) do a[k] = v end
    a.frozen = true
    local yaw = orv(o.yaw, 0)
    local nx, ny, nz = Course.normal(a.pos[1], a.pos[3], 1.1)
    a.nrm = o.flat and { 0.0, 1.0, 0.0 } or V.norm({ nx * 0.5, ny, nz * 0.85 })
    local f0 = { sin(yaw), 0.0, -cos(yaw) }
    a.fwd = V.norm(V.sub(f0, V.mul(a.nrm, V.dot(f0, a.nrm))))
    if o.ground ~= false then a.pos[2] = Course.height(a.pos[1], a.pos[3], 0.5) end
    place(a)
    return a
end

D.PI = PI
return D
