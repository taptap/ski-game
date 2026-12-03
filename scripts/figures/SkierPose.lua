-- The skier figure, each frame: the game's pose in, the 28 bones out. Port of Cold Smoke's src/08_skier.js
-- Skier.update (L1327-1431) with its helpers: the reset rules (a new pose object, a new place or a gap in time keeps
-- nothing), 'hold' (the menu's pause: the last pose is only placed again), flow() (the one input smoothing, 26 rad/s
-- critically damped: motion rule 4), standing at ease on the title page (ease: breath, weight shifts, looks, a pole
-- lifted), the trunk's readings of the crouch (sec.ct / cf), the pole plants and the double-pole tips kept in the world,
-- LabMo, the ground solver, solve(), the jacket's hem (cloth), and skinMats (helper bones half way between their
-- neighbours, the tail of the jacket, the breath in the chest). On the snowboard (G.boardOn(), the 'ride' setting) the
-- board's own solver poses the same bones (figures/BoardSolve.lua, 08a_board.js solve2): LabMo is not run, the ground
-- solver lays one bar under the board, and sec carries the snow under a point (sec.snowY) and gravity (sec.gDn).
--
-- Once: SkierPose.install(G) (the hooks below). Per frame, in 99_main.js tick() order: Input.update(real dt), G.update(game
-- dt) (physics, flight, updatePose - whose tipClear reads the figure of the frame before - and the cameras, which read
-- the figure as last drawn and solve this frame's pose statelessly through G.skierSolve), the floating origin updated,
-- then
--   SkierPose.update(G.root, G.pose, origin, now)    origin {x,y,z}: the render origin (the world's floating origin,
--                                                    absolute original coordinates; nil = {0,0,0}); now: the game
--                                                    clock (App.t: game time, slow motion included)
-- and then whatever draws or reads the figure this frame (bone nodes, headlamp, spray, motion blur).
-- Output: SkierPose.world (see below). Coordinates are the original's; matrices 1-based column-major 16-arrays.
--   world.J        joints in the figure's own frame (x right, y = snow normal, z backward; origin on the snow)
--   world.F        the 19 primary bone frames, figure space (index bone + 1, SkierDefs.B)
--   world.M        the 28 skin matrices (bone pose x inverse bind), figure space
--   world.N        the 28 bone NODE frames, figure space: M[i] x Bind[i] (Bind = the bind frame for frame bones, the
--                  translation to the pivot for helper bones: assets/Data/Figures/skier_bones.json). The view writes
--                  node = S N S (S = diag(1,1,-1)); the chest's N carries the breath as a scale.
--   world.root     figure -> render space (render = world - origin), world.X / Y / Z the figure's axes in the world
--   world.seg      {{tail, tip} left ski, right ski, {fist, tip} left pole, right pole} in render space
--   world.tipL / tipR / planted   pole tips in the world (absolute), and whether the snow has both (1) or not
--   world.hb, world.origin, world.clothWind {x,y,z,amp}, world.hem {back, side}, world.cloth {elbowL, elbowR, kneeL, kneeR}
-- Hooks installed on the Game table (SkierPose.install(G)): G.skierWorld, G.skierSolve, G.skierDrawnHead, G.skierPelvis.

local D = require("figures.SkierDefs")
local M3 = require("figures.Math3")
local Ease = require("figures.Ease")
local SS = require("figures.SkierSolve")
local LabMo = require("figures.LabMo")
local GS = require("figures.GroundSolver")
local BS = require("figures.BoardSolve")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local G = require("core.Game")

local sqrt, abs, sin, cos, exp, atan, min, max = math.sqrt, math.abs, math.sin, math.cos, math.exp, math.atan, math.min, math.max
local PI = math.pi
local hyp3, norm3 = M3.hyp3, M3.norm3
local clamp, sat, lerp, smooth, smoother, sign = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.smoother, MU.sign
-- (exact NaN tests: this VM's `x ~= x` is false for a NaN, docs/port/verify-nan.md)
local isnan, truthy = MU.isnan, MU.truthy
local vnoise1 = MU.vnoise1
local spr = Ease.spr
local B, LEN, DP, P0 = D.B, D.LEN, D.DP, D.P0

local SP = {}

-- ---------------------------------------------------------------- the bind pose (solve(P0), PROPB) and its inverses
local function copyP0()
    local o = {}
    for k, v in pairs(P0) do
        if type(v) == "table" then o[k] = { v[1], v[2], v[3] } else o[k] = v end
    end
    return o
end
local bind = SS.newResult()
SS.solve(copyP0(), nil, bind)
local invBind = {}
for _, i in ipairs(D.PRIMARY) do invBind[i + 1] = M3.invert(M3.newMat(), bind.F[i + 1]) end
local seatC = { M3.tp(bind.F[B.pelvis + 1], D.SEATC[1], D.SEATC[2], D.SEATC[3]) }
SP.bind = bind
SP.seatC = seatC
-- each bone's bind matrix as the mesh has it (frame bones: the bind frame; helpers: a translation to the pivot)
local BINDM = {}
do
    local function tr(p) local m = M3.newMat(); m[13], m[14], m[15] = p[1], p[2], p[3]; return m end
    for _, i in ipairs(D.PRIMARY) do BINDM[i + 1] = bind.F[i + 1] end
    local bj = bind.J
    BINDM[B.kneeL + 1], BINDM[B.kneeR + 1] = tr(bj.kneeL), tr(bj.kneeR)
    BINDM[B.elbowL + 1], BINDM[B.elbowR + 1] = tr(bj.elbowL), tr(bj.elbowR)
    BINDM[B.seatL + 1], BINDM[B.seatR + 1] = tr(bj.hipL), tr(bj.hipR)
    BINDM[B.shL + 1], BINDM[B.shR + 1] = tr(bj.shL), tr(bj.shR)
    BINDM[B.tail + 1] = tr(seatC)
end
SP.BINDM = BINDM

-- ---------------------------------------------------------------- state (08_skier.js L1231 st, L1240 idle)
local CLO_H = D.CLOTH_B[3]     -- clo.h: how freely the hem moves (cloth 'b')
local HEMP = D.HEMP

local function newSec()
    return { ct = 0, cf = 0, roll = 0, yaw = 0, hand = { 0, 0, 0 }, head = 0, drop = 0, dp = nil, pl = {}, idle = nil,
        pf = { { n = 0 }, { n = 0 } }, pfN = 0, pfDt = 0, lab = nil, gnd = nil, latA = nil, vb = 0, vs = 0, dpc = 0 }
end

local st, idle, fl, cur
local cw = { 0, 0, 1, 0 }          -- world-space cloth wind dir xyz + amplitude
local clo = { p = { 0, 0, 0, 0 }, q = { 0, 0, 1, 1 } }

local function reset()
    st = { t = 0, pose = nil, root = nil, pos = { 0, 0, 0 }, lean = { 0, 0 }, cf = { 0, 0 }, crouch = { 0, 0 }, f0 = 0, dp = nil, dpc = 0,
        pp = {}, pq = { 0, 0 }, hm = { p = { 0, 0 }, r = { 0, 0 }, v = nil, o = { 0, 0 } }, sec = newSec(), lastS = nil }
    idle = { w = { 0, 0 }, t = 0, W = nil, base = { { 0, 0 }, { 0, 0 } }, breath = 1.2, vapour = 1, ph = 0.30, per = 3.7, fl = 0, puff = 0,
        sh = { 0, 0 }, shT = 0, shN = 6, hy = { 0, 0 }, hp = { 0, 0 }, ty = { 0, 0 }, gy = 0, gp = 0, gN = 2.4, gH = 0, gS = 1, n = 0,
        u = { 0, 0 }, rk = -1, rq = 0, rN = 10, rS = 0, rA = { 0, 0, 0 }, rB = { 0, 0, 0 }, rnd = MU.RNG(4127),
        Wb = { { 0, 0, 0 }, { 0, 0, 0 } },
        sec = { rest = 0, T = { { 0, 0 }, { 0, 0 } }, u = { 0, 0 }, up = 0, br = 0, sh = 0, hy = 0, hp = 0, ty = 0, sx = 0 } }
    fl = {}
    cur = copyP0()
    cw[1], cw[2], cw[3], cw[4] = 0, 0, 1, 0
end
reset()
SP.reset = reset
SP.idle = function() return idle end
SP.sec = function() return st.sec end

--- Hooks: breath(now, at {x,y,z}, vel {x,y,z}, amount): puffs of vapour from the mouth at ease (Spray.breath; at and
--- vel are reused buffers, absolute world coordinates). A no-op by default rather than nil: the original game always
--- has Spray.breath, and the puffs' timing draws from the at-ease RNG, so with no hook the weight shifts and looks of
--- the title page would come at other times than the original's. cityAz: the city's azimuth for the title page's look
--- (Vista.cityAz; nil = the original's 0.14).
SP.breath = function() end
SP.cityAz = nil

local res = SS.newResult()           -- the drawn figure's solve
local resB = BS.newResult()          -- the drawn figure's solve on the snowboard
local resIdle = SS.newResult()       -- standing at ease: where the hands rest (finds where the poles are set down)
local secIdle = { ct = 0, cf = 0, roll = 0, yaw = 0, hand = { 0, 0, 0 }, head = 0, drop = 0, idle = nil }

-- the figure's frame this frame (X right, Y snow normal, Z backward) and its root position
local fX, fY, fZ = { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 }
local rpx, rpy, rpz = 0, 0, 0
--- the figure's frame -> the world (absolute), as scalars
local function toW(x, y, z)
    return rpx + fX[1] * x + fY[1] * y + fZ[1] * z, rpy + fX[2] * x + fY[2] * y + fZ[2] * z, rpz + fX[3] * x + fY[3] * y + fZ[3] * z
end
SP.toW = toW
--- the snow under a point of the figure's frame, as a height in that frame (08_skier.js L1396, sec.snowY)
local function snowY(x, y, z)
    local wx, wy, wz = toW(x, y, z)
    return y + (Course.height(wx, wz, 0.5) - wy) / max(fY[2], 0.3)
end

-- ---------------------------------------------------------------- flow(): the one input smoothing (L1313-1326)
local FLOW = D.FLOW
local FAK = { armL = { "armL0", "armL1", "armL2" }, armR = { "armR0", "armR1", "armR2" } }
local function go(key, x, w, dt)
    local q = fl[key]
    if not (dt > 0) or not q or isnan(x) then
        if q then q[1] = x; q[2] = 0 else fl[key] = { x, 0 } end
        return x
    end
    local e = exp(-w * dt)
    local d = q[1] - x
    local b = (q[2] + w * d) * dt
    q[1] = x + (d + b) * e
    q[2] = (q[2] - w * b) * e
    return q[1]
end
local function flow(p, dt)
    for i = 1, #FLOW do
        local k = FLOW[i]
        local v = p[k]
        if type(v) == "number" then p[k] = go(k, v, k == "crouch" and 26 + 30 * sat(p.cfast or 0) or 26, dt) end
    end
    -- (the stroke's phase too, where it turns back: the hands slow and come back, they do not bounce)
    do
        local d = type(p.dp) == "number" and p.dp or 0
        local q = fl.dp
        if not (dt > 0) or not q then
            if q then q[1], q[2], q[3] = d, 0, d else fl.dp = { d, 0, d } end
        elseif d > q[3] or (d == q[3] and abs(q[1] - d) < 1e-4) or d < q[3] - 0.5 or (d <= 0 and q[3] > 0.5) or (d <= 0 and q[1] <= 1e-3) then
            q[2] = (d >= q[3] and d - q[3] < 0.5) and (d - q[3]) / dt or 0
            q[1] = d; q[3] = d
        else
            q[3] = d
            p.dp = max(0, go("dp", d, 26, dt))
        end
    end
    for k, keys in pairs(FAK) do
        local a = p[k]
        if a then a[1], a[2], a[3] = go(keys[1], a[1], 26, dt), go(keys[2], a[2], 26, dt), go(keys[3], a[3], 26, dt) end
    end
end
-- (pairs over FAK: the order of the two arms does not matter, they do not share state)

-- ---------------------------------------------------------------- standing at ease (ease, L1242-1295)
local function idleUp(I)
    I.W = nil; I.rk = -1; I.u[1] = 0; I.u[2] = 0
    if I.rN < 8 then I.rN = 8 end
end

-- what the pose asked for before standing at ease took it over this frame (put() blends from it)
local PB = { br = 0, c0 = 0, s0 = 0, aL1 = 0, aL2 = 0, aL3 = 0, aR1 = 0, aR2 = 0, aR3 = 0 }

-- at ease (k: how far, a: with the life in it or without): taller on the legs and more upright, the head down toward
-- the run, the hands lower and nearer the hips, on the grips of poles that stand in the snow; never quite still
local function put(k, a)
    local I, e = idle, idle.sec
    cur.crouch = lerp(PB.c0, 0.13, k); cur.swing = PB.s0 * (1 - k)
    local L, R = cur.armL, cur.armR
    L[1], L[2], L[3] = PB.aL1 - 0.02 * k, PB.aL2 + (0.03 * a * I.u[1] - 0.05) * k, PB.aL3 + 0.16 * k
    R[1], R[2], R[3] = PB.aR1 + 0.02 * k, PB.aR2 + (0.03 * a * I.u[2] - 0.05) * k, PB.aR3 + 0.16 * k
    e.up = (-0.12 + a * 0.006 * vnoise1(I.t * 0.19, 12)) * k; e.sx = a * 0.006 * vnoise1(I.t * 0.23, 11) * k
    e.br = a * I.breath * PB.br * k; e.sh = a * I.sh[1] * k
    e.hy = a * I.hy[1] * k; e.hp = (0.13 + a * I.hp[1]) * k; e.ty = a * I.ty[1] * k
    e.u[1] = a * I.u[1]; e.u[2] = a * I.u[2]
end

local function ease(root, pose, cut, dt)
    local I, e, r = idle, idle.sec, idle.rnd
    local on = root == G.root and pose == G.pose and G.mode == "title"
    if cut then
        I.w[1] = on and 1 or 0; I.w[2] = 0
        idleUp(I)
        I.sh[2] = 0; I.hy[2] = 0; I.hp[2] = 0; I.ty[2] = 0
    elseif dt > 0 then
        spr(I.w, on and 1 or 0, 7, 1, dt)
    end
    local w = I.w[1] > 0.9995 and 1 or (I.w[1] < 5e-4 and 0 or I.w[1])
    if not (w > 0) then idleUp(I); I.fl = 0; return nil end
    if dt > 0 then
        if on then
            I.t = I.t + dt
            -- a breath: in over a second and a half, out over nearly two, a pause
            I.ph = I.ph + dt / I.per
            if I.ph >= 1 then I.ph = I.ph - 1; I.per = 3.4 + 0.7 * r() end
            -- the weight moved every seven to fifteen seconds
            I.shN = I.shN - dt
            if I.shN <= 0 then
                I.shN = 7 + 8 * r()
                if truthy(I.shT) then
                    local q = r()
                    if q < 0.4 then I.shT = 0 else I.shT = -sign(I.shT) * (0.7 + 0.3 * r()) end
                else
                    local s = r() < 0.5 and -1 or 1
                    I.shT = s * (0.7 + 0.3 * r())
                end
            end
            -- a look away: out at the city, across the valley, now and then down at the skis
            if I.gH > 0 then
                I.gH = I.gH - dt
                if I.gH <= 0 then I.gy = 0; I.gp = 0; I.gN = 5 + 6 * r() end
            else
                I.gN = I.gN - dt
                if I.gN <= 0 then
                    local n0 = I.n
                    I.n = I.n + 1
                    local q = n0 ~= 0 and r() or 0
                    local az = (SP.cityAz or 0.14) - atan(root.fwd[1], -root.fwd[3])
                    if q < 0.45 then
                        I.gy = clamp(atan(sin(az), cos(az)) + 0.22 * (r() - 0.2), -0.9, 0.9); I.gp = -0.16
                    elseif q < 0.86 then
                        I.gS = -I.gS; I.gy = I.gS * (0.45 + 0.3 * r()); I.gp = -0.13
                    else
                        I.gy = 0.12 * (r() - 0.5); I.gp = 0.22
                    end
                    I.gH = (q < 0.86 and 1.8 or 1.2) + 1.6 * r()
                end
            end
            -- a pole lifted and set down again, a hand's breadth from where it stood
            if I.rk < 0 then
                I.rN = I.rN - dt
                if I.rN <= 0 and I.W then
                    local k
                    if I.sh[1] > 0.2 then k = 0 elseif I.sh[1] < -0.2 then k = 1 else I.rS = 1 - I.rS; k = I.rS end
                    I.rk = k
                    local b = I.base[k + 1]
                    I.rq = 0
                    local Wk = I.W[k + 1]
                    I.rA[1], I.rA[2], I.rA[3] = Wk[1], Wk[2], Wk[3]
                    local x = b[1] + 0.06 * (r() - 0.5)
                    local z = b[2] + 0.08 * (r() - 0.5)
                    I.rB[1], I.rB[2], I.rB[3] = toW(x, DP.TIPY, z)
                end
            else
                local k = I.rk
                I.rq = I.rq + dt / 1.15
                local q = min(I.rq, 1)
                local sn = sin(PI * q)
                I.u[k + 1] = sn * sn
                local s = smooth(0.12, 0.88, q)
                local Wk, A, Bq = I.W[k + 1], I.rA, I.rB
                Wk[1], Wk[2], Wk[3] = A[1] + (Bq[1] - A[1]) * s, A[2] + (Bq[2] - A[2]) * s, A[3] + (Bq[3] - A[3]) * s
                if q >= 1 then I.rk = -1; I.rN = 13 + 12 * r() end
            end
        else
            I.shT = 0; I.gy = 0; I.gp = 0
        end
        spr(I.sh, I.shT, 2.3, 1, dt); spr(I.hy, I.gy, 5.2, 1, dt); spr(I.hp, I.gp, 4.6, 1, dt); spr(I.ty, I.gy * 0.17, 3.1, 1, dt)
    end
    -- (fl: the air going out, strongest as the breath is let go)
    local ph = I.ph
    PB.br = ph < 0.42 and smoother(0, 0.40, ph) or 1 - smoother(0.44, 0.92, ph)
    PB.c0, PB.s0 = cur.crouch, cur.swing
    PB.aL1, PB.aL2, PB.aL3 = cur.armL[1], cur.armL[2], cur.armL[3]
    PB.aR1, PB.aR2, PB.aR3 = cur.armR[1], cur.armR[2], cur.armR[3]
    I.fl = on and smooth(0.44, 0.49, ph) * (1 - smooth(0.52, 0.72, ph)) or 0
    -- (set down in another place without a cut: the poles are not left standing where the old snow was)
    if I.W and on then
        for k = 1, 2 do
            local Wk = I.W[k]
            local dx, dy, dz = Wk[1] - root.pos[1], Wk[2] - root.pos[2], Wk[3] - root.pos[3]
            if M3.hyp2(dx * fX[1] + dy * fX[2] + dz * fX[3] - I.base[k][1], dx * fZ[1] + dy * fZ[2] + dz * fZ[3] - I.base[k][2]) > 0.08 then
                idleUp(I); break
            end
        end
    end
    -- where the poles are set down: beside the boots, out from under the hands and a little behind them
    if not I.W then
        put(1, 0); e.rest = 0
        secIdle.idle = e
        local s = SS.solve(cur, secIdle, resIdle)
        I.W = I.Wb
        for k = 0, 1 do
            local g = k == 1 and s.J.gripR or s.J.gripL
            local d = sqrt(max(LEN.pole * LEN.pole - (g[2] - DP.TIPY) ^ 2, 0.02))
            local b = I.base[k + 1]
            b[1], b[2] = g[1] + (k == 1 and 0.55 or -0.55) * d, g[3] + 0.835 * d
            local Wk = I.W[k + 1]
            Wk[1], Wk[2], Wk[3] = toW(b[1], DP.TIPY, b[2])
        end
    end
    -- (and only as far as the pose is one to stand in)
    local k = w * (1 - sat(cur.tuck * 3)) * (1 - sat(cur.air * 3)) * (1 - smooth(0.04, 0.2, abs(cur.lean))) * (1 - sat((cur.grabL or 0) + (cur.grabR or 0)))
    put(k, 1); e.rest = k; I.fl = I.fl * k
    for j = 1, 2 do
        local Wk = I.W[j]
        local dx, dy, dz = Wk[1] - root.pos[1], Wk[2] - root.pos[2], Wk[3] - root.pos[3]
        e.T[j][1] = dx * fX[1] + dy * fX[2] + dz * fX[3]
        e.T[j][2] = dx * fZ[1] + dy * fZ[2] + dz * fZ[3]
    end
    return e
end

-- ---------------------------------------------------------------- skin: the bind -> pose matrix of every bone (L617-653)
local Mx = {}
for i = 1, D.NB do Mx[i] = M3.newMat() end
local tmpA, tmpB, tmpC = M3.newMat(), M3.newMat(), M3.newMat()
local HEMR = M3.newMat()

-- a helper bone: turned t of the way from a's turn to b's (t nil: half way), about the joint (pb bind, pp now)
local function half(M, i, a, b, pbx, pby, pbz, ppx, ppy, ppz, t)
    local ax, ay, az, aw = M3.quat(M[a + 1])
    local bx, by, bz, bw = M3.quat(M[b + 1])
    local sg = (ax * bx + ay * by + az * bz + aw * bw) < 0 and -1 or 1
    local ka = t == nil and 1 or 1 - t
    local kb = sg * (t == nil and 1 or t)
    local x, y, z, w = ka * ax + kb * bx, ka * ay + kb * by, ka * az + kb * bz, ka * aw + kb * bw
    local l = M3.hyp4(x, y, z, w)
    if l == 0 or isnan(l) then l = 1 end
    x = x / l; y = y / l; z = z / l; w = w / l
    local m = M[i + 1]
    m[1], m[2], m[3], m[4] = 1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y), 0
    m[5], m[6], m[7], m[8] = 2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x), 0
    m[9], m[10], m[11], m[12] = 2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y), 0
    m[13] = ppx - (m[1] * pbx + m[5] * pby + m[9] * pbz)
    m[14] = ppy - (m[2] * pbx + m[6] * pby + m[10] * pbz)
    m[15] = ppz - (m[3] * pbx + m[7] * pby + m[11] * pbz)
    m[16] = 1
end

-- the helper bones made half way between two bones about a joint: {helper, a, b, joint}, in the original's order
local HALVES = {
    { B.kneeL, B.thighL, B.shinL, "kneeL" }, { B.kneeR, B.thighR, B.shinR, "kneeR" },
    { B.elbowL, B.uarmL, B.farmL, "elbowL" }, { B.elbowR, B.uarmR, B.farmR, "elbowR" },
    { B.seatL, B.pelvis, B.thighL, "hipL" }, { B.seatR, B.pelvis, B.thighR, "hipR" },
    { B.shL, B.chest, B.uarmL, "shL" }, { B.shR, B.chest, B.uarmR, "shR" },
}

--- skinMats(s, hem): the 28 skin matrices into M (shared table, returned)
local function skinMats(s, hem, M)
    M = M or Mx
    local F, bj, j = s.F, bind.J, s.J
    for _, i in ipairs(D.PRIMARY) do M3.mul(M[i + 1], F[i + 1], invBind[i + 1]) end
    for q = 1, #HALVES do
        local h = HALVES[q]
        local p0, p1 = bj[h[4]], j[h[4]]
        half(M, h[1], h[2], h[3], p0[1], p0[2], p0[3], p1[1], p1[2], p1[3])
    end
    -- (the back of the jacket: turned about the middle of the seat, by more than the trunk)
    do
        local px, py, pz = M3.tp(F[B.pelvis + 1], D.SEATC[1], D.SEATC[2], D.SEATC[3])
        half(M, B.tail, B.pelvis, B.spine, seatC[1], seatC[2], seatC[3], px, py, pz, 1.4)
    end
    -- (and it is cloth: the back hem swings out from the seat and to the sides about the small of the back)
    if hem and (truthy(hem[1]) or truthy(hem[2])) then
        local a, b = -hem[1], hem[2]
        local ca, sa, cb, sb = cos(a), sin(a), cos(b), sin(b)
        local pv = HEMP
        local A = tmpA
        A[1], A[2], A[3], A[4], A[5], A[6], A[7], A[8] = 1, 0, 0, 0, 0, ca, sa, 0
        A[9], A[10], A[11], A[12], A[13], A[14], A[15], A[16] = 0, -sa, ca, 0, 0, 0, 0, 1
        local Bm = tmpB
        Bm[1], Bm[2], Bm[3], Bm[4], Bm[5], Bm[6], Bm[7], Bm[8] = cb, sb, 0, 0, -sb, cb, 0, 0
        Bm[9], Bm[10], Bm[11], Bm[12], Bm[13], Bm[14], Bm[15], Bm[16] = 0, 0, 1, 0, 0, 0, 0, 1
        local R = M3.mul(HEMR, A, Bm)
        R[13] = pv[1] - (R[1] * pv[1] + R[5] * pv[2] + R[9] * pv[3])
        R[14] = pv[2] - (R[2] * pv[1] + R[6] * pv[2] + R[10] * pv[3])
        R[15] = pv[3] - (R[3] * pv[1] + R[7] * pv[2] + R[11] * pv[3])
        M3.mul(tmpC, R, invBind[B.pelvis + 1])          -- R x invBind[pelvis]
        M3.mul(tmpA, bind.F[B.pelvis + 1], tmpC)         -- bind.F[pelvis] x (R x invBind)
        M3.copyMat(tmpB, M[B.tail + 1])
        M3.mul(M[B.tail + 1], tmpB, tmpA)
    end
    -- (a breath drawn: the ribs open, more from front to back than across)
    local br = s.br
    if truthy(br) then
        local Sc = tmpA
        Sc[1], Sc[2], Sc[3], Sc[4], Sc[5], Sc[6], Sc[7], Sc[8] = 1 + 0.018 * br, 0, 0, 0, 0, 1, 0, 0
        Sc[9], Sc[10], Sc[11], Sc[12], Sc[13], Sc[14], Sc[15], Sc[16] = 0, 0, 1 + 0.035 * br, 0, 0, 0, 0, 1
        M3.mul(tmpB, F[B.chest + 1], Sc)
        M3.mul(M[B.chest + 1], tmpB, invBind[B.chest + 1])
    end
    return M
end
SP.skinMats = skinMats

-- ---------------------------------------------------------------- the world (what the rest of the game reads)
local world = { J = nil, F = nil, M = Mx, N = {}, root = M3.newMat(), X = fX, Y = fY, Z = fZ, hb = nil, seg = nil, tipL = { 0, 0, 0 },
    tipR = { 0, 0, 0 }, planted = 0, origin = { 0, 0, 0 }, clothWind = cw, hem = nil, cloth = clo.p }
for i = 1, D.NB do world.N[i] = M3.newMat() end
local segBuf = { { { 0, 0, 0 }, { 0, 0, 0 } }, { { 0, 0, 0 }, { 0, 0, 0 } }, { { 0, 0, 0 }, { 0, 0, 0 } }, { { 0, 0, 0 }, { 0, 0, 0 } } }
SP.world = world

local function placeWorld(s, origin)
    local R = world.root
    M3.fromBasis(R, fX[1], fX[2], fX[3], fY[1], fY[2], fY[3], fZ[1], fZ[2], fZ[3], rpx - origin[1], rpy - origin[2], rpz - origin[3])
    world.origin[1], world.origin[2], world.origin[3] = origin[1], origin[2], origin[3]
    for i = 1, D.NB do M3.mul(world.N[i], Mx[i], BINDM[i]) end
end

-- the jacket's creases: how far the elbows, knees and hips are folded (cloth, L1308-1312)
-- how far a joint a-b-c is bent
local function clothBend(a, b, c)
    local ux, uy, uz = norm3(b[1] - a[1], b[2] - a[2], b[3] - a[3])
    local vx, vy, vz = norm3(c[1] - b[1], c[2] - b[2], c[3] - b[3])
    return sat(0.8 * (1 - (ux * vx + uy * vy + uz * vz)))
end
-- how far the thigh h-k points up along the trunk (upx, upy, upz)
local function clothHip(h, k, upx, upy, upz)
    local x, y, z = norm3(k[1] - h[1], k[2] - h[2], k[3] - h[3])
    return sat(0.5 + 0.5 * (upx * x + upy * y + upz * z))
end
local function cloth(J)
    local upx, upy, upz = norm3(J.chest[1] - J.pelvis[1], J.chest[2] - J.pelvis[2], J.chest[3] - J.pelvis[3])
    local P = clo.p
    P[1], P[2] = clothBend(J.shL, J.elbowL, J.gripL), clothBend(J.shR, J.elbowR, J.gripR)
    P[3], P[4] = clothBend(J.hipL, J.kneeL, J.ankleL), clothBend(J.hipR, J.kneeR, J.ankleR)
    clo.q[1] = clothHip(J.hipL, J.kneeL, upx, upy, upz); clo.q[2] = clothHip(J.hipR, J.kneeR, upx, upy, upz)
end
SP.clo = clo

local function setFrame(root)
    local Yx, Yy, Yz = norm3(root.nrm[1], root.nrm[2], root.nrm[3])
    local zx, zy, zz = root.fwd[1] * -1, root.fwd[2] * -1, root.fwd[3] * -1
    local Xx, Xy, Xz = norm3(Yy * zz - Yz * zy, Yz * zx - Yx * zz, Yx * zy - Yy * zx)
    fY[1], fY[2], fY[3] = Yx, Yy, Yz
    fX[1], fX[2], fX[3] = Xx, Xy, Xz
    fZ[1], fZ[2], fZ[3] = Xy * Yz - Xz * Yy, Xz * Yx - Xx * Yz, Xx * Yy - Xy * Yx
    rpx, rpy, rpz = root.pos[1], root.pos[2], root.pos[3]
end

local function copyPoseIn(pose)
    -- for (k in P0) cur[k] = P0[k]; Object.assign(cur, pose) (the arrays copied by value: the game's are never touched)
    for k, v in pairs(P0) do
        if type(v) ~= "table" then cur[k] = v end
    end
    local aL, aR = cur.armL, cur.armR
    aL[1], aL[2], aL[3] = 0, 0, 0
    aR[1], aR[2], aR[3] = 0, 0, 0
    for k, v in pairs(pose) do
        local tv = type(v)
        if tv == "number" then cur[k] = v
        elseif tv == "table" and (k == "armL" or k == "armR") then
            local a = cur[k]; a[1], a[2], a[3] = v[1], v[2], v[3]
        end
    end
end

local ZERO = { 0, 0, 0 }

-- a segment of a bone (two points in its frame) in render space: R x F, then each point
local function segOf(o, R, Fb, ax, ay, az, cx, cy, cz)
    local Fm = M3.mul(tmpA, R, Fb)
    local a, c = o[1], o[2]
    a[1], a[2], a[3] = M3.tp(Fm, ax, ay, az)
    c[1], c[2], c[3] = M3.tp(Fm, cx, cy, cz)
end

local breathA, breathV = { 0, 0, 0 }, { 0, 0, 0 }
local pelvisW = { 0, 0, 0 }

--- The pose copy the figure works on this frame (after flow / ease), and its state (tests).
function SP.cur() return cur end

--- One frame of the figure (see the file header). Returns the solve result (SkierSolve result table).
---@param root table {pos, fwd, nrm}
---@param pose table the game's pose (G.pose)
---@param origin number[]|nil the render origin (absolute), nil = {0, 0, 0}
---@param now number the game clock (App.t)
function SP.update(root, pose, origin, now)
    origin = origin or ZERO
    -- (a run held by the menu: the last solved pose is only placed again, and the clock is carried along)
    if G.mode == "hold" and st.lastS and st.root == root and hyp3(root.pos[1] - st.pos[1], root.pos[2] - st.pos[2], root.pos[3] - st.pos[3]) < 0.05 then
        st.t = not isnan(now) and now or st.t
        setFrame(root)
        skinMats(st.lastS, st.hm.o)
        placeWorld(st.lastS, origin)
        return st.lastS
    end
    copyPoseIn(pose)
    if isnan(now) then now = 0 end          -- (JS `App.t === App.t ? App.t : 0`)
    local sec = st.sec
    local f = clamp(MU.orNum(cur.dp, 0), 0, 1)
    local dt = now - st.t
    -- a new pose object, a new place or a gap in time: nothing to carry over
    local cut = st.pose ~= pose or st.root ~= root or not (dt >= 0) or dt > 0.25
        or hyp3(root.pos[1] - st.pos[1], root.pos[2] - st.pos[2], root.pos[3] - st.pos[3]) > 6
    setFrame(root)
    -- (standing at ease changes what the pose asks for: before anything is made of it)
    sec.idle = ease(root, pose, cut, cut and 0 or dt)
    sec.pfN = sec.pfN + 1
    sec.pfDt = cut and 0 or max(dt, 0)
    if cut then
        for i = 1, 2 do
            local q = sec.pf[i]
            q.o = nil; q.p = nil; q.ho = nil; q.hp = nil; q.ko = nil; q.kp = nil; q.fo = nil; q.fp = nil
        end
        st.lean[1], st.lean[2] = cur.lean, 0
        st.cf[1], st.cf[2] = cur.crouch, 0
        st.crouch[1], st.crouch[2] = cur.crouch, 0
        st.dp = nil; st.dpc = 0; st.pp[1] = nil; st.pp[2] = nil; st.f0 = f; dt = 0
    end
    -- (every change of move must flow: carried over a few hundredths of a second, critically damped)
    flow(cur, cut and 0 or dt)
    f = clamp(MU.orNum(cur.dp, 0), 0, 1)
    -- the hem of the jacket: lags behind what the body does, lifted and shaken by the wind of the run
    do
        local Hm, g = st.hm, CLO_H
        local ux, uy, uz = 0, 0, 0
        if not cut and dt > 0 then
            local idt = 1 / dt
            ux, uy, uz = (root.pos[1] - st.pos[1]) * idt, (root.pos[2] - st.pos[2]) * idt, (root.pos[3] - st.pos[3]) * idt
        end
        if cut or not Hm.v then
            Hm.v = Hm.v or { 0, 0, 0 }
            Hm.v[1], Hm.v[2], Hm.v[3] = ux, uy, uz
            Hm.p[1] = 0; Hm.p[2] = 0; Hm.r[1] = 0; Hm.r[2] = 0
        elseif dt > 0 then
            local v = Hm.v
            local k = 1 - exp(-dt * 18)
            local nx, ny, nz = v[1] + (ux - v[1]) * k, v[2] + (uy - v[2]) * k, v[3] + (uz - v[3]) * k
            local idt = 1 / dt
            local ax_, ay_, az_ = (nx - v[1]) * idt, (ny - v[2]) * idt, (nz - v[3]) * idt
            local ax = clamp(ax_ * fX[1] + ay_ * fX[2] + az_ * fX[3], -14, 14)
            local af = clamp(-(ax_ * fZ[1] + ay_ * fZ[2] + az_ * fZ[3]), -14, 14)
            local w = sat((-(nx * fZ[1] + ny * fZ[2] + nz * fZ[3]) - 4) / 22)
            sec.latA = ax
            v[1], v[2], v[3] = nx, ny, nz
            spr(Hm.p, g * (0.11 * w * w * (3 - 2 * w) + clamp(af * 0.008, -0.02, 0.06)), 14, 0.32, dt)
            spr(Hm.r, g * clamp(-ax * 0.007, -0.09, 0.09), 12, 0.3, dt)
        end
        local v = Hm.v
        local w = sat((-(v[1] * fZ[1] + v[2] * fZ[2] + v[3] * fZ[3]) - 6) / 20)
        local fl_ = g * w * (0.022 * sin(now * 47) + 0.014 * sin(now * 29 + 1.3) + 0.01 * sin(now * 71 + 0.4))
        Hm.o[1] = clamp(Hm.p[1] + fl_, -0.02, 0.2)
        Hm.o[2] = clamp(Hm.r[1] + 0.6 * fl_ * sin(now * 13), -0.12, 0.12)
        -- (clothWind: crisp shell flutter balanced for 30-70 km/h)
        local spd = hyp3(v[1], v[2], v[3])
        local wTgt = clamp((spd - 3.5) / 14.5, 0, 1.25) ^ 1.4 * CLO_H + 0.35 * sat(cur.lnd or 0)
        local aE = cut and 1 or 1 - exp(-max(dt, 0) / 0.20)
        cw[4] = cw[4] + (wTgt - cw[4]) * aE
        if spd > 0.5 then cw[1], cw[2], cw[3] = -v[1] / spd, -v[2] / spd, -v[3] / spd else cw[1], cw[2], cw[3] = fZ[1], fZ[2], fZ[3] end
    end
    st.t = now; st.pose = pose; st.root = root
    st.pos[1], st.pos[2], st.pos[3] = root.pos[1], root.pos[2], root.pos[3]
    if dt > 0 then spr(st.lean, cur.lean, 11, 0.8, dt); spr(st.crouch, cur.crouch, 7, 1, dt); spr(st.cf, cur.crouch, 40, 1, dt) end
    local dl, dc, quiet = st.lean[1] - cur.lean, cur.crouch - st.crouch[1], 1 - sat(cur.tuck * 1.5)
    -- (ct, cf: how far the trunk's two readings of the crouch are behind the legs' at this moment)
    sec.roll = clamp(dl * 0.45, -0.14, 0.14); sec.ct = clamp(-dc, -0.6, 0.6); sec.cf = clamp(st.cf[1] - cur.crouch, -0.6, 0.6)
    sec.drop = clamp(dl * 0.10, -0.04, 0.04) * quiet
    sec.hand[2] = clamp(dc * 0.16, -0.05, 0.07) * quiet; sec.hand[3] = clamp(-dc * 0.06, -0.03, 0.03) * quiet
    -- double-pole stroke: once the tips are in they belong to the snow: kept in the world, handed back in the figure's frame
    if f < st.f0 - 1e-6 then st.dpc = sec.dpmv or 0 end
    if not (f > 0) or f < st.f0 - 1e-6 then st.dp = nil end
    local Dp = st.dp
    if Dp then
        for k = 0, 1 do
            local w = Dp.W[k + 1]
            local dx, dy, dz = w[1] - root.pos[1], w[2] - root.pos[2], w[3] - root.pos[3]
            Dp.T[k * 2 + 1] = dx * fX[1] + dy * fX[2] + dz * fX[3]
            Dp.T[k * 2 + 2] = dx * fZ[1] + dy * fZ[2] + dz * fZ[3]
        end
        if f >= Dp.rel and not Dp.gone then Dp.gone = true; if Dp.g then Dp.rel = Dp.gf end end
    end
    sec.dp = st.dp; sec.dpc = st.dpc or 0
    -- the pole plant of a turn: the same, from the moment the tip goes in until it is taken back or left behind
    local pq1, pq2 = sat(cur.plantL or 0), sat(cur.plantR or 0)
    for k = 1, 2 do
        local P = st.pp[k]
        sec.pl[k] = P
        if P then
            if P.d then
                P.w = smooth(0, 0.3, now - P.rel); P.g = smooth(0.3, 0.6, now - P.rel)
            else
                local w = P.W
                local dx, dy, dz = w[1] - root.pos[1], w[2] - root.pos[2], w[3] - root.pos[3]
                P.T[1] = dx * fX[1] + dy * fX[2] + dz * fX[3]; P.T[2] = dx * fZ[1] + dy * fZ[2] + dz * fZ[3]
            end
        end
    end
    -- (the lab's turns: which posture, how much of it)
    local hv = st.hm.v
    local vlen = hv and hyp3(hv[1], hv[2], hv[3]) or 0
    -- (on the board LabMo.step is not run; its LabMo.stepB is, but solve2 never reads it: not ported)
    local brd = G.boardOn ~= nil and G.boardOn() or false
    sec.lab = (not brd) and LabMo.step(cur, sec, cut and 0 or dt, vlen, cut and 0 or (sec.latA or 0)) or nil
    sec.gnd = GS.ground(cur, root, fY, toW, sec, cut and 0 or dt, brd)
    -- (straight down, the real gravity, in the figure's frame; and the snow under a point of it: the board's hands)
    local gDn = sec.gDn
    if not gDn then gDn = { 0, 0, 0 }; sec.gDn = gDn end
    gDn[1], gDn[2], gDn[3] = -fX[2], -fY[2], -fZ[2]
    sec.snowY = snowY
    sec.vb = hv and -(hv[1] * fZ[1] + hv[2] * fZ[2] + hv[3] * fZ[3]) or 0
    sec.vs = vlen
    local s
    if brd then s = BS.solve(cur, sec, resB) else s = SS.solve(cur, sec, res) end
    local J = s.J
    for k = 1, 2 do
        local P = st.pp[k]
        local tp = k == 2 and J.tipR or J.tipL
        local gp = k == 2 and J.gripR or J.gripL
        local pqk = k == 2 and pq2 or pq1
        if not P then
            if not cut and dt > 0 and not (f > 0) and pqk > st.pq[k] and pqk > 0.5 and tp[2] <= 0 then
                local wx, wy, wz = toW(tp[1], tp[2], tp[3])
                st.pp[k] = { W = { wx, wy, wz }, T = { tp[1], tp[3] }, d = nil, h = nil, w = 0, g = 0, rel = 0 }
            end
        elseif not P.d then
            local hp = s.hp[k]
            if hp then P.h = P.h or { 0, 0, 0 }; P.h[1], P.h[2], P.h[3] = hp[1], hp[2], hp[3] else P.h = nil end
            if pqk < 0.3 or (P.h and hyp3(P.h[1], P.h[2], P.h[3]) > 0.06) or hyp3(P.T[1] - gp[1], DP.TIPY - gp[2], P.T[2] - gp[3]) > LEN.pole + 0.03
                or cur.air > 0.3 or cur.tuck > 0.6 or f > 0 then
                local pd = k == 2 and J.poleDR or J.poleDL
                P.d = { pd[1], pd[2], pd[3] }; P.rel = now; P.w = 0
            end
        elseif P.g >= 1 then
            st.pp[k] = nil
        end
    end
    st.pq[1], st.pq[2] = pq1, pq2
    if s.dp and not cut then
        local sd = s.dp
        if not st.dp then
            if st.f0 < DP.PLANT and f >= DP.PLANT then
                local a1, a2, a3 = toW(sd.T[1][1], sd.T[1][2], sd.T[1][3])
                local b1, b2, b3 = toW(sd.T[2][1], sd.T[2][2], sd.T[2][3])
                st.dp = { W = { { a1, a2, a3 }, { b1, b2, b3 } }, T = { 0, 0, 0, 0 }, rel = DP.REL, u = { sd.u[1], sd.u[2] }, d = nil, v = nil, g = nil, gf = f }
            end
        elseif f < st.dp.rel then
            local Dd = st.dp
            if sd.out and Dd.g then
                Dd.rel = Dd.gf; Dd.gone = true
            else
                local gL, gR, sL, sR = J.gripL, J.gripR, J.shL, J.shR
                if Dd.g and f > Dd.gf + 1e-5 then
                    local df = f - Dd.gf
                    Dd.v = Dd.v or {}
                    local g0 = Dd.g
                    Dd.v[1], Dd.v[2], Dd.v[3] = (gL[1] - g0[1]) / df, (gL[2] - g0[2]) / df, (gL[3] - g0[3]) / df
                    Dd.v[4], Dd.v[5], Dd.v[6] = (gR[1] - g0[4]) / df, (gR[2] - g0[5]) / df, (gR[3] - g0[6]) / df
                    if Dd.s then
                        local s0 = Dd.s
                        Dd.vs = Dd.vs or {}
                        Dd.vs[1], Dd.vs[2], Dd.vs[3] = (sL[1] - s0[1]) / df, (sL[2] - s0[2]) / df, (sL[3] - s0[3]) / df
                        Dd.vs[4], Dd.vs[5], Dd.vs[6] = (sR[1] - s0[4]) / df, (sR[2] - s0[5]) / df, (sR[3] - s0[6]) / df
                    end
                end
                Dd.g = Dd.g or {}
                Dd.g[1], Dd.g[2], Dd.g[3], Dd.g[4], Dd.g[5], Dd.g[6] = gL[1], gL[2], gL[3], gR[1], gR[2], gR[3]
                Dd.s = Dd.s or {}
                Dd.s[1], Dd.s[2], Dd.s[3], Dd.s[4], Dd.s[5], Dd.s[6] = sL[1], sL[2], sL[3], sR[1], sR[2], sR[3]
                Dd.gf = f
                if J.dpHL and J.dpHR then
                    Dd.h = Dd.h or {}
                    Dd.h[1], Dd.h[2], Dd.h[3], Dd.h[4], Dd.h[5], Dd.h[6] = J.dpHL[1], J.dpHL[2], J.dpHL[3], J.dpHR[1], J.dpHR[2], J.dpHR[3]
                else
                    Dd.h = nil
                end
                Dd.u[1], Dd.u[2] = sd.u[1], sd.u[2]
                Dd.d = Dd.d or {}
                local a, b = J.poleDL, J.poleDR
                Dd.d[1], Dd.d[2], Dd.d[3], Dd.d[4], Dd.d[5], Dd.d[6] = a[1], a[2], a[3], b[1], b[2], b[3]
                if sd.out then Dd.rel = f end
            end
        end
    end
    st.f0 = f
    -- the breath shows: a few small puffs of vapour as the air is let go (the effect is the breath hook's)
    if sec.idle and idle.fl > 0.02 and dt > 0 and SP.breath then
        idle.puff = idle.puff - dt
        if idle.puff <= 0 then
            local hb, r = s.hb, idle.rnd
            local fx, fy, fz = M3.fr(hb, 0, -0.07, -0.13)
            local mx, my, mz = J.head[1] + fx, J.head[2] + fy, J.head[3] + fz
            local ax, ay, az = toW(mx, my, mz)
            local q1 = 0.3 * (r() - 0.5)
            local q2 = -0.15 + 0.2 * (r() - 0.5)
            local gx, gy, gz = M3.fr(hb, q1, q2, -1)
            local bx, by, bz = toW(mx + gx, my + gy, mz + gz)
            local sp = 0.5 + 0.3 * r()
            idle.puff = 0.07 + 0.03 * r()
            breathA[1], breathA[2], breathA[3] = ax, ay, az
            breathV[1], breathV[2], breathV[3] = (bx - ax) * sp, (by - ay) * sp, (bz - az) * sp
            SP.breath(now, breathA, breathV, 2.4 * idle.fl * idle.vapour)
        end
    end
    cloth(J)
    skinMats(s, st.hm.o)
    placeWorld(s, origin)
    world.J = J; world.F = s.F; world.hb = s.hb; world.hem = st.hm.o
    -- the skis (tail to tip) and the poles (fist to tip) in render space
    do
        local R, F = world.root, s.F
        segOf(segBuf[1], R, F[B.footL + 1], 0, 0.02, 0.78, 0, 0.09, -0.94)
        segOf(segBuf[2], R, F[B.footR + 1], 0, 0.02, 0.78, 0, 0.09, -0.94)
        segOf(segBuf[3], R, F[B.poleL + 1], 0, 0.06, 0, 0, -1.12, 0)
        segOf(segBuf[4], R, F[B.poleR + 1], 0, 0.06, 0, 0, -1.12, 0)
        world.seg = segBuf
    end
    world.tipL[1], world.tipL[2], world.tipL[3] = toW(J.tipL[1], J.tipL[2], J.tipL[3])
    world.tipR[1], world.tipR[2], world.tipR[3] = toW(J.tipR[1], J.tipR[2], J.tipR[3])
    world.planted = min(J.plantedL, J.plantedR)
    st.lastS = s
    return s
end

-- ---------------------------------------------------------------- hooks for the game and the cameras
local camP = copyP0()
local camR = SS.newResult()
local camOut = { head = { 0, 0, 0 }, footL = nil, footR = nil, boardM = nil }

--- The original's Skier.solve(Object.assign(pz, Skier.P0, G.pose)) as the first-person view asks for it (07b_views.js
--- L228): a stateless solve of this frame's pose (no LabMo, no ground solver, no smoothing). Figure space; footL/footR
--- are this module's matrices (valid until the next call). On the board (board true) it returns nil, as the original
--- does: its Skier.solveBoard(pose) without a sec throws (solve2 reads sec.snowY before defaulting sec to SEC0), so
--- the first-person view always falls back to the head as last drawn there, and finds no board to frame.
---@param pose table
---@param board boolean|nil
---@return table|nil
function SP.solveStateless(pose, board)
    if board then return nil end
    for k, v in pairs(P0) do if type(v) ~= "table" then camP[k] = v end end
    camP.armL[1], camP.armL[2], camP.armL[3] = 0, 0, 0
    camP.armR[1], camP.armR[2], camP.armR[3] = 0, 0, 0
    for k, v in pairs(pose) do
        local tv = type(v)
        if tv == "number" then camP[k] = v
        elseif tv == "table" and (k == "armL" or k == "armR") then local a = camP[k]; a[1], a[2], a[3] = v[1], v[2], v[3] end
    end
    local s = SS.solve(camP, nil, camR)
    local h = s.J.head
    camOut.head[1], camOut.head[2], camOut.head[3] = h[1], h[2], h[3]
    camOut.footL = s.F[B.footL + 1]; camOut.footR = s.F[B.footR + 1]
    camOut.J = s.J; camOut.F = s.F
    return camOut
end

--- Install the hooks the other modules read on the Game table: G.skierWorld (core/Pose.lua tipClear),
--- G.skierSolve / G.skierDrawnHead (camera/Views.lua first person), G.skierPelvis (camera/ChaseCam.lua, board only).
function SP.install(Gt)
    Gt = Gt or G
    Gt.skierWorld = function() if world.seg then return world end return nil end
    Gt.skierSolve = SP.solveStateless
    Gt.skierDrawnHead = function() return world.J and world.J.head or nil end
    -- the pelvis as last drawn, in the world, absolute (not origin-relative)
    Gt.skierPelvis = function()
        if not world.J then return nil end
        local p = world.J.pelvis
        local R, o = world.root, world.origin
        local x, y, z = M3.tp(R, p[1], p[2], p[3])
        pelvisW[1], pelvisW[2], pelvisW[3] = x + o[1], y + o[2], z + o[3]
        return pelvisW
    end
end

return SP
