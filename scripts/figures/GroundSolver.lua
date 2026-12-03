-- 新求解器 step 1 (default on): the skis lie on the real snow. Port of Cold Smoke's src/08j_solver.js (K.ground). On
-- the snowboard (brd true) both 'skis' are read on the board's own line (stance 0, lead 0): one bar under its length.
-- Each ski is a stiff bar of 9 samples (+-0.75 m) the snow can push up anywhere but not pull down; a third bar lies on
-- the higher of the two skis' snow and each ski may hang at most APART below it. The bars are stepped on a clock of
-- their own (STEP = 1/60 s, at most NMAX steps a frame, the snow read between frames interpolated) and shown at the
-- frame's own time. Landings sink in and rise out at RISE; over moguls the body is lifted ahead of bumps the legs
-- cannot take (lift). Output (the original's sec.gnd, 1-based here): {hL, pitchL, hR, pitchR, bodyLift}.
--
-- GroundSolver.ground(cur, root, Y, toW, sec, dt, brd): cur the pose, root {pos, fwd, nrm}, Y the figure's up (snow
-- normal, unit), toW(x, y, z) -> world x, y, z (the figure's frame to the world), sec the figure's state (sec.gs etc.
-- kept there), dt game time (0 on a cut), brd the snowboard is on. Returns the shared output table.
--
-- The state array q keeps the original's 0-based slots (q[0] .. q[31]; nil = the original's null).

local Course = require("core.Course")
local MU = require("core.MathUtil")

local exp, atan, floor, min, max = math.exp, math.atan, math.floor, math.min, math.max
-- (NaN as in the original's JS: this VM's NaN comparisons are not IEEE, docs/port/verify-nan.md)
local isnan, orNum = MU.isnan, MU.orNum

local GS = {}

local NZ = 9
local ZS = { [0] = -0.75, -0.5625, -0.375, -0.1875, 0, 0.1875, 0.375, 0.5625, 0.75 }
local HALF, DROP, PUSH, UPK, PK, GIVE = 0.6, 60, 120, 40, 20, 0.004
local AHEAD, TRAVEL, SPARE, LW = 0.4, 0.38, 0.04, 9
local STEP, NMAX, OUT, APART, NEAR, SOFT, RISE, AHEADL = 1 / 60, 6, 12, 0.08, 0.05, 0.12, 24, 0.3

