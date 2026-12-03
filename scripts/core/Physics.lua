-- The skiing itself: a hand-written point-mass skier on spring legs, stepped at up to 120 Hz. Port of Cold Smoke's
-- src/07_game.js L182-L655 (constants, state S, still, reset, boardStand, step) plus G.start (L1625-L1635).
-- Installs on the Game table: G.still, G.reset, G.start, G.step, G.setRide; the state is G.s (created in Game.lua).
--
-- Only the Variants defaults players see are ported (docs/port/01-gameplay-core.md Appendix A): feel b, fa b,
-- keys d, mog c, tb b, grip a (1 g), ebite b, sbrsc a, pdepth b (0.18), tpass b, sbsol c. Every branch kept is
-- evaluated in the original's order with the original's constants; the dropped branches are named where they were.
-- Coordinates are the original's (x right, y up, downhill = -z); vectors are 1-based arrays {x, y, z} that keep
-- their identity (reset writes into them instead of replacing them). No engine types anywhere in here.
--
-- Events pushed onto G.events (consumed and cleared by the main loop each frame):
--   { type = 'land', v = speed into the snow (m/s), airT = time in the air (s) }
--   { type = 'takeoff' }
--   { type = 'pole' }                                   (a double-pole plant)
--   { type = 'crash', v = impact (m/s), x, z, h, r }    (tree trunk: h height, r trunk radius; rock: h, r = 1)
--   { type = 'brush', x, z, h, r }                      (into a tree's boughs)
--   { type = 'rustle', x, z, h, r, d = depth 0..1, v = speed }   (still among the boughs, Variants 'tpass' b)
--   { type = 'push' }                                   (G.start: the push off)

local G = require("core.Game")
local Course = require("core.Course")
local Input = require("core.Input")
local MU = require("core.MathUtil")

local sqrt, exp, sin, cos, tan, atan = math.sqrt, math.exp, math.sin, math.cos, math.tan, math.atan
local abs, min, max, floor = math.abs, math.min, math.max, math.floor
local clamp, sat, lerp, smooth, damp, sign = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp, MU.sign
local PI, TAU = math.pi, math.pi * 2
local isnan = MU.isnan      -- (exact: this VM's `l ~= l` is false for a NaN, docs/port/verify-nan.md)

local S = G.s

-- Math.hypot(...) || 1: the length, or 1 where it is 0 or NaN
local function hyp2or1(x, y)
    local l = sqrt(x * x + y * y)
    if l == 0 or isnan(l) then return 1 end
    return l
end
local function hyp3or1(x, y, z)
    local l = sqrt(x * x + y * y + z * z)
    if l == 0 or isnan(l) then return 1 end
    return l
end

-- ---------------------------------------------------------------- constants (07_game.js L189-L227)

-- the body on its legs: stiffness about the stance and toward the end of the travel, damping as they fold and (more)
-- as they push back, how far the legs reach down (E_MAX) and fold (E_MIN), the most they press in a turn or a dip and
-- in a hard landing, how fast the load that others read may change, how much of a mogul the body is told about,
-- what a landing costs (speed owed per m/s into the snow beyond LAND_V0), how fast a leg can follow snow that falls
-- away, how far the legs reach out for a landing, how fast the edges' grip follows the load, the skid spring
local GRAV, K_LEG, K3_LEG, C_LEG, C_REB = 9.81, 95, 420, 16, 40
local E_MAX, E_MIN = 0.22, -0.30
local N_MAX, N_HARD, N_SLEW = 7 * GRAV, 14 * GRAV, 2 * GRAV * 120
local MOG_K = 0.45
local LAND_K, LAND_V0, LEG_V, LEG_AIR, BITE_K, BETA_W = 0.3, 3, 4, 0.18, 4, 15
-- (feel b) the most the edges hold across the line, in parts of the load, on packed snow and in deep powder; the
-- snow's friction there at speed; the drag of powder ploughed, per metre of depth the skis ride at (m/s^2 per m)
local GRIP_B0, GRIP_B1 = 1.0, 0.95
local MU_B0, MU_B1 = 0.035, 0.04
local PLOW_K = 3.5
local GRIP_K = 1           -- Variants 'grip' a: 1 g
-- (turning brake b) a ski's sidecut radius (m); where the lean fades as the line comes round, from and to (rad off
-- the fall line); how far a held key swings the skis across (rad)
local TB_RSC, TB_H0, TB_H1, TB_SK = 14, 1.65, 2.2, 1.35
-- (mogul c) a leg's response time (s), the fastest a leg folds (m/s), the share of the body struck in rhythm, how
-- fast rhythm runs out (/s), how near a crest an edge change has to come (s), how much rhythm lowers the body's share
local MOG_TAU, MOG_WMAX, MOG_MU0, MOG_RD, MOG_WIN, MOG_KR = 0.1, 3.4, 0.25, 0.08, 0.18, 0.2
-- the jump: time to wind up, how far the legs fold for it, the speed a tap and a full wind-up give, how long the
-- drive lasts; how far a tuck sits down
local CHG_T, CHG_E, POP_V0, POP_V1, POP_T, TUCK_E = 0.65, 0.27, 1.5, 3.3, 0.14, 0.07
-- (单板真人表, sbsol c) the board's deeper wind-up drives it up faster: 1.2 x the pop (0.55 -> 0.8 m on the flat)
local SB_POP = 1.2
-- (Variants 'ebite' b) how far the new edge runs behind the body (s) on hard snow and in deep powder; how much
-- quicker the old edge lets go
local EB_T0, EB_T1, EB_REL = 0.10, 0.30, 0.5
-- the double-pole stroke: its length (s), the phase of the plant and of the end of the drive, what one stroke is worth
-- from rest (m/s), the speed above which poling gives nothing, the speed at which the strokes that leave the start stop
local DP_T, DP_PLANT, DP_END, DP_DV, V_POLE, V_GLIDE = 0.95, 0.22, 0.62, 1.6, 9.5, 6.5
local V_AUTO, V_AUTO1 = 3.3, 4.6       -- the skier poles by itself under 12 km/h, and keeps on to 16.5 km/h
local V_HOLD = 50 / 3.6                -- held down, the key keeps poling up to 50 km/h, then it is a tuck
-- (Variants 'pdepth' b, 17_tracks.js) how deep the skis ride in the deepest powder (m)
local PDV = 0.18
-- 单板横站: how fast steering turns a standing board (rad/s), how far below across it runs off, its speed then,
-- the body's lean while it stands
local SB_PIV, SB_GO, SB_V0, SB_SL = 1.6, 0.42, 0.8, -0.08

-- the wind-up: the body starts down at once and slows into the bottom of the crouch
local function chgK(t)
    local x = sat(t / CHG_T)
    return 1 - (1 - x) * (1 - x)
end
-- what a stroke is worth at speed v, 0..1 of the stroke from rest
local function poleGain(v)
    return max(0, 1 - (v / V_POLE) ^ 1.5, 0.15 * (1 - smooth(8, 18, v)))
end

-- (mog c) the speed at which a leg folding at MOG_WMAX just keeps up with the field: sR of the mogul shape (fixed, 'mogf' b)
local MOG_SR, MOG_H
do
    local M = Course.mogShape()
    MOG_SR = 1.5 * M.H * (M.B0 + 0.5 * M.B1) / (M.Q * M.L)
    MOG_H = M.H
end

local pc = {}                                   -- Course.at() output of the step
G.pc = pc                                       -- (the pose layer reads the step's course sample, as the original's shared `pc`)
local tn = { ok = false }                       -- Course.nearTree() output
local rk = {}                                   -- Course.rockHit() output

local function push(ev)
    local E = G.events
    E[#E + 1] = ev
end

-- ---------------------------------------------------------------- still / reset (L236, L301-L311)

--- The physics' own book-keeping for the moves; set whenever the skier is put somewhere.
local function still()
    S.charge = 0; S.tuckIn = 0; S.airK = 0; S.dp = 0; S.leg = 0
    S.betaV = 0; S.bite = GRAV; S.jOn = false; S.jT = 0; S.jLock = true; S.edge = 0; S.popT = -1; S.popV = 0
    S.lift = false; S.dpGo = 0; S.bPush = 0; S.owe = 0; S.load = GRAV; S.airT = 0; S.landV = 0; S.off = 0; S.hdOff = 0
    S.pdep = 0; S.aDrag = 0; S.wash = 0; S.mogR = 0; S.mogT = 9; S.mogF = 9; S.mogG = 0; S.mogA = 0; S.mogS = 0; S.aMog = 0
end
still()
G.still = still

--- Put the skier standing at distance s0 (m) down the mountain, on the run's centre line. Clears the run's
--- statistics (dist, drop, topSpeed, y0, runT) and asks the camera and the pose to start over (cam.init, pose.init).
---@param s0 number|nil default 14
function G.reset(s0)
    s0 = s0 or 14
    local c = Course.at(s0, pc)
    local x, z = c.cx, -s0
    local h = Course.height(x, z, 0.5)
    local p, v = S.p, S.v
    p[1], p[2], p[3] = x, h, z
    v[1], v[2], v[3] = 0, 0, 0
    S.lean = 0; S.leanV = 0; S.beta = 0; S.air = false; S.speed = 0; S.tuck = 0; S.crash = 0; S.h = h; S.e = 0
    local nx, ny, nz = Course.normal(x, z, 0.35)
    S.n[1], S.n[2], S.n[3] = nx, ny, nz
    S.t[1], S.t[2], S.t[3] = 0, 0, -1
    S.r[1], S.r[2], S.r[3] = 1, 0, 0
    G.cam.init = false; G.runT = 0; G.dist = 0; G.drop = 0; G.topSpeed = 0; G.y0 = h; G.acc = 0; G.pose.init = false
    still()
    -- (单板横站: a board put at the start stands across, the title page too; a scripted run's push-off sets it straight)
    S.sbStand = G.boardOn() and 1 or 0
    if S.sbStand ~= 0 then S.beta = -PI / 2; S.lean = SB_SL end
end

--- Switch between skis ('a') and the board ('b'), as the original's Variants.on('ride') hook: on the title page the
--- board stands across at once, or the skis straight (in a run only the setting changes).
---@param r string 'a' | 'b'
function G.setRide(r)
    G.ride = r
    if G.mode == "run" then return end
    local b = G.boardOn()
    S.sbStand = b and 1 or 0
    S.beta = b and -PI / 2 or 0
    S.betaV = 0
    S.lean = b and SB_SL or 0
    S.leanV = 0
end

-- ---------------------------------------------------------------- 单板横站 (L312-L331)

-- A board at the start stands across the slope on its uphill edge: nothing moves it. Any key swings the nose round
-- toward the fall line; once it is SB_GO below across, it runs off along its nose at SB_V0.
local function boardStand(dt, u, h, n)
    local p, v = S.p, S.v
    local fx, fy, fz = n[1] * n[2], n[2] * n[2] - 1, n[3] * n[2]
    local fl = hyp3or1(fx, fy, fz)
    fx, fy, fz = fx / fl, fy / fl, fz / fl
    local rx, ry, rz = fy * n[3] - fz * n[2], fz * n[1] - fx * n[3], fx * n[2] - fy * n[1]
    S.t[1], S.t[2], S.t[3] = fx, fy, fz
    S.r[1], S.r[2], S.r[3] = rx, ry, rz
    p[2] = h; v[1], v[2], v[3] = 0, 0, 0; S.e = 0; S.leg = 0; S.air = false; S.contact = true; S.speed = 0; S.hdot = 0
    S.airK = damp(S.airK, 0, 16, dt); S.airT = 0
    S.load = GRAV * n[2]; S.bite = min(S.load, 2 * GRAV)
    S.aReac = 0; S.aSkid = 0; S.aCarve = 0; S.aDrag = 0; S.wash = 0; S.hdOff = 0; S.aMog = 0
    S.jOn = false; S.jT = 0; S.jLock = true; S.charge = max(0, S.charge - dt / 0.07); S.popT = -1
    S.tuckIn = damp(S.tuckIn, 0, 5, dt); S.dp = 0; S.dpMore = false; S.autoP = false; S.bPush = 0
    S.leanV = S.leanV + (90 * (SB_SL - S.lean) - 17.5 * S.leanV) * dt; S.lean = S.lean + S.leanV * dt; S.edge = S.lean
    -- (any key starts the run: every key swings the nose round to the fall line, accelerate the fastest; a dead zone,
    -- so a phone held a little crooked does not)
    local go = 0
    if S.crash <= 0 then
        go = max(smooth(0.15, 0.6, abs(u)), Input.tuck and 1.5 or 0, Input.jump and 1 or 0, smooth(0.2, 0.6, Input.fa or 0))
    end
    S.betaV = damp(S.betaV, go * SB_PIV, 12, dt); S.beta = S.beta + S.betaV * dt
    if S.beta < -PI / 2 then
        S.beta = -PI / 2
        if S.betaV < 0 then S.betaV = 0 end
    end
    if S.beta >= -PI / 2 + SB_GO then
        local ca, sa = cos(S.beta), sin(S.beta)
        local dx, dy, dz = fx * ca + rx * sa, fy * ca + ry * sa, fz * ca + rz * sa
        v[1], v[2], v[3] = dx * SB_V0, dy * SB_V0, dz * SB_V0
        S.t[1], S.t[2], S.t[3] = dx, dy, dz
        S.speed = SB_V0; S.sbStand = 0; S.beta = 0; S.betaV = 0      -- (the path is the nose from this step on)
    end
end

-- ---------------------------------------------------------------- mogul helper (L544)

-- the part of a bump the legs take at (x, z): the drawn snow less what the body rides (Course.mogK = MOG_K)
local function dH(x, z)
    Course.mogK = 1
    local a = Course.height(x, z, 0.5)
    Course.mogK = MOG_K
    local b = Course.height(x, z, 0.5)
    Course.mogK = 1
    return a - b
end

-- ---------------------------------------------------------------- step (L333-L655)

--- One physics step of dt seconds (game time) with steering u (-1..1). Called by G.update in equal sub-steps.
---@param dt number
---@param u number
local function step(dt, u)
    local p, v, n = S.p, S.v, S.n
    -- (mogul c: the better the rhythm the more of each bump the legs take, from 0.45 of it down to 0.25; and legs fold
    -- no faster than MOG_WMAX, so met faster than that a face lifts the body with it. Eased: the snow never steps)
    local kT = MOG_K - MOG_KR * (S.mogR or 0)
    do
        local spd = sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3])
        kT = clamp(max(kT, 1 - MOG_WMAX / max(1e-3, spd * MOG_SR)), 0, 1)
    end
    S.mogKe = damp(S.mogKe or MOG_K, kT, 4, dt)
    Course.mogK = S.mogKe
    local h = Course.height(p[1], p[3], 0.5)
    n[1], n[2], n[3] = Course.normal(p[1], p[3], 0.35)
    Course.mogK = 1
    local c = Course.at(-p[3], pc)
    S.powder = c.powder; S.h = h; S.u = u
    if S.sbStand and S.sbStand ~= 0 then boardStand(dt, u, h, n); return end
    local e = p[2] - h
    local vn = v[1] * n[1] + v[2] * n[2] + v[3] * n[3]
    -- out of leg: what is left of the speed INTO the snow is lost in the blow, along the snow's own normal (the speed
    -- along the slope is kept, nothing is added); a share of it is owed as speed: the skis punch in and plough
    if e < E_MIN then
        if vn < 0 then
            S.owe = S.owe + 0.25 * -vn
            v[1] = v[1] - n[1] * vn; v[2] = v[2] - n[2] * vn; v[3] = v[3] - n[3] * vn
            vn = 0
        end
        p[2] = h + E_MIN; e = E_MIN
    end
    S.hdot = -(n[1] * v[1] + n[3] * v[3]) / n[2]; S.e = e
    -- skis on the snow? The legs follow it down as far as they reach (E_MAX) and no faster than a leg straightens
    -- (LEG_V): where the snow falls away quicker (a lip) the skis are off it at once. S.leg never jumps: the skis are
    -- always at p.y - S.leg
    local contact
    if S.air or S.lift then contact = e < S.leg else contact = e < min(E_MAX, S.leg + LEG_V * dt) end
    S.lift = false
    if contact then
        S.leg = e
    elseif S.leg > LEG_AIR or (v[2] < S.hdot and e - S.leg > 0.25) then
        S.leg = S.leg + clamp((LEG_AIR - S.leg) * 6, -2, 2) * dt
    end
    -- touchdown: landV is the speed INTO the snow; a flat landing is paid for in speed (owed, taken off over ~0.1 s)
    if S.air and contact then
        S.air = false
        S.landV = max(0, -vn)
        S.owe = S.owe + LAND_K * max(0, S.landV - LAND_V0) ^ 1.15 * (0.85 + 0.5 * S.powder)
        push({ type = "land", v = S.landV, airT = S.airT })
    elseif not S.air and not contact then
        S.air = true; S.airT = 0
        push({ type = "takeoff" })
    end
    if S.air then S.airT = S.airT + dt end
    S.contact = contact
    -- how airborne, 0..1, smooth (S.air is the switch, for logic)
    S.airK = damp(S.airK, S.air and lerp(0.55, 1, smooth(0, 0.4, e - S.leg)) * smooth(0.02, 0.2, S.airT) or 0, S.air and 14 or 16, dt)
    -- tangent frame on the snow: t along travel, r to the skier's right
    local tx, ty, tz = v[1] - n[1] * vn, v[2] - n[2] * vn, v[3] - n[3] * vn
    local sp = sqrt(tx * tx + ty * ty + tz * tz)
    local fx, fy, fz = n[1] * n[2], n[2] * n[2] - 1, n[3] * n[2]       -- fall line
    local fl = hyp3or1(fx, fy, fz)
    fx, fy, fz = fx / fl, fy / fl, fz / fl
    if sp < 0.3 then tx, ty, tz = fx, fy, fz else tx, ty, tz = tx / sp, ty / sp, tz / sp end
    local rx, ry, rz = ty * n[3] - tz * n[2], tz * n[1] - tx * n[3], tx * n[2] - ty * n[1]
    S.t[1], S.t[2], S.t[3] = tx, ty, tz
    S.r[1], S.r[2], S.r[3] = rx, ry, rz
    S.speed = sp

    -- ---- the player's own moves
    local sound = contact and S.crash <= 0
    local calm = abs(S.lean) < 0.3 and abs(u) < 0.6
    -- jump. Held on the snow the legs wind up (S.charge); let go, they drive the body up along the snow's normal with
    -- a sin^2 force over POP_T, more when the snow presses back (a ramp's kick, a dip)
    local jump = Input.jump
    if not jump then S.jLock = false end
    local go = S.jOn and not (jump and not S.jLock)
    if jump and not S.jLock then
        S.jOn = true
        if sound then S.jT = S.jT + dt end
        -- (still held as the lip of a jump or a roller's crest arrives: the legs fire by themselves, timed so that the
        -- drive ends where the snow falls away)
        if sound and S.jT > 0.1 and sp > 4 then
            local d = sp * (POP_T + 0.02)
            Course.mogK = S.mogKe
            go = h - (n[1] * tx + n[3] * tz) / n[2] * d - Course.height(p[1] + tx * d, p[3] + tz * d, 0.5) > 0.5
            Course.mogK = 1
            if go then S.jLock = true end
        end
    end
    if go then
        if sound and S.jT > 0 then
            S.popV = lerp(POP_V0, POP_V1, chgK(S.jT)) * (1 + 0.3 * sat((S.load / GRAV - 1.1) / 0.6)) * (G.boardOn() and SB_POP or 1)
            S.popT = 0
        end
        S.jOn = false; S.jT = 0
    end
    local previousCharge = S.charge
    S.charge = S.jOn and chgK(S.jT) or max(0, S.charge - dt / 0.07)
    if previousCharge < 1 and S.charge == 1 and G.onJumpCharged then G.onJumpCharged() end     -- (native shells: a haptic tick)
    local nPop = 0
    if S.popT >= 0 then
        local q = S.popT / POP_T
        local sq = sin(PI * q)
        if q >= 1 or not contact then
            S.popT = -1; S.lift = contact
        else
            nPop = S.popV * 2 / POP_T * sq * sq; S.popT = S.popT + dt
        end
    end
    -- accelerate: one control. Slow, the skier double-poles (S.dp: reach, plant at 0.22, drive to 0.62, release,
    -- recover); faster, where a tuck pays more, the same control held is a tuck (S.tuckIn). Leaving the start is the
    -- same stroke, up to three, until the slope takes over
    if S.dpGo > 0 and sp >= V_GLIDE then S.dpGo = 0 end
    -- (and by itself: slow on the snow and not turning, the skier poles, from under V_AUTO on to V_AUTO1; turning brake
    -- b: not while the player is steering)
    S.autoP = sound and not (abs(u) > 0.3) and abs(S.lean) < 0.16 and abs(S.beta) < 0.25 and not S.jOn
        and sp < (S.autoP and V_AUTO1 or V_AUTO)
    local tuckKey = Input.tuck
    local more = sound and ((calm and (S.dpGo > 0 or (tuckKey and sp < V_HOLD))) or S.autoP)
    S.dpMore = more
    -- (单板: the same control is a steady push along the board, the strokes' own average, eased on and off)
    local BRD = G.boardOn()
    if BRD then
        S.dp = 0
        S.bPush = damp(S.bPush or 0, more and 1 or 0, 8, dt)
        if more and S.dpGo > 0 then S.dpGo = max(0, S.dpGo - dt / DP_T) end
    elseif S.dp > 0 then
        local q0 = S.dp
        if q0 < DP_PLANT and not (sound and (calm or S.autoP)) then
            S.dp = max(0, q0 - 2 * dt / DP_T)      -- not planted and no longer possible: the hands come back
        else
            S.dp = q0 + dt / DP_T
            if q0 < DP_PLANT and S.dp >= DP_PLANT then push({ type = "pole" }) end
            if S.dp >= 1 then
                S.dp = more and (S.dp - 1 + 1e-4) or 0
                if more and S.dpGo > 0 then S.dpGo = S.dpGo - 1 end
            end
        end
    elseif more then
        S.dp = 1e-4
        if S.dpGo > 0 then S.dpGo = S.dpGo - 1 end
    end
    local aPole = 0
    if S.dp > DP_PLANT and S.dp < DP_END and contact and not BRD then
        local sq = sin(PI * (S.dp - DP_PLANT) / (DP_END - DP_PLANT))
        aPole = DP_DV * poleGain(sp) * 2 * sq * sq / ((DP_END - DP_PLANT) * DP_T)
    end
    if BRD and contact then aPole = S.bPush * DP_DV * poleGain(sp) / DP_T end
    S.tuckIn = damp(S.tuckIn, (tuckKey and S.dp == 0 and not (BRD and more) and S.crash <= 0) and 1 or 0, 5, dt)

    -- ---- legs: a damped spring along the snow's normal that can only push; a wind-up or a tuck lowers the stance
    local cn = (-(CHG_E * S.charge + TUCK_E * S.tuckIn) - e) * n[2]
    local N = 0
    if contact then
        -- (they give way faster than they push back: a landing is soaked up, not thrown back as a bounce)
        N = clamp(GRAV * n[2] + (cn > 0 and (K_LEG * cn + K3_LEG * cn * cn * cn) or K_LEG * cn) - (vn < 0 and C_LEG or C_REB) * vn, 0, N_MAX)
        -- a hard landing: press as hard as it takes to stop within the fold left (up to twice the usual limit)
        if vn < 0 then
            local a = vn * vn / (2 * max(0.02, (e - E_MIN - 0.03) * n[2]))
            N = max(N, min(N_HARD, (GRAV * n[2] + a) * smooth(1.5 * GRAV, 3 * GRAV, a)))
        end
        if nPop > 0 then N = max(N, GRAV * n[2]) + nPop end
    end
    -- (the load others read comes on and goes off over a few steps)
    S.load = clamp(N, S.load - 0.35 * N_SLEW * dt, S.load + N_SLEW * dt)
    -- the edges bite with the mean load of the last quarter second (never more than 2 g) and let go over a few steps
    S.bite = damp(S.bite, contact and min(N, 2 * GRAV) or 0, contact and BITE_K or 30, dt)

    -- ---- off the run. Nothing steers or pushes the skier back onto it (a design rule of the original): what keeps a
    -- skier near the run is the land (banks, hollows) and the deep unpacked snow off it, which drags (below)
    local eo = Course.rich and Course.offRun(p[1], p[3]) or (abs(p[1] - c.cx) - c.hw)
    S.off = eo
    -- (the lean asked for fades as the line swings round past across the slope (turning brake b: up to ~30 degrees
    -- uphill). The slope is the land's own, its fall line taken over 15 m so a bump does not swing it; where the land
    -- lies nearly level nothing fades. It acts on the player's steering only and never turns the skier anywhere)
    local uE, hd = u, 0
    do
        local H = Course.height
        local gx = H(p[1] - 15, p[3], 2) - H(p[1] + 15, p[3], 2)
        local gz = H(p[1], p[3] - 15, 2) - H(p[1], p[3] + 15, 2)
        local gl = sqrt(gx * gx + gz * gz)
        local w = smooth(0.06, 0.15, gl / 30)
        if sp > 1.5 and w > 0 then
            hd = atan(v[1], -v[3]) - atan(gx, -gz)
            hd = hd - TAU * floor(hd / TAU + 0.5)
            hd = hd * w
            if u * hd > 0 then uE = u * smooth(TB_H1, TB_H0, abs(hd)) end
        end
    end
    S.hdOff = hd

    -- the player leans; the lean is what turns the skis (tucked, the body cannot be thrown over as far)
    local gn = GRAV * n[2]
    -- ---- deep carve: down / S held WHILE steering drives the edges over (more angle, a tighter arc). The steering it
    -- waits for is remembered for half a second and the depth eased (edge to edge the keys pass through nothing)
    S.deepU = max(abs(u), (S.deepU or 0) * exp(-dt / 0.5))
    local deepT = 0
    if not S.air then deepT = clamp(-(Input.faT or 0), 0, 1) * smooth(0.15, 0.45, S.deepU) * smooth(3, 7, sp) end
    local deep0 = S.deep or 0
    local deep = damp(deep0, deepT, deepT > deep0 and 8 or 5, dt)
    S.deep = deep
    local cu = clamp(uE / 0.72 * (1 + 0.15 * deep), -1, 1)
    -- (turning brake b: across the hill the edges hold the skier against the slope too: gravity's pull across the line)
    local gHold = contact and max(0, sign(cu) * GRAV * ry) or 0
    -- (turning brake b: slow, the steering held over asks for an arc far tighter than a ski bends to, 10.5 m at 40 km/h
    -- down to 4 m at a crawl: the skis are swung and scraped round. A key (0.66, keys d) counts as held right over)
    local rMin = lerp(4, 10.5, max(smooth(4, 11, sp), 1 - smooth(0.45, 0.65, abs(u))))
    local phiMax = min(0.96 + 0.16 * deep, atan(max(sp, 2.5) ^ 2 / (rMin * (1 - 0.4 * deep) * gn) + gHold / gn)) * (1 - 0.3 * S.tuckIn)
    -- how much skid the player asks for, 0..1 (keys d): the weight forward while steering at all
    local skQ = smooth(0.15, 0.8, max(0, Input.faT or 0)) * smooth(0.2, 0.5, abs(u))
    local phiT = sign(cu) * abs(cu) ^ 1.2 * phiMax * ((S.air and S.airT > 0.14) and 0.3 or 1) * (1 - 0.28 * skQ * smooth(2.5, 6, sp))
    -- ---- fore/aft (fa b). fa: +1 on the shovels, -1 on the tails. ph: +1 at the top of a turn, -1 at the bottom.
    -- Shovels pressed: the tips bite (the body goes over quicker); held through the bottom the tails wash out into a
    -- braking skid. Tails pressed: the edges come up slower and the arc is wider; through the bottom the ski runs on
    -- out of the turn with less drag. Down held WHILE steering is the deep carve, not the tails (k below)
    local fa, ph, gripFA, turnFA, dragFA = 0, 0, 1, 1, 1
    if not S.air then
        fa = clamp(Input.faT or 0, -1, 1)
        S.fa = fa
        ph = clamp(-sign(S.lean) * hd / 0.55, -1, 1) * smooth(0.06, 0.22, abs(S.lean))
        local top, bot = max(ph, 0), max(-ph, 0)
        if fa > 0 then
            gripFA = 1 + fa * (0.25 * top - 0.55 * bot)
        else
            local k = max(0, -fa - deep)
            gripFA = 1 + k * (0.15 * bot - 0.35 * top); turnFA = 1 - 0.4 * k; dragFA = 1 - 0.6 * k * bot
        end
        -- (shovels pressed through the bottom of a turn swing the tails out by themselves)
        S.faKick = fa > 0 and fa * bot * smooth(0.1, 0.3, abs(S.lean)) * smooth(6, 12, sp) or 0
        S.faPh = ph; S.faGrip = gripFA
    else
        S.fa = 0; S.faPh = 0; S.faGrip = 1; S.faKick = 0
    end
    -- (feel b: the faster, the a little heavier the body is to throw over)
    local wn = (S.air and 5 or lerp(9.5, 7.5, smooth(14, 30, sp))) * (1 + 0.5 * fa)
    local zeta = 0.92
    S.leanV = S.leanV + (wn * wn * (phiT - S.lean) - 2 * zeta * wn * S.leanV) * dt
    S.lean = S.lean + S.leanV * dt
    -- (edge bite b: the edges after the body; off the snow they are the lean itself)
    if contact then
        local x = S.edge
        local eng = S.lean * x >= 0 and abs(S.lean) > abs(x)
        local tau = lerp(EB_T0, EB_T1, smooth(0.1, 1, S.powder)) * (eng and 1 or EB_REL)
        S.edge = S.lean + (x - S.lean) * exp(-dt / tau)
    else
        S.edge = S.lean
    end
    local eL = S.edge
    -- past the carve range the skis are pivoted across the line of travel: a skid that brakes. Only when asked for,
    -- swung as a leg moves them, never past straight across the hill, and only with speed to scrub (none under 9 km/h)
    local su = sign(u) * skQ * (1 - 0.8 * S.tuckIn) * smooth(2.5, 6, sp)
    -- (feel b: what the edges can hold, at most GRIP_B of the load (less in powder); asked for more, the skis wash out)
    local gripB = lerp(GRIP_B0, GRIP_B1, S.powder) * GRIP_K * gripFA * (1 + 0.35 * deep)
    -- (turning brake b: and no tighter than the ski's own arc, its sidecut radius times the cosine of the edge angle;
    -- sbrsc a: 14 m on the board too)
    local carveB = min(gripB, (sp * sp / (TB_RSC * max(0.3, cos(eL))) + gHold) / max(S.bite, 0.5 * GRAV))
    local exB = 0
    if contact and sp > 1 then exB = max(0, abs(tan(eL)) * lerp(1.0, 0.8, S.powder) / max(carveB, 0.05) - 1) * smooth(1, 3, sp) end
    S.wash = exB
    do
        local w = contact and BETA_W or 9
        local bMax = su * hd > 0 and max(0, PI / 2 - abs(hd)) or 9
        local bT = 0
        if contact then
            bT = clamp(su * TB_SK + sign(eL) * min(0.75, 0.6 * exB) * (1 - abs(su)) + sign(eL) * 0.35 * (S.faKick or 0) * (1 - abs(su)), -bMax, bMax)
        end
        S.betaV = S.betaV + (w * w * (bT - S.beta) - 2 * w * S.betaV) * dt
        S.beta = S.beta + S.betaV * dt
    end
    -- ---- moguls (mog c). gF: the rise just ahead of the boots of the part of each bump the legs take. Costs: the legs
    -- fold against the load (load x rise); a face that turns the skis up faster than a leg follows (MOG_TAU) is an
    -- inelastic blow, 1/2 mu v^2 dtheta^2, mu the share of the body struck (MOG_MU0 in rhythm, 1 stiff); in rhythm the
    -- legs pump the skis down the back of each bump. Rhythm (S.mogR): edge changes within MOG_WIN of a crest build it
    local mogA = 0
    if c.mog > 0.01 then
        local hl = hyp2or1(v[1], v[3])
        local hx, hz = v[1] / hl, v[3] / hl
        local gF = (dH(p[1] + hx * 0.35, p[3] + hz * 0.35) - dH(p[1] - hx * 0.15, p[3] - hz * 0.15)) / 0.5
        S.mogT = S.mogT + dt; S.mogF = S.mogF + dt; S.mogR = max(0, S.mogR - MOG_RD * dt)
        -- (a crest: the rise under the boots turning to a fall. An edge change waiting from just before it counts now)
        if gF > 0.04 * MOG_H / 0.92 then
            S.mogA = 1
        elseif S.mogA ~= 0 and gF <= 0 then
            S.mogA = 0
            if sp > 2 then
                if S.mogF < MOG_WIN then
                    S.mogR = S.mogR + 0.6 * (1 - S.mogR); S.mogF = 9; S.mogT = 9
                else
                    S.mogT = 0
                end
            end
        end
        S.mogG = gF
        -- (an edge change: the player's steering from one side to the other)
        local side = u > 0.2 and 1 or (u < -0.2 and -1 or 0)
        if side ~= 0 and side ~= S.mogS then
            if S.mogS ~= 0 then
                if S.mogT < MOG_WIN then S.mogR = S.mogR + 0.6 * (1 - S.mogR); S.mogT = 9 else S.mogF = 0 end
            end
            S.mogS = side
        end
        -- (out of time: a crest that waited in vain, or an edge change that no crest followed)
        if S.mogT >= MOG_WIN and S.mogT < 8 then S.mogR = S.mogR * 0.8; S.mogT = 9 end
        if S.mogF >= MOG_WIN and S.mogF < 8 then S.mogR = S.mogR * 0.75; S.mogF = 9 end
        local up = max(0, gF)
        if contact and sp > 1 then
            local ld = max(N, 0.6 * GRAV)
            S.mogL = up * ld
            local th = atan(up)
            local d = th - (S.mogTh or 0)
            local B0 = (S.mogBk or 0) * exp(-dt / MOG_TAU)
            local mu = lerp(1, MOG_MU0, S.mogR)
            local B = B0
            if d > 0 then B = B + d end
            S.mogTh = th; S.mogBk = B
            S.mogB = d > 0 and 0.5 * mu * sp * sp * (B * B - B0 * B0) / (sp * dt) or 0
            S.mogP = S.mogR * max(0, -gF) * ld
            mogA = S.mogL + S.mogB - S.mogP
        end
    else
        S.mogR = max(0, (S.mogR or 0) - MOG_RD * dt); S.mogG = 0
    end
    S.aMog = mogA
    local aLat, aTan = 0, aPole
    S.aReac = 0; S.aSkid = 0; S.aCarve = 0
    if contact then
        local grip = lerp(1.0, 0.8, S.powder)
        local sb, cb = sin(S.beta), cos(S.beta)
        local aC = S.bite * tan(eL) * grip * turnFA
        local aSk = (0.95 + 0.25 * S.powder) * S.bite * sat(abs(sb) / 0.34) * smooth(0.5, 3, sp)
        -- (feel b: the carve's own push is held to the grip; carve and skid together no more than 1.5 x the grip.
        -- The part of a skid that turns the skier fades as the carve's does)
        local aCb = clamp(aC, -carveB * S.bite, carveB * S.bite)
        local lim = gripB * 1.5 * S.bite
        local aReac = clamp(aCb + aSk * cb * sign(sb) * ((sb * hd > 0) and smooth(TB_H1, TB_H0, abs(hd)) or 1), -lim, lim)
        -- the snow's friction (feel b): stickier at a crawl, pressing on the whole load the edges carry; deep powder
        -- ploughed as deep as the skis ride in it (Tracks.deep), more with the skis thrown across. (mog c: the old flat
        -- mogul friction MOG_MU * Course.bumps is not used, so it is not evaluated)
        local lowV = sat(sp / 0.6)
        local mu = lerp(MU_B0, MU_B1, S.powder) * (1 + 1.5 * exp(-sp / 1.5))
        local Nf = sqrt(N * N + aReac * aReac)
        local soft = PDV * S.powder * S.powder
        local dT = soft * smooth(0.05, 0.14, soft) * clamp(0.55 + 0.45 * S.load / GRAV, 0.7, 1.4) * lerp(1, 0.45, smooth(6, 18, sp))
        local pd0 = S.pdep or 0
        S.pdep = damp(pd0, dT, dT > pd0 and 5 or 1.7, dt)
        local plow = PLOW_K * S.pdep * (1 + abs(sb))
        aLat = aReac
        local aDr = (aSk * abs(sb) + (0.05 * abs(aCb) + mu * Nf) * dragFA + plow + mogA) * lowV
        aTan = aTan - aDr; S.aDrag = aDr
        S.aReac = aReac; S.aSkid = aSk; S.aCarve = aC
        if S.crash > 0 then aTan = aTan - 2.5 * lowV end
        -- (it slows, never stops: off the run the skier still gathers speed down any real slope, only less of it.
        -- Deep, unpacked snow, wind-packed and firmer about a ridge; 0.5: the richer mountain)
        if eo > 0 then
            aTan = aTan - 0.5 * (0.3 + 0.0022 * sp * sp) * sat(eo / 16) * (1 - 0.5 * max(c.ridge, sat((c.rtail - 0.74) / 0.26))) * sat(sp / 6)
        end
        if S.owe > 0 then
            local d = min(S.owe, 16 * dt, sp)
            aTan = aTan - d / dt; S.owe = S.owe - d
        end
    end
    -- the air drags on the whole of the speed (in flight too); a tuck halves it, the player's own counting for more
    local sp3 = sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3])
    local kd = lerp(0.0036, 0.0021, max(0.55 * S.tuck, S.tuckIn)) * sp3
    local ax = n[1] * N + rx * aLat + tx * aTan - kd * v[1]
    local ay = -GRAV + n[2] * N + ry * aLat + ty * aTan - kd * v[2]
    local az = n[3] * N + rz * aLat + tz * aTan - kd * v[3]
    -- never stall: a gentle push down the fall line (turning brake b: not while a turn is held)
    if contact and sp < 2.5 and not (abs(u) > 0.3) then
        local k = 1.6 * (1 - sp / 2.5)
        ax = ax + fx * k; ay = ay + fy * k; az = az + fz * k
    end
    v[1] = v[1] + ax * dt; v[2] = v[2] + ay * dt; v[3] = v[3] + az * dt
    p[1] = p[1] + v[1] * dt; p[2] = p[2] + v[2] * dt; p[3] = p[3] + v[3] * dt
    -- trees: brushing the branches slows a little and shakes snow loose, hitting a trunk throws the skier off line
    S.brush = max(0, S.brush - dt * 3); S.crash = max(0, S.crash - dt)
    -- boulders: riding onto one is the low swell the body is told of (Course.rockCap); where the rock stands up as a
    -- wall the skier is stopped by it as by a trunk, or turned along its flank by a glancing touch. Never thrown up
    if e < 2 and Course.rockHit(p[1], p[3], rk) then
        local nx, nz = rk.nx, rk.nz
        local vd = v[1] * nx + v[3] * nz
        p[1] = rk.x + nx * 0.02; p[3] = rk.z + nz * 0.02
        if vd < 0 then
            local imp = -vd
            local head = imp / hyp2or1(v[1], v[3])          -- 1 straight at it, small for a glance
            v[1] = v[1] - (1 + 0.2 * head) * vd * nx; v[3] = v[3] - (1 + 0.2 * head) * vd * nz
            local k = 1 - 0.55 * smooth(0.25, 0.8, head)
            v[1] = v[1] * k; v[3] = v[3] * k
            if imp > 6 and head > 0.45 then
                if S.crash <= 0.2 then push({ type = "crash", v = imp, x = rk.x, z = rk.z, h = rk.h, r = 1 }) end
                S.crash = 0.9; S.leanV = S.leanV + (rx * nx + rz * nz) * 4
            end
        end
    end
    Course.nearTree(p[1], p[3], tn)
    if tn.ok and e < 2.5 then
        local trunk = 0.14 + tn.h * 0.012
        local d = tn.d
        if d < trunk + 0.30 and not tn.soft then
            local nx, nz = p[1] - tn.x, p[3] - tn.z
            local l = hyp2or1(nx, nz)
            nx, nz = nx / l, nz / l
            local vd = v[1] * nx + v[3] * nz
            if vd < 0 then v[1] = v[1] - 1.5 * vd * nx; v[3] = v[3] - 1.5 * vd * nz end
            local imp = max(0, -vd)
            v[1] = v[1] * 0.45; v[3] = v[3] * 0.45
            p[1] = tn.x + nx * (trunk + 0.31); p[3] = tn.z + nz * (trunk + 0.31)
            -- (brought to a stop against it, the skier shuffles round it on the side the slope goes)
            if sqrt(v[1] * v[1] + v[3] * v[3]) < 3 then
                local ux, uz = -nz, nx
                if ux * fx + uz * fz < 0 then ux, uz = -ux, -uz end
                v[1] = v[1] + ux * 1.5; v[3] = v[3] + uz * 1.5
            end
            if S.crash <= 0.2 then push({ type = "crash", v = imp, x = tn.x, z = tn.z, h = tn.h, r = tn.r }) end
            S.crash = 0.9; S.leanV = S.leanV + (rx * nx + rz * nz) * 4
        elseif d < tn.h * 0.20 and sp > 3 then
            if S.brush <= 0 then
                push({ type = "brush", x = tn.x, z = tn.z, h = tn.h, r = tn.r }); S.rusT = 0
            else
                -- (tpass b: for as long as the body is among the boughs they go on rustling and shedding snow, a little
                -- more often the faster it goes through them)
                S.rusT = (S.rusT or 0) + dt
                if S.rusT > lerp(0.3, 0.16, sat(sp / 16)) then
                    S.rusT = 0
                    push({ type = "rustle", x = tn.x, z = tn.z, h = tn.h, r = tn.r, d = d / (tn.h * 0.20), v = sp })
                end
            end
            S.brush = 1
            local k = 1 - 0.28 * dt
            v[1] = v[1] * k; v[3] = v[3] * k
            -- the boughs give, but only so far: inside half their reach they shoulder the skier back out
            local soft = tn.h * 0.115
            if d < soft then
                local nx, nz = p[1] - tn.x, p[3] - tn.z
                local l = hyp2or1(nx, nz)
                nx, nz = nx / l, nz / l
                local pu = (soft - d) * min(1, 16 * dt)
                p[1] = p[1] + nx * pu; p[3] = p[3] + nz * pu
                -- ...and off to one side: the speed carrying the skier into the tree is turned along its flank, not lost
                local vd = v[1] * nx + v[3] * nz
                if vd < 0 then
                    local kk = min(1, 12 * dt)
                    local h0 = sqrt(v[1] * v[1] + v[3] * v[3])
                    local ux, uz = -nz, nx
                    if v[1] * ux + v[3] * uz < 0 then ux, uz = -ux, -uz end
                    v[1] = v[1] - vd * (nx + 0.75 * ux) * kk; v[3] = v[3] - vd * (nz + 0.75 * uz) * kk
                    local h1 = sqrt(v[1] * v[1] + v[3] * v[3])
                    if h1 > h0 then v[1] = v[1] * (h0 / h1); v[3] = v[3] * (h0 / h1) end     -- (turned, never sped up)
                end
            end
        end
    end
end
G.step = step

-- ---------------------------------------------------------------- start (L1625-L1635)

--- Push off: a couple of skating strides' worth of speed straight down the fall line, then up to three double-pole
--- strokes (S.dpGo). Sets G.mode = 'run'. o.stand (board only): stand across the slope and wait for the player.
---@param o table|nil { stand = boolean }
function G.start(o)
    G.mode = "run"; G.runT = 0
    if G.boardOn() and o and o.stand then
        S.sbStand = 1; S.v[1], S.v[2], S.v[3] = 0, 0, 0; S.beta = -PI / 2; S.betaV = 0; S.lean = SB_SL; S.leanV = 0; S.dpGo = 0
        return
    end
    if S.sbStand and S.sbStand ~= 0 then S.sbStand = 0; S.beta = 0; S.betaV = 0; S.lean = 0; S.leanV = 0 end
    local n = S.n
    local fx, fy, fz = n[1] * n[2], n[2] * n[2] - 1, n[3] * n[2]
    local fl = hyp3or1(fx, fy, fz)
    if S.speed < 6 then
        if S.speed < 1.2 then S.v[1] = fx / fl * 1.2; S.v[2] = fy / fl * 1.2; S.v[3] = fz / fl * 1.2 end
        S.dpGo = 3      -- (the poles do the rest: up to three double-pole strokes, see step)
    end
    -- (the original also sets cam.launch = 2.2 when S.dp === undefined, which never happens: still() defines S.dp)
    push({ type = "push" })
end

return G
