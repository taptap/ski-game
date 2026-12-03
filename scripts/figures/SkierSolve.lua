-- The skier's pose solver: a handful of physical quantities in (the game's pose, see SkierDefs.P0), joint positions
-- and bone frames out. Line-by-line port of Cold Smoke's src/08_skier.js solve() (L120-602) for the skis (the
-- snowboard's solve2 is a separate, later port). Order (fixed, motion rules of tools/motion/README.md):
--   feet on the snow (sec.gnd) -> the hips' one height account H -> LabMo's pelvis -> knees by the boot rule (the legs
--   have one owner) -> boot flex -> trunk and head (LabMo mixed in) -> body capsules -> hands, elbows and poles with
--   every constraint done last -> LabMo's arms, poles re-aimed -> the 19 primary bone frames.
--
-- Hot path: no tables are created per frame. Vectors are scalars or preallocated {x, y, z} tables written in place;
-- the body capsules are flat scalar arrays. Every formula keeps the original's order of operations (golden test:
-- scripts/dev/TestSkierGolden.lua).
--
-- Usage:
--   local SS = require("figures.SkierSolve")
--   local r = SS.newResult()            -- once per consumer (the drawn figure, the camera's second solve, the bind pose)
--   SS.solve(p, sec, r)                 -- p: a full pose (P0 keys present), sec: the frame's state (SkierPose) or nil
--   r.J.<joint> = {x,y,z}, r.F[i + 1] = 16-array (column-major, bone i of SkierDefs.B; helpers 18-25, 27 untouched)
-- A solve with sec == nil uses a stateless sec (the original's SEC0): what the camera's first-person view asks.
-- LabMo is read from sec.lab (filled by figures/LabMo.lua), the snow under the skis from sec.gnd (GroundSolver).

local D = require("figures.SkierDefs")
local M3 = require("figures.Math3")
local Ease = require("figures.Ease")

local SS = {}

local sqrt, abs, sin, cos, exp, acos, asin, atan = math.sqrt, math.abs, math.sin, math.cos, math.exp, math.acos, math.asin, math.atan
local min, max = math.min, math.max
local PI = math.pi
local hyp3, hyp2, norm3 = M3.hyp3, M3.hyp2, M3.norm3
local basis, yawB, copyBasis, newBasis = M3.basis, M3.yawB, M3.copyBasis, M3.newBasis
local frameXY, fromB = M3.frameXY, M3.fromB
local ez = Ease.ez

local LEN, B, DP = D.LEN, D.B, D.DP
local P0 = D.P0
local CHG_H, LND_H = D.CHG_H, D.LND_H
local DP_C, DP_H, DP_A, DP_Z, DP_LOCUS, DP_LOCUS2 = D.DP_C, D.DP_H, D.DP_A, D.DP_Z, D.DP_LOCUS, D.DP_LOCUS2
local LABMO_LEG = 1.05      -- LabMo.LEG: the lab body's legs (hip to ankle 0.82 m) to the game skier's (0.86 m, in boots)

-- ---------------------------------------------------------------- small scalar helpers (00_util.js, 08_skier.js)
-- (a NaN goes through sat / clamp / smooth as in JS: NaN out. This VM's NaN comparisons are not IEEE (docs/port/
-- verify-nan.md), so the exact test sits inside the clamping branches, where a NaN lands here: in range costs nothing)
local isnan = require("core.MathUtil").isnan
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
local function clamp(x, a, b)
    if x < a then
        if isnan(x) then return x end
        return a
    elseif x > b then
        if isnan(x) then return x end
        return b
    end
    return x
end
local function lerp(a, b, t) return a + (b - a) * t end
local function smooth(a, b, x)
    local t = (x - a) / (b - a)
    if t < 0 then
        if not isnan(t) then t = 0 end
    elseif t > 1 then
        if not isnan(t) then t = 1 end
    end
    return t * t * (3 - 2 * t)
end
local function smin(a, b, k)
    local h = k - abs(a - b)
    if h < 0 then h = 0 end
    h = h / k
    return (a < b and a or b) - h * h * k * 0.25
end
local function wrap(q) return atan(sin(q), cos(q)) end
-- JS truthiness of a number (nil, 0 and NaN are false)
local function T(x) return x ~= nil and x ~= 0 and not isnan(x) end
-- `x || 0` for a number
local function o0(x) if x == nil or isnan(x) then return 0 end return x end

--- v3.norm(v3.lerp(a, b, t)) on scalars
local function nlerp(ax, ay, az, bx, by, bz, t)
    return norm3(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t)
end

--- slerp(a, b, t): along the arc at an even pace (straight blend when nearly parallel)
local function slerp(ax, ay, az, bx, by, bz, t)
    local c = clamp(ax * bx + ay * by + az * bz, -1, 1)
    local th = acos(c)
    local sn = sin(th)
    if sn < 1e-4 then return nlerp(ax, ay, az, bx, by, bz, t) end
    local ka, kb = sin((1 - t) * th) / sn, sin(t * th) / sn
    return norm3(ax * ka + bx * kb, ay * ka + by * kb, az * ka + bz * kb)
end

--- swingTo(a, b, t, via): by way of `via`, so two nearly opposite directions do not swing through nothing
local function swingTo(ax, ay, az, bx, by, bz, t, vx, vy, vz)
    local mx, my, mz = norm3(ax + bx + vx * 1.2, ay + by + vy * 1.2, az + bz + vz * 1.2)
    if t < 0.5 then return slerp(ax, ay, az, mx, my, mz, t * 2) end
    return slerp(mx, my, mz, bx, by, bz, t * 2 - 1)
end

--- spl(ks, t) for number values: a curve through keys {t, value} that passes each without stopping (no loop)
local function spl1(ks, t)
    local n = #ks - 1
    local i = 0
    while i < n - 1 and t > ks[i + 2][1] do i = i + 1 end
    local a, b = ks[i + 1], ks[i + 2]
    local h = b[1] - a[1]
    local u = sat((t - a[1]) / h)
    local u2 = u * u
    local u3 = u2 * u
    local ta, tb = 0, 0
    if i > 0 and i < n then ta = (ks[i + 2][2] - ks[i][2]) / (ks[i + 2][1] - ks[i][1]) end
    local j = i + 1
    if j > 0 and j < n then tb = (ks[j + 2][2] - ks[j][2]) / (ks[j + 2][1] - ks[j][1]) end
    return (2 * u3 - 3 * u2 + 1) * a[2] + (u3 - 2 * u2 + u) * h * ta + (-2 * u3 + 3 * u2) * b[2] + (u3 - u2) * h * tb
end


--- spl(ks, t) for vector values {t, {x, y, z}}: returns x, y, z (tangents per component, as the original's)
local function splV(ks, t)
    local n = #ks - 1
    local i = 0
    while i < n - 1 and t > ks[i + 2][1] do i = i + 1 end
    local a, b = ks[i + 1], ks[i + 2]
    local h = b[1] - a[1]
    local u = sat((t - a[1]) / h)
    local u2 = u * u
    local u3 = u2 * u
    local k0, k1, k2, k3 = 2 * u3 - 3 * u2 + 1, (u3 - 2 * u2 + u) * h, -2 * u3 + 3 * u2, (u3 - u2) * h
    local va, vb = a[2], b[2]
    local tax, tay, taz, tbx, tby, tbz = 0, 0, 0, 0, 0, 0
    if i > 0 and i < n then
        local da = ks[i + 2][1] - ks[i][1]
        local p1, p0 = ks[i + 2][2], ks[i][2]
        tax, tay, taz = (p1[1] - p0[1]) / da, (p1[2] - p0[2]) / da, (p1[3] - p0[3]) / da
    end
    local j = i + 1
    if j > 0 and j < n then
        local db = ks[j + 2][1] - ks[j][1]
        local p1, p0 = ks[j + 2][2], ks[j][2]
        tbx, tby, tbz = (p1[1] - p0[1]) / db, (p1[2] - p0[2]) / db, (p1[3] - p0[3]) / db
    end
    return k0 * va[1] + k1 * tax + k2 * vb[1] + k3 * tbx,
        k0 * va[2] + k1 * tay + k2 * vb[2] + k3 * tby,
        k0 * va[3] + k1 * taz + k2 * vb[3] + k3 * tbz
end
SS.spl1, SS.splV = spl1, splV

local fr = M3.fr

-- ---------------------------------------------------------------- the state of the solve in progress
-- (module locals, so hand() and the shape queries reach them as upvalues; solve() is not re-entrant)
local p, sec, J
local lean, sl, al, edge, tuck, air, stance, liftL, liftR, armL, armR = 0, 0, 0, 0, 0, 0, 0, 0, 0, nil, nil
local gL, gR, gM, gS, f, dpw, PL, id, ish, ibr, gd, c, dpy = 0, 0, 0, 0, 0, 0, 0, nil, 0, 0, nil, 0, 0
local csL, snL = 1, 0          -- cos / sin of the lean (the double-pole path's roll)
local dpNat = false            -- the double-pole path with its lead-in and lead-out points (新求解器)
local dpd, dpRel, dpOut, wide, reach = nil, 0, false, 0, 0
local pel                      -- J.pelvis
local pb, t1, t2, hb           -- result bases
local fbL0, fbR0               -- the skis' frames before the boot flex (the ones the poles keep clear of)
local fbl, fbr                 -- result bases after the boot flex (r.fbL / r.fbR)
local fb = newBasis()
local hf, hl, plB = newBasis(), newBasis(), newBasis()
local tmpB = newBasis()
local fbL0s, fbR0s = newBasis(), newBasis()
local tkwSide = { 0, 0 }

-- LabMo's mixB(a, b, w): w >= 1 -> b, else ortho(lerp(a.X, b.X, w), lerp(a.Y, b.Y, w)) (08f_labmo.js). Into o (o may be a).
local function mixB(o, a, b, w)
    if w >= 1 then return copyBasis(o, b) end
    local AX, AY, BX, BY = a.X, a.Y, b.X, b.Y
    local Xx, Xy, Xz = AX[1] + (BX[1] - AX[1]) * w, AX[2] + (BX[2] - AX[2]) * w, AX[3] + (BX[3] - AX[3]) * w
    local Yx, Yy, Yz = AY[1] + (BY[1] - AY[1]) * w, AY[2] + (BY[2] - AY[2]) * w, AY[3] + (BY[3] - AY[3]) * w
    -- ortho(X, Y): Y kept (normalised), X squared to it, Z = X x Y
    Yx, Yy, Yz = norm3(Yx, Yy, Yz)
    local dd = Xx * Yx + Xy * Yy + Xz * Yz
    local xx, xy, xz = norm3(Xx - Yx * dd, Xy - Yy * dd, Xz - Yz * dd)
    local X, Y, Z = o.X, o.Y, o.Z
    X[1], X[2], X[3] = xx, xy, xz
    Y[1], Y[2], Y[3] = Yx, Yy, Yz
    Z[1], Z[2], Z[3] = xy * Yz - xz * Yy, xz * Yx - xx * Yz, xx * Yy - xy * Yx
    return o
end
SS.mixB = mixB

-- ---------------------------------------------------------------- the double-pole path
-- (given for the upright figure; tipped over sideways with the body by the lean, about the line between the skis)
local function tipR(x, y, z) return x * csL + y * snL, -x * snL + y * csL, z end

local function dpLocus(u, side, yo)
    local cx, cy, cz = splV(dpNat and DP_LOCUS2 or DP_LOCUS, u)
    return tipR(cx * side, cy + yo, cz)
end

-- the point of the locus from which the planted tip T is exactly a pole length away (> 1: out of reach behind)
local function dpG(u, Tx, Ty, Tz, side, yo)
    local x, y, z = dpLocus(u, side, yo)
    return hyp3(x - Tx, y - Ty, z - Tz) - PL
end
local function dpSolveU(Tx, Ty, Tz, side, yo)
    if dpG(0, Tx, Ty, Tz, side, yo) <= 0 then return 0 end
    local g1 = dpG(1, Tx, Ty, Tz, side, yo)
    if g1 >= 0 then return 1 + min(1, g1 / 0.3) end
    local a, b = 0, 1
    for _ = 1, 18 do
        local m = (a + b) / 2
        if dpG(m, Tx, Ty, Tz, side, yo) > 0 then a = m else b = m end
    end
    return (a + b) / 2
end

-- dpWrap(n): where and how fast the hand passes from one stroke's recovery into the next one's reach. Returns W, V.
local function dpWrap(nx, ny, nz, side, yo)
    local lx, ly, lz = dpLocus(0, side, yo)
    local ddx, ddy, ddz = lx + 0 - nx, ly + 0.16 - ny, lz + -0.09 - nz
    return nx + ddx * 0.2, ny + ddy * 0.2, nz + ddz * 0.2, ddx * 5.5, ddy * 5.5, ddz * 5.5
end

-- ---------------------------------------------------------------- the body's shapes (capsules) and the queries on them
local NCAP = 9
local CAx, CAy, CAz, CBx, CBy, CBz, ABx, ABy, ABz, CL2, CRa, CRb = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
for i = 1, NCAP do
    CAx[i], CAy[i], CAz[i], CBx[i], CBy[i], CBz[i], ABx[i], ABy[i], ABz[i], CL2[i], CRa[i], CRb[i] = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
end
local CAPR = { { 0.115, 0.095 }, { 0.115, 0.095 }, { 0.09, 0.085 }, { 0.09, 0.085 }, { 0.15, 0.15 }, { 0.155, 0.165 }, { 0.165, 0.15 },
    { 0.115, 0.10 }, { 0.135, 0.135 } }
for i = 1, NCAP do CRa[i], CRb[i] = CAPR[i][1], CAPR[i][2] end
local function setCap(i, ax, ay, az, bx, by, bz)
    CAx[i], CAy[i], CAz[i], CBx[i], CBy[i], CBz[i] = ax, ay, az, bx, by, bz
    local x, y, z = bx - ax, by - ay, bz - az
    ABx[i], ABy[i], ABz[i] = x, y, z
    CL2[i] = x * x + y * y + z * z
end

-- how far q is from the body (the capsules as one smooth surface, smin 0.03); n: the first n capsules
local function bodyD(qx, qy, qz, n)
    local m = 1e9
    for i = 1, n do
        local ax, ay, az, abx, aby, abz, l2 = CAx[i], CAy[i], CAz[i], ABx[i], ABy[i], ABz[i], CL2[i]
        local t = 0
        if l2 > 1e-9 then
            t = ((qx - ax) * abx + (qy - ay) * aby + (qz - az) * abz) / l2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local ra = CRa[i]
        local dd = hyp3(qx - (ax + abx * t), qy - (ay + aby * t), qz - (az + abz * t)) - (ra + (CRb[i] - ra) * t)
        local h = 0.03 - abs(m - dd)
        if h < 0 then h = 0 end
        h = h / 0.03
        m = (m < dd and m or dd) - h * h * 0.03 * 0.25
    end
    return m
end

-- the way out of the body for a point free to go anywhere (a fist): straight away from the surface
local function clearOf(qx, qy, qz, r)
    for _ = 1, 3 do
        local g0 = bodyD(qx, qy, qz, NCAP) - r
        local M, Bd = 0.005, 0.02
        local Tg
        if g0 >= M + Bd then Tg = g0 elseif g0 <= M - Bd then Tg = M else Tg = g0 + (M + Bd - g0) * (M + Bd - g0) / (4 * Bd) end
        if Tg <= g0 + 1e-5 then break end
        local h = 0.01
        local nx = bodyD(qx + h, qy, qz, NCAP) - bodyD(qx - h, qy, qz, NCAP)
        local ny = bodyD(qx, qy + h, qz, NCAP) - bodyD(qx, qy - h, qz, NCAP)
        local nz = bodyD(qx, qy, qz + h, NCAP) - bodyD(qx, qy, qz - h, NCAP)
        local l = hyp3(nx, ny, nz)
        if l < 1e-6 then break end
        local s = (Tg - g0) / l
        qx, qy, qz = qx + nx * s, qy + ny * s, qz + nz * s
    end
    return qx, qy, qz
end

-- (the old solver's) pushed out of each capsule in turn; returns the point and whether it moved
local function pushOut(qx, qy, qz, r, side, n)
    local moved = false
    for i = 1, n do
        local ax, ay, az, abx, aby, abz, l2 = CAx[i], CAy[i], CAz[i], ABx[i], ABy[i], ABz[i], CL2[i]
        local t = 0
        if l2 > 1e-9 then
            t = ((qx - ax) * abx + (qy - ay) * aby + (qz - az) * abz) / l2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local cx, cy, cz = ax + abx * t, ay + aby * t, az + abz * t
        local ra = CRa[i]
        local R = ra + (CRb[i] - ra) * t + r
        local vx, vy, vz = qx - cx, qy - cy, qz - cz
        local dl = hyp3(vx, vy, vz)
        if dl < R then
            if dl < 1e-4 then vx, vy, vz = side, 0, 0; dl = 1 end
            local s = R / dl
            qx, qy, qz = cx + vx * s, cy + vy * s, cz + vz * s
            moved = true
        end
    end
    return qx, qy, qz, moved
end

-- closest approach of segments p0p1 and q0q1: the two points and where along each
local function segSeg(p0x, p0y, p0z, p1x, p1y, p1z, q0x, q0y, q0z, q1x, q1y, q1z)
    local ux, uy, uz = p1x - p0x, p1y - p0y, p1z - p0z
    local vx, vy, vz = q1x - q0x, q1y - q0y, q1z - q0z
    local wx, wy, wz = p0x - q0x, p0y - q0y, p0z - q0z
    local a = ux * ux + uy * uy + uz * uz
    local b = ux * vx + uy * vy + uz * vz
    local cc = vx * vx + vy * vy + vz * vz
    local d = ux * wx + uy * wy + uz * wz
    local e = vx * wx + vy * wy + vz * wz
    local Dd = a * cc - b * b
    local s = Dd > 1e-9 and clamp((b * e - cc * d) / Dd, 0, 1) or 0
    local t = cc > 1e-9 and clamp((b * s + e) / cc, 0, 1) or 0
    s = a > 1e-9 and clamp((b * t - d) / a, 0, 1) or 0
    return p0x + ux * s, p0y + uy * s, p0z + uz * s, q0x + vx * t, q0y + vy * t, q0z + vz * t, s, t
end

-- how far the shaft of a pole held at g and pointing along d is from the body (negative: it cuts through)
local function shaftGap(gx, gy, gz, dx, dy, dz)
    local m = 1e9
    local p0x, p0y, p0z = gx + dx * 0.15, gy + dy * 0.15, gz + dz * 0.15
    local p1x, p1y, p1z = gx + dx * PL, gy + dy * PL, gz + dz * PL
    for i = 1, NCAP do
        local ax, ay, az, bx, by, bz, _, t = segSeg(p0x, p0y, p0z, p1x, p1y, p1z, CAx[i], CAy[i], CAz[i], CBx[i], CBy[i], CBz[i])
        local ra = CRa[i]
        local v = hyp3(ax - bx, ay - by, az - bz) - (ra + (CRb[i] - ra) * t) - 0.028
        if v < m then m = v end
    end
    return m
end

-- two-bone IK: the middle joint for root a, end c, bone lengths l1, l2, bent toward `pole`
local function ik2(ax, ay, az, cx, cy, cz, l1, l2, px, py, pz)
    local dx, dy, dz = cx - ax, cy - ay, cz - az
    local L = hyp3(dx, dy, dz)
    if L == 0 or isnan(L) then L = 1e-6 end
    local Lc = clamp(L, abs(l1 - l2) + 1e-4, l1 + l2 - 1e-4)
    local iL = 1 / L
    local nx, ny, nz = dx * iL, dy * iL, dz * iL
    local x = (l1 * l1 - l2 * l2 + Lc * Lc) / (2 * Lc)
    local h = sqrt(max(0, l1 * l1 - x * x))
    local pd = px * nx + py * ny + pz * nz
    local qx, qy, qz = norm3(px - nx * pd, py - ny * pd, pz - nz * pd)
    return ax + nx * x + qx * h, ay + ny * x + qy * h, az + nz * x + qz * h
end
-- (the NaN-sensitive helpers, for dev/nan/CasesFigures.lua)
SS._nan = { sat = sat, clamp = clamp, smooth = smooth, T = T, o0 = o0, ik2 = ik2 }

-- the hands' outputs (per side), reused
local function newHand()
    return { w = { 0, 0, 0 }, e = { 0, 0, 0 }, d = { 0, 0, 0 }, planted = 0, T = { 0, 0, 0 }, hasT = false, u = 0, ur = 0, slip = 0,
        hp = { 0, 0, 0 }, hasHp = false, hk = { 0, 0, 0 }, hasHk = false }
end
local HS = { newHand(), newHand() }

-- keys of the curves the stroke's hand rides (filled per call)
local KA = { { 0, { 0, 0, 0 } }, { 0.11, { 0, 0, 0 } }, { DP.PLANT, { 0, 0, 0 } }, { 0.34, { 0, 0, 0 } } }
local KR = { { 0, { 0, 0, 0 } }, { 0.11, { 0, 0, 0 } }, { DP.PLANT, { 0, 0, 0 } }, { 0.34, { 0, 0, 0 } } }
local KG = { { -0.3, { 0, 0, 0 } }, { 0, { 0, 0, 0 } }, { 0, { 0, 0, 0 } }, { 0, { 0, 0, 0 } }, { 1, { 0, 0, 0 } } }
local KF = { { -0.3, { 0, 0, 0 } }, { 0, { 0, 0, 0 } }, { 0.24, { 0, 0, 0 } }, { 0.62, { 0, 0, 0 } }, { 1, { 0, 0, 0 } } }
local function setK(k, x, y, z) local v = k[2]; v[1], v[2], v[3] = x, y, z end

-- the vector buffers of sec.pf (hp/ho: the fist, p/o: the pole), swapped at a new frame (the original's `x.p = x.o`)
local function v3buf(q, key) local b = q[key]; if not b then b = { 0, 0, 0 }; q[key] = b end return b end


local pfDt = 0                -- sec.pfDt of the solve in progress (0 when the sec has none)
local csv = 0                 -- the stroke's leg term spl(DP_C, f)
local SEC0 = D.newSec0()      -- the stateless sec of solve(p) without one (shared, as the original's SEC0)

-- how far the legs are folded (ce0: before a grab's own fold; ce: with it)
local function ce0(q)
    local cc = sat(q)
    if tuck > 0 then cc = -smin(-cc, -0.36 * tuck, 0.3 * tuck + 1e-6) end
    if dpw > 0 then return sat(lerp(cc, min(cc, 0.45), dpw) + dpw * csv) end
    return cc
end
local function ce(q) return lerp(ce0(q), 1, gM * 0.9) end

-- a fist kept within reach of its shoulder, and not so close that the arm has nowhere to fold
local function inReach(qx, qy, qz, shx, shy, shz, side)
    local vx, vy, vz = qx - shx, qy - shy, qz - shz
    local l = hyp3(vx, vy, vz)
    if l > reach then
        local s = reach / l
        return shx + vx * s, shy + vy * s, shz + vz * s
    end
    if l < 0.21 then
        local fx, fy, fz = fr(hl, side * 0.02, -0.02, -0.03)
        local w = sat((0.21 - l) / 0.05)
        local nx, ny, nz = norm3(vx + fx * w, vy + fy * w, vz + fz * w)
        return shx + nx * 0.21, shy + ny * 0.21, shz + nz * 0.21
    end
    return qx, qy, qz
end

-- sq(v, w): v's part square to the arm axis, weighted by w and by its own length squared
local function sq(vx, vy, vz, w, ax, ay, az)
    local dd = vx * ax + vy * ay + vz * az
    local qx, qy, qz = vx - ax * dd, vy - ay * dd, vz - az * dd
    local s = w * (qx * qx + qy * qy + qz * qz)
    return qx * s, qy * s, qz * s
end

-- the elbow's circle (shoulder and fist given): centre, radius, the two axes in its plane, and the fist
local Ecx, Ecy, Ecz, Eux, Euy, Euz, Ewx, Ewy, Ewz, Erho, Etx, Ety, Etz = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
local function elbowAt(th)
    local a, b = Erho * cos(th), Erho * sin(th)
    return Ecx + (Eux * a + Ewx * b), Ecy + (Euy * a + Ewy * b), Ecz + (Euz * a + Ewz * b)
end
-- the clearance of the elbow (and of the forearm a little below it) from the body
local function elbowG(th)
    local qx, qy, qz = elbowAt(th)
    return smin(bodyD(qx, qy, qz, 7) - 0.055, bodyD(qx + (Etx - qx) * 0.45, qy + (Ety - qy) * 0.45, qz + (Etz - qz) * 0.45, 7) - 0.05, 0.02)
end

--- hand(side): side -1 left, +1 right. Fills HS[side] with the grip (middle of the fist) w, the elbow e, the pole
--- direction d, how far the snow has the pole (planted), the stroke's held tip T (hasT), u / ur, slip, hp, hk.
local function hand(side)
    local k = side < 0 and 1 or 2
    local kk = k - 1
    local ho = HS[k]
    local inside, outside = sat(side * sl * 1.6), sat(-side * sl * 1.6)
    local sh = side < 0 and J.shL or J.shR
    local shx, shy, shz = sh[1], sh[2], sh[3]
    local g = side < 0 and gL or gR
    -- (the plane of its own leg, seen from behind: hand and pole are carried on the outer side of it)
    local hipS = side < 0 and J.hipL or J.hipR
    local ankS = side < 0 and J.ankleL or J.ankleR
    local asx, asy, asz = ankS[1], ankS[2], ankS[3]
    local nlx, nly, nlz = norm3(side * (hipS[2] - asy), -side * (hipS[1] - asx), 0)
    local chest = J.chest
    local tx, ty, tz
    do
        local fx, fy, fz = fr(hf, side * (0.275 + 0.03 * c + wide), -0.075 - 0.02 * c, -0.375)
        tx, ty, tz = chest[1] + fx, chest[2] + fy, chest[3] + fz
    end
    tx = tx + (side * 0.05 * inside - side * 0.02 * outside)
    ty = ty + (-0.06 * inside * al + 0.06 * outside)
    tz = tz + (-0.05 * outside - 0.04 * inside)
    do
        local sh_ = sec.hand
        tx = tx + sh_[1]; ty = ty + (sh_[2] + side * sec.drop); tz = tz + sh_[3]
    end
    do
        local o = (tx - asx) * nlx + (ty - asy) * nly + (tz - asz) * nlz
        local s = -smin(-o, -0.20, 0.06) - o
        tx, ty, tz = tx + nlx * s, ty + nly * s, tz + nlz * s
    end
    -- tuck: fists a little apart just under the line of the chin
    if tuck > 0 then
        local fx, fy, fz = fr(hl, side * 0.095, -0.23, -0.17)
        local hd = J.head
        local qx, qy, qz = hd[1] + fx, hd[2] + fy, hd[3] + fz
        local w
        if sec.gnd then w = smooth(0, 0.45, tuck) else w = smooth(0, 1, tuck) end
        tx, ty, tz = tx + (qx - tx) * w, ty + (qy - ty) * w, tz + (qz - tz) * w
    end
    if air > 0 then
        local fx, fy, fz = fr(t2, side * 0.54, 0.06, -0.22)
        local qx, qy, qz = chest[1] + fx, chest[2] + fy, chest[3] + fz
        local w = air * 0.8 * (1 - g)
        tx, ty, tz = tx + (qx - tx) * w, ty + (qy - ty) * w, tz + (qz - tz) * w
    end
    do
        local arm = side < 0 and armL or armR
        tx, ty, tz = tx + arm[1], ty + arm[2], tz + arm[3]
    end
    -- pole: trails behind with the basket just off the snow
    local tipH = 0.10 + 0.05 * c + 0.22 * air
    local sy0 = clamp((ty - tipH) / PL, -0.2, 0.97)
    local dx, dy, dz = norm3(side * 0.07, -sy0, sqrt(max(0.02, 1 - sy0 * sy0 - 0.0049)))
    do
        local px, py, pz = tx + dx * PL, ty + dy * PL, tz + dz * PL
        local o = (px - asx) * nlx + (py - asy) * nly + (pz - asz) * nlz
        local s = -smin(-o, -0.20, 0.06) - o
        dx, dy, dz = norm3(px + nlx * s - tx, py + nly * s - ty, pz + nlz * s - tz)
    end
    if air > 0 then
        local qx, qy, qz = norm3(side * 0.34, -0.22, 0.92)
        dx, dy, dz = nlerp(dx, dy, dz, qx, qy, qz, air * 0.8)
    end
    -- tuck: the shaft from the fist back through the armpit (新求解器)
    local pitx, pity, pitz
    do
        local fx, fy, fz = fr(t2, side * 0.01, -0.07, 0)
        pitx, pity, pitz = shx + fx, shy + fy, shz + fz
    end
    local tkw0 = smooth(0.15, 0.6, tuck)
    local t2X = t2.X
    local tkw = tkw0 * (1 - smooth(0.18, 0.40, side * ((tx - chest[1]) * t2X[1] + (ty - chest[2]) * t2X[2] + (tz - chest[3]) * t2X[3])))
    if tuck > 0 and sec.gnd then
        local qx, qy, qz = norm3(pitx - tx, pity - ty, pitz - tz)
        dx, dy, dz = nlerp(dx, dy, dz, qx, qy, qz, tkw)
    elseif tuck > 0 then
        local fx, fy, fz = fr(plB, side * 0.54, 0.16, 0.36)
        local qx, qy, qz = norm3(pel[1] + fx - tx, pel[2] + fy - ty, pel[3] + fz - tz)
        dx, dy, dz = nlerp(dx, dy, dz, qx, qy, qz, smooth(0, 1, tuck))
    end
    dy = dy + 0.10 * sin((p.swing or 0) * side) * (1 - tuck) * (1 - dpw)
    dx, dy, dz = norm3(dx, dy, dz)
    -- the plant
    local plant = sat((side < 0 and p.plantL or p.plantR) or 0)
    local ps = plant * plant * (3 - 2 * plant)
    local pin = smooth(0.6, 1, ps)
    local pp = nil
    if sec.pl and dpw <= 0 then pp = sec.pl[k] end
    local planted, low, deep, uo, ur = 0, 0, 0, 0, 0
    local hasTip, tpx, tpy, tpz = false, 0, 0, 0          -- tipT
    local hasTm, Tmx, Tmy, Tmz = false, 0, 0, 0          -- Tm
    local hasHp, hpx, hpy, hpz = false, 0, 0, 0
    local hasRelH, rhx, rhy, rhz = false, 0, 0, 0
    local hasHk, hkx, hky, hkz = false, 0, 0, 0
    -- at ease: the pole stands where it was set down and the hand rests on its grip
    local rs = 0
    if id and id.T then rs = id.rest * (1 - tuck) * (1 - air) * (1 - g) * (1 - sat(plant * 4)) * (1 - smooth(0, 0.16, f)) end
    if rs > 0 then
        local TT = id.T[k]
        local qx, qy, qz = TT[1], lerp(DP.TIPY, 0.05, id.u[k]), TT[2]
        local vx, vy, vz = tx - qx, ty - qy, tz - qz
        local l = hyp3(vx, vy, vz)
        if l == 0 or isnan(l) then l = 1 end
        local s = clamp(PL - l, -0.06, 0.06) / l * rs
        tx, ty, tz = tx + vx * s, ty + vy * s, tz + vz * s
        hasTip = true; tpx, tpy, tpz = qx, qy, qz; planted = rs; low = rs
        local nx, ny, nz = norm3(qx - tx, qy - ty, qz - tz)
        dx, dy, dz = nlerp(dx, dy, dz, nx, ny, nz, rs)
    end
    if plant > 0 then
        local ft = side < 0 and J.footL or J.footR
        local sw = sin(PI * ps ^ 1.45)
        local out = smin(-smin(-side * (ft[1] + side * 0.10 - tx), 0, 0.04), 0.12, 0.06)
        local rb = sqrt(max(PL * PL - (ty + 0.015) ^ 2, 0) + 0.02)
        tx, ty, tz = tx + side * out * ps, ty + 0.06 * sw, tz + 0
        local x1 = side * max(side * tx + 0.08, side * ft[1] + 0.17)
        local ddx = x1 - tx
        local tyy = lerp(0.02, DP.TIPY, pin)
        ty = ty - smooth(0.62, 1, ps) * clamp(ty - tyy - sqrt(max(PL * PL - ddx * ddx - 0.09, 0.25)), 0, 0.10)
        local ddy = max(ty - tyy, 0.2)
        local ddz = sqrt(max(PL * PL - ddy * ddy - ddx * ddx, 0.04))
        local bx, by, bz = norm3(ddx, -ddy, -ddz)
        local vx, vy, vz = norm3(side * 0.45, -0.89, 0)
        local sx, sy, sz = swingTo(dx, dy, dz, bx, by, bz, ps, vx, vy, vz)
        local qx, qy, qz = norm3(sx + side * 0.85 * rb / PL * sw, sy + 0, sz + 0)
        if pp and not pp.d then
            hasTip = true; tpx, tpy, tpz = pp.T[1], DP.TIPY, pp.T[2]
            local wx, wy, wz = tx - tpx, ty - tpy, tz - tpz
            local l = hyp3(wx, wy, wz)
            local s = max(PL - 0.04 - l, 0) / l
            hasHp = true; hpx, hpy, hpz = wx * s, wy * s, wz * s
            tx, ty, tz = tx + hpx, ty + hpy, tz + hpz
            dx, dy, dz = norm3(tpx - tx, tpy - ty, tpz - tz)
            planted = 1; low = 1; deep = 1
        elseif pp then
            if pp.h then
                local s = 1 - pp.w
                tx, ty, tz = tx + pp.h[1] * s, ty + pp.h[2] * s, tz + pp.h[3] * s
            end
            local ax_, ay_, az_ = nlerp(dx, dy, dz, qx, qy, qz, pp.g)
            local pd = pp.d
            dx, dy, dz = nlerp(pd[1], pd[2], pd[3], ax_, ay_, az_, pp.w)
            low = lerp(1 - pp.w, pin, pp.g); deep = 1 - pp.w
        else
            dx, dy, dz = qx, qy, qz; low = pin
        end
    end
    -- double-pole stroke
    if dpw > 0 then
        local nTx, nTy, nTz, nDx, nDy, nDz = tx, ty, tz, dx, dy, dz
        local C0x, C0y, C0z = dpLocus(0, side, dpy)
        local txx = side * max(side * C0x + 0.05, stance / 2 + 0.24)
        local T0x, T0y = txx, DP.TIPY
        local T0z = C0z + sqrt(max(0.01, PL * PL - (C0y - DP.TIPY) ^ 2 - (txx - C0x) ^ 2))
        local g2x, g2y, g2z, d2x, d2y, d2z
        if f < DP.PLANT then
            -- reach: hands swing forward and up, the tips forward low over the snow to where they will go in
            setK(KA[1], nTx, nTy, nTz)
            setK(KA[2], tipR(side * 0.25, 1.33 + dpy, -0.49))
            setK(KA[3], C0x, C0y, C0z)
            setK(KA[4], dpLocus(0.3, side, dpy))
            g2x, g2y, g2z = splV(KA, f)
            if sec.gnd then
                local A = 0.11
                local hh = DP.PLANT - A
                local vb = max(sec.vb or 0, 0)
                local cc = sec.dpc or 0
                local Wx, Wy, Wz, Vx, Vy, Vz = dpWrap(nTx, nTy, nTz, side, dpy)
                local S0x, S0y, S0z = nTx + (Wx - nTx) * cc, nTy + (Wy - nTy) * cc, nTz + (Wz - nTz) * cc
                local dq, e = 0.02, 1e-3
                local uA = min(1, dpSolveU(T0x, T0y, T0z + vb * DP.T * dq, side, dpy))
                local lx, ly, lz = dpLocus(uA, side, dpy)
                local idq = 1 / dq
                local vAx, vAy, vAz = (lx - C0x) * idq, (ly - C0y) * idq, (lz - C0z) * idq
                local k2 = 2 * hh / 3
                local ofx, ofy, ofz = vAx * k2, vAy * k2, vAz * k2
                local ol = hyp3(ofx, ofy, ofz)
                local ks = ol > 0.14 and 0.14 / ol or 1
                local k3 = -hh / 3 / DP.PLANT
                setK(KR[1], S0x, S0y, S0z)
                setK(KR[2], C0x + (C0x - S0x) * k3 - ofx * ks + 0, C0y + (C0y - S0y) * k3 - ofy * ks + 0.04, C0z + (C0z - S0z) * k3 - ofz * ks + 0)
                setK(KR[3], C0x, C0y, C0z)
                setK(KR[4], dpLocus(0.3, side, dpy))
                g2x, g2y, g2z = splV(KR, f)
                local sx, sy, sz = splV(KR, DP.PLANT - e)
                local ie = 1 / e
                local v1x, v1y, v1z = (C0x - sx) * ie, (C0y - sy) * ie, (C0z - sz) * ie
                if f < A then
                    local q = f / A
                    local s = cc * A * q * (1 - q) * (1 - q)
                    g2x, g2y, g2z = g2x + Vx * s, g2y + Vy * s, g2z + Vz * s
                else
                    local q = (f - A) / hh
                    local s = hh * q * q * (q - 1)
                    g2x, g2y, g2z = g2x + (vAx - v1x) * s, g2y + (vAy - v1y) * s, g2z + (vAz - v1z) * s
                end
            end
            local s = smooth(0, DP.PLANT, f)
            local n0x, n0y, n0z = nTx + nDx * PL, nTy + nDy * PL, nTz + nDz * PL
            local qx, qy, qz = n0x + (T0x - n0x) * s, n0y + (T0y - n0y) * s, n0z + (T0z - n0z) * s
            qy = qy + 0.10 * sin(PI * s) * (1 - s * 0.3)
            if sec.gnd then
                local q = f / DP.PLANT
                qz = qz + max(sec.vb or 0, 0) * DP.T * DP.PLANT * q * q * (q - 1)
            end
            d2x, d2y, d2z = norm3(qx - g2x, qy - g2y, qz - g2z)
            if f > DP.PLANT - 0.03 then
                planted = smooth(DP.PLANT - 0.03, DP.PLANT, f); hasTip = true; tpx, tpy, tpz = T0x, T0y, T0z
            end
            if sec.gnd then low = smooth(DP.PLANT - 0.10, DP.PLANT, f) end
        else
            -- the tip stays where it went in and the hand rides the shaft down and back; then it is let go
            local rel = dpRel
            local held = f < rel
            local Tx, Ty, Tz
            if dpd and dpd.T then
                Tx, Ty, Tz = dpd.T[kk * 2 + 1], DP.TIPY, dpd.T[kk * 2 + 2]
            else
                Tx, Ty, Tz = T0x, T0y, T0z + (sec.gnd and max(sec.vb or 0, 0) or DP.V) * DP.T * (min(f, rel) - DP.PLANT)
            end
            local raw = dpSolveU(Tx, Ty, Tz, side, dpy)
            local u
            if dpd and not held then u = dpd.u[k] else u = min(raw, 1) end
            local gux, guy, guz = dpLocus(u, side, dpy)
            local dux, duy, duz = norm3(Tx - gux, Ty - guy, Tz - guz)
            hasTm = true; Tmx, Tmy, Tmz = Tx, Ty, Tz; uo = u; ur = raw
            if held then
                g2x, g2y, g2z, d2x, d2y, d2z = gux, guy, guz, dux, duy, duz
                planted = 1; hasTip = true; tpx, tpy, tpz = Tx, Ty, Tz
            else
                local q = (f - rel) / (1 - rel)
                local w = smooth(0.35, 0.85, u)
                local g0x, g0y, g0z
                if dpd and dpd.g then g0x, g0y, g0z = dpd.g[kk * 3 + 1], dpd.g[kk * 3 + 2], dpd.g[kk * 3 + 3] else g0x, g0y, g0z = gux, guy, guz end
                low = 1 - smooth(0, 0.16, q)
                local kf, km = (0.3 + 0.7 * u) * w, (0.4 + 0.6 * u) * w
                local ax_, ay_, az_ = tipR(side * 0.27, 0.77 + dpy, 0.21)
                local finx, finy, finz = g0x + (ax_ - g0x) * kf, g0y + (ay_ - g0y) * kf, g0z + (az_ - g0z) * kf
                local m0x, m0y, m0z = g0x + (nTx - g0x) * 0.45, g0y + (nTy - g0y) * 0.45, g0z + (nTz - g0z) * 0.45
                local bx_, by_, bz_ = tipR(side * 0.295, 0.80 + dpy, -0.06)
                local midx, midy, midz = m0x + (bx_ - m0x) * km, m0y + (by_ - m0y) * km, m0z + (bz_ - m0z) * km
                local velx, vely, velz
                if dpd and dpd.v then
                    velx, vely, velz = dpd.v[kk * 3 + 1], dpd.v[kk * 3 + 2], dpd.v[kk * 3 + 3]
                else
                    local e = 0.02
                    local lx, ly, lz = dpLocus(min(dpSolveU(Tx, Ty, Tz - DP.V * DP.T * e, side, dpy), 1), side, dpy)
                    local ie = 1 / e
                    velx, vely, velz = (gux - lx) * ie, (guy - ly) * ie, (guz - lz) * ie
                end
                if sec.gnd then
                    -- let go, the hand goes on the way it was going, on the end of its arm, round the shoulder
                    local s0x, s0y, s0z = shx, shy, shz
                    if dpd and dpd.s then s0x, s0y, s0z = dpd.s[kk * 3 + 1], dpd.s[kk * 3 + 2], dpd.s[kk * 3 + 3] end
                    local vSx, vSy, vSz = 0, 0, 0
                    if dpd and dpd.vs then vSx, vSy, vSz = dpd.vs[kk * 3 + 1], dpd.vs[kk * 3 + 2], dpd.vs[kk * 3 + 3] end
                    local G0x, G0y, G0z = g0x + (shx - s0x), g0y + (shy - s0y), g0z + (shz - s0z)
                    local vRx, vRy, vRz = velx - vSx, vely - vSy, velz - vSz
                    local ddx = g0x - s0x
                    local rSy, rSz = g0y - s0y, g0z - s0z
                    local rl = hyp3(0, rSy, rSz)
                    if rl == 0 or isnan(rl) then rl = 1 end
                    local irl = 1 / rl
                    local rnx, rny, rnz = 0 * irl, rSy * irl, rSz * irl
                    local vr = vRx * rnx + vRy * rny + vRz * rnz
                    local vtx, vty, vtz = 0, vRy - vr * rny, vRz - vr * rnz
                    local sp = hyp3(vtx, vty, vtz)
                    local th = min(sp * 0.14 / 1.5 / rl, 0.8)
                    local qc = clamp(sp > 1e-6 and th * rl * 1.5 / sp / (1 - rel) or 0.24, 0.15, 0.5)
                    local rF = min(max(sqrt(max(reach * reach - ddx * ddx, 0.01)) - 0.005, rl), rl + max(vr, 0) * (1 - rel) * qc / 3)
                    local fcx, fcy, fcz
                    if sp > 1e-6 then
                        local a1, a2 = rF * cos(th), rF / sp * sin(th)
                        fcx, fcy, fcz = G0x + (rnx * a1 + vtx * a2), shy + (rny * a1 + vty * a2), shz + (rnz * a1 + vtz * a2)
                    else
                        fcx, fcy, fcz = G0x, G0y, G0z
                    end
                    local m = sec.dpmv or 0
                    local Wx, Wy, Wz, Vx, Vy, Vz = dpWrap(nTx, nTy, nTz, side, dpy)
                    local l1x, l1y, l1z = fcx + (nTx - fcx) * 0.45, fcy + (nTy - fcy) * 0.45, fcz + (nTz - fcz) * 0.45
                    local Px, Py, Pz = shx + side * 0.11, shy - 0.82 * reach, shz + 0.03
                    local mdx, mdy, mdz = l1x + (Px - l1x) * km, l1y + (Py - l1y) * km, l1z + (Pz - l1z) * km
                    local qm = qc + (1 - qc) * 0.52
                    local s1 = -(1 - rel) * (qc + 0.3)
                    setK(KG[1], fcx + vRx * s1, fcy + vRy * s1, fcz + vRz * s1)
                    setK(KG[2], G0x, G0y, G0z)
                    KG[3][1] = qc; setK(KG[3], fcx, fcy, fcz)
                    KG[4][1] = qm; setK(KG[4], mdx, mdy, mdz)
                    setK(KG[5], nTx + (Wx - nTx) * m, nTy + (Wy - nTy) * m, nTz + (Wz - nTz) * m)
                    g2x, g2y, g2z = splV(KG, q)
                    if dpd and dpd.h then
                        local s = (1 - smooth(0, 0.4, q)) * dpw
                        hasRelH = true; rhx, rhy, rhz = dpd.h[kk * 3 + 1] * s, dpd.h[kk * 3 + 2] * s, dpd.h[kk * 3 + 3] * s
                    end
                    if q > qm then
                        local r = (q - qm) / (1 - qm)
                        local s = m * (1 - rel) * (1 - qm) * r * r * (r - 1)
                        g2x, g2y, g2z = g2x + Vx * s, g2y + Vy * s, g2z + Vz * s
                    end
                else
                    local s1 = -(1 - rel) * 0.54
                    setK(KF[1], finx + velx * s1, finy + vely * s1, finz + velz * s1)
                    setK(KF[2], g0x, g0y, g0z)
                    setK(KF[3], finx, finy, finz)
                    setK(KF[4], midx, midy, midz)
                    setK(KF[5], nTx, nTy, nTz)
                    g2x, g2y, g2z = splV(KF, q)
                end
                local dRx, dRy, dRz = dux, duy, duz
                if dpd and dpd.d then dRx, dRy, dRz = dpd.d[kk * 3 + 1], dpd.d[kk * 3 + 2], dpd.d[kk * 3 + 3] end
                local ax1, ay1, az1 = nlerp(dRx, dRy, dRz, nDx, nDy, nDz, 0.3)
                local bx1, by1, bz1 = norm3(tipR(side * 0.06, -0.26, 0.96))
                local trx, try_, trz = nlerp(ax1, ay1, az1, bx1, by1, bz1, w)
                if q < 0.3 then
                    d2x, d2y, d2z = nlerp(dRx, dRy, dRz, trx, try_, trz, smooth(0, 0.3, q))
                else
                    d2x, d2y, d2z = nlerp(trx, try_, trz, nDx, nDy, nDz, smooth(0.3, 1, q))
                end
            end
        end
        tx, ty, tz = nTx + (g2x - nTx) * dpw, nTy + (g2y - nTy) * dpw, nTz + (g2z - nTz) * dpw
        dx, dy, dz = nlerp(nDx, nDy, nDz, d2x, d2y, d2z, dpw)
        planted = planted * dpw
        low = max(low * dpw, planted)
    end
    -- grab: 1/0 safety, 2 mute (cross-hand), 3 tail, 4 nose, 5 truckdriver
    if g > 0 then
        local gk = p.grabK or 0
        local cross = gk == 2
        local opp = cross and -side or side
        local ft = opp < 0 and J.footL or J.footR
        local b = opp < 0 and fbl or fbr
        local ox_, oy_, oz_
        if gk == 2 then ox_, oy_, oz_ = side * 0.04, 0.075, -0.44
        elseif gk == 3 then ox_, oy_, oz_ = opp * 0.145, 0.055, 0.22
        elseif gk == 4 then ox_, oy_, oz_ = opp * 0.10, 0.05, -0.44
        else ox_, oy_, oz_ = opp * 0.095, 0.038, -0.335 end
        local fx, fy, fz = fr(b, ox_, oy_, oz_)
        local qx, qy, qz = ft[1] + fx, ft[2] + fy, ft[3] + fz
        tx, ty, tz = tx + (qx - tx) * g, ty + (qy - ty) * g, tz + (qz - tz) * g
        local nx, ny, nz = norm3(fr(b, side * (cross and 0.55 or 0.34), 0.22, 0.88))
        dx, dy, dz = nlerp(dx, dy, dz, nx, ny, nz, g)
    end
    -- nothing goes through the body: the fist outside legs, hips and trunk, then within reach of the shoulder
    if ty < 0.09 then ty = 0.09 + (ty - 0.09) * 0.2 end
    tx, ty, tz = inReach(tx, ty, tz, shx, shy, shz, side)
    if g < 1 then
        local qx, qy, qz
        if sec.gnd then
            qx, qy, qz = clearOf(tx, ty, tz, 0.062)
        else
            qx, qy, qz = pushOut(tx, ty, tz, 0.062, side, NCAP)
            qx, qy, qz = pushOut(qx, qy, qz, 0.062, side, NCAP)
        end
        if g > 0 then qx, qy, qz = qx + (tx - qx) * g, qy + (ty - qy) * g, qz + (tz - qz) * g end
        tx, ty, tz = inReach(qx, qy, qz, shx, shy, shz, side)
    end
    -- (the fist the same, where it sits against its shoulder: followed over 0.04 s; not on a planted pole, nor in a stroke)
    do
        local hq = sec.pf and sec.pf[k] or nil
        if hq then
            if hq.hn ~= sec.pfN then hq.hp, hq.ho = hq.ho, hq.hp; hq.hn = sec.pfN end
            local rx, ry, rz = tx - shx, ty - shy, tz - shz
            local wv = (1 - planted) * (1 - dpw)
            local hp_ = hq.hp
            if hp_ and pfDt > 0 and wv > 0 then
                local a = 1 - exp(-pfDt / 0.04)
                local lx, ly, lz = hp_[1] + (rx - hp_[1]) * a, hp_[2] + (ry - hp_[2]) * a, hp_[3] + (rz - hp_[3]) * a
                tx, ty, tz = shx + (rx + (lx - rx) * wv), shy + (ry + (ly - ry) * wv), shz + (rz + (lz - rz) * wv)
            end
            local ob = v3buf(hq, "ho")
            ob[1], ob[2], ob[3] = tx - shx, ty - shy, tz - shz
        end
    end
    local slip = 0
    local tbx, tby, tbz = tx, ty, tz
    if hasRelH then tx, ty, tz = tx + rhx, ty + rhy, tz + rhz end
    -- held on a planted pole the hand is kept a pole's length from the tip
    if planted >= (sec.gnd and 0.999 or 1) and hasTip then
        local vx, vy, vz = tx - tpx, ty - tpy, tz - tpz
        local l = hyp3(vx, vy, vz)
        local kq = 1 - smooth(0.02, 0.03, abs(l - PL))
        local s = PL / l
        local mx, my, mz = tpx + vx * s, tpy + vy * s, tpz + vz * s
        tx, ty, tz = tx + (mx - tx) * kq, ty + (my - ty) * kq, tz + (mz - tz) * kq
        local sx, sy, sz = tx - shx, ty - shy, tz - shz
        local ls = hyp3(sx, sy, sz)
        if ls > reach then
            local s2 = reach / ls
            tx, ty, tz = shx + sx * s2, shy + sy * s2, shz + sz * s2
        end
        slip = abs(hyp3(tx - tpx, ty - tpy, tz - tpz) - PL)
        if dpw > 0 then hasHk = true; hkx, hky, hkz = tx - tbx, ty - tby, tz - tbz end
    end
    -- elbows hang: down and a little out and back, never winged out sideways
    local axx, axy, axz = norm3(tx - shx, ty - shy, tz - shz)
    local kb = 0
    if dpw > 0 then
        local hZ = hl.Z
        local dz_ = axx * hZ[1] + axy * hZ[2] + axz * hZ[3]
        if sec.gnd then kb = dpw * smooth(-0.3, 0.8, dz_) else kb = dpw * smooth(0, 0.45, dz_) end
    end
    local epx, epy, epz
    do
        local vx, vy, vz
        if kb > 0 then vx, vy, vz = fr(hl, side * lerp(0.25, 0.08, kb), lerp(-1, 1, kb), 0.25)
        else vx, vy, vz = fr(hl, side * 0.25, -1, 0.25) end
        local a1x, a1y, a1z = sq(vx, vy, vz, 1, axx, axy, axz)
        vx, vy, vz = fr(hl, 0, 0, 1)
        local a2x, a2y, a2z = sq(vx, vy, vz, 0.35, axx, axy, axz)
        vx, vy, vz = fr(hl, side, 0, 0.2)
        local a3x, a3y, a3z = sq(vx, vy, vz, lerp(0.15, 0.10, tuck), axx, axy, axz)
        epx, epy, epz = a1x + a2x + a3x, a1y + a2y + a3y, a1z + a2z + a3z
    end
    local fg = LEN.farm + LEN.grip
    local ex, ey, ez_ = ik2(shx, shy, shz, tx, ty, tz, LEN.uarm, fg, epx, epy, epz)
    if sec.gnd then
        -- (the elbow lies on a circle; turned along it, once, to the clearance it is owed)
        local d0_ = (ex - shx) * axx + (ey - shy) * axy + (ez_ - shz) * axz
        local ccx, ccy, ccz = shx + axx * d0_, shy + axy * d0_, shz + axz * d0_
        local u0x, u0y, u0z = ex - ccx, ey - ccy, ez_ - ccz
        local rho = hyp3(u0x, u0y, u0z)
        if rho > 1e-4 then
            local ir = 1 / rho
            local ux, uy, uz = u0x * ir, u0y * ir, u0z * ir
            Ecx, Ecy, Ecz, Eux, Euy, Euz = ccx, ccy, ccz, ux, uy, uz
            Ewx, Ewy, Ewz = axy * uz - axz * uy, axz * ux - axx * uz, axx * uy - axy * ux
            Erho, Etx, Ety, Etz = rho, tx, ty, tz
            local g0 = elbowG(0)
            local M, Bd = 0.005, 0.02
            local Tg
            if g0 >= M + Bd then Tg = g0 elseif g0 <= M - Bd then Tg = M else Tg = g0 + (M + Bd - g0) * (M + Bd - g0) / (4 * Bd) end
            if Tg > g0 + 1e-5 then
                local th, gg = 0, g0
                local lam = rho * 0.4
                local d0 = (elbowG(0.02) - elbowG(-0.02)) / 0.04
                local lim = min(Tg - g0, 0.03) / (rho * 0.8) * abs(d0) / sqrt(d0 * d0 + lam * lam)
                for _ = 1, 3 do
                    local dg = (elbowG(th + 0.02) - elbowG(th - 0.02)) / 0.04
                    th = clamp(th + (Tg - gg) * dg / (dg * dg + lam * lam), -lim, lim)
                    gg = elbowG(th)
                    if gg >= Tg - 1e-4 then break end
                end
                ex, ey, ez_ = elbowAt(th)
            end
        end
    else
        local qx, qy, qz, moved = pushOut(ex, ey, ez_, 0.055, side, 7)
        if moved then
            ex, ey, ez_ = ik2(shx, shy, shz, tx, ty, tz, LEN.uarm, fg, qx - (shx + (tx - shx) * 0.5), qy - (shy + (ty - shy) * 0.5), qz - (shz + (tz - shz) * 0.5))
        end
    end
    if planted > 0 and hasTip then
        local qx, qy, qz = norm3(tpx - tx, tpy - ty, tpz - tz)
        dx, dy, dz = nlerp(dx, dy, dz, qx, qy, qz, planted)
    end
    -- (a pole on its way to the plant brushes past its own leg: it gives way round it)
    if plant > 0 and planted < 1 then
        local w = smooth(0, 0.15, plant)
        for _ = 1, 3 do
            local i = side < 0 and 1 or 2
            while i <= 4 do
                local ax_, ay_, az_, bx_, by_, bz_, _, rt = segSeg(tx + dx * 0.15, ty + dy * 0.15, tz + dz * 0.15, tx + dx * PL, ty + dy * PL, tz + dz * PL,
                    CAx[i], CAy[i], CAz[i], CBx[i], CBy[i], CBz[i])
                local vx, vy, vz = ax_ - bx_, ay_ - by_, az_ - bz_
                local dl = hyp3(vx, vy, vz)
                local R = CRa[i] + (CRb[i] - CRa[i]) * rt + 0.031
                if dl < R and dl > 1e-3 then
                    local s = (R - dl) / dl * w
                    dx, dy, dz = norm3(ax_ + vx * s - tx, ay_ + vy * s - ty, az_ + vz * s - tz)
                end
                i = i + 2
            end
        end
    end
    -- ...and neither does the shaft: swung outward and up toward a direction that is always free, only as far as it takes
    if planted < 1 and shaftGap(tx, ty, tz, dx, dy, dz) < 0 then
        local fx, fy, fz = fr(pb, side * 0.75, 0.25, 0.55)
        local sfx, sfy, sfz = norm3(pel[1] + fx - tx, pel[2] + fy - ty, pel[3] + fz - tz)
        local sg = shaftGap(tx, ty, tz, sfx, sfy, sfz)
        local N, b0, b1 = 8, 1, 1
        if sg < 0 then
            for j = 1, 3 do
                local qx, qy, qz
                if j == 1 then qx, qy, qz = fr(hl, side * 0.40, 0.25, 0.88)
                elseif j == 2 then qx, qy, qz = fr(hl, side * 0.30, 0.60, 0.74)
                else qx, qy, qz = 0, 0.86, 0.5 end
                local nx, ny, nz = norm3(qx, qy, qz)
                local qg = shaftGap(tx, ty, tz, nx, ny, nz)
                if qg > sg then sfx, sfy, sfz = nx, ny, nz; sg = qg end
                if sg >= 0 then break end
            end
        end
        for i = 1, N do
            if shaftGap(tx, ty, tz, nlerp(dx, dy, dz, sfx, sfy, sfz, i / N)) >= 0 then b1 = i / N; b0 = (i - 1) / N; break end
        end
        local i = 0
        while i < 7 and b1 > b0 do
            local m = (b0 + b1) / 2
            if shaftGap(tx, ty, tz, nlerp(dx, dy, dz, sfx, sfy, sfz, m)) >= 0 then b1 = m else b0 = m end
            i = i + 1
        end
        dx, dy, dz = nlerp(dx, dy, dz, sfx, sfy, sfz, b1 * (1 - planted) * (sec.gnd and (1 - tkw) or 1))
    end
    if tuck > 0 and sec.gnd then
        tkw = tkw0 * (1 - smooth(0.18, 0.40, side * ((tx - chest[1]) * t2X[1] + (ty - chest[2]) * t2X[2] + (tz - chest[3]) * t2X[3])))
        local qx, qy, qz = norm3(pitx - tx, pity - ty, pitz - tz)
        dx, dy, dz = nlerp(dx, dy, dz, qx, qy, qz, tkw * (1 - planted) * (1 - g))
    end
    -- (while the snow does not have it, the pole's direction follows what is worked out over a twentieth of a second)
    do
        local pf = sec.pf and sec.pf[k] or nil
        if pf then
            if pf.n ~= sec.pfN then pf.p, pf.o = pf.o, pf.p; pf.n = sec.pfN end
            local pq = pf.p
            if pq and pfDt > 0 and planted < 1 then
                dx, dy, dz = slerp(pq[1], pq[2], pq[3], dx, dy, dz, lerp(1 - exp(-pfDt / 0.05), 1, planted))
            end
            local ob = v3buf(pf, "o")
            ob[1], ob[2], ob[3] = dx, dy, dz
        end
    end
    -- (新求解器: and outside its own ski: the basket trails at least 15 cm clear of the ski's edge)
    if sec.gnd and planted < 1 and g < 1 and tuck < 1 then
        local ft = side < 0 and J.footL or J.footR
        local bX = (side < 0 and fbL0 or fbR0).X
        local xl = hyp2(bX[1], bX[3])
        if xl == 0 or isnan(xl) then xl = 1 end
        local xhx, xhy, xhz = bX[1] / xl, 0, bX[3] / xl
        local qx, qy, qz = tx + dx * PL, ty + dy * PL, tz + dz * PL
        local o = side * ((qx - ft[1]) * xhx + (qy - ft[2]) * xhy + (qz - ft[3]) * xhz)
        local s = side * (-smin(-o, -0.21, 0.06) - o)
        local nx, ny, nz = norm3(qx + xhx * s - tx, qy + xhy * s - ty, qz + xhz * s - tz)
        dx, dy, dz = nlerp(dx, dy, dz, nx, ny, nz, (1 - planted) * (1 - g) * (1 - tuck) * (1 - air))
    end
    -- (and the tip never goes under the snow, except to be planted)
    do
        local sy = clamp((lerp(0.035, DP.TIPY, low) - 0.045 * deep - ty) / PL, -1, 1)
        if dy < sy then
            local hz = hyp2(dx, dz)
            local kq = sqrt(1 - sy * sy) / ((hz == 0 or isnan(hz)) and 1 or hz)
            if hz > 1e-6 then dx, dy, dz = dx * kq, sy, dz * kq else dx, dy, dz = 0, sy, sqrt(1 - sy * sy) end
        end
    end
    local w = ho.w; w[1], w[2], w[3] = tx, ty, tz
    local e = ho.e; e[1], e[2], e[3] = ex, ey, ez_
    local d = ho.d; d[1], d[2], d[3] = dx, dy, dz
    ho.planted = planted
    ho.hasT = hasTm; local T_ = ho.T; T_[1], T_[2], T_[3] = Tmx, Tmy, Tmz
    ho.u = uo; ho.ur = ur; ho.slip = slip
    ho.hasHp = hasHp; local hp_ = ho.hp; hp_[1], hp_[2], hp_[3] = hpx, hpy, hpz
    ho.hasHk = hasHk; local hk_ = ho.hk; hk_[1], hk_[2], hk_[3] = hkx, hky, hkz
    return ho
end

-- the leg from the boot up: the knee on its circle about the hip-ankle line, where the shin stays square to the ski
-- sideways (the boot rule); the one nearer straight ahead, with hysteresis, followed critically over 1/30 s (sec.pf)
local function knee(hx, hy, hz, ank, b, side, raw, out)
    local ax, ay, az = ank[1], ank[2], ank[3]
    local dx, dy, dz = hx - ax, hy - ay, hz - az
    local L = hyp3(dx, dy, dz)
    if L == 0 or isnan(L) then L = 1e-6 end
    local Ls, Lt = LEN.shin, LEN.thigh
    local Lc = clamp(L, 0.02, Ls + Lt - 1e-4)
    local iL = 1 / L
    local nx, ny, nz = dx * iL, dy * iL, dz * iL
    local x = (Ls * Ls - Lt * Lt + Lc * Lc) / (2 * Lc)
    local hc = sqrt(max(0, Ls * Ls - x * x))
    local BX, BY, BZ = b.X, b.Y, b.Z
    local fwx, fwy, fwz = BZ[1] * -1, BZ[2] * -1, BZ[3] * -1
    local fd = fwx * nx + fwy * ny + fwz * nz
    local e1x, e1y, e1z = fwx - nx * fd, fwy - ny * fd, fwz - nz * fd
    if hyp3(e1x, e1y, e1z) < 1e-4 then
        local yd = BY[1] * nx + BY[2] * ny + BY[3] * nz
        e1x, e1y, e1z = BY[1] - nx * yd, BY[2] - ny * yd, BY[3] - nz * yd
    end
    e1x, e1y, e1z = norm3(e1x, e1y, e1z)
    local e2x, e2y, e2z = ny * e1z - nz * e1y, nz * e1x - nx * e1z, nx * e1y - ny * e1x
    local A = x * (nx * BX[1] + ny * BX[2] + nz * BX[3]) - Ls * sin(clamp(lean * 0.10, -0.09, 0.09))
    local Bc = e1x * BX[1] + e1y * BX[2] + e1z * BX[3]
    local Cc = e2x * BX[1] + e2y * BX[2] + e2z * BX[3]
    local R = hyp2(Bc, Cc)
    local th, th0 = 0, 0
    local kq = sec.pf and sec.pf[side < 0 and 1 or 2] or nil
    if hc > 1e-5 and R > 1e-5 then
        local t0 = atan(Cc, Bc)
        local w = acos(clamp(-A / (hc * R), -1, 1))
        local ta, tb = wrap(t0 + w), wrap(t0 - w)
        -- (the one it took last frame keeps it until the other is the nearer by a good margin)
        if kq and kq.kn ~= sec.pfN then kq.kp = kq.ko; kq.kvp = kq.kvo; kq.kn = sec.pfN end
        local ca, cb = abs(ta), abs(tb)
        if kq and kq.kp ~= nil then
            if abs(wrap(ta - kq.kp)) < abs(wrap(tb - kq.kp)) then ca = ca - 0.3 else cb = cb - 0.3 end
        end
        if ca < cb then th = ta else th = tb end
        if kq then
            if kq.kp ~= nil and pfDt > 0 then
                local w2, h = 30, pfDt
                local d = -wrap(th - kq.kp)
                local e = exp(-w2 * h)
                local vv = kq.kvp or 0
                local bb = (vv + w2 * d) * h
                th = th + (d + bb) * e
                kq.kvo = (vv - w2 * bb) * e
            else
                kq.kvo = 0
            end
            kq.ko = th
        end
        -- (past what the boot can hold the knee goes back to bending over the ski's tip)
        th0 = th
        th = th * ez(sec, side < 0 and "kf-1" or "kf1", 1 - smooth(0.5, 1.5, abs(A) / (hc * R)), 20)
    end
    -- (and the swing as drawn, whichever way it was found, eased once more the same way)
    if kq then
        if kq.fn ~= sec.pfN then kq.fp = kq.fo; kq.fvp = kq.fvo; kq.fn = sec.pfN end
        if kq.fp ~= nil and pfDt > 0 then
            local w2, h = 30, pfDt
            local d = wrap(kq.fp - th)
            local e = exp(-w2 * h)
            local vv = kq.fvp or 0
            local bb = (vv + w2 * d) * h
            th = th + (d + bb) * e
            kq.fvo = (vv - w2 * bb) * e
        else
            kq.fvo = 0
        end
        kq.fo = th
    end
    local bx, by, bz = ax + nx * x, ay + ny * x, az + nz * x
    local q = th0 + (th - th0) * 0.15
    local a1, a2 = hc * cos(q), hc * sin(q)
    raw[1], raw[2], raw[3] = bx + (e1x * a1 + e2x * a2), by + (e1y * a1 + e2y * a2), bz + (e1z * a1 + e2z * a2)
    a1, a2 = hc * cos(th), hc * sin(th)
    out[1], out[2], out[3] = bx + (e1x * a1 + e2x * a2), by + (e1y * a1 + e2y * a2), bz + (e1z * a1 + e2z * a2)
end

-- a boot only flexes so far: a ski off the snow gives way and pitches with the shin instead. Into o (o may be b).
local function boot(o, b, kn, an, w)
    if w <= 0 then if o ~= b then copyBasis(o, b) end return o end
    local sx, sy, sz = norm3(kn[1] - an[1], kn[2] - an[2], kn[3] - an[3])
    local BY, BZ = b.Y, b.Z
    local fl = atan(-(sx * BZ[1] + sy * BZ[2] + sz * BZ[3]), sx * BY[1] + sy * BY[2] + sz * BY[3])
    local e = (fl - clamp(fl, 0.10, 0.58)) * w
    if abs(e) < 1e-5 then if o ~= b then copyBasis(o, b) end return o end
    local c_, s_ = cos(e), sin(e)
    local y1, y2, y3, z1, z2, z3 = BY[1], BY[2], BY[3], BZ[1], BZ[2], BZ[3]
    if o ~= b then local X = o.X; X[1], X[2], X[3] = b.X[1], b.X[2], b.X[3] end
    local Y, Z = o.Y, o.Z
    Y[1], Y[2], Y[3] = y1 * c_ - z1 * s_, y2 * c_ - z2 * s_, y3 * c_ - z3 * s_
    Z[1], Z[2], Z[3] = z1 * c_ + y1 * s_, z2 * c_ + y2 * s_, z3 * c_ + y3 * s_
    return o
end

-- the ski pitched up at the boot (the old solver only; under the new one the ski already lies on the snow). In place.
local function tipUp(b, a)
    if not T(a) then return b end
    local c_, s_ = cos(-a), sin(-a)
    local Y, Z = b.Y, b.Z
    local y1, y2, y3, z1, z2, z3 = Y[1], Y[2], Y[3], Z[1], Z[2], Z[3]
    Y[1], Y[2], Y[3] = y1 * c_ - z1 * s_, y2 * c_ - z2 * s_, y3 * c_ - z3 * s_
    Z[1], Z[2], Z[3] = z1 * c_ + y1 * s_, z2 * c_ + y2 * s_, z3 * c_ + y3 * s_
    return b
end

-- a limb's two frames: x square to the plane the limb bends in (or xh when it is straight)
local function limb(F, i0, a, b, cc, xhx, xhy, xhz)
    local ux, uy, uz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
    local vx, vy, vz = cc[1] - b[1], cc[2] - b[2], cc[3] - b[3]
    local ax, ay, az = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    local hx, hy, hz = xhx, xhy, xhz
    if hyp3(ax, ay, az) > 1e-4 then hx, hy, hz = norm3(ax, ay, az) end
    frameXY(F[i0 + 1], a[1], a[2], a[3], ux, uy, uz, hx, hy, hz)
    frameXY(F[i0 + 2], b[1], b[2], b[3], vx, vy, vz, hx, hy, hz)
end

-- a fist's frame at the grip: y up the pole, z toward the wrist, x out of the back of the hand (k: rolled round the
-- shaft as in a tuck); rt: the body's right
local function fistFrame(m, g, pd, wr, rtx, rty, rtz, k)
    local yx, yy, yz = norm3(pd[1] * -1, pd[2] * -1, pd[3] * -1)
    local wx, wy, wz = wr[1] - g[1], wr[2] - g[2], wr[3] - g[3]
    local dd = wx * yx + wy * yy + wz * yz
    local zx, zy, zz = wx - yx * dd, wy - yy * dd, wz - yz * dd
    local cx, cy, cz = yy * zz - yz * zy, yz * zx - yx * zz, yx * zy - yy * zx
    local hx, hy, hz
    if k > 0 then
        local s = 0.025 + k * max(hyp3(cx, cy, cz), 0.05)
        local a = 1 - k
        hx, hy, hz = cx * a + rtx * s, cy * a + rty * s, cz * a + rtz * s
    else
        hx, hy, hz = cx + rtx * 0.025, cy + rty * 0.025, cz + rtz * 0.025
    end
    return frameXY(m, g[1], g[2], g[3], yx, yy, yz, hx, hy, hz)
end

local function set3(v, x, y, z) v[1], v[2], v[3] = x, y, z; return v end

-- how far a foot over snow lower than the physics' (g < 0) reaches down for it: only as far as the leg is long, and
-- less and less as the leg straightens (nothing from 0.93 of its length)
local function reachG(hip, an, gg, Lsum)
    if not (gg < 0) then return 0 end
    local Lm = Lsum * 0.975
    local dx, dz = hip[1] - an[1], hip[3] - an[3]
    local h2 = Lm * Lm - dx * dx - dz * dz
    local u = sat((hyp3(hip[1] - an[1], hip[2] - an[2], hip[3] - an[3]) / Lsum - 0.84) / 0.09)
    local w = 1 - u * u * (3 - 2 * u)
    if h2 > 0 then return min(0, max(gg * w, hip[2] - sqrt(h2) - an[2])) end
    return 0
end
local function wristOf(w, e, g)
    local nx, ny, nz = norm3(g[1] - e[1], g[2] - e[2], g[3] - e[3])
    local L = LEN.farm
    w[1], w[2], w[3] = e[1] + nx * L, e[2] + ny * L, e[3] + nz * L
end

-- ---------------------------------------------------------------- the result
local JVEC = { "footL", "footR", "ankleL", "ankleR", "pelvis", "hipL", "hipR", "kneeRawL", "kneeL", "kneeRawR", "kneeR", "chest", "neck",
    "shL", "shR", "skull", "head", "gripL", "elbowL", "gripR", "elbowR", "poleDL", "poleDR", "wristL", "wristR", "tipL", "tipR" }
SS.JVEC = JVEC

--- A result table for solve() (allocate once per consumer and reuse every frame).
---@return table
function SS.newResult()
    local J = {}
    for _, key in ipairs(JVEC) do J[key] = { 0.0, 0.0, 0.0 } end
    J.plantedL, J.plantedR = 0.0, 0.0
    J.dpHL, J.dpHR = nil, nil
    local F = {}
    for i = 1, D.NB do F[i] = M3.newMat() end
    return {
        J = J, F = F, hb = newBasis(), t1 = newBasis(), t2 = newBasis(), pb = newBasis(), fbL = newBasis(), fbR = newBasis(),
        c = 0.0, hinge = 0.0, up2 = 0.0, br = 0.0, dp = nil, hp = { nil, nil }, nY = { 0.0, 1.0, 0.0 },
        _dpH = { { 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0 } }, _hp = { { 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0 } },
        _dp = { T = { { 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0 } }, u = { 0.0, 0.0 }, out = false },
    }
end

--- solve(p, sec, r): the pose p (every P0 key present) with the frame's state sec (nil: stateless, the original's
--- SEC0) into the result r (SS.newResult()). Returns r: r.J joints, r.F[i + 1] the 19 primary bone frames
--- (SkierDefs.PRIMARY), r.hb / t1 / t2 / pb / fbL / fbR bases, r.c, r.hinge, r.up2, r.br, r.dp (the stroke: T, u, out,
--- or nil), r.hp (how far each planted pole pushed its hand up, or nil).
---@param pose table
---@param sc table|nil
---@param r table
---@return table
function SS.solve(pose, sc, r)
    p = pose
    sec = sc or SEC0
    J = r.J
    pfDt = sec.pfDt or 0
    lean = p.lean or 0
    sl = sin(lean); al = abs(sl)
    csL, snL = cos(lean), sin(lean)
    edge = p.edge or 0
    tuck = sat(p.tuck or 0); air = sat(p.air or 0)
    stance = p.stance == nil and 0.31 or p.stance
    local lead = p.lead or 0
    liftL = p.liftL or 0; liftR = p.liftR or 0
    armL = p.armL or P0.armL; armR = p.armR or P0.armR
    gL = smooth(0, 1, p.grabL or 0); gR = smooth(0, 1, p.grabR or 0)
    gM = max(gL, gR); gS = gR - gL
    f = clamp(p.dp or 0, 0, 1)
    -- (nobody double-poles on one edge. Eased: a stroke begun or given up hands the arms over in a moment)
    do
        local x = 0
        if f > 0 then x = (1 - smooth(0, 0.7, tuck)) * (1 - air) * (1 - gM) * (1 - smooth(0.14, 0.5, abs(lean))) end
        dpw = ez(sec, "dpw", x, 16)
    end
    PL = LEN.pole
    id = sec.idle
    ish = id and id.sh or 0
    ibr = id and id.br or 0
    -- feet (ski frames): rolled onto their edges; the inside ski leads
    basis(fb, 0, 0, edge)
    local liftE = 0.05 * abs(sin(edge))
    gd = sec.gnd
    local gyL, gpL, gyR, gpR = 0, 0, 0, 0
    if gd then gyL, gpL, gyR, gpR = gd[1], gd[2], gd[3], gd[4] end
    if T(p.pitchL) or T(p.rollL) or T(gpL) then fbL0 = basis(fbL0s, 0, -(p.pitchL or 0) - gpL, edge + (p.rollL or 0)) else fbL0 = fb end
    if T(p.pitchR) or T(p.rollR) or T(gpR) then fbR0 = basis(fbR0s, 0, -(p.pitchR or 0) - gpR, edge + (p.rollR or 0)) else fbR0 = fb end
    local fL, fR, aL, aR = J.footL, J.footR, J.ankleL, J.ankleR
    set3(fL, -stance / 2, liftE + liftL + max(gyL, 0), lead)
    set3(fR, stance / 2, liftE + liftR + max(gyR, 0), -lead)
    do
        local A = LEN.ankle
        local Y = fbL0.Y
        set3(aL, fL[1] + Y[1] * A, fL[2] + Y[2] * A, fL[3] + Y[3] * A)
        Y = fbR0.Y
        set3(aR, fR[1] + Y[1] * A, fR[2] + Y[2] * A, fR[3] + Y[3] * A)
    end
    -- how far the legs are folded: the physics' suspension travel, plus what the stroke and a grab ask for
    local c0 = sat(p.crouch == nil and P0.crouch or p.crouch)
    csv = dpw > 0 and spl1(DP_C, f) or 0
    c = ce(c0)
    dpy = dpw > 0 and 0.8 * 0.38 * (sat(P0.crouch + csv) - ce0(c0)) or 0
    local cT = T(sec.ct) and ce(c0 + sec.ct) or c
    local cF = T(sec.cf) and ce(c0 + sec.cf) or c
    local fa = p.fa or 0
    local faF, faA = max(fa, 0), max(-fa, 0)
    -- the hips' one height account
    local H = 1.085 - 0.38 * c - 0.06 * smooth(0.7, 1, c) - 0.11 * tuck - 0.05 * gM - 0.06 * faF - 0.085 * faA
    local chgH = 0
    if gd then chgH = min(CHG_H * sat(ez(sec, "chg", sat(p.chg or 0), 14)) + LND_H * sat(p.lnd or 0), CHG_H) end
    H = H - chgH
    if gd and T(gd[5]) then H = H + gd[5] end
    local hinge0 = 0.36 + 0.46 * cT + 0.70 * tuck - 0.14 * air * (1 - gM) + 0.42 * gM * (1 - tuck) + (dpw > 0 and dpw * spl1(DP_H, f) or 0)
        + (id and id.up or 0) + 0.24 * faF + 0.08 * faA + 0.17 * (p.reach or 0) * (1 - tuck)
    local hmax = PI / 2 + asin(clamp((1.085 - 0.38 * cF - 0.06 * smooth(0.7, 1, cF) - 0.11 * tuck - 0.05 * gM - chgH - 0.58) / LEN.thigh, -1, 1))
        - 0.66 + 0.45 * gM
    local hinge = smin(min(hinge0, 1.42), hmax, 0.12)
    local crunch = (dpw > 0 and dpw * spl1(DP_A, f) or 0) + 0.22 * gM
    -- pelvis: the body line from the snow contact tilts by the lean; hips inside the turn; a deep crouch sits back
    pb = basis(r.pb, (p.sep or 0) * 0.35, hinge * 0.5, lean * 0.62 + gS * 0.10 - 0.075 * ish)
    local Lsum = LEN.thigh + LEN.shin
    local fore = p.fore or 0
    local dpz = dpw > 0 and dpw * spl1(DP_Z, f) or 0
    local pelx, pely, pelz = 0, 0, 0
    local hLx, hLy, hLz, hRx, hRy, hRz = 0, 0, 0, 0, 0, 0
    local hipW, hipD = LEN.hipW, LEN.hipD
    for _ = 1, 6 do
        local D0 = smin(H - hipD - LEN.ankle, 0.8385, 0.10)
        local flex = smin(acos(clamp(D0 / Lsum, -1, 1)), 0.54, 0.15)
        local dy = D0 - LEN.shin * cos(flex)
        local zP = -LEN.shin * sin(flex) + sqrt(max(0, LEN.thigh * LEN.thigh - dy * dy)) - 0.012 - fore * 0.06 - 0.16 * faF + 0.13 * faA + dpz
        pelx, pely, pelz = H * sin(lean) + 0.07 * sl + 0.045 * ish, H * cos(lean) + (liftL + liftR) * 0.5, zP
        local X, Y = pb.X, pb.Y
        hLx, hLy, hLz = pelx + X[1] * -hipW + Y[1] * -hipD, pely + X[2] * -hipW + Y[2] * -hipD, pelz + X[3] * -hipW + Y[3] * -hipD
        hRx, hRy, hRz = pelx + X[1] * hipW + Y[1] * -hipD, pely + X[2] * hipW + Y[2] * -hipD, pelz + X[3] * hipW + Y[3] * -hipD
        -- (a leg is never locked straight: the last few centimetres are given up softly)
        local over = max(hyp3(hLx - aL[1], hLy - aL[2], hLz - aL[3]), hyp3(hRx - aR[1], hRy - aR[2], hRz - aR[3])) - Lsum * 0.975
        if over <= -0.03 then break end
        H = H - (over >= 0.03 and over or (over + 0.03) * (over + 0.03) / 0.12) * 1.1
    end
    -- the lab's turns (08f_labmo.js): the pelvis from a real skier's posture at this lean, faded in by lab.w
    local Lab = sec.lab
    local labOn = Lab ~= nil and Lab.w > 0
    if labOn then
        local amx, amy, amz = aL[1] + (aR[1] - aL[1]) * 0.5, aL[2] + (aR[2] - aL[2]) * 0.5, aL[3] + (aR[3] - aL[3]) * 0.5
        if gd then amy = amy - ((max(gyL, 0) + max(gyR, 0)) / 2 - (gd[5] or 0)) end
        local Lp = Lab.pel
        local lpx, lpy, lpz = amx + Lp[1] * LABMO_LEG, amy + Lp[2] * LABMO_LEG, amz + Lp[3] * LABMO_LEG
        lpy = lpy + (-0.38 * (c - Lab.cref) - chgH - 0.06 * faF - 0.085 * faA + (liftL + liftR) * 0.5)
        lpz = lpz + (-fore * 0.06 - 0.16 * faF + 0.13 * faA)
        lpy = lpy + (pely - lpy) * sat(p.drive or 0)
        local w = Lab.w
        pelx, pely, pelz = pelx + (lpx - pelx) * w, pely + (lpy - pely) * w, pelz + (lpz - pelz) * w
        mixB(pb, pb, Lab.pb, w)
        if sec.gnd and T(p.sepQ) then yawB(pb, pb, 0.35 * p.sepQ * w) end
        for _ = 1, 3 do
            local X, Y = pb.X, pb.Y
            hLx, hLy, hLz = pelx + X[1] * -hipW + Y[1] * -hipD, pely + X[2] * -hipW + Y[2] * -hipD, pelz + X[3] * -hipW + Y[3] * -hipD
            hRx, hRy, hRz = pelx + X[1] * hipW + Y[1] * -hipD, pely + X[2] * hipW + Y[2] * -hipD, pelz + X[3] * hipW + Y[3] * -hipD
            local over = max(hyp3(hLx - aL[1], hLy - aL[2], hLz - aL[3]), hyp3(hRx - aR[1], hRy - aR[2], hRz - aR[3])) - Lsum * 0.975
            if over <= -0.03 then break end
            local nx, ny, nz = norm3(amx - pelx, amy - pely, amz - pelz)
            local s = over >= 0.03 and over or (over + 0.03) * (over + 0.03) / 0.12
            pelx, pely, pelz = pelx + nx * s, pely + ny * s, pelz + nz * s
        end
    end
    pel = set3(J.pelvis, pelx, pely, pelz)
    local hipL, hipR = set3(J.hipL, hLx, hLy, hLz), set3(J.hipR, hRx, hRy, hRz)
    -- (snow lower under a ski is reached for only as far as the leg is long, less and less as it straightens)
    if gyL < 0 or gyR < 0 then
        local dl, dr = reachG(hipL, aL, gyL, Lsum), reachG(hipR, aR, gyR, Lsum)
        fL[2] = fL[2] + dl; aL[2] = aL[2] + dl; fR[2] = fR[2] + dr; aR[2] = aR[2] + dr
    end
    -- legs from the boot up
    knee(hLx, hLy, hLz, aL, fbL0, -1, J.kneeRawL, J.kneeL)
    knee(hRx, hRy, hRz, aR, fbR0, 1, J.kneeRawR, J.kneeR)
    fbl = boot(r.fbL, fbL0, J.kneeRawL, aL, max(sat(liftL / 0.06), air, sat(abs(p.pitchL or 0) / 0.08)))
    fbr = boot(r.fbR, fbR0, J.kneeRawR, aR, max(sat(liftR / 0.06), air, sat(abs(p.pitchR or 0) / 0.08)))
    if not gd then tipUp(fbl, p.tipL or 0); tipUp(fbr, p.tipR or 0) end
    do
        local A = LEN.ankle
        local Y = fbl.Y
        set3(fL, aL[1] + Y[1] * -A, aL[2] + Y[2] * -A, aL[3] + Y[3] * -A)
        Y = fbr.Y
        set3(fR, aR[1] + Y[1] * -A, aR[2] + Y[2] * -A, aR[3] + Y[3] * -A)
    end
    -- torso: hinged forward at the hips, more upright sideways than the legs, turned toward the fall line (feel b)
    local leanT = lean * lerp(0.66, 0.48, smooth(0.2, 0.9, abs(lean))) * (1 - 0.4 * (p.quiet or 0)) + sec.roll + gS * 0.26
        + (id and 0.03 * ish + id.sx or 0) + 0
    local sep = (p.sep or 0) + sec.yaw + (id and id.ty or 0)
    local up2 = min(hinge * 1.15 + 0.06 + crunch - 0.035 * ibr, 1.74)
    t1 = basis(r.t1, sep * 0.7, hinge, leanT)
    t2 = basis(r.t2, sep, up2, leanT * 0.82)
    if labOn then
        local wq = Lab.w      -- (mo3 a)
        mixB(t1, t1, Lab.t1, wq); mixB(t2, t2, Lab.t2, wq)
        if sec.gnd and T(p.sepQ) then yawB(t1, t1, 0.7 * p.sepQ * wq); yawB(t2, t2, p.sepQ * wq) end
    end
    local chest, neck = J.chest, J.neck
    do
        local Y, s = t1.Y, LEN.spine + 0.004 * ibr
        set3(chest, pelx + Y[1] * s, pely + Y[2] * s, pelz + Y[3] * s)
        Y = t2.Y
        set3(neck, chest[1] + Y[1] * LEN.chest, chest[2] + Y[2] * LEN.chest, chest[3] + Y[3] * LEN.chest)
    end
    -- (shoulders come forward and together when the arms are in front of the face)
    do
        local prot = 0.035 * tuck + 0.02 * gM
        local X, Y, Z = t2.X, t2.Y, t2.Z
        local a, bq, cq = -LEN.shW + prot * 0.5, -LEN.shD, -prot
        set3(J.shL, neck[1] + X[1] * a + Y[1] * bq + Z[1] * cq, neck[2] + X[2] * a + Y[2] * bq + Z[2] * cq, neck[3] + X[3] * a + Y[3] * bq + Z[3] * cq)
        a = LEN.shW - prot * 0.5
        set3(J.shR, neck[1] + X[1] * a + Y[1] * bq + Z[1] * cq, neck[2] + X[2] * a + Y[2] * bq + Z[2] * cq, neck[3] + X[3] * a + Y[3] * bq + Z[3] * cq)
        if T(ibr) then
            local s = J.shL
            local fx, fy, fz = fr(t2, -0.003 * ibr, 0.012 * ibr, 0.004 * ibr)
            set3(s, s[1] + fx, s[2] + fy, s[3] + fz)
            s = J.shR
            fx, fy, fz = fr(t2, 0.003 * ibr, 0.012 * ibr, 0.004 * ibr)
            set3(s, s[1] + fx, s[2] + fy, s[3] + fz)
        end
    end
    -- head: eyes near level, looking where the skier is going
    local hp = max(0.05 + 0.10 * cT + 0.02 * tuck + sec.head + (id and id.hp or 0), up2 - 1.0)
    hb = basis(r.hb, (p.sep or 0) + (p.headYaw or 0) + (id and id.hy or 0), hp, lean * 0.10)
    if labOn then
        mixB(hb, hb, Lab.hb, Lab.w)
        if sec.gnd and (T(p.sepQ) or T(p.hdQ)) then yawB(hb, hb, ((p.sepQ or 0) + (p.hdQ or 0)) * Lab.w) end
    end
    local nYx, nYy, nYz = norm3(t2.Y[1] + hb.Y[1], t2.Y[2] + hb.Y[2], t2.Y[3] + hb.Y[3])
    set3(r.nY, nYx, nYy, nYz)
    local skull, head = J.skull, J.head
    set3(skull, neck[1] + nYx * LEN.neck, neck[2] + nYy * LEN.neck, neck[3] + nYz * LEN.neck)
    do
        local Y, Z = hb.Y, hb.Z
        set3(head, skull[1] + Y[1] * LEN.head + Z[1] * -0.015, skull[2] + Y[2] * LEN.head + Z[2] * -0.015, skull[3] + Y[3] * LEN.head + Z[3] * -0.015)
    end
    -- body shapes the hands and the poles have to stay out of
    do
        local kL, kR = J.kneeL, J.kneeR
        setCap(1, hLx, hLy, hLz, kL[1], kL[2], kL[3])
        setCap(2, hRx, hRy, hRz, kR[1], kR[2], kR[3])
        setCap(3, kL[1], kL[2], kL[3], aL[1], aL[2], aL[3])
        setCap(4, kR[1], kR[2], kR[3], aR[1], aR[2], aR[3])
        local X, Z = pb.X, pb.Z
        setCap(5, hLx + Z[1] * 0.03 + X[1] * 0.035, hLy + Z[2] * 0.03 + X[2] * 0.035, hLz + Z[3] * 0.03 + X[3] * 0.035,
            hRx + Z[1] * 0.03 + X[1] * -0.035, hRy + Z[2] * 0.03 + X[2] * -0.035, hRz + Z[3] * 0.03 + X[3] * -0.035)
        setCap(6, pelx, pely, pelz, chest[1], chest[2], chest[3])
        local Y2, Z2 = t2.Y, t2.Z
        setCap(7, chest[1], chest[2], chest[3], neck[1] + Y2[1] * -0.07, neck[2] + Y2[2] * -0.07, neck[3] + Y2[3] * -0.07)
        setCap(8, chest[1] + Z2[1] * 0.19 + Y2[1] * -0.16, chest[2] + Z2[2] * 0.19 + Y2[2] * -0.16, chest[3] + Z2[3] * 0.19 + Y2[3] * -0.16,
            chest[1] + Z2[1] * 0.18 + Y2[1] * 0.12, chest[2] + Z2[2] * 0.18 + Y2[2] * 0.12, chest[3] + Z2[3] * 0.18 + Y2[3] * 0.12)
        setCap(9, head[1], head[2], head[3], head[1], head[2], head[3])
    end
    -- hands: forward and wide in the stance, elbows soft
    basis(hf, sep, hinge * 0.4, leanT * 0.85)
    basis(hl, sep, 0, leanT * 0.6)
    reach = (LEN.uarm + LEN.farm + LEN.grip) * 0.975
    dpNat = not not sec.gnd
    sec.dpmv = sec.gnd and ez(sec, "dpm", T(p.dpn) and 1 or 0, 12) or 0
    dpd = sec.dp
    wide = max(0, stance - 0.36) * 0.35
    basis(plB, (p.sep or 0) * 0.35, 0, lean * 0.62 + gS * 0.10)
    -- (when the stroke lets go of the snow: at its time, or, with a tip a hand can no longer reach, at the step before)
    dpRel = dpd and dpd.rel or DP.REL
    dpOut = false
    if dpw > 0 and dpd and dpd.T and dpd.g and f >= DP.PLANT and f < dpRel then
        for kk = 0, 1 do
            if dpSolveU(dpd.T[kk * 2 + 1], DP.TIPY, dpd.T[kk * 2 + 2], kk == 1 and 1 or -1, dpy) > 1 then dpRel = dpd.gf; dpOut = true end
        end
    end
    -- (新求解器: ...and before the arm is at its full length, if the hand is still going away from the shoulder)
    if sec.gnd and dpw > 0 and dpd and dpd.T and dpd.g and dpd.v and f >= DP.PLANT and f < dpRel and pfDt > 0 then
        for kk = 0, 1 do
            local sd = kk == 1 and 1 or -1
            local shk = kk == 1 and J.shR or J.shL
            local uu = min(dpSolveU(dpd.T[kk * 2 + 1], DP.TIPY, dpd.T[kk * 2 + 2], sd, dpy), 1)
            local gx, gy, gz = dpLocus(uu, sd, dpy)
            local rx, ry, rz = gx - shk[1], gy - shk[2], gz - shk[3]
            local l = hyp3(rx, ry, rz)
            if l == 0 or isnan(l) then l = 1 end
            local vr = (dpd.v[kk * 3 + 1] * rx + dpd.v[kk * 3 + 2] * ry + dpd.v[kk * 3 + 3] * rz) / l * pfDt / DP.T
            if l + 2 * max(vr, 0) > (LEN.uarm + LEN.farm + LEN.grip) * 0.975 then dpRel = dpd.gf; dpOut = true end
        end
    end
    local hL, hR = hand(-1), hand(1)
    if dpd and dpd.g and f < dpRel and max(hL.slip, hR.slip) > 1e-4 then
        dpRel = dpd.gf; dpOut = true
        hand(-1); hand(1)
    end
    local gripL, gripR, elbowL, elbowR, poleDL, poleDR = J.gripL, J.gripR, J.elbowL, J.elbowR, J.poleDL, J.poleDR
    if hL.hasHk then J.dpHL = set3(r._dpH[1], hL.hk[1], hL.hk[2], hL.hk[3]) else J.dpHL = nil end
    if hR.hasHk then J.dpHR = set3(r._dpH[2], hR.hk[1], hR.hk[2], hR.hk[3]) else J.dpHR = nil end
    set3(gripL, hL.w[1], hL.w[2], hL.w[3]); set3(elbowL, hL.e[1], hL.e[2], hL.e[3])
    set3(gripR, hR.w[1], hR.w[2], hR.w[3]); set3(elbowR, hR.e[1], hR.e[2], hR.e[3])
    set3(poleDL, hL.d[1], hL.d[2], hL.d[3]); set3(poleDR, hR.d[1], hR.d[2], hR.d[3])
    wristOf(J.wristL, elbowL, gripL); wristOf(J.wristR, elbowR, gripR)
    -- (the lab's arms, except while a pole is being planted or held in the snow, or in a stroke, or in a tuck)
    if not labOn then ez(sec, "wa0", 0, 18); ez(sec, "wa1", 0, 18) end
    if labOn then
        for kk = 0, 1 do
            local h = kk == 1 and hR or hL
            local side = kk == 1 and 1 or -1
            local plantv
            if kk == 1 then plantv = p.plantR else plantv = p.plantL end
            local wa = ez(sec, kk == 1 and "wa1" or "wa0",
                Lab.w * (1 - max(sat((plantv or 0) * 1.5), sat(h.planted * 2))) * (1 - dpw) * (sec.gnd and (1 - smooth(0, 0.3, tuck)) or 1), 18)
            if wa > 1e-4 then
                local sh = kk == 1 and J.shR or J.shL
                local ua, fa_ = Lab.ua[kk + 1], Lab.fa[kk + 1]
                local U, fg = LEN.uarm, LEN.farm + LEN.grip
                local lex, ley, lez = sh[1] + ua[1] * U, sh[2] + ua[2] * U, sh[3] + ua[3] * U
                local lgx, lgy, lgz = pushOut(lex + fa_[1] * fg, ley + fa_[2] * fg, lez + fa_[3] * fg, 0.045, side, NCAP)
                local el = kk == 1 and elbowR or elbowL
                local gr = kk == 1 and gripR or gripL
                local nx, ny, nz = norm3(el[1] + (lex - el[1]) * wa - sh[1], el[2] + (ley - el[2]) * wa - sh[2], el[3] + (lez - el[3]) * wa - sh[3])
                local ex, ey, ez_ = sh[1] + nx * U, sh[2] + ny * U, sh[3] + nz * U
                nx, ny, nz = norm3(gr[1] + (lgx - gr[1]) * wa - ex, gr[2] + (lgy - gr[2]) * wa - ey, gr[3] + (lgz - gr[3]) * wa - ez_)
                local gx, gy, gz = ex + nx * fg, ey + ny * fg, ez_ + nz * fg
                local g0x, g0y, g0z = gr[1], gr[2], gr[3]
                set3(el, ex, ey, ez_); set3(gr, gx, gy, gz); set3(h.e, ex, ey, ez_); set3(h.w, gx, gy, gz)
                -- (the pole trails from the hand where it is now; its tip kept a little off the snow)
                local hd = h.d
                local dx, dy, dz = hd[1], hd[2], hd[3]
                if sec.gnd and h.planted < 1 then dx, dy, dz = norm3(g0x + dx * PL - gx, g0y + dy * PL - gy, g0z + dz * PL - gz) end
                if sec.gnd then
                    local ty = gy + dy * PL
                    local ty2 = -smin(-ty, -0.03, 0.06)
                    if ty2 > ty + 1e-5 then
                        local hz = hyp2(dx, dz)
                        if hz == 0 or isnan(hz) then hz = 1 end
                        local dyy = clamp((ty2 - gy) / PL, -1, 1)
                        local k2 = sqrt(1 - dyy * dyy) / hz
                        dx, dy, dz = dx * k2, dyy, dz * k2
                    end
                elseif gy + dy * PL < 0.03 then
                    local hz = hyp2(dx, dz)
                    if hz == 0 or isnan(hz) then hz = 1 end
                    local dyy = clamp((0.03 - gy) / PL, -1, 1)
                    local k2 = sqrt(1 - dyy * dyy) / hz
                    dx, dy, dz = dx * k2, dyy, dz * k2
                end
                set3(hd, dx, dy, dz)
                set3(kk == 1 and poleDR or poleDL, dx, dy, dz)
            end
        end
    end
    wristOf(J.wristL, elbowL, gripL); wristOf(J.wristR, elbowR, gripR)
    set3(J.tipL, gripL[1] + hL.d[1] * PL, gripL[2] + hL.d[2] * PL, gripL[3] + hL.d[3] * PL)
    set3(J.tipR, gripR[1] + hR.d[1] * PL, gripR[2] + hR.d[2] * PL, gripR[3] + hR.d[3] * PL)
    J.plantedL = hL.planted; J.plantedR = hR.planted
    -- ---- frames
    local F = r.F
    fromB(F[B.pelvis + 1], pb, pelx, pely, pelz)
    frameXY(F[B.spine + 1], pelx, pely, pelz, chest[1] - pelx, chest[2] - pely, chest[3] - pelz, pb.X[1] + t1.X[1], pb.X[2] + t1.X[2], pb.X[3] + t1.X[3])
    frameXY(F[B.chest + 1], chest[1], chest[2], chest[3], neck[1] - chest[1], neck[2] - chest[2], neck[3] - chest[3], t2.X[1], t2.X[2], t2.X[3])
    frameXY(F[B.neck + 1], neck[1], neck[2], neck[3], nYx, nYy, nYz, t2.X[1] + hb.X[1], t2.X[2] + hb.X[2], t2.X[3] + hb.X[3])
    fromB(F[B.head + 1], hb, skull[1], skull[2], skull[3])
    limb(F, B.uarmL, J.shL, elbowL, gripL, 1, 0, 0)
    do
        local ux, uy, uz = gripL[1] - elbowL[1], gripL[2] - elbowL[2], gripL[3] - elbowL[3]
        local d = hL.d
        local w = J.wristL
        frameXY(F[B.handL + 1], w[1], w[2], w[3], ux, uy, uz, uy * d[3] - uz * d[2], uz * d[1] - ux * d[3], ux * d[2] - uy * d[1])
    end
    limb(F, B.uarmR, J.shR, elbowR, gripR, 1, 0, 0)
    do
        local ux, uy, uz = gripR[1] - elbowR[1], gripR[2] - elbowR[2], gripR[3] - elbowR[3]
        local d = hR.d
        local w = J.wristR
        frameXY(F[B.handR + 1], w[1], w[2], w[3], ux, uy, uz, uy * d[3] - uz * d[2], uz * d[1] - ux * d[3], ux * d[2] - uy * d[1])
    end
    limb(F, B.thighL, hipL, J.kneeL, aL, -1, 0, 0)
    limb(F, B.thighR, hipR, J.kneeR, aR, -1, 0, 0)
    fromB(F[B.footL + 1], fbl, fL[1], fL[2], fL[3])
    fromB(F[B.footR + 1], fbr, fR[1], fR[2], fR[3])
    -- (the pole's frame is also the fist's: y up the grip, x out of the back of the hand, z back toward the wrist)
    do
        local Fc = F[B.chest + 1]
        local fk = sec.gnd and smooth(0.15, 0.6, tuck) or 0
        fistFrame(F[B.poleL + 1], gripL, poleDL, J.wristL, Fc[1], Fc[2], Fc[3], fk)
        fistFrame(F[B.poleR + 1], gripR, poleDR, J.wristR, Fc[1], Fc[2], Fc[3], fk)
    end
    -- (what the stroke did this time: where the tips are held, how far along the hands are, whether a tip went out of reach)
    if dpw > 0 and hL.hasT then
        local o = r._dp
        set3(o.T[1], hL.T[1], hL.T[2], hL.T[3]); set3(o.T[2], hR.T[1], hR.T[2], hR.T[3])
        o.u[1], o.u[2] = hL.u, hR.u
        o.out = dpOut or max(hL.ur, hR.ur) > 1
        r.dp = o
    else
        r.dp = nil
    end
    r.hp[1] = hL.hasHp and set3(r._hp[1], hL.hp[1], hL.hp[2], hL.hp[3]) or nil
    r.hp[2] = hR.hasHp and set3(r._hp[2], hR.hp[1], hR.hp[2], hR.hp[3]) or nil
    r.c, r.hinge, r.up2, r.br = c, hinge, up2, ibr
    return r
end

--- The stateless sec (the original's SEC0) shared by every solve without a sec.
SS.SEC0 = SEC0

return SS
