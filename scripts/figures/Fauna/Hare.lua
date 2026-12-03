-- The snow hare (Lepus timidus in its winter coat) of Cold Smoke src/08c_fauna.js: its standing joints and gait
-- (L259-L361, without the mesh, which tools/bake/bake_fauna.js bakes), its meeting (EV.hare, L897-L909) and its few
-- seconds on the hill (hareStep, L910-L947). It sits in its form where the trees begin; sits up when it hears the skis;
-- and when they are nearly on it, goes: down the hill ahead of the skier in great bounds, jinking, until it has had
-- enough of being followed and cuts back into the trees.
-- Loaded by Scheduler.lua: returns function(F) that adds F.sp.hare and F.EV.hare.

return function(F)
    local Q, V, IO, Course, G = F.Q, F.V, F.IO, F.Course, F.G
    local MU = require("core.MathUtil")
    local abs, min, max, sqrt, atan = math.abs, math.min, math.max, math.sqrt, math.atan
    local clamp, lerp, sat, smooth, damp, sign = MU.clamp, MU.lerp, MU.sat, MU.smooth, MU.damp, MU.sign
    local hyp2, orv = V.hyp2, V.orv
    local pc, pc2 = F.pc, F.pc2
    local P1, P2 = F.P1, F.P2

    local S = {
        MID = { 0.0, 0.222, 0.012 }, HALF = 0.128, blade = 0.10,
        SH = { 0.040, 0.196, -0.128 }, EL = { 0.043, 0.128, -0.088 }, CA = { 0.039, 0.042, -0.118 }, FF = { 0.039, 0.013, -0.128 }, TOEF = { 0.0, -0.006, -0.034 },
        HP = { 0.050, 0.212, 0.142 }, ST = { 0.064, 0.132, 0.078 }, HK = { 0.058, 0.060, 0.186 }, HF = { 0.058, 0.013, 0.128 }, TOEH = { 0.0, -0.005, -0.060 },
        neck = { base = { 0.0, 0.020, -0.028 }, l1 = 0.036, l2 = 0.036, a1 = 0.50, a2 = 0.36, steady = 0.5 }, headA = -0.24,
        ear = { base = { 0.0165, 0.041, -0.010 }, back = 0.50, out = 0.22, len = 0.106, twist = 0.85 },
        tail = { base = { 0.0, -0.012, 0.078 }, a = { -0.30, -0.30, -0.30 }, l = { 0.036, 0.01, 0.01 }, follow = 1 },
    }
    local Qd = Q.quad(S)
    local K = { id = "hare", Q = Qd, NB = Q.QNB, scale = 1.45, tex = { 5.0, 0.5, 0.22, -9 }, eyeL = { 0.0258, 0.0170, -0.0500, 0.0112 },
        eyeCol = { 0.07, 0.035, 0.02 }, pupil = { 0.72, 0.72 }, nose = { 0, -0.008, -0.1165, 0.0085 }, soft = 0.013 }
    K.bind = Qd.solve(Q.newPose())
    do local e = K.bind.J.inHd(K.eyeL[1], K.eyeL[2], K.eyeL[3]); K.eye = { e[1], e[2], e[3], K.eyeL[4] } end

    -- sitting: back on its hocks, the hind feet flat, the chest raised. up 0: crouched in its form, ears laid along the
    -- back; 1: bolt upright, ears raised, looking
    function K.sit(up, o)
        Q.zeroPose(o)
        o.aH = lerp(0.30, 0.52, up); o.aC = lerp(0.04, 1.00, up); o.my = lerp(-0.080, -0.050, up); o.mz = lerp(0.020, 0.050, up)
        local lg = o.lg
        for i = 0, 1 do
            lg[i * 5 + 1] = lerp(0.020, -0.075, up); lg[i * 5 + 2] = lerp(0, 0.118, up); lg[i * 5 + 4] = lerp(0, 0.75, up); lg[i * 5 + 3] = -0.006 * up
        end
        for i = 2, 3 do lg[i * 5 + 1] = lerp(0.085, 0.100, up); lg[i * 5 + 3] = 0.016 end
        local pl = Qd.plant(o, 2, 0.017)
        lg[15] = pl; lg[20] = pl
        o.nA = lerp(-0.42, 0.20, up); o.nB = lerp(-0.30, 0.25, up); o.hA = lerp(0.10, 0.06, up); o.eB = lerp(1.00, -0.30, up); o.eO = lerp(-0.12, 0.10, up); o.t0 = 0.3
        return o
    end
    K.gait = { gather = 0.22, flex = 0.52, flexBias = 0.90, flexC = 0.30, flexH = 1.0, pit = 0.11, pitAt = 0.30, pit0 = 0.02, bob = 0.030, bobAt = 0, arch = 0.030, my0 = -0.004, surge = 0.0,
        fOn = 0.0, fDur = 0.17, sF = 0.05, fLand = 0.105, fSweep = 0.150, fOver = 0.03, fBack = 0.035, fLift = 0.075,
        hOn = 0.27, hDur = 0.22, sH = 0.016, hLand = 0.205, hSweep = 0.345, hBack = 0.05, hTrail = 0.150, hLift = 0.045, splay = 0.024,
        neck = -0.30, neckSw = 0.05, head = 0.18, headLevel = 0.75, ear = 1.05, earSw = 0.10, earOut = -0.10, tail = 0.35, tail1 = 0, tailSw = 0.12 }
    -- (tests) L1158-L1162
    function K.anim(p, o)
        if o.anim == "stand" then return Q.zeroPose(p) end
        if o.anim == "sit" then K.sit(o.up == nil and 1 or o.up, p); p.hY = orv(o.look, 0); return p end
        local v = o.v == nil and 9 or o.v
        local T = 1 / orv(o.freq, 3.4)
        return Q.leap(K.gait, orv(o.ph, 0), v, T, o.run == nil and 1 or o.run, p)
    end
    F.sp.hare = K

    local hareStep
    F.EV.hare = {
        ok = function(s)
            return F.along(s, function(c) return c.forest >= 0.6 and c.hw <= 34 and orv(c.glade, 0) < 0.25 and orv(c.ridge, 0) < 0.3 end)
        end,
        begin = function(ev)
            local Sg = G.s
            local sS = -Sg.p[3]
            local vs = max(-Sg.v[3], 0)
            local still = vs < 4
            local s = sS + (still and 17 or clamp(vs * 5, 80, 125))
            local c = Course.at(s, pc)
            local uS = Sg.p[1] - Course.at(sS, pc2).cx
            local side
            if abs(uS) > 2 then side = -sign(uS) else side = F.rnd() < 0.5 and -1 or 1 end
            local room = c.hw - 0.5
            -- (its form is where the trees begin if that is near the skier's line, out on the open snow if the run is wide)
            -- (the original's object literal, evaluated in its own order: the random draws come in this order)
            local o = { ev = ev, step = hareStep, s = s }
            o.off = clamp(uS + side * (still and 6 or 7 + 3 * F.rnd()), -room, room)
            o.side = side; o.st = 0; o.ts = 0; o.up = 0; o.look = 0; o.runK = 0; o.vf = 0; o.latV = 0; o.dodge = 0; o.trees = 1.5; o.tilt = 0.7
            o.yaw = atan(-side * 0.8, 0.6)
            o.d1 = 2.7 + 0.3 * F.rnd(); o.d2 = 1.55 + 0.2 * F.rnd()
            o.w1 = still and 0.9 or 9; o.w2 = still and 1.3 or 2.0
            o.lead = 3 + 1.0 * F.rnd(); o.gap = 2.4 + 0.5 * F.rnd(); o.runFor = 5.5 + 1.5 * F.rnd()
            o.vMax = 22.5; o.jk = side; o.jt = 0.6; o.ph = 0.3; o.fadeT = 1
            local a = F.actor(K, o)
            if not a then return false end
            ev.actors[#ev.actors + 1] = a
        end,
    }

    local FRONT = { { 0, 1 }, { 0, 0 } }        -- landing phases filled below: fore at fOn, hind at hOn + 0.04
    FRONT[1][1] = K.gait.fOn; FRONT[2][1] = K.gait.hOn + 0.04

    hareStep = function(a, dt, t, ev)
        local Sg = G.s
        local sS = -Sg.p[3]
        local vs = max(-Sg.v[3], 0)
        local still = vs < 4
        local c = Course.at(a.s, pc)
        local ds = a.s - sS
        local uS = Sg.p[1] - Course.at(sS, pc2).cx
        a.ts = a.ts + dt
        local tau = still and 9 or ds / max(vs, 4)          -- seconds until the skier is here
        if a.st == 0 and (tau < a.d1 or a.ts > a.w1 or ev.leave) then a.st = 1; a.ts = 0
        elseif a.st == 1 and (tau < a.d2 or a.ts > a.w2 or (ev.leave and a.ts > 0.3)) then
            a.st = 2; a.ts = 0
            if abs(a.off - uS) > 0.8 then a.side = sign(a.off - uS) end      -- (it goes on the side of the skis it is on)
        elseif a.st == 2 and (a.ts > a.runFor or (ds < 4.6 and a.ts > 0.8) or (still and a.ts > 2.4) or (ev.leave and a.ts > 1.2) or (c.forest < 0.3 and a.ts > 1.5)) then
            a.st = 3; a.ts = 0
        end
        if a.st < 2 then
            a.up = damp(a.up, a.st, a.st ~= 0 and 9 or 4, dt)
            a.look = damp(a.look, a.st ~= 0 and clamp(F.bearing(a, Sg), -1.25, 1.25) or 0, 7, dt)
            F.onGround(a, dt, c, 9, 0, 0)
        else
            if (a.off - uS) * a.side < 0 then a.side = -a.side end      -- (it never comes back across the skis)
            -- pace: it keeps a few lengths ahead of the skis for as long as a hare can; then it is done with being followed
            local vT
            if a.st == 3 then vT = max(min(vs + 1, a.vMax), 12)
            elseif still then vT = 11
            else vT = clamp(vs + clamp((a.lead - ds) * 0.9, -7, 3), 8, a.vMax) end
            a.vf = a.vf + clamp((vT - a.vf) * 4, -22, 15) * dt
            a.jt = a.jt - dt
            if a.jt <= 0 then
                a.jt = 0.5 + 0.7 * F.rnd()
                a.jk = (a.jk > 0 and -1 or 1) * (0.7 + 1.5 * F.rnd())
            end
            local room = c.hw - 1.5
            local offT = a.st == 3 and a.side * (c.hw + 18) or clamp(uS + a.side * a.gap + a.jk, -room, room)
            local lat = clamp((offT - a.off) * (a.st == 3 and 1.1 or 2.8), -0.62 * a.vf, 0.62 * a.vf)
            a.latV = damp(a.latV, lat, a.st == 3 and 3 or 6.5, dt)
            a.off = a.off + a.latV * dt
            do      -- never under the skis
                local gap = (a.off - uS) * a.side
                if abs(ds) < 12 and gap < 2.2 then a.off = a.off + a.side * min(2.2 - gap, 9 * dt) end
            end
            local vfe = min(a.vf, sqrt(max(a.vMax * a.vMax - a.latV * a.latV, 1)))
            a.v = hyp2(vfe, a.latV)
            a.s = a.s + vfe * dt
            F.onGround(a, dt, c, 11, 2.4, 0.4)
            a.runK = min(1, a.runK + dt / 0.3); a.up = damp(a.up, 0.55, 6, dt); a.look = damp(a.look, 0, 8, dt)
            if abs(ds) < 45 then F.rider(a, 0.22, 0.55) end
            local e = abs(a.off) - c.hw
            if (a.st == 3 and (e > 6 or a.ts > 5)) or ds < -14 or ds > 150 then a.fadeT = 0 end
        end
        K.sit(a.up, P1); P1.hY = a.look
        if a.runK > 0 then
            a.freq = lerp(3.0, 4.3, sat((a.v - 5) / 12))
            local ph0 = a.ph
            a.ph = math.fmod(a.ph + a.freq * dt, 1)
            Q.leap(K.gait, a.ph, a.v / a.scale, 1 / a.freq, 1, P2)
            Q.mixPose(a.pose, P1, P2, smooth(0, 1, a.runK))
            -- each landing throws a little snow, and can just be heard
            if a.R then
                for fi = 1, 2 do
                    local p, fore = FRONT[fi][1], FRONT[fi][2] ~= 0
                    if F.crossed(ph0, a.ph, p) then
                        local w0 = F.toWorld(a, { 0, 0.01, fore and -0.12 or 0.10 })
                        local d = hyp2(w0[1] - Sg.p[1], w0[3] - Sg.p[3])
                        local f = a.fwd
                        if d < 70 then
                            IO.kick(t, w0, { f[1] * a.v * (fore and 0.35 or -0.2), 0.5, f[3] * a.v * (fore and 0.35 or -0.2) }, (fore and 0.4 or 0.7) * (0.7 + 0.8 * orv(c.powder, 0.3)))
                        end
                        if d < 22 then IO.sound({ type = "hoof", d = d * 1.5, side = F.sideOf(w0, Sg), k = fore and 0.2 or 0.3 }) end
                    end
                end
            end
        else
            Q.mixPose(a.pose, P1, P1, 0)
        end
    end
    K.step = hareStep
    return K
end