-- (the original's Math.max(0, Math.min(1, x)): NaN stays NaN)
local function sat(x)
    if x < 0 then
        if isnan(x) then return x end
        return 0
    elseif x > 1 then
        if isnan(x) then return x end
        return 1
    end
    return x
end

-- the snow under one ski standing at (x0, z0) of the figure's frame, sampled along it, relative to ref, along the up
local function read(E, x0, z0, toW, ref, iy)
    local height = Course.height
    for i = 0, NZ - 1 do
        local wx, wy, wz = toW(x0, 0, z0 + ZS[i])
        E[i] = (height(wx, wz, 0.5) - wy - ref) * iy
    end
end

-- one ski bar stepped by dt (see the file header); q[k .. k + 3]: front end height and speed, rear end height and speed
local function lay(q, k, E, dt, on, near, hold)
    local n, zf, zr = NZ, -HALF, HALF
    local fresh = not (dt > 0) or q[k] == nil
    local f0, r0 = q[k], q[k + 2]
    local f, r
    if fresh then
        if on then
            local sz, se, szz, sze = 0, 0, 0, 0
            for i = 0, n - 1 do
                local z = ZS[i]
                sz = sz + z; se = se + E[i]; szz = szz + z * z; sze = sze + z * E[i]
            end
            local b = (n * sze - sz * se) / (n * szz - sz * sz)
            local a = (se - b * sz) / n
            f = a + b * zf; r = a + b * zr
        else
            f = 0; r = 0
        end
    elseif on then
        local vm = (q[k + 1] + q[k + 3]) / 2
        local vd = (q[k + 3] - q[k + 1]) / 2 * exp(-PK * dt)
        if vm > 0 then vm = vm * exp(-UPK * dt) end
        if hold > 0 then vm = vm * (1 - hold) end
        local mid = (f0 + r0) / 2 + (vm - DROP * (1 - hold) * dt) * dt
        local d = (r0 - f0) / 2 + vd * dt
        local m, sz, se, szz, sze, z0, z1 = 0, 0, 0, 0, 0, 9, -9
        for i = 0, n - 1 do
            local z = ZS[i]
            local wr = (z - zf) / (zr - zf)
            local u = sat((f0 * (1 - wr) + r0 * wr - E[i] - NEAR * 0.5) / NEAR)
            local w = 1 - u * u * (3 - 2 * u)
            if w > 0 and not isnan(w) then          -- (JS `if (!(w > 0)) continue`: a NaN sample is left out)
                m = m + w; sz = sz + w * z; se = se + w * E[i]; szz = szz + w * z * z; sze = sze + w * z * E[i]
                z0 = min(z0, z); z1 = max(z1, z)
            end
        end
        local det = m * szz - sz * sz
        if m >= 2.5 and z1 - z0 >= 0.5 and det > 1e-6 then
            local b = (m * sze - sz * se) / det
            d = d + (b * HALF - d) * (1 - exp(-PK * dt) * 1) * sat((m - 2.5) / 2)
        end
        f = mid - d; r = mid + d
    else
        -- in the air: back to where the pose has it, turning to lie along the snow that is about to come
        local tg = 0
        if near > 0 then
            local sz, se, szz, sze = 0, 0, 0, 0
            for i = 0, n - 1 do
                local z = ZS[i]
                sz = sz + z; se = se + E[i]; szz = szz + z * z; sze = sze + z * E[i]
            end
            tg = max(-0.35, min(0.35, (n * sze - sz * se) / (n * szz - sz * sz))) * HALF * near
        end
        local e = exp(-OUT * dt)
        local xf, xr = f0 + tg, r0 - tg
        local bf, br = (q[k + 1] + OUT * xf) * dt, (q[k + 3] + OUT * xr) * dt
        f = (xf + bf) * e - tg; r = (xr + br) * e + tg
    end
    -- the snow pushes the ski up wherever it meets it
    for _ = 1, 4 do
        for i = 0, n - 1 do
            local wr = (ZS[i] - zf) / (zr - zf)
            local wf = 1 - wr
            local d = E[i] - (f * wf + r * wr)
            if d > 0 and not isnan(d) then          -- (JS `d > 0` is false for NaN snow)
                local g = d / (wf * wf + wr * wr)
                f = f + g * wf; r = r + g * wr
            end
        end
    end
    -- (an end's speed upward grows by at most PUSH)
    if not fresh then
        local vf = min((f - f0) / dt, q[k + 1] + PUSH * dt)
        local vr = min((r - r0) / dt, q[k + 3] + PUSH * dt)
        f = f0 + vf * dt; r = r0 + vr * dt
    end
    q[k + 1] = fresh and 0 or max(-6, min(6, (f - f0) / dt))
    q[k + 3] = fresh and 0 or max(-6, min(6, (r - r0) / dt))
    q[k] = f; q[k + 2] = r
end

-- the part of a mogul the physics leaves to the legs (the real snow less the one the body is told about)
local function bump(x, z, mk)
    local real = Course.height(x, z, 0.5)
    if not (mk < 1) then return 0 end
    local k0 = Course.mogK
    Course.mogK = mk
    local ph = Course.height(x, z, 0.5)
    Course.mogK = k0
    return real - ph
end

-- the body lifted ahead of bumps the legs cannot take; q[13], q[15]: where the figure was; q[16], q[17]: lift, speed
local function lift(q, cur, root, dt, on, over)
    local p = root.pos
    local vx, vz = 0, 0
    if dt > 0 and q[13] ~= nil then vx = (p[1] - q[13]) / dt; vz = (p[3] - q[15]) / dt end
    q[13] = p[1]; q[15] = p[3]
    if not (dt > 0) or q[16] == nil then q[16] = 0; q[17] = 0 end
    local need = 0
    local mk = cur.mogK == nil and 1 or cur.mogK
    if on and mk < 1 then
        local room = TRAVEL * (1 - sat(cur.crouch == nil and 0.21 or cur.crouch)) - SPARE
        for k = 0, 4 do
            local t = AHEAD * k / 4
            need = MU.jsmax(need, (bump(p[1] + vx * t, p[3] + vz * t, cur.mogK) - room) * (1 - 0.5 * k / 4))
        end
    end
    need = MU.jsmax(need, orNum(over, 0))           -- (JS Math.max(need, over || 0): over NaN gives 0)
    if dt > 0 then
        local d = q[16] - need
        local e = exp(-LW * dt)
        local b = (q[17] + LW * d) * dt
        q[16] = need + (d + b) * e
        q[17] = (q[17] - LW * b) * e
    end
    return q[16]
end

local EL, ER, EC = {}, {}, {}
local CUR = { EL, ER, EC }
local OUTV = { 0, 0, 0, 0, 0 }

local function copy0(E) local o = {}; for i = 0, NZ - 1 do o[i] = E[i] end return o end

-- the snow the bars are laid on in a step: w of the way from the last frame's reading P to this one's
local function at(SL, P, w)
    for b = 1, 3 do
        local Sb, Pb, Cb = SL[b], P[b], CUR[b]
        for i = 0, NZ - 1 do Sb[i] = Pb[i] + (Cb[i] - Pb[i]) * w end
    end
end

-- one step of the three bars; each ski hangs at most APART below the wide bar (or the other ski)
local function step(q, SL, h, on, near, hold)
    lay(q, 0, SL[1], h, on, near, hold)
    lay(q, 4, SL[2], h, on, near, hold)
    lay(q, 18, SL[3], h, on, near, hold)
    for e = 0, 2, 2 do
        local top = max(q[18 + e], q[e], q[4 + e])
        local vt
        if top == q[18 + e] then vt = q[19 + e] elseif top == q[e] then vt = q[1 + e] else vt = q[5 + e] end
        for k = e, 7, 4 do
            if q[k] < top - APART then q[k] = top - APART; q[k + 1] = max(q[k + 1], vt) end
        end
    end
end

--- sec.gnd for this frame (see the file header). Returns the shared {hL, pitchL, hR, pitchR, bodyLift}.
function GS.ground(cur, root, Y, toW, sec, dt, brd)
    local q = sec.gs
    if not q then q = {}; sec.gs = q end
    local on
    if cur.onSnow == nil then on = (cur.air or 0) < 0.5 else on = cur.onSnow > 0 end
    local out = OUTV
    if not (dt > 0) then
        q[30] = nil; q[31] = nil
        for k = 0, 7 do q[k] = nil end
        for k = 18, 21 do q[k] = nil end
    end
    -- (the snow is read relative to where the physics has the skis, sunk as far as it says: pose.sink)
    local ref
    if not on then ref = SOFT
    elseif cur.sink == nil then ref = Course.height(root.pos[1], root.pos[3], 0.5) - root.pos[2]
    else ref = cur.sink end
    local iy = 1 / MU.jsmax(Y[2], 0.3)             -- (Math.max: a NaN up stays NaN)
    local st = brd and 0 or (cur.stance == nil and 0.31 or cur.stance)
    local ld = brd and 0 or (cur.lead or 0)
    read(EL, -st / 2, ld, toW, ref, iy)
    read(ER, st / 2, -ld, toW, ref, iy)
    for i = 0, NZ - 1 do EC[i] = max(EL[i], ER[i]) end
    -- a landing: in the snow by more than the game's count; from there they come up on a path that starts at rest
    if on and q[11] == 0 and dt > 0 and q[18] ~= nil then
        local pen = 0
        for i = 0, NZ - 1 do
            local wr = (ZS[i] + HALF) / (2 * HALF)
            pen = MU.jsmax(pen, EC[i] - (q[18] * (1 - wr) + q[20] * wr))     -- (Math.max / min: NaN snow stays NaN)
        end
        q[9] = MU.jsmin(pen, 0.3); q[10] = 0
    end
    q[11] = on and 1 or 0
    if on and (q[9] or 0) > 1e-4 and not isnan(q[9]) and dt > 0 then
        local e = exp(-RISE * dt)
        local b = (q[10] + RISE * q[9]) * dt
        q[9] = (q[9] + b) * e
        q[10] = (q[10] - RISE * b) * e
        local top = 0
        for i = 0, NZ - 1 do top = max(top, EC[i]) end
        if q[9] > top then q[9] = top; q[10] = min(q[10], 0) end
        for i = 0, NZ - 1 do EL[i] = EL[i] - q[9]; ER[i] = ER[i] - q[9]; EC[i] = EC[i] - q[9] end
    elseif not on or not (dt > 0) then
        q[9] = 0; q[10] = 0
    end
    -- how soon the snow arrives, in the air
    local near = 0
    if not on then
        local top = -9
        for i = 0, NZ - 1 do top = MU.jsmax(top, EC[i]) end
        if isnan(top) then
            -- (NaN snow: every comparison below is false in JS, near stays 0)
        elseif dt > 0 and q[12] ~= nil and not isnan(q[12]) and top > q[12] and top < 0 then
            local ttc = -top / ((top - q[12]) / dt)
            near = sat(1 - ttc / AHEADL)
            near = near * (near * (3 - 2 * near))
        elseif top >= 0 then
            near = 1
        end
        q[12] = top
    else
        q[12] = nil
    end
    local hold = on and sat(orNum(q[9], 0) / 0.02) or 0
    -- the bars on their own clock: STEP a step, the snow between this reading and the last interpolated
    local P = sec.gsE
    if not P then P = { copy0(EL), copy0(ER), copy0(EC) }; sec.gsE = P end
    local SL = sec.gsS
    if not SL then SL = { copy0(EL), copy0(ER), copy0(EC) }; sec.gsS = SL end
    if not (dt > 0) or q[0] == nil or q[4] == nil or q[18] == nil then
        q[28] = 0; sec.gsQ = nil
        at(SL, P, 1); step(q, SL, 0, on, near, hold)
    else
        local a0 = orNum(q[28], 0)
        q[28] = a0 + dt
        local n = floor(q[28] / STEP + 0.5)
        if n > NMAX then n = NMAX; q[28] = n * STEP end
        q[28] = q[28] - n * STEP
        for i = 0, n - 1 do
            local Q = sec.gsQ
            if not Q then Q = { 0, 0, 0, 0 }; sec.gsQ = Q end
            Q[1] = q[0]; Q[2] = q[2]; Q[3] = q[4]; Q[4] = q[6]
            at(SL, P, sat(((i + 1) * STEP - a0) / dt))
            step(q, SL, STEP, on, near, hold)
        end
    end
    for b = 1, 3 do
        local Pb, Cb = P[b], CUR[b]
        for i = 0, NZ - 1 do Pb[i] = Cb[i] end
    end
    -- shown at the frame's own time, along the line from the step before to the last one
    local Q0 = sec.gsQ
    local al = 0
    if dt > 0 and Q0 then al = max(-1, min(1, orNum(q[28], 0) / STEP)) end
    local alOn = al ~= 0 and not isnan(al)          -- (JS `al ? ... : ...`)
    for k = 0, 1 do
        local f, r
        if alOn then
            f = q[k * 4] + (q[k * 4] - Q0[k * 2 + 1]) * al
            r = q[k * 4 + 2] + (q[k * 4 + 2] - Q0[k * 2 + 2]) * al
        else
            f = q[k * 4]; r = q[k * 4 + 2]
        end
        -- (within GIVE the foot stays where it is: the body's own spring against the snow, a few millimetres)
        local h = (f + r) / 2
        local h0 = q[30 + k]
        if h0 ~= nil then
            if h > h0 + GIVE then h = h - GIVE elseif h < h0 - GIVE then h = h + GIVE else h = h0 end
        end
        q[30 + k] = h
        out[k * 2 + 1] = h
        out[k * 2 + 2] = -atan((r - f) / (2 * HALF))
    end
    -- a leg has only so far to fold: the rest is the body's to go up by
    local room = TRAVEL * (1 - sat(cur.crouch == nil and 0.21 or cur.crouch)) - SPARE
    out[5] = lift(q, cur, root, dt, on, max(out[1], out[3]) - room)
    out[1] = MU.jsmin(out[1], room + out[5]); out[3] = MU.jsmin(out[3], room + out[5])
    return out
end

return GS
