-- 人物动作 b (default): the skier turns the way the human lab's real skiers do. Port of Cold Smoke's src/08f_labmo.js
-- (skis only; the board's stepB is not ported: its result is not read by the default board solver).
-- The lab's postures by lean (src/08e_labmodata.js, baked to assets/Data/Figures/labmo.json) are picked by the game's
-- own lean: the lean as a share of how deep the recent turns went, going in or coming out by how the lean changes
-- (eased, never switched), short turns / carve / giant slalom by speed; then the whole figure is rolled by what is left
-- between the lab's lean and the game's, and (新求解器) the trunk, head and hips get the heading order and the
-- balance corrections. Only pelvis, trunk, head and arm targets come out of here: the legs stay the boot rule's
-- (motion rule 1).
--
-- LabMo.step(p, sec, dt, speed, latA) -> the shared result table (fields below) or nil when its weight is ~0.
-- State is per LabMo instance: LabMo.new() makes another (tests); the module itself is the game's instance.

local M3 = require("figures.Math3")

local sqrt, abs, exp, log, sin, cos, atan, tan, floor, min, max = math.sqrt, math.abs, math.exp, math.log, math.sin, math.cos,
    math.atan, math.tan, math.floor, math.min, math.max
local tanh, hyp2, norm3 = M3.tanh, M3.hyp2, M3.norm3
local isnan = require("core.MathUtil").isnan

-- ---------------------------------------------------------------- the data (loaded once)
local DATA = nil
local SOURCE = nil
local function loadData()
    if DATA then return DATA end
    local d = nil
    if cache and cjson then
        local f = cache:GetFile("Data/Figures/labmo.json")
        if f then
            local ok, r = pcall(cjson.decode, f:ReadString())
            if ok then d = r; SOURCE = "Data/Figures/labmo.json" end
            if f.Close then f:Close() end
        end
    end
    if not d then
        -- (dev only: the original's 08e_labmodata.js as a Lua table, tools/golden/gen_labmo.js)
        local ok, r = pcall(require, "dev.golden.labmo_data")
        if ok then d = r; SOURCE = "dev.golden.labmo_data" end
    end
    assert(d, "LabMo: no data (assets/Data/Figures/labmo.json)")
    -- 0-based rows as the original indexes them: T.rise[i] (i = 0..G-1) is a 1-based array of 39 numbers
    local G = d.G
    -- Each turn is smoothed along its own path (way in, through the deepest, way out) with a small Gaussian, once
    local function smoothTurn(T, sg)
        if not T or T.sm then return end
        local P = {}
        for i = 1, G do P[#P + 1] = T.rise[i] end
        for i = G - 1, 1, -1 do P[#P + 1] = T.fall[i] end       -- fall.slice(0, G - 1).reverse()
        local n = #P
        local R = math.ceil(sg * 2.5)
        local nc = #P[1]
        local o = {}
        for i = 0, n - 1 do
            local acc = {}
            for c = 1, nc do acc[c] = 0 end
            local ws = 0
            for j = -R, R do
                local kq = min(n - 1, max(0, i + j))
                local w = exp(-j * j / (2 * sg * sg))
                ws = ws + w
                local Pk = P[kq + 1]
                for c = 1, nc do acc[c] = acc[c] + w * Pk[c] end
            end
            for c = 1, nc do acc[c] = acc[c] / ws end
            o[i + 1] = acc
        end
        o[1] = P[1]; o[n] = P[n]
        local rise, fall = {}, {}
        for i = 1, G do rise[i] = o[i] end
        for i = n, G, -1 do fall[#fall + 1] = o[i] end          -- o.slice(G - 1).reverse()
        T.rise = rise; T.fall = fall; T.sm = 1
    end
    for _, c in ipairs({ "shortturn", "carve", "gsturn" }) do smoothTurn(d.clips[c], 1.6) end
    DATA = d
    return d
end

-- ---------------------------------------------------------------- helpers
-- (NaN as in the original's JS: Math.min(1, Math.max(0, NaN)) and Math.sign(NaN) are NaN. On an IEEE VM a NaN takes no
-- branch; Windows Release runtimes built before 2026-12-03 compare NaN non-IEEE (docs/port/verify-nan.md) and send it
-- down one: the exact test sits on every path a NaN can end on, in range costs nothing)
local function sm(e0, e1, x)
    local t = (x - e0) / (e1 - e0)
    if t > 1 then
        if not isnan(t) then t = 1 end
    elseif t < 0 then
        if not isnan(t) then t = 0 end
    end
    return t * t * (3 - 2 * t)
end
local function sign(x)
    if x < 0 then
        if isnan(x) then return x end
        return -1
    elseif x > 0 then
        if isnan(x) then return x end
        return 1
    end
    if isnan(x) then return x end
    return 0
end

-- ortho(X, Y) into basis o: Y kept (normalised), X squared to it, Z = X x Y
local function ortho(o, Xx, Xy, Xz, Yx, Yy, Yz)
    Yx, Yy, Yz = norm3(Yx, Yy, Yz)
    local dd = Xx * Yx + Xy * Yy + Xz * Yz
    local xx, xy, xz = norm3(Xx - Yx * dd, Xy - Yy * dd, Xz - Yz * dd)
    local X, Y, Z = o.X, o.Y, o.Z
    X[1], X[2], X[3] = xx, xy, xz
    Y[1], Y[2], Y[3] = Yx, Yy, Yz
    Z[1], Z[2], Z[3] = xy * Yz - xz * Yy, xz * Yx - xx * Yz, xx * Yy - xy * Yx
    return o
end

-- one grid row by the lean's share v (0..1), Catmull-Rom through the grid points, into out (1-based, 39)
local function row(out, tab, v, G)
    local x = min(1, max(0, v)) * (G - 1)
    local i = min(G - 2, floor(x))
    local u = x - i
    local p0, p1, p2, p3 = tab[max(0, i - 1) + 1], tab[i + 1], tab[i + 2], tab[min(G - 1, i + 2) + 1]
    local u2 = u * u
    local u3 = u2 * u
    for k = 1, #p1 do
        local q = p1[k]
        out[k] = 0.5 * (2 * q + (-p0[k] + p2[k]) * u + (2 * p0[k] - 5 * q + 4 * p2[k] - p3[k]) * u2 + (-p0[k] + 3 * q - 3 * p2[k] + p3[k]) * u3)
    end
    return out
end

-- (新求解器: trunk, head and arms take the posture half way between the way in and the way out, and only a little of the
-- difference: UK)
local UK = {}
for i = 1, 39 do UK[i] = 1 end
for i = 4, 9 do UK[i] = 0.5 end
for i = 10, 39 do UK[i] = 0.15 end

local CL = { "shortturn", "carve", "gsturn" }
local HEAD_FAR, HEAD_CAP = 0.8, 0.5
local TRUNK_LEAD_T, TRUNK_UNLAG, LEAD_RATE_MAX, TRUNK_IN_DEEP = 0.07, 0, 3.0, 0.14
local LOOK_H, LOOK_C, LOOK_END, HEAD_AHEAD, CHEST_AHEAD, PEL_SQ, HEAD_ROLL_KEEP = 0.5, 0.35, 0.6, 0.16, 0.03, 0.3, 0.45
local TRUNK_IN, TRUNK_IN_SLOW, SLOW_V0, SLOW_V1, BAL = 0.27, -0.06, 5, 13, 0.18
local ARM_IN = 0.0

-- (module-level so nothing is created per frame)
local function mx3(rm, x, dst, i) rm[dst], rm[dst + 1], rm[dst + 2] = -x[i], x[i + 1], x[i + 2] end
local function mX3(rm, x, dst, i) rm[dst], rm[dst + 1], rm[dst + 2] = x[i], -x[i + 1], -x[i + 2] end
-- row entries i..i+2 rolled about z (cos cs, sin sn)
local function rotZv(rr, i, cs, sn) return rr[i] * cs + rr[i + 1] * sn, -rr[i] * sn + rr[i + 1] * cs, rr[i + 2] end
-- rolled about z by c
local function rz(c, x, y, z) local cs, sn = cos(c), sin(c); return x * cs + y * sn, -x * sn + y * cs, z end
local function rotY(q, a) local c, n = cos(a), sin(a); return q[1] * c + q[3] * n, q[2], -q[1] * n + q[3] * c end
local function capY(x, m) return m * tanh(x / m) end
-- how long the lean x has left to come off at the rate lr, times LOOK_END (9: not coming off)
local function leftOf(x, lr) if x * lr < 0 then return LOOK_END * abs(x) / max(abs(lr), 1e-3) end return 9 end
local function sminT(x, y) return -log(exp(-x / 0.05) + exp(-y / 0.05)) * 0.05 end
-- how fast the line turns at lean l (the path's own share eff of the lean's promise)
local function wOf(l, eff, speed) return eff * 9.81 * tan(max(-1, min(1, l))) / max(speed, 6) end
-- q turned by the angle (cos c, sin n) about the unit axis ax (Rodrigues)
local function rod(c, n, axx, axy, axz, qx, qy, qz)
    local d = axx * qx + axy * qy + axz * qz
    local xx, xy, xz = axy * qz - axz * qy, axz * qx - axx * qz, axx * qy - axy * qx
    return qx * c + xx * n + axx * d * (1 - c), qy * c + xy * n + axy * d * (1 - c), qz * c + xz * n + axz * d * (1 - c)
end

local LabMo = {}
LabMo.LEG = 1.05      -- the lab body's legs (hip to ankle 0.82 m) to the game skier's (0.86 m, in boots)

local function newBasis() return M3.newBasis() end

--- A LabMo instance (its own phase / weight state and result table).
function LabMo.new()
    local self = {}
    local st = { w = 0, cref = 0.21, dl = 0, u = 0, prev = nil, ref = 0.6, sv = nil, svv = 0, su = 0, suv = 0, wv = 0, le = nil, lev = nil, eff = nil }
    self.st = st
    local out = { w = 0, cref = 0.21, pel = { 0, 0, 0 }, pb = newBasis(), t1 = newBasis(), t2 = newBasis(), hb = newBasis(),
        ua = { { 0, 0, 0 }, { 0, 0, 0 } }, fa = { { 0, 0, 0 }, { 0, 0, 0 } }, clip = { 0, 0, 0 }, v = 0, u = 0 }
    self.out = out
    local ph = { v = 0, side = 1, u = 0, lean = 0, le = 0, lev = 0, wn = 16 }
    local ra, rb, rx, rm, r = {}, {}, {}, {}, {}

    -- where in the turn: v how far over (share, soft at zero), u going in (-1) or out (+1), both eased
    local function phase(S, p, dt, peak, wn)
        local lean = p.lean or 0
        local cr = p.crouch == nil and 0.21 or p.crouch
        if dt > 0 and S.prev ~= nil then
            local rr = (lean - S.prev) / dt
            S.dl = S.dl + (rr - S.dl) * (1 - exp(-dt / 0.08))
            local uT = tanh(-S.dl / 1.5 * 1.6)
            S.u = S.u + (uT - S.u) * (1 - exp(-dt / 0.06))
            local a = abs(lean)
            S.ref = S.ref + (a - S.ref) * (1 - exp(-dt / (a > S.ref and 0.3 or 3)))
            S.cref = S.cref + (cr - S.cref) * (1 - exp(-dt / 1.5))
        else
            S.dl = 0; S.u = 0; S.ref = max(0.6 * peak, abs(lean)); S.cref = cr
        end
        S.prev = lean
        local ref = max(S.ref, 0.45 * peak)
        local sa = abs(lean)
        local sv = (lean >= 0 and 1 or -1) * min(1, sa / ref)
        if dt > 0 and S.sv ~= nil then
            local h = min(dt, 0.05)
            S.svv = S.svv + (wn * wn * (sv - S.sv) - 2 * wn * S.svv) * h
            S.sv = S.sv + S.svv * h
            S.suv = S.suv + (wn * wn * (S.u - S.su) - 2 * wn * S.suv) * h
            S.su = S.su + S.suv * h
            S.lev = (S.lev or 0) + (wn * wn * (lean - S.le) - 2 * wn * (S.lev or 0)) * h
            S.le = S.le + S.lev * h
        else
            S.sv = sv; S.svv = 0; S.su = S.u; S.suv = 0; S.le = lean; S.lev = 0
        end
        local e2 = 0.25
        ph.v = min(1, (sqrt(S.sv * S.sv + e2 * e2) - e2) / (sqrt(1 + e2 * e2) - e2))
        ph.side = S.sv >= 0 and 1 or -1
        ph.u = S.su; ph.lean = lean
        if S.le == nil then ph.le = lean else ph.le = S.le end
        ph.lev = S.lev or 0; ph.wn = wn
        return ph
    end

    -- a turn table at share v, going in / coming out by u, into rx
    local function at(T, v, u, G)
        row(ra, T.rise, v, G); row(rb, T.fall, v, G)
        for k = 1, 39 do
            local q, b = ra[k], rb[k]
            rx[k] = (q + b) * 0.5 + (b - q) * 0.5 * u * UK[k]
        end
        return rx
    end

    -- a right turn as a left one: x mirrored for positions and X axes, y and z for Y axes; the arms swap sides
    local function mirRow(x)
        mx3(rm, x, 1, 1); mX3(rm, x, 4, 4); mx3(rm, x, 7, 7); mX3(rm, x, 10, 10); mx3(rm, x, 13, 13); mX3(rm, x, 16, 16)
        mx3(rm, x, 19, 19); mX3(rm, x, 22, 22); mx3(rm, x, 25, 25)
        mx3(rm, x, 28, 31); mx3(rm, x, 31, 28); mx3(rm, x, 34, 37); mx3(rm, x, 37, 34)
        return rm
    end

    local function weight(S, p, dt, extra)
        local idle = p.idleRest or 0
        local grab = max(p.grabL or 0, p.grabR or 0)
        local wT = (1 - min(1, (p.air or 0) * 2.5)) * (1 - min(1, (p.tuck or 0) * 1.6)) * (1 - min(1, grab * 2)) * extra * (1 - idle)
        if dt > 0 then
            local w = 12
            local d = S.w - wT
            local e = exp(-w * dt)
            local b = ((S.wv or 0) + w * d) * dt
            S.w = min(1, max(0, wT + (d + b) * e))
            S.wv = ((S.wv or 0) - w * b) * e
        else
            S.w = wT; S.wv = 0
        end
        return S.w
    end

    local function fill(o, S, rr, cr, crT, crA)
        o.w = S.w; o.cref = S.cref
        local cR, sR = cos(cr), sin(cr)
        local cT, sT = cos(crT), sin(crT)
        local hc = (cr + crT) / 2
        local cH, sH = cos(hc), sin(hc)
        local cA, sA = cos(crA), sin(crA)
        local pel = o.pel
        pel[1], pel[2], pel[3] = rotZv(rr, 1, cR, sR)
        local ax, ay, az = rotZv(rr, 4, cH, sH)
        local bx, by, bz = rotZv(rr, 7, cH, sH)
        ortho(o.pb, ax, ay, az, bx, by, bz)
        ax, ay, az = rotZv(rr, 10, cT, sT); bx, by, bz = rotZv(rr, 13, cT, sT); ortho(o.t1, ax, ay, az, bx, by, bz)
        ax, ay, az = rotZv(rr, 16, cT, sT); bx, by, bz = rotZv(rr, 19, cT, sT); ortho(o.t2, ax, ay, az, bx, by, bz)
        ax, ay, az = rotZv(rr, 22, cT, sT); bx, by, bz = rotZv(rr, 25, cT, sT); ortho(o.hb, ax, ay, az, bx, by, bz)
        local v = o.ua[1]; v[1], v[2], v[3] = norm3(rotZv(rr, 28, cA, sA))
        v = o.ua[2]; v[1], v[2], v[3] = norm3(rotZv(rr, 31, cA, sA))
        v = o.fa[1]; v[1], v[2], v[3] = norm3(rotZv(rr, 34, cA, sA))
        v = o.fa[2]; v[1], v[2], v[3] = norm3(rotZv(rr, 37, cA, sA))
        return o
    end

    --- One frame: p the pose (p.idleRest is written, as the original does), sec the figure's sec (idle), dt game
    --- time, speed the figure's speed (m/s), latA its sideways acceleration. Returns the result or nil.
    function self.step(p, sec, dt, speed, latA)
        local Dd = loadData()
        local G = Dd.G
        p.idleRest = sec.idle and (sec.idle.rest or 0) or 0
        local ph_ = phase(st, p, dt, Dd.clips.carve.peak, 16)
        weight(st, p, dt, (p.dp or 0) > 0 and 0 or 1)
        if st.w < 1e-3 then return nil end
        -- which turns, by speed (m/s)
        local wS = 1 - sm(5, 9, speed)
        local wG = sm(14, 20, speed)
        local cw = out.clip
        cw[1], cw[2], cw[3] = wS, max(0, 1 - wS - wG), wG
        for i = 1, 39 do r[i] = 0 end
        for cc = 1, 3 do
            if cw[cc] > 0 then
                local x = at(Dd.clips[CL[cc]], ph_.v, ph_.u * ph_.side, G)
                local y = ph_.side > 0 and x or mirRow(x)
                local w = cw[cc]
                for i = 1, 39 do r[i] = r[i] + w * y[i] end
            end
        end
        out.v = ph_.v; out.u = ph_.u
        local lab = atan(r[1], r[2])
        -- (新求解器: quietU) the trunk leads by its own rate, gives back part of the lean, balances the weight
        local lr = LEAD_RATE_MAX * tanh(ph_.lev / LEAD_RATE_MAX)
        local lt = ph_.le + (2 / ph_.wn + TRUNK_LEAD_T) * lr
        local kin = TRUNK_IN_SLOW + (TRUNK_IN - TRUNK_IN_SLOW) * sm(SLOW_V0, SLOW_V1, speed) - TRUNK_IN_DEEP * sm(0.45, 0.85, abs(lt))
        local l0 = ph_.le + TRUNK_UNLAG * (2 / ph_.wn) * lr
        local bal = BAL * (0.6 - kin) * l0
        fill(out, st, r, ph_.lean * 1.07 - lab + bal, l0 * 1.07 - lab + kin * lt + bal, lt * 1.07 - lab + ARM_IN * ph_.le + bal)
        -- (the shoulders never tip to the outside of the turn, at slow speed)
        do
            local X2 = out.t2.X
            local c0 = atan(-X2[2], X2[1])
            local n = max(0, -c0 * sign(ph_.le))
            local c = -sign(ph_.le) * (n * n / (n + 0.035)) * (1 - sm(4, 7, speed)) * sm(0, 0.08, abs(ph_.le))
            if c ~= 0 then
                local t2, t1 = out.t2, out.t1
                local ax, ay, az = rz(-c, t2.X[1], t2.X[2], t2.X[3])
                local bx, by, bz = rz(-c, t2.Y[1], t2.Y[2], t2.Y[3])
                ortho(t2, ax, ay, az, bx, by, bz)
                ax, ay, az = rz(-c / 2, t1.X[1], t1.X[2], t1.X[3])
                bx, by, bz = rz(-c / 2, t1.Y[1], t1.Y[2], t1.Y[3])
                ortho(t1, ax, ay, az, bx, by, bz)
            end
        end
        -- (heading order: the head looks where the skier will be in LOOK_H s, the chest LOOK_C, the skis last; how much
        -- of the lean's promise the path really turns: eff)
        do
            local wl = 9.81 * tan(max(-1, min(1, ph_.le))) / max(speed, 6)
            local wa = (latA or 0) / max(speed, 6)
            if st.eff == nil then st.eff = 0.6 end
            if dt > 0 and abs(wl) > 0.12 then st.eff = st.eff + (max(0.2, min(1, wa / wl)) - st.eff) * (1 - exp(-dt * 2.5)) end
        end
        local kC = sminT(LOOK_C, leftOf(lt + CHEST_AHEAD * lr, lr)) / LOOK_C
        local a = -capY(LOOK_C * kC * wOf(lt + CHEST_AHEAD * lr, st.eff, speed), 0.30)
        local aH = -capY(LOOK_H * wOf(0.8 * tanh((lt + HEAD_FAR * lr) / 0.8), st.eff, speed), HEAD_CAP)
        local aP = capY(PEL_SQ * lt, 0.12)
        do
            local B = out.pb
            local ax, ay, az = rotY(B.X, aP)
            local bx, by, bz = rotY(B.Y, aP)
            ortho(B, ax, ay, az, bx, by, bz)
            B = out.t1
            local a1 = (a + aP) / 2
            ax, ay, az = rotY(B.X, a1); bx, by, bz = rotY(B.Y, a1)
            ortho(B, ax, ay, az, bx, by, bz)
            B = out.t2
            ax, ay, az = rotY(B.X, a); bx, by, bz = rotY(B.Y, a)
            ortho(B, ax, ay, az, bx, by, bz)
        end
        do
            local hb = out.hb
            local Xx, Xy, Xz = rotY(hb.X, aH)
            local Yx, Yy, Yz = rotY(hb.Y, aH)
            -- (a head keeps HEAD_ROLL_KEEP of a tilt into the turn and none of a tilt out of it)
            local hx = atan(Xy, hyp2(Xx, Xz))
            local bh = -hx * (1 - HEAD_ROLL_KEEP * sm(-0.01, 0.01, -hx * ph_.le))
            local fx, fz = -Xz, Xx
            local fl = hyp2(fx, fz)
            if fl == 0 or isnan(fl) then fl = 1 end
            local axx, axy, axz = fx / fl, 0, fz / fl
            local c, n = cos(bh), sin(bh)
            local ax, ay, az = rod(c, n, axx, axy, axz, Xx, Xy, Xz)
            local bx, by, bz = rod(c, n, axx, axy, axz, Yx, Yy, Yz)
            ortho(hb, ax, ay, az, bx, by, bz)
        end
        return out
    end

    return self
end

--- The data as loaded (smoothed), and where it came from, for tests.
function LabMo.data() return loadData(), SOURCE end

-- the game's instance
local inst = LabMo.new()
LabMo.step = inst.step
LabMo.inst = inst
-- (the NaN-sensitive helpers, for dev/nan/CasesFigures.lua)
LabMo._nan = { sm = sm, sign = sign }

return LabMo
