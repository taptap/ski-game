-- Anything on four legs (Cold Smoke src/08c_fauna.js L35-L204): the skeleton of the hare, the fox and the ibex, the
-- pose as plain numbers (so two poses mix before the skeleton is solved), the leg IK, and the two gaits: leap() (a
-- hare's bound, a fox's gallop, an ibex's stiff jumps) and trot() (walk and trot in diagonal pairs).
-- Model space as the deer's: origin on the snow under the middle of the trunk, +y up, -z ahead, +x the animal's right.
-- Bones (original indices; engine index = original + 1): hips 0, spine 1, chest 2, neck1 3, neck2 4, head 5, earL 6,
-- earR 7, tail 8..10, legs 11..26 (fore left, fore right, hind left, hind right; each upper, middle, cannon, foot).
-- Solved frames are 1-based column-major 4x4 arrays: F[i + 1] is bone i.

local V = require("figures.Fauna.FaunaMath")
local MU = require("core.MathUtil")

local sin, cos, atan, acos, sqrt, abs, min, max = math.sin, math.cos, math.atan, math.acos, math.sqrt, math.abs, math.min, math.max
local PI, TAU = math.pi, math.pi * 2
local clamp, lerp, sat, smooth = MU.clamp, MU.lerp, MU.sat, MU.smooth
local hyp2 = V.hyp2
local ahead, above, turn, bump, frame = V.ahead, V.above, V.turn, V.bump, V.frame
local fmod = math.fmod

local Q = {}

Q.QB = { hips = 0, spine = 1, chest = 2, neck1 = 3, neck2 = 4, head = 5, earL = 6, earR = 7, tail = 8, leg = 11 }
Q.QNB = 27
local QB = Q.QB

-- a leg of three bones folds like a Z: the top bone and the cannon keep a set angle to each other, which leaves a
-- two-bone problem. `dd` opens or closes that angle (a hare sitting on its hocks)
function Q.legSpec(a, b, c, d)
    local function ang(p, q) return atan(q[2] - p[2], q[3] - p[3]) end
    local function len(p, q) return hyp2(q[2] - p[2], q[3] - p[3]) end
    local l1, l2, l3, a1, a3 = len(a, b), len(b, c), len(c, d), ang(a, b), ang(c, d)
    local del = a3 - a1
    del = atan(sin(del), cos(del))
    local A = sqrt(l1 * l1 + l3 * l3 + 2 * l1 * l3 * cos(del))
    local al = atan(l3 * sin(del), l1 + l3 * cos(del))
    local bd = (a1 + al) - ang(a, d)
    bd = atan(sin(bd), cos(bd))
    return { l1 = l1, l2 = l2, l3 = l3, del = del, bend = bd >= 0 and 1 or -1, L = l1 + l2 + l3 }
end

function Q.legIK(H, T, L, dd, o)
    local del = L.del + dd
    local A = sqrt(L.l1 * L.l1 + L.l3 * L.l3 + 2 * L.l1 * L.l3 * cos(del))
    local al = atan(L.l3 * sin(del), L.l1 + L.l3 * cos(del))
    local dz, dy = T[3] - H[3], T[2] - H[2]
    local Dd = hyp2(dz, dy)
    local Dc = clamp(Dd, abs(A - L.l2) + 0.03 * L.L, A + L.l2 - 0.004 * L.L)
    local base = atan(dy, dz)
    local g = acos(clamp((A * A + Dc * Dc - L.l2 * L.l2) / (2 * A * Dc), -1, 1))
    local eA = base + L.bend * g
    local aA = eA - al
    local cA = aA + del
    local k1 = { lerp(H[1], T[1], 0.3), H[2] + L.l1 * sin(aA), H[3] + L.l1 * cos(aA) }
    local k2 = { lerp(H[1], T[1], 0.7), k1[2] + Dc * sin(base) - A * sin(eA), k1[3] + Dc * cos(base) - A * cos(eA) }
    o.k1 = k1; o.k2 = k2
    o.k3 = { T[1], k2[2] + L.l3 * sin(cA), k2[3] + L.l3 * cos(cA) }
    return o
end

-- ---------------------------------------------------------------- poses (plain numbers)
-- my, mz: the middle of the back, up and back from where it rests; aC, aH: the chest and the hips pitched nose-up;
-- nA, nB, hA: neck (two parts) and head, raised; hY, hR: the head turned (to its right) and cocked; eB, eO: ears laid
-- back and spread, eL, eR each ear's own; t0..t2, y0..y2: the tail raised and swung; nY: the neck's share of a look;
-- lg[i * 5 + 1 .. 5] for foot i (fore left, fore right, hind left, hind right): ahead, high, out, toes curled, Z opened
Q.PK = { "my", "mz", "aC", "aH", "nA", "nB", "hA", "hY", "hR", "eB", "eO", "eL", "eR", "t0", "t1", "t2", "y0", "y1", "y2", "nY" }
local PK = Q.PK
local NPK = #PK

function Q.newPose()
    local p = { lg = {} }
    for i = 1, 20 do p.lg[i] = 0.0 end
    for i = 1, NPK do p[PK[i]] = 0.0 end
    return p
end
function Q.zeroPose(p)
    for i = 1, NPK do p[PK[i]] = 0.0 end
    local lg = p.lg
    for i = 1, 20 do lg[i] = 0.0 end
    return p
end
--- o = a + (b - a) * t (o may be a or b)
function Q.mixPose(o, a, b, t)
    for i = 1, NPK do
        local k = PK[i]
        o[k] = a[k] + (b[k] - a[k]) * t
    end
    local ol, al, bl = o.lg, a.lg, b.lg
    for i = 1, 20 do ol[i] = al[i] + (bl[i] - al[i]) * t end
    return o
end
local zeroPose = Q.zeroPose

local _lg = {}

--- quad(S): the solver of one kind of four-footed animal from its standing joints S
function Q.quad(S)
    local K = { S = S, NB = Q.QNB, LF = Q.legSpec(S.SH, S.EL, S.CA, S.FF), LH = Q.legSpec(S.HP, S.ST, S.HK, S.HF) }
    local toeF, toeH = hyp2(S.TOEF[2], S.TOEF[3]), hyp2(S.TOEH[2], S.TOEH[3])
    local taF, taH = atan(S.TOEF[2], S.TOEF[3]), atan(S.TOEH[2], S.TOEH[3])
    local MID, HALF = S.MID, S.HALF
    local function trunk(p)
        local M = { 0.0, MID[2] + p.my, MID[3] + p.mz }
        local fc, uc, fh, uh = ahead(p.aC), above(p.aC), ahead(p.aH), above(p.aH)
        local Oc, Oh = V.mad(M, fc, HALF), V.mad(M, fh, -HALF)
        local t = { M = M, fc = fc, uc = uc, fh = fh, uh = uh, Oc = Oc, Oh = Oh }
        -- chest-local (x right, y up, z back) -> model
        t.inC = function(x, y, z) return { Oc[1] + x, Oc[2] + uc[2] * y - fc[2] * z, Oc[3] + uc[3] * y - fc[3] * z } end
        t.inH = function(x, y, z) return { Oh[1] + x, Oh[2] + uh[2] * y - fh[2] * z, Oh[3] + uh[3] * y - fh[3] * z } end
        return t
    end
    K.trunk = trunk
    -- the joint a leg hangs from rides on the chest (the shoulder blade slides with the reach of the leg) or on the
    -- pelvis; and where its foot is asked to be
    local function legEnds(t, p, i)
        local fore = i < 2
        local sx = (i & 1) ~= 0 and 1 or -1
        local k = i * 5
        local f = p.lg[k + 1]
        local rest, top = fore and S.FF or S.HF, fore and S.SH or S.HP
        local Hj
        if fore then Hj = t.inC(sx * top[1], top[2] - MID[2], top[3] - (MID[3] - HALF) - S.blade * f)
        else Hj = t.inH(sx * top[1], top[2] - MID[2], top[3] - (MID[3] + HALF)) end
        return Hj, { sx * (rest[1] + p.lg[k + 3]), rest[2] + p.lg[k + 2], rest[3] - f }
    end
    -- how far the Z of a leg must open for its hock to rest at a given height (an animal sitting back on its heels)
    function K.plant(p, i, y0)
        local H, T = legEnds(trunk(p), p, i)
        local L = i < 2 and K.LF or K.LH
        local function err(dd) return Q.legIK(H, T, L, dd, _lg).k2[2] - y0 end
        local lo, hi = -0.9, 1.5
        local elo, ehi = err(lo), err(hi)
        if elo * ehi > 0 then return abs(elo) < abs(ehi) and lo or hi end
        for _ = 1, 14 do
            local m = (lo + hi) / 2
            local em = err(m)
            if em * elo > 0 then lo = m; elo = em else hi = m end
        end
        return (lo + hi) / 2
    end
    -- a foot put where the body would carry it, for the moments when an animal is off the ground
    function K.foot(p, i, alongK, down, w)
        local t = trunk(p)
        local H = legEnds(t, p, i)
        local fore = i < 2
        local f, u, rest, k = fore and t.fc or t.fh, fore and t.uc or t.uh, fore and S.FF or S.HF, i * 5
        local y = H[2] + f[2] * alongK - u[2] * down
        local z = H[3] + f[3] * alongK - u[3] * down
        local lg = p.lg
        lg[k + 1] = lg[k + 1] + (rest[3] - z - lg[k + 1]) * w
        lg[k + 2] = lg[k + 2] + (y - rest[2] - lg[k + 2]) * w
    end
    local X1 = { 1.0, 0.0, 0.0 }
    function K.solve(p)
        local J, Fm = {}, {}
        local t = trunk(p)
        local M, fc, uc, fh, uh, Oc, Oh, inC, inH = t.M, t.fc, t.uc, t.fh, t.uh, t.Oc, t.Oh, t.inC, t.inH
        J.M = M; J.Oc = Oc; J.Oh = Oh
        Fm[QB.chest + 1] = V.fromBasis(X1, uc, V.mul(fc, -1), Oc)
        Fm[QB.hips + 1] = V.fromBasis(X1, uh, V.mul(fh, -1), Oh)
        do
            local am = (p.aC + p.aH) / 2
            Fm[QB.spine + 1] = V.fromBasis(X1, above(am), V.mul(ahead(am), -1), M)
        end
        J.legs = {}
        local lg = p.lg
        for i = 0, 3 do
            local fore = i < 2
            local c, dd, b0 = lg[i * 5 + 4], lg[i * 5 + 5], QB.leg + i * 4
            local Hj, T = legEnds(t, p, i)
            local k = Q.legIK(Hj, T, fore and K.LF or K.LH, dd, _lg)
            local k1, k2, k3 = k.k1, k.k2, k.k3
            Fm[b0 + 1] = frame(Hj, V.sub(k1, Hj), X1)
            Fm[b0 + 2] = frame(k1, V.sub(k2, k1), X1)
            Fm[b0 + 3] = frame(k2, V.sub(k3, k2), X1)
            -- the foot: flat to the snow while it bears weight, trailing when the leg is carried
            local ha = (fore and taF or taH) + c * 1.05
            local tl = fore and toeF or toeH
            local tip = { k3[1], k3[2] + tl * sin(ha), k3[3] + tl * cos(ha) }
            Fm[b0 + 4] = frame(k3, V.sub(tip, k3), X1)
            J.legs[i + 1] = { Hj, V.copy(k1), V.copy(k2), V.copy(k3), tip }
        end
        -- neck and head: a quarter of a long look is taken by the lower neck, half by the upper
        local N = S.neck
        local nA = N.a1 + p.nA - p.aC * N.steady
        local nB = N.a2 + p.nB - p.aC * N.steady
        local yw = p.hY + p.nY
        local NB0 = inC(N.base[1], N.base[2], N.base[3])
        local NM = V.mad(NB0, turn(ahead(nA + p.aC), yw * 0.2), N.l1)
        local HB = V.mad(NM, turn(ahead(nB + p.aC), yw * 0.5), N.l2)
        J.NB = NB0; J.NM = NM; J.HB = HB
        Fm[QB.neck1 + 1] = frame(NB0, V.sub(NM, NB0), X1)
        Fm[QB.neck2 + 1] = frame(NM, V.sub(HB, NM), X1)
        local hA = S.headA + p.hA
        local hf0, hu0 = ahead(hA), above(hA)
        local cy, sy, cr, sr = cos(yw), sin(yw), cos(p.hR), sin(p.hR)
        local hf = { sy, hf0[2] * cy, hf0[3] * cy }
        local hx = { cy, -hf0[2] * sy, -hf0[3] * sy }
        local hb = {
            X = { hx[1] * cr + hu0[1] * sr, hx[2] * cr + hu0[2] * sr, hx[3] * cr + hu0[3] * sr },
            Y = { hu0[1] * cr - hx[1] * sr, hu0[2] * cr - hx[2] * sr, hu0[3] * cr - hx[3] * sr },
            Z = V.mul(hf, -1),
        }
        J.hb = hb
        Fm[QB.head + 1] = V.fromBasis(hb.X, hb.Y, hb.Z, HB)
        local X, Y, Z = hb.X, hb.Y, hb.Z
        local function inHd(x, y, z)
            return { HB[1] + X[1] * x + Y[1] * y + Z[1] * z, HB[2] + X[2] * x + Y[2] * y + Z[2] * z, HB[3] + X[3] * x + Y[3] * y + Z[3] * z }
        end
        J.inHd = inHd
        for sx = -1, 1, 2 do
            local E = S.ear
            local eb = inHd(sx * E.base[1], E.base[2], E.base[3])
            local back = E.back + p.eB + (sx < 0 and p.eL or p.eR)
            local out = E.out + p.eO
            local dl = { sx * sin(out), cos(out) * cos(back), cos(out) * sin(back) }
            local dir = { X[1] * dl[1] + Y[1] * dl[2] + Z[1] * dl[3], X[2] * dl[1] + Y[2] * dl[2] + Z[2] * dl[3], X[3] * dl[1] + Y[3] * dl[2] + Z[3] * dl[3] }
            -- the hollow of the ear is turned outward
            local tw = V.orv(E.twist, 0)
            local ct, st = cos(tw), sx * sin(tw)
            J[sx < 0 and "earL" or "earR"] = { eb, dir }
            Fm[(sx < 0 and QB.earL or QB.earR) + 1] = frame(eb, dir, { X[1] * ct + Z[1] * st, X[2] * ct + Z[2] * st, X[3] * ct + Z[3] * st })
        end
        -- the tail: three lengths, each with its own lift and swing
        do
            local Tl = S.tail
            local o = inH(Tl.base[1], Tl.base[2], Tl.base[3])
            J.tail = { o }
            local tk, yk = { p.t0, p.t1, p.t2 }, { p.y0, p.y1, p.y2 }
            for k = 1, 3 do
                local a = Tl.a[k] + tk[k] - p.aH * Tl.follow
                local yw2 = yk[k]
                local d = { sin(yw2) * cos(a), sin(a), cos(a) * cos(yw2) }
                Fm[QB.tail + k] = frame(o, d, X1)
                o = V.mad(o, d, Tl.l[k])
                J.tail[k + 1] = o
            end
        end
        return { J = J, F = Fm, inC = inC, inH = inH }
    end
    return K
end

-- ---------------------------------------------------------------- the leap (08c L138-L186)
-- Phase 0 is the moment the fore feet come down. A foot that is down stays where it is on the snow: in the body's own
-- frame it travels back at the speed the body goes forward. v: speed in the model's own metres per second; T: the time
-- one stride takes
local function leapFoot(p, on, durMax, land, sweep, v, T, o)
    local q = V.wrap01(p - on)
    local dur = min(durMax, sweep / max(v * T, 1e-3))
    if q < dur then o.f = land - v * T * q; o.u = 0; o.s = -1; return o end      -- down
    o.s = (q - dur) / (1 - dur); o.f0 = land - v * T * dur; return o           -- carried: s 0..1 from lift to touch
end
local _lf = { f = 0, u = 0, s = 0, f0 = 0 }

function Q.leap(G, ph, v, T, run, o)
    zeroPose(o)
    local w = TAU * ph
    local th = TAU * (ph - G.gather)
    local fl = cos(th + 0.4 * sin(th))           -- +1 gathered and arched, -1 stretched
    local flex = run * G.flex * (fl * 0.5 + 0.5 * G.flexBias + 0.5 * fl * (1 - G.flexBias))
    local pit = run * (G.pit * sin(TAU * (ph - G.pitAt)) + G.pit0)
    o.aC = pit - G.flexC * flex; o.aH = pit + G.flexH * flex
    o.my = run * (-G.bob * sin(w + G.bobAt) + G.arch * max(fl, 0) + G.my0); o.mz = run * G.surge * sin(w + 1.0)
    local lg = o.lg
    for i = 0, 3 do
        local fore = i < 2
        local lead = (i & 1) ~= 0 and 0.5 or -0.5
        local k = i * 5 + 1
        if fore then
            local fp = leapFoot(ph, G.fOn + lead * G.sF, G.fDur, G.fLand, G.fSweep, v, T, _lf)
            if fp.s < 0 then
                lg[k] = fp.f * run
            else
                -- let go behind the shoulder, folded under the chest through the drive of the hind legs, then thrown
                -- out ahead and brought back a little to meet the snow
                local s = fp.s
                local reach = G.fLand + G.fOver
                lg[k] = run * (lerp(fp.f0, reach, smooth(0.38, 0.90, s)) - G.fOver * smooth(0.88, 1.0, s) - G.fBack * bump(s / 0.34))
                lg[k + 1] = run * (G.fLift * smooth(0.0, 0.22, s) * (1 - smooth(0.62, 1.0, s)) + 0.12 * G.fLift * bump(s))
                lg[k + 3] = run * smooth(0.0, 0.14, s) * (1 - smooth(0.74, 0.98, s))
            end
        else
            local fp = leapFoot(ph, G.hOn + lead * G.sH, G.hDur, G.hLand, G.hSweep, v, T, _lf)
            if fp.s < 0 then
                lg[k] = fp.f * run; lg[k + 2] = run * G.splay
            else
                -- trails out behind and up through the long leap, then is thrown forward under the belly
                local s = fp.s
                lg[k] = run * lerp(fp.f0 - G.hBack * bump(s / 0.45), G.hLand, smooth(0.42, 0.97, s))
                lg[k + 1] = run * (G.hTrail * bump(s * 0.9 + 0.02) ^ 1.2 * (1 - 0.45 * smooth(0.5, 0.95, s)) + G.hLift * bump((s - 0.45) / 0.55))
                lg[k + 2] = run * G.splay * smooth(0.35, 0.9, s)
                lg[k + 3] = run * smooth(0.0, 0.16, s) * (1 - smooth(0.72, 0.98, s))
            end
        end
    end
    -- the head is carried level whatever the chest does; ears and tail answer the stride a beat late
    o.nA = run * (G.neck + G.neckSw * sin(w - 1.9)); o.nB = o.nA * 0.6; o.hA = run * (G.head + 0.04 * sin(w - 0.6)) - o.aC * G.headLevel
    o.eB = run * (G.ear + G.earSw * sin(w - 2.4)); o.eO = run * G.earOut
    o.t0 = run * (G.tail + G.tailSw * sin(w - 2.0)); o.t1 = run * (G.tail1 + G.tailSw * 1.3 * sin(w - 2.7)); o.t2 = run * (G.tail1 + G.tailSw * 1.6 * sin(w - 3.4))
    return o
end

-- ---------------------------------------------------------------- the walk / trot (08c L188-L204)
function Q.trot(G, ph, v, T, run, o)
    zeroPose(o)
    local w = TAU * ph
    local lg = o.lg
    for i = 0, 3 do
        local fore = i < 2
        local q = V.wrap01(ph - (fore and 0 or 0.5 + G.lag) - ((i & 1) ~= 0 and 0.5 or 0))
        local k = i * 5 + 1
        local A = min(v * T * G.duty, fore and G.fMax or G.hMax)
        local c = fore and G.fMid or G.hMid
        if q < G.duty then
            lg[k] = run * (c + A * (0.5 - q / G.duty))
        else
            local s = (q - G.duty) / (1 - G.duty)
            local e = s * s * (3 - 2 * s)
            local up = sin(PI * s)
            lg[k] = run * (c + A * (e - 0.5))
            lg[k + 1] = run * (fore and G.fLift or G.hLift) * up * (0.55 + 0.45 * up)
            lg[k + 3] = run * 0.8 * sin(PI * min(1, s * 1.35))
        end
    end
    o.my = run * (G.my0 - G.bob * cos(2 * w + G.bobAt)); o.aC = run * (G.pit0 + G.pit * sin(2 * w)); o.aH = run * (G.pit0 - G.pit * sin(2 * w))
    o.nA = run * (G.neck + G.nod * sin(2 * w - 0.8)); o.nB = o.nA * 0.7; o.hA = run * G.head - o.nA * 0.5
    o.t0 = run * (G.tail + 0.04 * sin(2 * w - 1.0)); o.t1 = run * (G.tail1 + 0.06 * sin(2 * w - 1.8)); o.t2 = run * (G.tail2 + 0.08 * sin(2 * w - 2.6))
    o.y0 = run * G.wag * sin(w - 0.5); o.y1 = run * G.wag * 1.7 * sin(w - 1.2); o.y2 = run * G.wag * 2.4 * sin(w - 1.9)
    o.eB = run * G.ear
    return o
end

Q.fmod = fmod
return Q
