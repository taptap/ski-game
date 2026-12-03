-- The first-person arms, hands, poles and skis, posed each frame. Port of Cold Smoke's src/07d_fpv.js: the arm with a
-- wrist (solveArm, L224-267), where a skier holds the hands seen from the eyes (carryFrame / carry, L270-332, Variants
-- 'fphand' b), the figure's pose taken over with a weight of its own (F.pose, L334-405: the hands lag on springs, the
-- poles swing from the fists, a planted pole holds the hand, the double-pole reach and drive, a soft floor between the
-- fists), the skis slid forward to keep their tips in the picture (slide, L406-431), and the per-frame state of
-- F.tick (L889-919: what shows, the snow on the kit).
--
-- Pure Lua in the original frame (x right, y up, -z downhill); vectors are 1-based {x, y, z}, matrices 1-based
-- column-major arrays of 16. Nothing here touches the engine: figures/Fpv.lua draws what this poses.
-- Bones (as the original's): per side 1 upper arm, 2 forearm, 3 hand, 4 pole, 5 ski; side 1 = right (sg 1), 2 = left
-- (sg -1, worked in the mirror and flipped back).
-- Written without per-frame tables (scalars and tables kept from frame to frame): the first transcription with the
-- original's v3 helpers allocated ~52 KB a frame. That version is kept as scripts/dev/fpv/FpvPoseRef.lua, and
-- dev/fpv/RunFpCheck.lua runs both side by side in the game; dev/TestFpv.lua checks solveArm against the original.

local MU = require("core.MathUtil")
local G = require("core.Game")
local CO = require("camera.CameraOut")
local SDEF = require("figures.SkierDefs")

local sqrt, abs, sin, cos, exp, atan, asin, acos, tan, min, max, floor = math.sqrt, math.abs, math.sin, math.cos, math.exp,
    math.atan, math.asin, math.acos, math.tan, math.min, math.max, math.floor
local PI, TAU = math.pi, math.pi * 2
local clamp, sat, lerp, smooth, damp = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp
local hypot = MU.jshypot
-- (exact NaN test: this engine's Lua VM compares a NaN as equal to everything, so `x ~= x` misses it; verify-nan.md)
local isnan = MU.isnan

local P = {}

-- ---------------------------------------------------------------- constants (07d_fpv.js L10-27, L224, L280-282, L411-413)
local L1, L2 = 0.30, 0.26
local LA = L1 + L2
local HW = { 0.020, -0.030, 0.082 }
local HC, HS = 0.940, 0.342
local TH0 = acos(HS)
-- from the arm's space to the hand's (column-major)
local AH = { 1, 0, 0, 0, 0, HC, HS, 0, 0, -HS, HC, 0, HW[1], HW[2] - HS * LA, HW[3] + HC * LA, 1 }
local POLE = { len = 1.14, basket = 1.045, r = 0.0165, piv = 0.030 }
local LIM = { tw0 = 0.20, twLo = -1.20, twHi = 1.45, wU = 0.63, wR = 0.40, pBack = 0.20, pFwd = 0.80, skew = 0.14 }
local CARRY = { out = 0.30, dn = 0.50, fw = 0.26, keep = 0.85, mean = 1.1, reach = 0.52 }
local LENSCUT = { 0.80, 1.00 }
local YAWMAX = 0.6
local SLIDE = { y = -0.70, max = 0.46, out = 2.2, back = 7 }
local TV0 = { slideY = -0.50, slideMax = 0.30, close = 0.04, lens = 0.06, blur = 0.04, sink = 0.020, gather = 1, flat = 0.55 }
P.L1, P.L2, P.LA, P.HW, P.HC, P.HS, P.POLE, P.LIM, P.CARRY, P.LENSCUT, P.SLIDE = L1, L2, LA, HW, HC, HS, POLE, LIM, CARRY, LENSCUT, SLIDE

-- the view of the ski tips has numbers of its own (camera/Views.lua VD.tips); TV0 when they are missing
local function tv()
    local d = G.viewDefs
    if d and d.tips and d.tips.lens ~= nil then return d.tips end
    return TV0
end
P.tv = tv

-- ---------------------------------------------------------------- small helpers (00_util.js v3 / m4, without tables)
-- v3.norm: (|v| || 1), so 0 and NaN lengths leave the vector as it is
local function norm3(x, y, z)
    local l = hypot(x, y, z)
    if l == 0 or isnan(l) then l = 1 end
    return x / l, y / l, z / l
end
local function cross3(ax, ay, az, bx, by, bz) return ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx end
local function set3(v, x, y, z) v[1] = x; v[2] = y; v[3] = z; return v end
local function setBasis(m, xx, xy, xz, yx, yy, yz, zx, zy, zz, tx, ty, tz)
    m[1], m[2], m[3], m[4] = xx, xy, xz, 0
    m[5], m[6], m[7], m[8] = yx, yy, yz, 0
    m[9], m[10], m[11], m[12] = zx, zy, zz, 0
    m[13], m[14], m[15], m[16] = tx, ty, tz, 1
    return m
end
-- o = a * b (m4.mul; o must not be a or b)
local function m4mulInto(o, a, b)
    for c = 0, 3 do
        local c4 = c * 4
        local b1, b2, b3, b4 = b[c4 + 1], b[c4 + 2], b[c4 + 3], b[c4 + 4]
        for r = 1, 4 do
            o[c4 + r] = a[r] * b1 + a[4 + r] * b2 + a[8 + r] * b3 + a[12 + r] * b4
        end
    end
    return o
end
local function newMat() return { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } end
P.m4mulInto, P.newMat = m4mulInto, newMat
-- Math.tanh (fdlibm's form; agrees with V8 to the last bit or two)
local function tanh(x)
    local ax = abs(x)
    if ax > 22 then
        if isnan(x) then return x end          -- (a NaN comes here on this VM; elsewhere the arithmetic keeps it)
        return x > 0 and 1 or -1
    end
    local t = exp(-2 * ax)
    local r = (1 - t) / (1 + t)
    return x < 0 and -r or r
end
-- Math.round: halves go up
local function wrapPi(a) return a - TAU * floor(a / TAU + 0.5) end
-- the mesher's smooth min (06_sdfmesh.js sd.smin, NaN kept)
local function smin(a, b, k)
    local d = a - b
    local h = k - (d < 0 and -d or d)
    -- (JS `a < b ? a : b <= a ? b : NaN`, `!(h > 0)`: the NaN cases spelt out, this VM's NaN comparisons are true)
    local m
    if isnan(a) or isnan(b) then m = 0 / 0 elseif a < b then m = a else m = b end
    if not (h > 0) or isnan(h) then return m end
    local q = h / k
    return m - q * q * k * 0.25
end
P.smin = smin

-- ---------------------------------------------------------------- the arm (L224-267)
local PB = newMat()            -- (scratch: the pole's frame before AH)
local function ensureArm(A)
    local m = A.m
    for i = 1, 4 do if not m[i] then m[i] = newMat() end end
    if not A.S then
        A.S, A.E, A.W, A.G = { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }
        A.hx, A.hy, A.hz, A.ap, A.f, A.Xf, A.Yf = { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }
        A.tip, A.O = { 0, 0, 0 }, { 0, 0, 0 }
    end
end

-- Worked out for a right arm in the figure's own space (origin on the snow between the skis, +y up from the snow, -z
-- the way the skis point); the left arm is the same in a mirror. The hand gets a wrist: the pole says how the forearm
-- is turned (as far as a forearm turns); how far the pole leans from the forearm is shared between the wrist bending
-- and the pole turning in the fist, the lower fingers opening to let it swing forward for a plant.
---@param A table the side's state (tau, init, m; outputs written into it)
---@param S number[] shoulder
---@param Gp number[] where the fist is wanted
---@param d number[] which way the pole points
---@param Eh number[] where the figure's elbow hangs (only its side is used)
---@param hold number how planted the pole is (0..1)
---@param T number[]|nil the pole tip in the snow
---@param dt number seconds (0: no time has passed)
local function solveArm(A, S, Gp, d, Eh, hold, T, dt)
    ensureArm(A)
    local Sx, Sy, Sz = S[1], S[2], S[3]
    local Gx, Gy, Gz = Gp[1], Gp[2], Gp[3]
    local ehx, ehy, ehz = Eh[1], Eh[2], Eh[3]
    local ax, ay, az = d[1] * -1, d[2] * -1, d[3] * -1
    local Ex, Ey, Ez = ehx, ehy, ehz
    local fx, fy, fz = norm3(Gx - Ex, Gy - Ey, Gz - Ez)
    local Wx, Wy, Wz = Gx + fx * -0.087, Gy + fy * -0.087, Gz + fz * -0.087
    local hxx, hxy, hxz, hyx, hyy, hyz, hzx, hzy, hzz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    local apx, apy, apz = 0.0, 0.0, 0.0
    local Xx, Xy, Xz, Yx, Yy, Yz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    local tau = A.tau
    local dW, dP, bS = 0.0, 0.0, 0.0
    local Px, Py, Pz = Gx, Gy, Gz        -- PV: where in the fist the pole turns
    for it = 0, 3 do
        -- the elbow, on the side the figure's elbow is on
        local mx, my, mz = Sx + (Wx - Sx) * 0.5, Sy + (Wy - Sy) * 0.5, Sz + (Wz - Sz) * 0.5
        local dnx, dny, dnz = norm3(Wx - Sx, Wy - Sy, Wz - Sz)
        local px, py, pz = ehx - mx, ehy - my, ehz - mz
        local pdn = px * dnx + py * dny + pz * dnz
        px, py, pz = px - dnx * pdn, py - dny * pdn, pz - dnz * pdn
        if hypot(px, py, pz) < 1e-4 then px, py, pz = 0, -1, 0.3 end
        px, py, pz = norm3(px, py, pz)
        local L = hypot(Wx - Sx, Wy - Sy, Wz - Sz)
        local Lc = clamp(L, abs(L1 - L2) + 1e-3, L1 + L2 - 2e-4)
        local x = (L1 * L1 - L2 * L2 + Lc * Lc) / (2 * Lc)
        local h = sqrt(max(0, L1 * L1 - x * x))
        if it == 3 then
            -- (a hand out of reach is brought back within it, the last time round)
            local shx, shy, shz = Sx + dnx * Lc - Wx, Sy + dny * Lc - Wy, Sz + dnz * Lc - Wz
            Wx, Wy, Wz = Wx + shx, Wy + shy, Wz + shz
            Gx, Gy, Gz = Gx + shx, Gy + shy, Gz + shz
            Px, Py, Pz = Px + shx, Py + shy, Pz + shz
        end
        Ex, Ey, Ez = Sx + dnx * x + px * h, Sy + dny * x + py * h, Sz + dnz * x + pz * h
        fx, fy, fz = norm3(Wx - Ex, Wy - Ey, Wz - Ez)
        Xx, Xy, Xz = norm3(cross3(px, py, pz, dnx, dny, dnz))
        local xf = Xx * fx + Xy * fy + Xz * fz
        Xx, Xy, Xz = norm3(Xx - fx * xf, Xy - fy * xf, Xz - fz * xf)
        Yx, Yy, Yz = cross3(Xx, Xy, Xz, fx, fy, fz)
        if it == 3 then break end
        if hold > 0 and T then
            local tx, ty, tz = norm3(Px - T[1], Py - T[2], Pz - T[3])
            ax, ay, az = norm3(ax + (tx - ax) * hold, ay + (ty - ay) * hold, az + (tz - az) * hold)
        end
        -- how the forearm is turned: the pole asks, the forearm goes as far as it can (a pole laid along the forearm
        -- does not ask)
        if it == 0 then
            local aX, aY = ax * Xx + ay * Xy + az * Xz, ax * Yx + ay * Yy + az * Yz
            local D = wrapPi(atan(-aX, aY) - LIM.tw0)
            local hi, lo = LIM.twHi - LIM.tw0, LIM.twLo - LIM.tw0
            local g = (D > 0 and hi * tanh(D / hi) or lo * tanh(D / lo)) * smooth(PI, 2.2, abs(D))
            local want = LIM.tw0 + smooth(0.10, 0.40, hypot(aX, aY)) * g
            if A.init or not (dt > 0) then
                tau = A.init and want or A.tau
            else
                tau = damp(A.tau, want, 16, dt)
            end
        end
        local ct, sn = cos(tau), sin(tau)
        local nsn = -sn
        local rx, ry, rz = Yx * ct + Xx * nsn, Yy * ct + Xy * nsn, Yz * ct + Xz * nsn
        hxx, hxy, hxz = Xx * ct + Yx * sn, Xy * ct + Yy * sn, Xz * ct + Yz * sn
        -- how far the pole leans from the forearm (0 = along it, positive toward the thumb's side), and how far it
        -- stands out of the hand's own plane
        local th = atan(ax * rx + ay * ry + az * rz, ax * fx + ay * fy + az * fz)
        if th < -PI / 2 then th = th + TAU end
        local be = asin(clamp(ax * hxx + ay * hxy + az * hxz, -1, 1))
        local del = th - TH0
        if del < 0 then dW = max(del * 0.72, -LIM.wU) else dW = min(del * 0.35, LIM.wR) end
        dP = clamp(del - dW, -LIM.pBack, LIM.pFwd)
        -- (what is left over a planted pole takes from the wrist all the same: its tip is held; a free pole just does
        -- not go all the way)
        local rest = del - dW - dP
        dW = clamp(dW + rest * lerp(0.15, 1, hold), -0.78 - 1.2 * hold, 0.60 + 1.15 * hold)
        bS = clamp(be, -LIM.skew, LIM.skew)
        bS = bS + (be - bS) * hold
        local cw, sw = cos(TH0 + dW), sin(TH0 + dW)
        hyx, hyy, hyz = fx * cw + rx * sw, fy * cw + ry * sw, fz * cw + rz * sw
        hzx, hzy, hzz = cross3(hxx, hxy, hxz, hyx, hyy, hyz)
        local tpa = TH0 + dW + dP
        local cb = cos(bS)
        local k1, k2, k3 = cos(tpa) * cb, sin(tpa) * cb, sin(bS)
        apx, apy, apz = norm3(fx * k1 + rx * k2 + hxx * k3, fy * k1 + ry * k2 + hxy * k3, fz * k1 + rz * k2 + hxz * k3)
        Px, Py, Pz = Gx + hyx * POLE.piv, Gy + hyy * POLE.piv, Gz + hyz * POLE.piv
        Wx = Gx + (hxx * HW[1] + hyx * HW[2] + hzx * HW[3])
        Wy = Gy + (hxy * HW[1] + hyy * HW[2] + hzy * HW[3])
        Wz = Gz + (hxz * HW[1] + hyz * HW[2] + hzz * HW[3])
    end
    A.tau = tau
    A.twist = atan(hxx * Yx + hxy * Yy + hxz * Yz, hxx * Xx + hxy * Xy + hxz * Xz)
    A.dW = dW; A.dP = dP; A.bS = bS
    A.open = smooth(0.10, 0.75, dP) * 1.5
    do
        local ux, uy, uz = norm3(Ex - Sx, Ey - Sy, Ez - Sz)
        A.bend = acos(clamp(ux * fx + uy * fy + uz * fz, -1, 1))
    end
    set3(A.S, Sx, Sy, Sz); set3(A.E, Ex, Ey, Ez); set3(A.W, Wx, Wy, Wz); set3(A.G, Gx, Gy, Gz)
    set3(A.hx, hxx, hxy, hxz); set3(A.hy, hyx, hyy, hyz); set3(A.hz, hzx, hzy, hzz); set3(A.ap, apx, apy, apz)
    set3(A.f, fx, fy, fz); set3(A.Xf, Xx, Xy, Xz); set3(A.Yf, Yx, Yy, Yz)
    -- ---- what each part is carried by
    local Zux, Zuy, Zuz = norm3(Sx - Ex, Sy - Ey, Sz - Ez)
    local xz = Xx * Zux + Xy * Zuy + Xz * Zuz
    local Xux, Xuy, Xuz = norm3(Xx - Zux * xz, Xy - Zuy * xz, Xz - Zuz * xz)
    local Yux, Yuy, Yuz = cross3(Zux, Zuy, Zuz, Xux, Xuy, Xuz)
    setBasis(A.m[1], Xux, Xuy, Xuz, Yux, Yuy, Yuz, Zux, Zuy, Zuz, Sx, Sy, Sz)
    local Zfx, Zfy, Zfz = fx * -1, fy * -1, fz * -1
    setBasis(A.m[2], Xx, Xy, Xz, Yx, Yy, Yz, Zfx, Zfy, Zfz, Ex + Zfx * L1, Ey + Zfy * L1, Ez + Zfz * L1)
    local c1x, c1y, c1z = hyx * HC + hzx * HS, hyy * HC + hzy * HS, hyz * HC + hzz * HS
    local c2x, c2y, c2z = hyx * -HS + hzx * HC, hyy * -HS + hzy * HC, hyz * -HS + hzz * HC
    setBasis(A.m[3], hxx, hxy, hxz, c1x, c1y, c1z, c2x, c2y, c2z, Wx + c2x * LA, Wy + c2y * LA, Wz + c2z * LA)
    local hza = hzx * apx + hzy * apy + hzz * apz
    local Zpx, Zpy, Zpz = norm3(hzx - apx * hza, hzy - apy * hza, hzz - apz * hza)
    local Ox, Oy, Oz = Px + apx * -POLE.piv, Py + apy * -POLE.piv, Pz + apz * -POLE.piv
    local qx, qy, qz = cross3(apx, apy, apz, Zpx, Zpy, Zpz)
    setBasis(PB, qx, qy, qz, apx, apy, apz, Zpx, Zpy, Zpz, Ox, Oy, Oz)
    m4mulInto(A.m[4], PB, AH)
    set3(A.tip, Ox + apx * -POLE.len, Oy + apy * -POLE.len, Oz + apz * -POLE.len)
    set3(A.O, Ox, Oy, Oz)
    return A
end
P.solveArm = solveArm

-- ---------------------------------------------------------------- where the hands are held (L270-332)
local function carryOn() return true end      -- (Variants 'fphand' b, the default)
P.carryOn = carryOn

local F = { on = false, k = 0.0, tk = 0.0, vis = false, posed = false, arms = true, hideFig = false, swap = 0.55,
    yawOff = 0.0, lensCut = nil, ready = true, dead = false }
P.F = F

local function mkSide(sg)
    return { sg = sg, init = true, init0 = true, tau = LIM.tw0, dW = 0.0, dP = 0.0, bS = 0.0, open = 0.0, bend = 0.0, twist = 0.0,
        o = { 0.0, 0.0, 0.0 }, ov = { 0.0, 0.0, 0.0 }, pd = { 0.0, 0.0 }, pdv = { 0.0, 0.0 }, m = {}, M = {}, foot = nil, cm = nil,
        hold = 0.0, tipW = { 0.0, 0.0, 0.0 }, eh = { 0.0, 0.0, 0.0 }, eh0 = { 0.0, 0.0, 0.0 },
        -- (this frame's inputs in the side's own (mirrored) space)
        iSh = { 0.0, 0.0, 0.0 }, iG1 = { 0.0, 0.0, 0.0 }, iD = { 0.0, 0.0, 0.0 }, iT = { 0.0, 0.0, 0.0 },
        Mf = { newMat(), newMat(), newMat(), newMat() }, ski = newMat() }
end
local SD = { mkSide(1), mkSide(-1) }
P.sides = SD
-- the left side's matrices flipped back (o = Sx * m * Sx, Sx = diag(-1, 1, 1))
local function flipInto(o, m)
    for i = 1, 16 do o[i] = m[i] end
    o[2] = -o[2]; o[3] = -o[3]; o[5] = -o[5]; o[9] = -o[9]; o[13] = -o[13]
    return o
end
-- the skier's change of speed as the body feels it (figure's space), the step to take, how much of the hands' own
-- motion shows
local PH = { v = { 0.0, 0.0, 0.0 }, vOK = false, a = { 0.0, 0.0, 0.0 }, dt = 0.0, own = 1.0, snow = 0.22, slide = 0.0, sink = 0.0,
    slideWant = 0.0 }
P.phys = PH

-- the lens and the body's frame, in the figure's space (world: SkierPose.world); written into CF
local CF = { C = { 0.0, 0.0, 0.0 }, X = { 0.0, 0.0, 0.0 }, U = { 0.0, 0.0, 0.0 }, Z = { 0.0, 0.0, 0.0 } }
local function carryFrame(world)
    local c = CO.R.cam
    local R = world and world.root
    if not c or not R then return nil end
    local o = CO.R.origin
    local o1, o2, o3 = 0, 0, 0
    if o then o1, o2, o3 = o[1], o[2], o[3] end
    local q1, q2, q3 = c.pos[1] - o1 - R[13], c.pos[2] - o2 - R[14], c.pos[3] - o3 - R[15]
    set3(CF.C, q1 * R[1] + q2 * R[2] + q3 * R[3], q1 * R[5] + q2 * R[6] + q3 * R[7], q1 * R[9] + q2 * R[10] + q3 * R[11])
    -- the eyes' own frame as the body carries them (Views: G.fpBody, where the head faces and how far the lens is
    -- tipped with the lean, without the looking about): ahead, across, up; in the world, then in the figure's space
    local B = G.fpBody
    local fw1, fw2, fw3, X1, X2, X3, U1, U2, U3
    if B then
        fw1, fw2, fw3 = sin(B.yaw), 0, -cos(B.yaw)
        local xh1, xh3 = cos(B.yaw), sin(B.yaw)
        local cr, sr = cos(B.roll), sin(B.roll)
        X1, X2, X3 = xh1 * cr, sr, xh3 * cr
        U1, U2, U3 = -xh1 * sr, cr, -xh3 * sr
    else
        fw1, fw2, fw3 = -R[9], -R[10], -R[11]
        X1, X2, X3 = R[1], R[2], R[3]
        U1, U2, U3 = R[5], R[6], R[7]
    end
    local Zm1 = fw1 * R[1] + fw2 * R[2] + fw3 * R[3]
    local Zm2 = fw1 * R[5] + fw2 * R[6] + fw3 * R[7]
    local Zm3 = fw1 * R[9] + fw2 * R[10] + fw3 * R[11]
    local Xm1, Xm2, Xm3 = X1 * R[1] + X2 * R[2] + X3 * R[3], X1 * R[5] + X2 * R[6] + X3 * R[7], X1 * R[9] + X2 * R[10] + X3 * R[11]
    local Um1, Um2, Um3 = U1 * R[1] + U2 * R[2] + U3 * R[3], U1 * R[5] + U2 * R[6] + U3 * R[7], U1 * R[9] + U2 * R[10] + U3 * R[11]
    local Z1, Z2, Z3 = -Zm1, -Zm2, -Zm3
    -- (the hands are held in front of the chest, not the eyes: the frame is turned back toward where the shoulders face,
    -- to within YAWMAX of it)
    local J = world.J
    if J and J.shL and J.shR then
        local sx, sz = J.shR[1] - J.shL[1], J.shR[3] - J.shL[3]
        local fa = atan(sz, sx)
        local fe = atan(Zm1, -Zm3)
        local d = atan(sin(fe - fa), cos(fe - fa))
        local ex = d - clamp(d, -YAWMAX, YAWMAX)
        if ex ~= 0 then
            local cc, sn = cos(-ex), sin(-ex)
            Xm1, Xm3 = Xm1 * cc - Xm3 * sn, Xm1 * sn + Xm3 * cc
            Um1, Um3 = Um1 * cc - Um3 * sn, Um1 * sn + Um3 * cc
            Z1, Z3 = Z1 * cc - Z3 * sn, Z1 * sn + Z3 * cc
        end
        F.yawOff = ex
    end
    set3(CF.X, Xm1, Xm2, Xm3); set3(CF.U, Um1, Um2, Um3); set3(CF.Z, Z1, Z2, Z3)
    return CF
end
P.carryFrame = carryFrame

-- G1 (the side's own space) carried toward where a skier holds the hand; written in place. Also sets A.eh.
local function carry(A, sg, G1, Sh, w, cf, dt)
    -- (in the mirrored space the left hand is worked in, the right's numbers do for it; across runs from the left
    -- shoulder to the right: mirrored it points to the left, and the left hand's outside is the other way)
    local C1, C2, C3 = cf.C[1] * sg, cf.C[2], cf.C[3]
    local X1, X2, X3 = cf.X[1] * sg, cf.X[2], cf.X[3]
    local U1, U2, U3 = cf.U[1] * sg, cf.U[2], cf.U[3]
    local Z1, Z2, Z3 = cf.Z[1] * sg, cf.Z[2], cf.Z[3]
    local o1, o2, o3 = X1, X2, X3
    if sg < 0 then o1, o2, o3 = X1 * -1, X2 * -1, X3 * -1 end
    local H1 = C1 + o1 * CARRY.out + U1 * -CARRY.dn + Z1 * -CARRY.fw
    local H2 = C2 + o2 * CARRY.out + U2 * -CARRY.dn + Z2 * -CARRY.fw
    local H3 = C3 + o3 * CARRY.out + U3 * -CARRY.dn + Z3 * -CARRY.fw
    -- the figure's own motion of this hand, about its slow average, off its shoulder
    local r1, r2, r3 = G1[1] - Sh[1], G1[2] - Sh[2], G1[3] - Sh[3]
    if not A.cm then A.cm = { 0.0, 0.0, 0.0 }; A.cmOK = false end
    local cm = A.cm
    if not A.cmOK or A.init or not (dt > 0) then
        set3(cm, r1, r2, r3); A.cmOK = true
    else
        local e = 1 - exp(-dt / CARRY.mean)
        cm[1] = cm[1] + (r1 - cm[1]) * e; cm[2] = cm[2] + (r2 - cm[2]) * e; cm[3] = cm[3] + (r3 - cm[3]) * e
    end
    local T1, T2, T3 = H1 + (r1 - cm[1]) * CARRY.keep, H2 + (r2 - cm[2]) * CARRY.keep, H3 + (r3 - cm[3]) * CARRY.keep
    -- (and never further from the shoulder than a bent arm holds it)
    do
        local v1, v2, v3 = T1 - Sh[1], T2 - Sh[2], T3 - Sh[3]
        local l = hypot(v1, v2, v3)
        local lm = CARRY.reach
        if l > lm then T1, T2, T3 = Sh[1] + v1 * (lm / l), Sh[2] + v2 * (lm / l), Sh[3] + v3 * (lm / l) end
    end
    -- the elbow is let hang down and a little out, as a held arm's does
    local e1 = Sh[1] + o1 * 0.14 + (U1 * -0.32 + Z1 * 0.04)
    local e2 = Sh[2] + o2 * 0.14 + (U2 * -0.32 + Z2 * 0.04)
    local e3 = Sh[3] + o3 * 0.14 + (U3 * -0.32 + Z3 * 0.04)
    local h0 = A.eh0
    set3(A.eh, h0[1] + (e1 - h0[1]) * w, h0[2] + (e2 - h0[2]) * w, h0[3] + (e3 - h0[3]) * w)
    set3(G1, G1[1] + (T1 - G1[1]) * w, G1[2] + (T2 - G1[2]) * w, G1[3] + (T3 - G1[3]) * w)
end

-- ---------------------------------------------------------------- the skis' tips (L406-431)
-- the skis are drawn slid forward along their own line, on the snow as they are, just far enough to keep their tips
-- in the picture, never further than SLIDE.max; slowly on the way out
local function slide(world, dt)
    local want = 0.0
    local tk = F.tk or 0
    local mx = lerp(SLIDE.max, tv().slideMax, tk)
    local c, R = CO.R.cam, world and world.root
    local a, b = SD[1].foot, SD[2].foot
    if c and c.up and R and a and b then
        local o = CO.R.origin
        local o1, o2, o3 = 0, 0, 0
        if o then o1, o2, o3 = o[1], o[2], o[3] end
        -- (the middle of the two tips' upper ends, and the way the skis point)
        local x = (a[13] + b[13]) * 0.5 + (a[5] + b[5]) * 0.0685 - (a[9] + b[9]) * 0.4775
        local y = (a[14] + b[14]) * 0.5 + (a[6] + b[6]) * 0.0685 - (a[10] + b[10]) * 0.4775
        local z = (a[15] + b[15]) * 0.5 + (a[7] + b[7]) * 0.0685 - (a[11] + b[11]) * 0.4775
        local P1 = R[1] * x + R[5] * y + R[9] * z + R[13]
        local P2 = R[2] * x + R[6] * y + R[10] * z + R[14]
        local P3 = R[3] * x + R[7] * y + R[11] * z + R[15]
        local dm1, dm2, dm3 = -(a[9] + b[9]) * 0.5, -(a[10] + b[10]) * 0.5, -(a[11] + b[11]) * 0.5
        local D1 = R[1] * dm1 + R[5] * dm2 + R[9] * dm3
        local D2 = R[2] * dm1 + R[6] * dm2 + R[10] * dm3
        local D3 = R[3] * dm1 + R[7] * dm2 + R[11] * dm3
        local v1, v2, v3 = P1 - c.pos[1] + o1, P2 - c.pos[2] + o2, P3 - c.pos[3] + o3
        local k = lerp(SLIDE.y, tv().slideY, tk) * tan(c.fovY / 2)
        local up, fw = c.up, c.fwd
        local a0 = v1 * up[1] + v2 * up[2] + v3 * up[3]
        local a1 = D1 * up[1] + D2 * up[2] + D3 * up[3]
        local b0 = v1 * fw[1] + v2 * fw[2] + v3 * fw[3]
        local b1 = D1 * fw[1] + D2 * fw[2] + D3 * fw[3]
        local den = a1 - k * b1
        -- (how far along D the tip has to go to stand at SLIDE.y of the picture's half height)
        local raw
        if b0 > 0.15 and den > 0.05 then raw = (k * b0 - a0) / den else raw = (a0 < 0) and mx or 0 end
        want = smin(-smin(-raw, 0, 0.06), mx, 0.10)
        -- (the original keeps a NaN here: its try/catch only turns a thrown error into 0. The port's `want ~= want`
        -- guard never fired on this VM, so the old behaviour was already the original's and the guard is gone)
    end
    if SD[1].init0 or not (dt > 0) then
        if SD[1].init0 then PH.slide = want end
    else
        PH.slide = damp(PH.slide, want, (want < PH.slide) and SLIDE.back or SLIDE.out, dt)
    end
    SD[1].init0 = false
    PH.slideWant = want
end

-- ---------------------------------------------------------------- each frame: the figure's pose taken over (L334-405)
local KM = { 0.0030, 0.0042, 0.0026 }
local ACC = { 0.0, 0.0, 0.0 }
---@param world table SkierPose.world (J, F, root)
---@param root table G.root {pos, fwd, nrm}
---@param dt number seconds since the last pose (0: no time has passed)
function P.pose(world, root, dt)
    local B = SDEF.B
    local J = world.J
    local S, ps = G.s, G.pose or TV0
    -- what the body is being pushed by: the change of the skier's velocity in the figure's axes, eased over a couple
    -- of frames
    if S and dt > 0 then
        local Y1, Y2, Y3 = norm3(root.nrm[1], root.nrm[2], root.nrm[3])
        local f = root.fwd
        local X1, X2, X3 = norm3(cross3(Y1, Y2, Y3, f[1] * -1, f[2] * -1, f[3] * -1))
        local Z1, Z2, Z3 = cross3(X1, X2, X3, Y1, Y2, Y3)
        local v = S.v
        if PH.vOK then
            local k = 1 / dt
            local ax = clamp((v[1] - PH.v[1]) * k, -60, 60)
            local ay = clamp((v[2] - PH.v[2]) * k, -60, 60)
            local az = clamp((v[3] - PH.v[3]) * k, -60, 60)
            local e = 1 - exp(-dt * 30)
            local m1, m2, m3 = X1 * ax + X2 * ay + X3 * az, Y1 * ax + Y2 * ay + Y3 * az, Z1 * ax + Z2 * ay + Z3 * az
            PH.a[1] = PH.a[1] + (m1 - PH.a[1]) * e; PH.a[2] = PH.a[2] + (m2 - PH.a[2]) * e; PH.a[3] = PH.a[3] + (m3 - PH.a[3]) * e
        end
        set3(PH.v, v[1], v[2], v[3]); PH.vOK = true
    elseif not S then
        PH.a[1] = 0; PH.a[2] = 0; PH.a[3] = 0
    end
    local tuck = sat(ps.tuck or 0)
    local own = PH.own
    local fq = ps.dp or 0
    local dropK = smooth(0, 0.7, F.tk or 0)
    -- (a double-pole stroke seen from the helmet: the hands are carried higher and further forward through the reach,
    -- and let down and out over the first part of the drive. rch: how much, by the stroke's phase; dr: the drive)
    local dpOK = 0.0
    if fq > 0 then dpOK = (1 - tuck) * (1 - sat(ps.air or 0)) * (1 - smooth(0.14, 0.5, abs(ps.lean or 0))) end
    local rch = dpOK > 0 and smooth(0, 0.12, fq) * smooth(0.50, 0.24, fq) * dpOK or 0
    local dr = dpOK > 0 and smooth(0.22, 0.46, fq) * smooth(0.62, 0.50, fq) * dpOK or 0
    local cw = 0.0
    if carryOn() then
        local fw = G.flight and (G.flight.w or 0) or 0
        cw = own * (1 - tuck) * (1 - dropK) * (1 - sat(max((ps.air or 0) / 0.5, fw)))
    end
    local cf = cw > 0 and carryFrame(world) or nil
    for k = 1, 2 do
        local A = SD[k]
        local sg = A.sg
        local right = sg > 0
        local hold = sat((right and J.plantedR or J.plantedL) or 0)
        local sh, el, gr = right and J.shR or J.shL, right and J.elbowR or J.elbowL, right and J.gripR or J.gripL
        local pd0, tp0 = right and J.poleDR or J.poleDL, right and J.tipR or J.tipL
        local Sh = set3(A.iSh, sh[1] * sg, sh[2], sh[3])
        local Eh = set3(A.eh0, el[1] * sg, el[2], el[3])
        local G0x, G0y, G0z = gr[1] * sg, gr[2], gr[3]
        local T = set3(A.iT, tp0[1] * sg, tp0[2], tp0[3])
        set3(ACC, PH.a[1] * sg, PH.a[2], PH.a[3])
        -- the hand: carried where the figure has it, hanging back a little from every shove (a landing drops it, a turn
        -- swings it wide), and settling
        if A.init or not (dt > 0) then
            A.o[1], A.o[2], A.o[3] = 0, 0, 0; A.ov[1], A.ov[2], A.ov[3] = 0, 0, 0
            A.pd[1], A.pd[2] = 0, 0; A.pdv[1], A.pdv[2] = 0, 0
        else
            local w, z = 15, 0.5
            local free = (1 - 0.7 * hold) * (1 - 0.6 * tuck)
            for i = 1, 3 do
                local to = clamp(-ACC[i] * KM[i], -0.07, 0.07) * free
                A.ov[i] = (A.ov[i] + w * w * (to - A.o[i]) * dt) / (1 + 2 * z * w * dt + w * w * dt * dt)
                A.o[i] = clamp(A.o[i] + A.ov[i] * dt, -0.09, 0.09)
            end
            -- the pole: hung from the fist, it swings a little behind every move of the hand (not once its tip is in
            -- the snow, nor clamped under an arm)
            local wp, zp = 11, 0.32
            local fr = (1 - hold) * (1 - tuck)
            for i = 1, 2 do
                local ai = (i == 2) and 3 or 1
                local to = clamp(-ACC[ai] * 0.011 - A.ov[ai] * 0.35, -0.16, 0.16) * fr
                A.pdv[i] = (A.pdv[i] + wp * wp * (to - A.pd[i]) * dt) / (1 + 2 * zp * wp * dt + wp * wp * dt * dt)
                A.pd[i] = clamp(A.pd[i] + A.pdv[i] * dt, -0.22, 0.22) * ((hold >= 1) and 0 or 1)
            end
        end
        local G1 = set3(A.iG1, G0x + A.o[1] * own, G0y + A.o[2] * own, G0z + A.o[3] * own)
        local d = set3(A.iD, norm3(pd0[1] * sg + A.pd[1] * own, pd0[2], pd0[3] + A.pd[2] * own))
        -- (where a skier's hands are, as the eyes see them)
        set3(A.eh, Eh[1], Eh[2], Eh[3])
        if cw > 0 and cf then carry(A, sg, G1, Sh, cw, cf, dt) end
        -- (on the way down to the view of the ski tips the hands are let down and back, out of the picture)
        if dropK > 0 then G1[1] = G1[1] + 0.10 * dropK; G1[2] = G1[2] - 0.45 * dropK; G1[3] = G1[3] + 0.32 * dropK end
        -- (a hand on a planted pole stays the pole's length from where the tip went in)
        if hold > 0 then
            local dv1, dv2, dv3 = G1[1] - T[1], G1[2] - T[2], G1[3] - T[3]
            local l = hypot(dv1, dv2, dv3)
            if l == 0 or isnan(l) then l = 1 end
            local l0 = hypot(G0x - T[1], G0y - T[2], G0z - T[3])
            local q = l0 / l
            local t1, t2, t3 = T[1] + dv1 * q, T[2] + dv2 * q, T[3] + dv3 * q
            set3(G1, G1[1] + (t1 - G1[1]) * hold, G1[2] + (t2 - G1[2]) * hold, G1[3] + (t3 - G1[3]) * hold)
        end
        if rch > 0 or dr > 0 then
            G1[1] = G1[1] + (0.15 * rch + 0.16 * dr) * own
            G1[2] = G1[2] + 0.21 * rch * own
            G1[3] = G1[3] - (0.16 * rch + 0.22 * dr) * own
        end
        -- (and a fist never comes in past a hand's breadth of the body's middle: a soft floor)
        do
            local mid = sg * (J.shR[1] + J.shL[1]) * 0.5
            local h = max(0.08 - abs(G1[1] - mid - 0.15), 0) / 0.08
            G1[1] = max(G1[1], mid + 0.15) + h * h * 0.02
        end
        solveArm(A, Sh, G1, d, A.eh, hold, T, dt)
        A.init = false; A.hold = hold
        for i = 1, 4 do A.M[i] = right and A.m[i] or flipInto(A.Mf[i], A.m[i]) end
        A.foot = world.F[(right and B.footR or B.footL) + 1]
        set3(A.tipW, A.tip[1] * sg, A.tip[2], A.tip[3])
    end
    -- (in soft snow, seen from down among them, the skis run a finger's breadth under the snow)
    do
        local snk = 0.0
        if S then snk = (tv().sink or 0) * smooth(0.3, 0.6, sat(S.powder or 0)) * (F.tk or 0) * (S.air and 0 or 1) end
        if dt > 0 and not SD[1].init0 then PH.sink = damp(PH.sink or 0, snk, 9, dt) else PH.sink = snk end
    end
    slide(world, dt)
    -- (and in the view of the ski tips they are two tips side by side at the foot of the picture: drawn a little closer
    -- together, not as far apart in a turn, not as far over on their edges)
    local Tv, tq = tv(), F.tk or 0
    for k = 1, 2 do
        local m = SD[k].ski
        local foot = SD[k].foot
        for i = 1, 16 do m[i] = foot[i] end
        local d, sg = PH.slide, SD[k].sg
        if tq > 0 then
            local g = (Tv.gather or 0) * tq
            local e = atan(m[5], m[6])
            local dl = e * (Tv.flat or 0) * tq
            local c, sn = cos(dl), sin(dl)
            for i = 0, 2 do
                local x, y = m[1 + i], m[5 + i]
                m[1 + i] = x * c + y * sn; m[5 + i] = y * c - x * sn
            end
            -- (a ski on its edge stands that much higher at its middle: it comes back down as it is laid flatter)
            m[13] = m[13] - (sg * Tv.close * tq + g * (m[13] - sg * 0.16))
            m[14] = m[14] - 0.049 * (sin(abs(e)) - sin(abs(e - dl)))
            m[15] = m[15] * (1 - 0.6 * g)
        end
        m[13] = m[13] - m[9] * d; m[14] = m[14] - (m[10] * d + PH.sink); m[15] = m[15] - m[11] * d
        SD[k].M[5] = m
    end
    F.posed = true
end

-- ---------------------------------------------------------------- each frame, from the views (F.tick, L889-919)
local NOEV = {}
--- dt: game seconds; fpc: how far the lens is into the helmet (0..1); tk: how far down to the ski tips (0..1);
--- board: on the snowboard. Returns whether the kit is shown.
function P.tick(dt, fpc, tk, board)
    F.k = fpc; F.tk = tk or 0; PH.dt = PH.dt + dt
    if fpc <= 0 then
        if F.posed then
            SD[1].init = true; SD[2].init = true; SD[1].init0 = true; PH.vOK = false; F.posed = false
        end
        PH.dt = 0
    end
    F.vis = F.ready and not F.dead and fpc >= F.swap
    PH.own = smooth(F.swap, 1, fpc)
    -- the view of the ski tips: the arms are drawn until they are down behind the lens, the figure is left out once the
    -- lens has left the helmet (or turned away under the lens: G.fpIn)
    F.arms = F.tk < 0.7 and not G.fpIn
    F.hideFig = F.vis and not board and (F.tk > 0.25 or (G.fpIn and true or false))
    -- (all of the figure within LENSCUT of the lens is left out: its head and neck never come into the picture)
    F.lensCut = (F.vis and not board and carryOn() and not F.hideFig) and LENSCUT or nil
    -- snow on gloves, cuffs and skis: a little always in the cold, more the deeper the snow is ridden, a lot after a
    -- fall; it wears off
    local S = G.s
    local want = 0.22 + 0.36 * sat(S.powder or 0)
    for _, e in ipairs(G.events or NOEV) do
        if e.type == "crash" then PH.snow = 1.25
        elseif e.type == "land" then PH.snow = max(PH.snow, 0.3 + 0.5 * sat(S.powder or 0) + 0.02 * (e.v or 0)) end
    end
    if PH.snow > want then PH.snow = max(want, PH.snow - dt * 0.07) else PH.snow = min(want, PH.snow + dt * 0.12) end
    return F.vis
end

-- (for dev/nan/CasesBoard.lua)
P.tanh, P.norm3 = tanh, norm3

return P
