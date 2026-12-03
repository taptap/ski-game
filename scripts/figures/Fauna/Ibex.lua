-- The Siberian ibex, a big male in his pale winter coat, of Cold Smoke src/08c_fauna.js: joints and gaits (L484-L612,
-- without the mesh and horns, which tools/bake/bake_fauna.js bakes), its meeting (EV.ibex, L1049-L1061) and its step
-- (ibexStep, L1062-L1099). It is there before the skier is: on the lip of the ridge, the rim of the gully or the foot of
-- the bank above the run, broadside, its head turned up the hill toward what is coming down. Two or three seconds short
-- of it, it wheels and goes down along the edge in the stiff high bounds of its kind; as the skis draw level it is over
-- the edge and gone.
-- Loaded by Scheduler.lua: returns function(F) that adds F.sp.ibex and F.EV.ibex.

return function(F)
    local Q, V, IO, Course, G = F.Q, F.V, F.IO, F.Course, F.G
    local MU = require("core.MathUtil")
    local abs, min, max, sin, sqrt = math.abs, math.min, math.max, math.sin, math.sqrt
    local clamp, lerp, sat, smooth, damp, sign = MU.clamp, MU.lerp, MU.sat, MU.smooth, MU.damp, MU.sign
    local hyp2, orv, bump = V.hyp2, V.orv, V.bump
    local pc, pc2, tn = F.pc, F.pc2, F.tn
    local P1, P2 = F.P1, F.P2

    local S = {
        MID = { 0.0, 0.86, 0.02 }, HALF = 0.34, blade = 0.12,
        SH = { 0.105, 0.74, -0.36 }, EL = { 0.110, 0.52, -0.29 }, CA = { 0.105, 0.25, -0.32 }, FF = { 0.105, 0.045, -0.335 }, TOEF = { 0.0, -0.02, -0.06 },
        HP = { 0.105, 0.78, 0.36 }, ST = { 0.120, 0.55, 0.25 }, HK = { 0.110, 0.31, 0.43 }, HF = { 0.110, 0.045, 0.37 }, TOEH = { 0.0, -0.02, -0.06 },
        neck = { base = { 0.0, 0.06, -0.07 }, l1 = 0.17, l2 = 0.16, a1 = 0.95, a2 = 0.80, steady = 0.5 }, headA = -0.38,
        ear = { base = { 0.072, 0.058, 0.030 }, back = 1.05, out = 1.0, len = 0.145, twist = 0.2 },
        tail = { base = { 0.0, 0.03, 0.10 }, a = { 0.25, 0.05, 0.0 }, l = { 0.07, 0.04, 0.03 }, follow = 0.5 },
    }
    local Qd = Q.quad(S)
    local K = { id = "ibex", Q = Qd, NB = Q.QNB, scale = 1.0, tex = { 1.5, 1.0, 0.36, -9 }, eyeL = { 0.0590, 0.0240, -0.1050, 0.0135 },
        eyeCol = { 0.55, 0.40, 0.12 }, pupil = { 1.7, 0.42 }, soft = 0.035, hs = 1.2 }
    K.bind = Qd.solve(Q.newPose())
    do
        local hs = K.hs
        local e = K.bind.J.inHd(K.eyeL[1] * hs, K.eyeL[2] * hs, K.eyeL[3] * hs)
        K.eye = { e[1], e[2], e[3], K.eyeL[4] * hs }
    end
    K.walk = { duty = 0.62, lag = 0.22, fMax = 0.50, hMax = 0.50, fMid = 0.0, hMid = 0.0, fLift = 0.09, hLift = 0.07, my0 = -0.004, bob = 0.008, bobAt = 0.6, pit0 = 0, pit = 0.010, neck = -0.10, nod = 0.05, head = 0.0, tail = 0.0, tail1 = 0, tail2 = 0, wag = 0.0, ear = 0 }
    -- the bound of a goat going up a mountain: all four legs almost straight, the whole animal thrown up and down stiff
    K.gait = { gather = 0.16, flex = 0.20, flexBias = 0.6, flexC = 0.45, flexH = 0.8, pit = 0.10, pitAt = 0.30, pit0 = 0.03, bob = 0.085, bobAt = -0.5, arch = 0.02, my0 = 0.01, surge = 0.0,
        fOn = 0.0, fDur = 0.26, sF = 0.05, fLand = 0.30, fSweep = 0.52, fOver = 0.06, fBack = 0.06, fLift = 0.16,
        hOn = 0.20, hDur = 0.30, sH = 0.04, hLand = 0.24, hSweep = 0.56, hBack = 0.05, hTrail = 0.14, hLift = 0.05, splay = 0.01,
        neck = -0.12, neckSw = 0.06, head = 0.10, headLevel = 0.5, ear = 0.2, earSw = 0.08, earOut = 0, tail = 0.9, tail1 = 0.3, tailSw = 0.1 }
    -- standing, watching: head high and turned to look (yaw), weight shifting a little as it breathes (t), alert 0..1
    function K.stand(yaw, alert, t, o)
        Q.zeroPose(o)
        local br = sin(t * 1.7)
        o.my = 0.004 * br; o.aC = 0.012 * br + 0.03 * alert; o.nA = 0.10 + 0.16 * alert; o.nB = 0.08 + 0.14 * alert; o.hA = 0.10 + 0.10 * alert
        o.hY = yaw * 0.85; o.nY = yaw * 0.15
        o.eB = -0.35 * alert + 0.25 * max(0, sin(t * 0.9 + 1)) ^ 8; o.eL = 0.5 * max(0, sin(t * 1.3)) ^ 12; o.t0 = 0.5 * max(0, sin(t * 2.1 + 2)) ^ 6
        local lg = o.lg
        lg[1] = 0.03; lg[6] = -0.04; lg[11] = -0.05; lg[16] = 0.04
        return o
    end
    function K.anim(p, o)
        if o.anim == "stand" then return Q.zeroPose(p) end
        if o.anim == "watch" then return K.stand(o.look == nil and 1.1 or o.look, o.alert == nil and 1 or o.alert, orv(o.t, 0), p) end
        if o.anim == "walk" then return Q.trot(K.walk, orv(o.ph, 0), o.v == nil and 1.3 or o.v, 1 / orv(o.freq, 1.1), 1, p) end
        return Q.leap(K.gait, orv(o.ph, 0), o.v == nil and 8 or o.v, 1 / orv(o.freq, 2.2), 1, p)
    end
    F.sp.ibex = K

    local ibexStep
    local EVI
    EVI = {
        -- (its ground is the ridge, the walls of the steeps and the rim of the gully: not a piste of bumps)
        ok = function(s)
            if not F.along(s, function(c) return orv(c.glade, 0) < 0.3 and (c.hw <= 27 or orv(c.ridge, 0) >= 0.5 or orv(c.gul, 0) >= 2) end) then return false end
            for _, d in ipairs({ 40, 150 }) do
                local k = Course.segAt(s + d).type
                if not (k == "ridge" or k == "steeps" or k == "gully") then return false end
            end
            return true
        end,
        -- the line it keeps to, across the run: the wind lip of a ridge, the rim of a gully where that is nearer than
        -- the bank, or the foot of the bank
        edge = function(c, side)
            local e = side * (c.hw + 1.5 + 1.2 * (1 - orv(c.ridge, 0)))
            if orv(c.gul, 0) >= 2 then
                local g = orv(c.goff, 0) + side * c.gw * 1.5
                if abs(g) < abs(e) then return g end
            end
            return e
        end,
        begin = function(ev)
            local Sg = G.s
            local sS = -Sg.p[3]
            local vs = max(-Sg.v[3], 0)
            local still = vs < 4
            local uS = Sg.p[1] - Course.at(sS, pc2).cx
            local side
            if abs(uS) > 3 then side = sign(uS) else side = F.rnd() < 0.5 and -1 or 1 end
            local s = sS + (still and 21 or clamp(vs * 8, 130, 190))
            local off = 0
            for _ = 1, 6 do      -- (not with a tree at its shoulder)
                local c = Course.at(s, pc)
                off = still and uS + side * 8 or clamp(EVI.edge(c, side), uS - 14, uS + 14)
                Course.nearTree(c.cx + off, -s, tn)
                if not tn.ok or tn.d > 2.6 then break end
                s = s + 7
            end
            local o = { ev = ev, step = ibexStep, s = s, off = off, side = side, st = 0, ts = 0, v = 0 }
            o.yaw = -side * (1.15 + 0.5 * F.rnd())
            o.tilt = 0.5; o.look = 0.4 * side; o.alert = 0; o.runK = 0; o.latV = 0; o.ph = 0.9
            o.d1 = 3.0 + 0.5 * F.rnd()
            o.w1 = still and 3.2 or 30; o.snow = 0.7; o.fadeT = 1
            local a = F.actor(K, o)
            if not a then return false end
            ev.actors[#ev.actors + 1] = a
        end,
    }
    F.EV.ibex = EVI

    local LAND = { { K.gait.fOn, 1 }, { K.gait.hOn + 0.03, 0 } }
    ibexStep = function(a, dt, t, ev)
        local Sg = G.s
        local sS = -Sg.p[3]
        local vs = max(-Sg.v[3], 0)
        local still = vs < 4
        local c = Course.at(a.s, pc)
        local ds = a.s - sS
        local uS = Sg.p[1] - Course.at(sS, pc2).cx
        local tau = still and 9 or ds / max(vs, 4)
        a.ts = a.ts + dt
        if a.st == 0 and (tau < a.d1 or a.ts > a.w1 or (ev.leave and a.ts > 0.4)) then
            a.st = 1; a.ts = 0; a.trees = 2.4
            if abs(a.off - uS) > 3 then a.side = sign(a.off - uS) end
        elseif a.st == 1 and a.ts > 0.34 then a.st = 2; a.ts = 0
        elseif a.st == 2 and (ds < 8 or a.ts > 8 or (still and a.ts > 2.2) or (ev.leave and a.ts > 1)) then a.st = 3; a.ts = 0 end
        if a.st == 0 then
            a.alert = damp(a.alert, smooth(8, 4.5, tau), 3, dt)
            a.look = damp(a.look, a.alert > 0.3 and clamp(F.bearing(a, Sg), -1.7, 1.7) or 0.35 * a.side, 3.5, dt)
            F.onGround(a, dt, c, 6, 0, 0)
        else
            if (a.off - uS) * a.side < 0 then a.side = -a.side end
            -- pace: fast for a goat and not fast enough
            local vT
            if a.st == 1 then vT = 2.5 elseif still then vT = 9 else vT = clamp(vs * 0.66, 9.5, 15) end
            a.v = a.v + clamp((vT - a.v) * 5, -12, 22) * dt
            -- (down off its edge and along the run, some lengths off the skier's line; out over the edge again when the
            -- skis draw level)
            local ed = EVI.edge(c, a.side)
            local offT
            if a.st == 3 then offT = a.side * (c.hw + 40)
            elseif a.side > 0 then offT = min(ed + 1, uS + 8)
            else offT = max(ed - 1, uS - 8) end
            local lat = clamp((offT - a.off) * (a.st == 3 and 1.2 or 1.6), -0.75 * a.v, 0.75 * a.v)
            a.latV = damp(a.latV, a.st == 1 and -a.side * 0.6 or lat, 4, dt)
            a.off = a.off + a.latV * dt
            a.s = a.s + sqrt(max(a.v * a.v - a.latV * a.latV, 0.01)) * dt
            do      -- never under the skis
                local gap = (a.off - uS) * a.side
                if abs(ds) < 16 and gap < 5 then a.off = a.off + a.side * min(5 - gap, 7 * dt) end
            end
            F.onGround(a, dt, c, a.st == 1 and 7 or 6, 1.2, 0.2)
            a.runK = min(1, a.runK + dt / 0.32); a.alert = damp(a.alert, 0.3, 4, dt); a.look = damp(a.look, 0, 6, dt); a.tilt = damp(a.tilt, 0.8, 3, dt)
            local e = abs(a.off) - c.hw
            if (a.st == 3 and (e > 9 or a.ts > 4)) or ds < -14 or ds > 220 then a.fadeT = 0 end
            if ds < 60 then F.rider(a, 0.8, 1.9) end
        end
        K.stand(a.look, a.alert, a.t, P1)
        F.plantFeet(a, P1)
        if a.st == 1 then      -- (it sits back on its hocks to throw itself round)
            local g = bump(a.ts / 0.34)
            P1.my = P1.my - 0.07 * g; P1.aH = P1.aH + 0.10 * g; P1.aC = P1.aC + 0.16 * g
        end
        if a.runK > 0 then
            a.freq = lerp(1.9, 2.5, sat((a.v - 4) / 9))
            local ph0 = a.ph
            a.ph = math.fmod(a.ph + a.freq * dt, 1)
            Q.leap(K.gait, a.ph, max(a.v, 3) / a.scale, 1 / a.freq, 1, P2)
            Q.mixPose(P1, P1, P2, smooth(0, 1, a.runK))
            if a.R then
                for li = 1, 2 do
                    local p, fore = LAND[li][1], LAND[li][2] ~= 0
                    if F.crossed(ph0, a.ph, p) then
                        local w0 = F.toWorld(a, { 0, 0.02, fore and -0.33 or 0.37 })
                        local d = hyp2(w0[1] - Sg.p[1], w0[3] - Sg.p[3])
                        local f = a.fwd
                        if d < 110 then
                            IO.kick(t, w0, { f[1] * a.v * (fore and 0.3 or -0.15), 0.7, f[3] * a.v * (fore and 0.3 or -0.15) }, (fore and 0.5 or 0.65) * (0.7 + 0.8 * orv(c.powder, 0.3)))
                        end
                        if d < 34 then IO.sound({ type = "hoof", d = d, side = F.sideOf(w0, Sg), k = fore and 0.6 or 0.8 }) end
                    end
                end
            end
        end
        F.chase(a, P1, dt, a.runK > 0 and 40 or 12)
    end
    K.step = ibexStep
    return K
end
