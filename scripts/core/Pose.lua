-- Body language: the physical state turned into the pose parameters the figure is drawn from, smoothed where a real
-- body would lag. Port of Cold Smoke's src/07_game.js L1046-L1401 (tipClear, updatePose). Installs G.updatePose(dt)
-- on the Game table; fills G.pose (every field of the original; defaults of 08_skier.js P0 where it has none yet)
-- and G.root {pos, fwd, nrm} (the feet on the snow, the skis' line, the skis' up), and the flight fields the lens
-- frames by (fl.sg, fl.fr, fl.fy, fl.Xs, ...). G.updateFlight (core/Flight.lua) runs before it every frame.
--
-- Only the Variants defaults players see are ported (docs/port/01-gameplay-core.md Appendix A): feel b, motion b,
-- poles b, land b, solver b, mog c; mo1 / medge / mo2 / mo3 / mo4 a (forced in the original outside dev mode);
-- mocap / labmo b, which leaves the mocap layer (06c_mocap.js) at weight 0: it is not ported and its terms are gone
-- (they were multiplied by exactly 0). The 'ride' setting stays live (G.ride / G.boardOn()).
--
-- Hooks this reads from other parts (all optional, nil = the original's behaviour without that module):
--   G.skierWorld  table or function returning one: { seg = { {tail, tip}, {tail, tip} }, origin = {x,y,z}|nil } --
--                 the left and right ski's tail / tip points from the last solved figure (the original's
--                 Skier.world.seg; points relative to `origin`, absolute when origin is nil). Without it the ski
--                 tips are not lifted clear of the snow (tipClear returns at once, as the original with no Skier).
--   G.tracks      the snow-tracks module (the original's Tracks): .lift(x, z) powder standing above the ground (m),
--                 .deep how deep the powder the skier is in (0..1).
--   G.pc          the physics' own Course.at() output of its last step (Physics.lua `pc`); when nil it is looked
--                 up again at the skier's position (only its `mog` field is read).
--
-- Coordinates are the original's (x right, y up, downhill = -z); vectors are 1-based arrays {x, y, z}.

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local F = require("core.Flight")
local Input = require("core.Input")

local exp, sqrt, abs, min, max = math.exp, math.sqrt, math.abs, math.min, math.max
local sin, cos, atan, fmod = math.sin, math.cos, math.atan, math.fmod
local clamp, sat, lerp, smooth, damp, sign = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp, MU.sign
local vnoise1 = MU.vnoise1
local isnan, orNum = MU.isnan, MU.orNum      -- (exact NaN tests: this VM's `x ~= x` is false for a NaN)
local TAU = math.pi * 2

local spring, weighted, smax, smin, cmax = F.spring, F.weighted, F.smax, F.smin, F.cmax
local legP, mogKe, T = F.legP, F.mogKe, F.truthy
local GRAV, E_MAX, E_MIN, H = F.GRAV, F.E_MAX, F.E_MIN, F.H
local V_LEG, L_AIR, L_R, ABS, AB_DEC, FOLD_MIN = F.V_LEG, F.L_AIR, F.L_R, F.ABS, F.AB_DEC, F.FOLD_MIN

-- the hands and poles while skiing (Variants 'poles' b: hands ahead at the belt, a plant at every edge change):
-- [wider, higher, further forward, higher and further forward for the outside hand, the same for the inside one] (m)
local HANDS_B = { 0.03, 0.07, 0.07, 0.04, 0.05, 0.12, 0.10 }
local PL_LEAD, PL_HOLD = 0.16, 0.14
local FB = true            -- Variants 'feel' b
local MOL = true           -- mo4 b || land b (land b is the default)

local Pose = {}

-- ---------------------------------------------------------------- the pose's fields (08_skier.js P0 + what updatePose writes)
local pose, root = G.pose, G.root
do
    local P0 = {
        lean = 0, edge = 0, crouch = 0.21, tuck = 0, air = 0, sep = 0, headYaw = 0, lead = 0, stance = 0.31, fore = 0, fa = 0,
        swing = 0, liftL = 0, liftR = 0, pitchL = 0, pitchR = 0, plantL = 0, plantR = 0, dp = 0, dpn = 0, chg = 0, sepQ = 0, hdQ = 0,
        grabL = 0, grabR = 0,
        -- (written by updatePose, absent from P0)
        bal = 0, tilt = 0, rollL = 0, rollR = 0, tuckHi = 0, onSnow = 1, tipL = 0, tipR = 0, grabK = 0, grabA = 0, mogK = 1, sink = 0,
        load = 1, lnd = 0, reach = 0, quiet = 0, drive = 0, cfast = 0, beta = 0, fwd = 0,
    }
    for k, v in pairs(P0) do if pose[k] == nil then pose[k] = v end end
    if pose.armL == nil then pose.armL = { 0, 0, 0 } end
    if pose.armR == nil then pose.armR = { 0, 0, 0 } end
    if pose.init == nil then pose.init = false end
end

local _pc = {}
local _ah = { 0, 0.04, 0.08 }

-- Math.hypot(...) || 1
local function len3or1(x, y, z)
    local l = sqrt(x * x + y * y + z * z)
    if l == 0 or isnan(l) then return 1 end
    return l
end

--- A ski's shovel never digs into the snow: where its tip (on last frame's figure, carried on a few hundredths of a
--- second at the body's speed) would be under the snow as drawn, it is pitched up at the boot until it stands 2 cm
--- clear; raised within a few hundredths of a second, let down over a few tenths (fl.tcL / fl.tcR, rad).
local function tipClear(fl, pose, dt, S)
    fl.tcL = fl.tcL or 0; fl.tcR = fl.tcR or 0
    local W = G.skierWorld
    if type(W) == "function" then W = W() end
    if not W or not W.seg or dt <= 0 then return end
    local o = W.origin
    local ox, oy, oz = 0, 0, 0
    if o then ox, oy, oz = o[1], o[2], o[3] end
    local height, Tr = Course.height, G.tracks
    local lift = Tr and Tr.lift
    local ce = max(cos(pose.edge or 0), 0.35)
    local v = S.v
    for k = 0, 1 do
        local tip = W.seg[k + 1][2]
        -- (mo1 a: carried on at the body's speed, the original's default)
        local pen = -1
        for i = 1, 3 do
            local a = _ah[i]
            local x, z = tip[1] + ox + v[1] * a, tip[3] + oz + v[3] * a
            local sf = height(x, z, 0.5) + (lift and lift(x, z) or 0)
            pen = max(pen, sf - (tip[2] + oy + v[2] * a))
        end
        -- (in deep powder the shovel planes well up out of it: a hand's breadth of tip shows)
        pen = pen + 0.02 + 0.06 * (Tr and Tr.deep or 0)
        local key = k ~= 0 and "tcR" or "tcL"
        local cur = fl[key]
        local want = clamp(cur + pen / (0.94 * ce), 0, 0.5)
        if want > cur then fl[key] = cur + (want - cur) * (1 - exp(-dt / 0.03))
        else fl[key] = cur + (want - cur) * (1 - exp(-dt / 0.25)) end
    end
end
Pose.tipClear = tipClear

local function wr(a) return atan(sin(a), cos(a)) end

--- The pose, each frame after the flight. dt: game time.
---@param dt number
local function updatePose(dt)
    local fl, S = G.flight, G.s
    pose, root = G.pose, G.root
    local height = Course.height
    local first = not pose.init
    local k = first and 1e6 or 1
    local kd = dt * k
    pose.init = true
    -- (speeds are the body's own: S.speed, the speed along the snow under the skis, collapses for a few steps over a lip)
    local P, v, q, w = fl.P, S.v, fl.q, fl.w
    local vh = sqrt(v[1] * v[1] + v[3] * v[3])
    local sp = sqrt(vh * vh + v[2] * v[2])
    local cy = cos(q.yaw)
    local sAir = S.air == true
    local contact = T(S.contact)
    local sbStand = T(S.sbStand)
    -- the snow under the body at this instant: the snow that is drawn (hv) and, over bumps, the smoother one the body
    -- is told about (hb)
    local hv = height(P[1], P[3], 0.5)
    local hb = hv
    local pcMog = G.pc and G.pc.mog or Course.at(-S.p[3], _pc).mog
    if pcMog > 0.01 then Course.mogK = mogKe(S); hb = height(P[1], P[3], 0.5); Course.mogK = 1 end
    S.hv = hv
    local eV = P[2] - hv
    fl.eV = eV
    -- the snow under the skier as the lens is to take it (fl.sg): off a lip it sinks away to the landing below over a
    -- few tenths of a second, and the skier is seen to rise from it
    if first or dt <= 0 then fl.sg = hb; fl.sgV = 0; fl.sgP = hb else weighted(fl, "sg", hb, fl.sgV, 4.5, dt) end
    -- a double-pole stroke is drawn by the skier from pose.dp: while one runs, the pole plant, the tuck and the
    -- balance arms stand back
    local dpK = damp(fl.dpK, S.dp > 0 and 1 or 0, 14, kd)
    fl.dpK = dpK
    pose.dp = S.dp or 0; pose.dpn = T(S.dpMore) and 1 or 0; pose.chg = S.charge or 0
    fl.crashK = damp(fl.crashK, S.crash, S.crash > fl.crashK and 25 or 60, kd)
    local crash = fl.crashK
    -- tuck when running straight and fast (above a hundred an hour through long turns too)
    local fast = smooth(24, 31, sp)
    local wantTuck = (not sAir and sp > 15 and abs(S.u) < lerp(0.12, 0.55, fast) and abs(S.lean) < lerp(0.14, 0.40, fast)
        and S.crash <= 0 and not (S.dp > 0)) and 1 or 0
    S.tuckT = wantTuck ~= 0 and S.tuckT + dt or 0
    S.tuck = damp(S.tuck, S.tuckT > 0.45 and 1 or 0, wantTuck ~= 0 and 2.5 or 6, dt)
    -- (...and at that pace nobody stands tall even to turn: between tucks it is a high tuck)
    pose.tuckHi = damp(pose.tuckHi or 0, 0.62 * fast * (1 - 0.5 * sat((abs(S.lean) - 0.4) / 0.45)) * (1 - w) * (1 - sat(S.crash * 5)), 3, dt)
    -- (in the air the tuck is let go as the flight shape comes on, unless the player is holding one; a hard landing
    -- folds the chest down over the knees. mo4 a: rdy = 0)
    fl.pop = ((S.popT or -1) >= 0 or (T(fl.pop) and sAir)) and 1 or 0
    local rdy = 0
    pose.tuck = sat(spring(fl, "tk", max(max(S.tuck, pose.tuckHi) * (1 - w) * (1 - rdy), (S.tuckIn or 0) * (1 - q.own)) * (1 - dpK)
        + q.tuck + 0.45 * fl.soak, 11, kd))
    pose.air = 0.42 * w * (1 - q.own) + q.air
    pose.onSnow = contact and 1 or 0      -- (new solver: whether the skis have snow under them, the physics' own word)
    -- the body stands where the forces put it: its inclination follows what the snow pushes back with (sideways push
    -- over load), believed over a few steps after the load comes back (fl.rl); while the load goes off fast (fl.hold)
    -- the body keeps the angle it had
    do
        local tS = G.stepT or 0
        if tS ~= fl.stP then
            fl.hold = first and 0 or smooth(200, 500, (fl.loadP - S.load) / max(tS - fl.stP, H))
            fl.loadP = S.load; fl.stP = tS
        end
    end
    fl.rl = S.load > 1.5 and (fl.rl + dt) * (1 - fl.hold) or 0
    if S.load > 1.5 then fl.balG = damp(fl.balG, atan(S.aReac, S.load), lerp(12, 120, smooth(0, 0.15, fl.rl)) * (1 - fl.hold), kd) end
    fl.gk = damp(fl.gk, S.load > 1.5 and 1 or 0, S.load > 1.5 and 10 or ((fl.on and fl.t > 0.14) and 9 or 0), kd)
    pose.bal = lerp(S.lean * 0.5, fl.balG, fl.gk)
    local BMX = G.boardOn() and 1.13 or 0.92      -- (board solver c: a board rider lays it down further, to 65 deg)
    local balT = lerp(S.lean, clamp(pose.bal or 0, -BMX, BMX), 0.8 * smooth(3, 9, sp))
    -- (turned round in the air or riding switch, what was the body's right is its left: cy)
    fl.lean = damp(fl.lean, balT, 15, kd)
    -- (the figure leans as the physics' own lean does, and what the balance adds comes through a ~1 Hz spring; in the
    -- air, a fall or a trick it follows more closely)
    local ownK = max(w, sat(crash * 5), q.own)
    local lnW = lerp(8, 30, ownK)
    local lnC = spring(fl, "lnC", fl.lean - S.lean, lnW, kd)
    fl.lb = S.lean + lnC
    fl.lbV = (S.leanV or 0) + (fl.lnCV or 0)
    do
        local r
        if first or dt <= 0 then r = abs(fl.lbV) else r = damp(fl.lbR or 0, abs(fl.lbV), 8, dt) end
        fl.lbR = r
        local fc = 2.5 + 30 * ownK      -- (feel b; a: 0.8 + 3.5 r)
        if first or dt <= 0 or fl.lbF == nil then fl.lbF = fl.lb
        else fl.lbF = fl.lbF + (fl.lb - fl.lbF) * (1 - exp(-TAU * fc * dt)) end
        fl.lb = fl.lbF
    end
    local Lv = fl.lb * cy * (1 - ((T(fl.pre) and fl.on and q.yaw ~= 0) and 1 or 0.7 * w) * q.own)
    local sL = sin(Lv)
    pose.lean = Lv
    -- (feel b, medge a: the body goes first, the edges follow through a critically damped spring)
    do
        local eT = clamp(Lv * 1.12 + S.beta * 0.25 * cy, -1.3, 1.3)
        if FB and not first then
            fl.edB = spring(fl, "edB", eT, lerp(30, 16, (1 - w) * (1 - sat(crash * 5))), kd)
            pose.edge = clamp(fl.edB, -1.3, 1.3)
        else
            fl.edB = eT; fl.edBV = 0; pose.edge = eT
        end
    end
    -- legs. The hips ride where the physics has the body, set lower by how the skier is standing (Xs); the legs are
    -- whatever it takes to get from there to the skis (fl.l from the hips, fl.L as the physics counts S.leg: the skis
    -- are at P.y - L). fl.l moves no faster than V_LEG and takes up a pace over two or three steps.
    fl.pump = damp(fl.pump, clamp(S.load / GRAV - 1, -1, 2), 9, kd)
    -- (feel b: the hips settle lower the harder the turn, a hand's width at the apex of a hard carve)
    fl.pumpL = damp(fl.pumpL or 0, (FB and contact) and clamp((sqrt(S.load * S.load + S.aReac * S.aReac) - S.load) / GRAV, 0, 1.5) or 0, 9, kd)
    local pumpL = spring(fl, "pmL", fl.pumpL, 8, kd)
    local pumpH = spring(fl, "pmH", fl.pump, 10, kd)
    local Xo = abs(Lv) * 0.10 + pose.tuck * 0.22 + 0.16 * smooth(17, 30, sp) + 0.25 * smooth(0, 0.25, crash) + 0.3 * fl.prepL + q.dip
        + 0.09 * pumpH + 0.22 * pumpL * (1 - w)
    -- (land b: coming down the hips are let down by what leaves the legs long (L_R); held through the landing and let
    -- out with fl.reach; plus a quick-in, slow-out fold into a real landing, ABS by how hard the snow was met)
    local Xr = (0.12 + 2.7 * (L_AIR - 0.08)) * fl.reach
    fl.tl = sAir and 0 or (fl.tl or 0) + dt      -- (how long the skis have been back on the snow)
    -- (how much of a landing this one is, set once at touchdown: a brush off a crest is not one)
    if sAir then fl.airT0 = S.airT
    elseif fl.tl <= dt + 1e-6 then fl.rlK = smooth(2, 4, S.landV or 0) * smooth(0.12, 0.3, fl.airT0 or 0) end
    if MOL then
        if sAir then
            local rrP = fl.rrP
            local held = (rrP and rrP > 0.01) and (fl.rxP or 0) * min(fl.reach / rrP, 1) or 0
            Xr = max(sat(fl.reach / max(fl.big, 0.2)) * max(((fl.L or 0) - L_R) / 0.38 - Xo, 0), held)
            fl.rx0 = Xr; fl.rr0 = fl.reach
        else
            local rr0 = fl.rr0
            local r = (rr0 and rr0 > 0.01) and min(fl.reach / rr0, 1) or 0
            local tl = fl.tl or 0
            Xr = (fl.rx0 or 0) * r + ABS * smooth(0.5, 2.5, S.landV or 0) * fl.big * (1 - exp(-tl / 0.035)) * exp(-tl / 0.3) / 0.688
        end
        fl.rxP = Xr; fl.rrP = fl.reach
    end
    local Xs = clamp(Xo + Xr, -0.1, 0.8)
    -- (eH: the hips' line over the snow that is drawn; Xs as it comes out with that floor)
    local eH = cmax(eV - 0.38 * Xs, -0.32, 0.25)
    Xs = (eV - eH) / 0.38
    fl.Xs = Xs
    if first then
        fl.l = eH; fl.lV = 0; fl.L = eV; fl.LV = 0
    elseif dt > 0 then
        local l0, V0, L0 = fl.l, fl.lV, fl.L
        -- (where the legs would go by themselves: in the air to the shape of the flight, on the snow out after the snow)
        local lg0 = legP(S)
        local lw
        if sAir then
            lw = spring(fl, "L", lerp(lg0, max(0.08 - 0.38 * (lerp(0.38, q.c, q.own) - Xs), E_MIN), w), 24, dt) - 0.38 * Xs
        else
            lw = min(l0 + (V0 < 0 and min(V0 + 120 * dt, 60 * dt) or min(V0 + 60 * dt, V_LEG)) * dt, E_MAX + 0.03 - 0.38 * Xs)
        end
        -- (...which is in the way: the skis are on it, less what it still holds of them)
        if lw >= eH then lw = eH + max(l0 - fl.eH0, 0) * exp(-20 * dt) end
        -- (land b: in a real landing the legs fold as fast as the snow comes up, braking at no more than AB_DEC)
        local fold = MOL and not sAir and (fl.tl or 0) < 0.25 and (fl.rlK or 0) > 0.5
        local vF = fold and max(V_LEG, min(S.landV or 0, 8)) or V_LEG
        local aF = fold and 360 or 120
        local vT = (lw - l0) / dt
        if fold and V0 < 0 then
            local lS = max(lw, eH - 0.01, FOLD_MIN)
            if lS < l0 then vT = max(vT, -sqrt(2 * AB_DEC * (l0 - lS))) end
        end
        local l = l0 + clamp(vT, max(V0 - aF * dt, -vF), min(V0 + (fold and AB_DEC or 120) * dt, V_LEG)) * dt
        if fold and l < max(eH, FOLD_MIN) and l < l0 then l = min(l0, max(eH, FOLD_MIN)) end      -- (no further than the snow)
        if l > eH + 0.45 then l = eH + 0.45 end
        fl.lV = (l - l0) / dt; fl.l = l; fl.L = l + 0.38 * Xs; fl.LV = (fl.L - L0) / dt
    end
    fl.eH0 = eH
    fl.sink = max(fl.l - eH, 0)
    -- (the knee bend is that length and nothing else; toward either end of their travel the legs give less and less.
    -- mo4 a: no drive term)
    pose.drive = 0
    pose.crouch = clamp(smin(smax((0.08 - fl.l) / 0.38, 0.03, 0.1), 1, 0.15), 0, 1)
    pose.load = sAir and 1 or S.load / GRAV      -- (the snow's push in g, for the board's legs to take)
    local bSk = sbStand and 0 or S.beta          -- (board standing across: standing across is no skid)
    fl.sepB = damp(fl.sepB, -bSk * 0.8 - fl.lean * 0.22, 8, kd)
    fl.hy = damp(fl.hy, fl.lean * 0.3 + bSk * 0.3, 6, kd)
    -- ---- motion b: the shoulders and head stay on the fall line while the legs turn under them (only on the snow,
    -- forwards, with the skis under the body: gnd says how far all that holds). The mocap layer has weight 0.
    local mo = 1
    fl.mo = 1; fl.mcK = 0
    local gnd = (1 - w) * (1 - dpK) * (1 - sat(S.crash * 5)) * smooth(3, 8, sp) * smooth(0.3, 0.8, cy) * (1 - 0.6 * smooth(0.3, 1, pose.tuck))
        * (1 - sat(abs(q.yaw) * 3))
    fl.gnd = gnd
    -- (mog c, in a field of bumps: the trunk faces straight down the hill, the head still)
    fl.mogU = damp(fl.mogU or 0, pcMog > 0.01 and 1 or 0, 2, kd)
    local fall = Course.yawAt(-P[3])
    local rf = root.fwd
    local skY = atan(rf[1], -rf[3])
    local skR = wr(skY - fall)
    local trR = vh > 1 and wr(atan(v[1], -v[3]) - fall) or skR
    -- (the trunk follows the skis, never leads them)
    local kS = lerp(lerp(0.3, 0.8, smooth(-0.04, 0.04, skR * fl.lean * cy)), 1, fl.mogU)
    local skL = spring(fl, "skL", skR, 6, kd)
    fl.gS = damp(fl.gS == nil and gnd or fl.gS, gnd, 12, kd)
    local sepM = clamp((1 - kS) * skL - skR, -0.85, 0.85) * fl.gS
    local hdM = spring(fl, "hdM", clamp((0.35 * trR - 0.34 * skR) * gnd - 0.15 * skR * gnd, -0.7, 0.7) * (1 - fl.mogU), 9, kd)
    pose.quiet = fl.mogU
    do
        -- (a turn in the air is wound up on the way in: shoulders drawn back against it as the body sinks)
        local plan = fl.plan
        local wu = spring(fl, "wu", (plan and plan.spin and not T(fl.pre)) and plan.dir * 0.3 * fl.prep or 0, 20, kd)
        pose.sep = lerp(fl.sepB * cy, sepM, mo) + q.sep - wu
        pose.sepQ = q.sep - wu
        pose.hdQ = spring(fl, "hq", q.head, 16, kd)
    end
    pose.headYaw = clamp(spring(fl, "hd", lerp(fl.hy * cy, hdM, mo) + q.head, 16, kd), -1.3, 1.3)
    -- (the inside ski draws ahead as the edges come up: hardly at all in a shallow turn)
    pose.lead = 0.19 * sL * abs(sL) + q.lead
    pose.stance = 0.31 + 0.16 * abs(sL) + 0.04 * w + q.st
    fl.foreS = damp(fl.foreS or 0, clamp(-0.25 * w * (1 - q.own) + q.fore - 0.5 * fl.soak, -1, 1), 8, kd)
    pose.fore = fl.foreS
    pose.reach = MOL and fl.reach or 0
    -- (land b: for a hard landing the figure sits further down by itself: in over 0.07 s, out over 0.4 s)
    do
        local tl = fl.tl or 0
        pose.lnd = (MOL and not sAir) and smooth(4, 8, S.landV or 0) * (fl.rlK or 0) * (fl.bigL or 0) * (1 - exp(-tl / 0.07)) * exp(-tl / 0.4) / 0.61 or 0
        if sAir then fl.bigL = fl.big end
    end
    -- (land b: for the first quarter second of a landing the figure takes its knee bend more quickly)
    pose.cfast = (not MOL or sAir) and 0 or (fl.rlK or 0) * (1 - smooth(0.2, 0.4, fl.tl))
    -- (board: the player holding accelerate, the body turns to face forward)
    pose.fwd = (G.boardOn() and T(Input.tuck) and not sbStand and S.crash <= 0) and 1 or 0
    pose.beta = sbStand and 0 or (S.beta or 0)
    -- (fore/aft, Variants 'fa': the stance itself moved; nothing of it in the air or a trick. board: down held while
    -- steering is the deep carve, not the tails)
    local fa = S.fa or 0
    local faP = (G.ride == "b" and fa < 0) and min(0, fa + (S.deep or 0)) or fa
    pose.fa = damp(pose.fa or 0, faP * (1 - w) * (1 - q.own) * (1 - sat(S.crash * 5)) * (1 - smooth(0.3, 0.9, pose.tuck)), 9, kd)
    pose.liftL = q.lL; pose.liftR = q.lR
    -- (in deep powder the skis ride tips up, planing)
    local Tr = G.tracks
    fl.tipUp = damp(fl.tipUp or 0, (contact and Tr) and (Tr.deep or 0) * lerp(0.22, 0.14, smooth(5, 18, sp)) * (1 - w) or 0, 5, dt)
    tipClear(fl, pose, dt, S)
    pose.pitchL = q.pL; pose.pitchR = q.pR; pose.tipL = fl.tipUp + fl.tcL; pose.tipR = fl.tipUp + fl.tcR; pose.rollL = q.rL; pose.rollR = q.rR
    pose.grabL = q.gL; pose.grabR = q.gR
    pose.grabK = T(q.gk) and q.gk or 0
    pose.grabA = T(q.gA) and q.gA or 0
    -- the pole plant: as one turn is let go the new inside pole swings forward, its basket touches the snow beside
    -- the ski tip as the edges change, then it is left behind (poles b)
    local quiet = (1 - sat((pose.tuck - 0.25) * 2.5)) * smooth(3, 7, sp) * (1 - fl.aK) * (1 - sat(S.crash * 5)) * (1 - dpK) * (1 - sat(abs(q.yaw) * 3))
    -- (timed to the edge change itself: the plant is asked for PL_LEAD s before the lean heads through zero; a turn
    -- must have leaned more than 0.14 to earn one)
    if dt > 0 then
        local lv = damp(fl.lnV or 0, (fl.lean - (fl.lnP == nil and fl.lean or fl.lnP)) / dt, 25, dt)
        fl.lnV = lv; fl.lnP = fl.lean; fl.plT = (fl.plT or 0) + dt
        local sn = sign(fl.lean)
        if not T(fl.plSg) then fl.plSg = sn end
        if sn == fl.plSg then fl.plPk = max(fl.plPk or 0, abs(fl.lean)) end
        local sg = fl.plSg
        local tc
        if sn == sg then tc = (fl.lean * lv < 0) and abs(fl.lean / lv) or 9
        else tc = abs(fl.lean) < 0.25 and 0 or 9 end      -- (crossed already, between two steps: at once)
        -- (fast, the pole is only swung forward and flicked toward the snow, not planted)
        if T(sg) and tc < PL_LEAD then
            local pk = fl.plPk or 0
            fl.plSg = -sg; fl.plPk = 0
            if pk > 0.14 then
                fl.plS = -sg; fl.plT = 0; fl.plDur = tc + PL_HOLD
                fl.plK = lerp(0.62, 1, smooth(0.14, 0.32, pk)) * lerp(1, 0.5, smooth(8, 13, sp))
            end
        end
    end
    -- hands ahead: carried in front and a little wide at the belt, the outside hand reaching on round the turn
    local act = (1 - smooth(0.2, 0.8, pose.tuck)) * (1 - dpK) * (1 - fl.aK) * (1 - sat(S.crash * 5)) * smooth(2, 6, sp)
    local sLn = sin(fl.lean * cy)
    do
        local HA = fl.ha
        if not HA then HA = { HANDS_B[1], HANDS_B[2], HANDS_B[3], HANDS_B[4], HANDS_B[5], HANDS_B[6], HANDS_B[7] }; fl.ha = HA end
        for i = 1, 7 do HA[i] = damp(HA[i], HANDS_B[i], 5, kd) end
    end
    -- hands, beyond the stance: low and back before a jump, forward and apart to meet a landing, forward and down as
    -- a hard one is taken up, wherever the trick wants them; (new solver) carried forward and up in a full wind-up
    local SQX, SQY, SQZ = 0.03, 0.08, -0.12
    local hk = 1 - dpK
    local hy0 = (-0.05 * fl.prep + 0.05 * fl.reach + 0.04 * fl.soak) * hk
    local hz0 = (0.08 * fl.prep - 0.12 * fl.reach - 0.16 * fl.soak) * hk
    local sq = (S.charge or 0) * hk
    local hx = (0.05 * fl.reach + 0.04 * fl.soak) * hk + SQX * sq
    local hy = hy0 + SQY * sq
    local hz = hz0 + SQZ * sq
    -- (the figure knows how to take hold of a ski (08_skier.js P0 has grabL): the hands are not sent there from here)
    local g = 0
    local HA = fl.ha
    for si = 1, 2 do
        local side = si == 1 and -1 or 1
        local key = side < 0 and "plantL" or "plantR"
        local want = (fl.plS == side and fl.plT < (fl.plDur or 0)) and quiet * fl.plK or 0
        -- (asked for at a stroke; the hand sets off after it through a spring)
        pose[key] = sat(spring(fl, side < 0 and "plL" or "plR", want, want > (pose[key] or 0) and 16 or 11, dt * k))
        local a = side < 0 and pose.armL or pose.armR
        local pl = pose[key]
        local out = sat(-side * sLn * 1.6)
        local inn = sat(side * sLn * 1.6)
        local ac = act * (1 - g)
        a[1] = side * (0.03 * pl + hx - 0.13 * g + HA[1] * ac) + (side < 0 and q.ax or q.bx) * hk
        a[2] = 0.03 * pl + hy - 0.6 * g + (HA[2] + HA[4] * out + HA[6] * inn) * ac + (side < 0 and q.ay or q.by) * hk
        a[3] = -0.10 * pl + hz + 0.32 * g - (HA[3] + HA[5] * out + HA[7] * inn) * ac + (side < 0 and q.az or q.bz) * hk
    end
    -- (b: the poles nod with how the legs are loaded and with the body going over, and with the snow's chatter)
    pose.swing = lerp(sin(G.t * 2.3) * 0.25 + S.leanV * 0.12, S.leanV * 0.12 + 0.16 * clamp(fl.pump, -1, 1) + 6 * (fl.chat or 0), mo) * hk
    -- (angulation: knees and hips inside, the chest nearer upright over the outside ski, through a spring)
    pose.tilt = spring(fl, "tlt", -0.17 * fl.lean * cy * smooth(0.08, 0.6, abs(fl.lean)) * gnd, 9, kd) * mo
    -- ---- motion b, the legs: flex to let the old turn go, rise into the new one; a landing comes back past level
    -- once (underdamped spring, W 7, zeta 0.3); at speed a tremor through the legs and hands
    do
        local lv = fl.lbV or 0
        local aL = abs(fl.lb)
        local rel = sat(-fl.lb * lv / 1.2) * smooth(0.04, 0.3, aL)
        local ent = sat(fl.lb * lv / 1.2) * smooth(0.55, 0.12, aL)
        local fx = spring(fl, "xo", (0.13 * rel - 0.17 * ent) * gnd, 11, kd)
        if dt > 0 then
            if fl.wasAir and not sAir then fl.ldV = (fl.ldV or 0) + min(S.landV or 0, 9) * 0.2 end
            local x, vv = fl.ld or 0, fl.ldV or 0
            local W, Z = 7, 0.3
            local ac = -W * W * x - 2 * Z * W * vv
            fl.ldV = vv + ac * dt
            fl.ld = x + fl.ldV * dt
        end
        fl.wasAir = sAir
        if dt > 0 then fl.dist = fmod((fl.dist or 0) + sp * dt, 4096) end
        local dist = fl.dist or 0
        local ch = 0.011 * smooth(10, 30, sp) * (1 - w) * (1 - 0.6 * (S.powder or 0)) * (vnoise1(dist * 0.42, 31) * 0.7 + vnoise1(dist * 1.1, 37) * 0.3)
        fl.chat = ch
        pose.crouch = clamp(pose.crouch + mo * fx + mo * (fl.ld or 0) * (1 - w), 0, 1)
        -- (feel b: fore and aft on the snow: into a turn forward, out of it back, a skid or powder sets the body back)
        local foT = FB and clamp((0.55 * ent - 0.35 * rel - 0.06 * (S.aDrag or 0)) * gnd, -0.6, 0.6) or 0
        pose.fore = clamp(pose.fore + spring(fl, "foB", foT, 5.5, kd), -1, 1)
        local ld = fl.ld or 0
        local aL1, aR1 = pose.armL, pose.armR
        aL1[2] = aL1[2] + mo * (1.6 * ch - 0.25 * ld) * hk; aL1[3] = aL1[3] - mo * 0.4 * ld * hk
        aR1[2] = aR1[2] + mo * (1.6 * ch - 0.25 * ld) * hk; aR1[3] = aR1[3] - mo * 0.4 * ld * hk
    end
    if crash > 0.001 then
        local wb = sin(crash * 22) * crash
        pose.armL[2] = pose.armL[2] + 0.18 * crash + 0.05 * wb
        pose.armR[2] = pose.armR[2] + 0.18 * crash - 0.05 * wb
        pose.sep = pose.sep + wb * 0.25
    end
    -- ---- root frame
    -- the feet (on the snow they stand on the snow that is drawn; over bumps the legs make up the difference)
    local fy = P[2] - fl.L
    fl.fy = fy
    -- how the skis lie. On the snow: along the line of travel, on the snow's own plane taken over their length (tail,
    -- boot, tip and a hand to either side); toward the end of a flight the plane is taken where they will come down
    local dx, dz
    if vh > 1 then
        dx = v[1] / vh; dz = v[3] / vh
    elseif sbStand then
        local c, s = cos(S.beta), sin(S.beta)
        local hx2, hz2 = S.t[1] * c + S.r[1] * s, S.t[3] * c + S.r[3] * s
        local l = sqrt(hx2 * hx2 + hz2 * hz2)
        if l == 0 or isnan(l) then l = 1 end
        dx = hx2 / l; dz = hz2 / l
    else
        local l = sqrt(S.t[1] * S.t[1] + S.t[3] * S.t[3])
        if l == 0 or isnan(l) then l = 1 end
        dx = S.t[1] / l; dz = S.t[3] / l
    end
    local ah = fl.on and fl.rem * smooth(0.5, 0.34, fl.rem) * smooth(0, 0.12, fl.t) or 0
    local qx, qz = P[1] + v[1] * ah, P[3] + v[3] * ah
    local rx, rz = -dz, dx
    local Lh, Wh = 0.8, 0.45
    Course.mogK = mogKe(S)
    local gC = ah > 0 and height(qx, qz, 0.5) or hb
    local gT = height(qx - dx * Lh, qz - dz * Lh, 0.5)
    local gF = height(qx + dx * Lh, qz + dz * Lh, 0.5)
    local gL = height(qx - rx * Wh, qz - rz * Wh, 0.5)
    local gR = height(qx + rx * Wh, qz + rz * Wh, 0.5)
    Course.mogK = 1
    local sR, sF = (gC - gT) / Lh, (gF - gC) / Lh
    local sc = 0.5 * (sR + sF)
    local sk = clamp(vh > 1 and v[2] / vh or sc, min(sF, sc), max(sR, sc))
    local sl = (gR - gL) / (2 * Wh)
    local nx, ny, nz = -sk * dx - sl * rx, 1, -sk * dz - sl * rz
    do local l = sqrt(nx * nx + ny * ny + nz * nz); nx = nx / l; ny = ny / l; nz = nz / l end
    local fx, fyv, fz = dx, sk, dz
    do local l = sqrt(fx * fx + fyv * fyv + fz * fz); fx = fx / l; fyv = fyv / l; fz = fz / l end
    -- In the air: along the flight path, nose slightly up, level from side to side; over the last third of a second
    -- the skis are laid back onto the plane of the snow they are about to meet (m)
    do
        local il = 1 / orNum(sp, 1)
        local ax, ay, az = v[1] * il, v[2] * il + 0.10 * w, v[3] * il
        local al = len3or1(ax, ay, az)
        ax = ax / al; ay = ay / al; az = az / al
        local ux, uy, uz = -ax * ay, 1 - ay * ay, -az * ay
        local ul = len3or1(ux, uy, uz)
        ux = ux / ul; uy = uy / ul; uz = uz / ul
        local m = fl.on and smooth(0.34, 0.04, fl.rem) or fl.mL
        local wo = sp > 1 and (1 - (1 - w) * (1 - smooth(0.03, 0.15, fy - hv))) * (1 - m) or 0
        fx = fx + (ax - fx) * wo; fyv = fyv + (ay - fyv) * wo; fz = fz + (az - fz) * wo
        nx = nx + (ux - nx) * wo; ny = ny + (uy - ny) * wo; nz = nz + (uz - nz) * wo
    end
    -- (followed with a spring, not a lag: when what it follows steps, it starts to move without a jolt)
    spring(fl, "fX", fx, 30, kd); spring(fl, "fY", fyv, 30, kd); spring(fl, "fZ", fz, 30, kd)
    spring(fl, "nX", nx, 30, kd); spring(fl, "nY", ny, 30, kd); spring(fl, "nZ", nz, 30, kd)
    do
        local l = len3or1(fl.nX, fl.nY, fl.nZ)
        nx = fl.nX / l; ny = fl.nY / l; nz = fl.nZ / l
        local d = fl.fX * nx + fl.fY * ny + fl.fZ * nz
        fx = fl.fX - nx * d; fyv = fl.fY - ny * d; fz = fl.fZ - nz * d
        local m = len3or1(fx, fyv, fz)
        fx = fx / m; fyv = fyv / m; fz = fz / m
    end
    -- the skis pivoted across the line of travel by the skid angle, and the turns of a trick: a spin about the body's
    -- own long axis, a somersault and an off-axis roll about the hips (Hc above the feet)
    local ox, oy, oz = 0, 0, 0
    do
        local a = (sbStand and 0 or S.beta) + q.yaw
        local c, s = cos(a), sin(a)
        local bx, by, bz = fyv * nz - fz * ny, fz * nx - fx * nz, fx * ny - fyv * nx
        fx = fx * c + bx * s; fyv = fyv * c + by * s; fz = fz * c + bz * s
    end
    if q.flip ~= 0 then
        local c, s = cos(q.flip), sin(q.flip)
        local Hc = 0.98 - 0.38 * pose.crouch
        local ax, ay, az = fx * c + nx * s, fyv * c + ny * s, fz * c + nz * s
        local ux, uy, uz = nx * c - fx * s, ny * c - fyv * s, nz * c - fz * s
        ox = (nx - ux) * Hc; oy = (ny - uy) * Hc; oz = (nz - uz) * Hc
        fx = ax; fyv = ay; fz = az; nx = ux; ny = uy; nz = uz
    end
    if q.roll ~= 0 then
        local c, s = cos(q.roll), sin(q.roll)
        local Hc = 0.98 - 0.38 * pose.crouch
        local bx, by, bz = fyv * nz - fz * ny, fz * nx - fx * nz, fx * ny - fyv * nx
        local ux, uy, uz = nx * c + bx * s, ny * c + by * s, nz * c + bz * s
        ox = ox + (nx - ux) * Hc; oy = oy + (ny - uy) * Hc; oz = oz + (nz - uz) * Hc
        nx = ux; ny = uy; nz = uz
    end
    pose.mogK = S.mogKe == nil and 1 or S.mogKe      -- (new solver: how much of a mogul's height the physics rides)
    pose.sink = contact and fl.L - S.e or 0          -- (new solver: how far under the physics' own snow the skis are put)
    local rp, rfw, rn = root.pos, root.fwd, root.nrm
    rp[1] = P[1] + ox; rp[2] = fy + oy; rp[3] = P[3] + oz
    rfw[1] = fx; rfw[2] = fyv; rfw[3] = fz
    rn[1] = nx; rn[2] = ny; rn[3] = nz
    -- (what the lens frames by: the feet on the snow; in the air the level the feet would hang at)
    fl.fr = lerp(fy, P[2] + 0.03 - 0.38 * Xs, fl.kc)
    -- (...and the snow the lens goes by cannot stay above them: coming down faster than it sinks, the skier takes it along)
    if not contact and fl.sg > fl.fr and fl.sg > hb then
        fl.sg = max(fl.fr, hb)
        fl.sgV = min(fl.sgV, v[2])
    end
end

G.updatePose = updatePose
Pose.updatePose = updatePose

return Pose
