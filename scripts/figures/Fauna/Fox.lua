-- The red fox in its long pale winter coat, of Cold Smoke src/08c_fauna.js: joints and gaits (L363-L482, without the
-- mesh), its meeting (EV.fox, L949-L967) and its wandering (foxLeg, foxStep, L968-L1036). About its own business where
-- the trees give way to the run: a few lengths at a walk, a stop to look about it, on again. It sees the skier while
-- they are still far up the hill, stands, head up, and watches them come; when they are nearly on it, it turns and runs
-- for the trees. (Nobody coming, it goes back to its wandering, and after a while trots off.)
-- st: 0 walking, 1 stopped and looking about, 2 watching the skier, 3 trotting off, 4 running.
-- Loaded by Scheduler.lua: returns function(F) that adds F.sp.fox and F.EV.fox.

return function(F)
    local Q, V, IO, Course, G = F.Q, F.V, F.IO, F.Course, F.G
    local MU = require("core.MathUtil")
    local abs, min, max, sin, cos, atan = math.abs, math.min, math.max, math.sin, math.cos, math.atan
    local clamp, lerp, sat, smooth, damp, sign = MU.clamp, MU.lerp, MU.sat, MU.smooth, MU.damp, MU.sign
    local hyp2, orv = V.hyp2, V.orv
    local pc, pc2, tn = F.pc, F.pc2, F.tn
    local P1, P2, P3 = F.P1, F.P2, F.P3

    local S = {
        MID = { 0.0, 0.375, 0.0 }, HALF = 0.17, blade = 0.10,
        SH = { 0.045, 0.335, -0.175 }, EL = { 0.050, 0.225, -0.130 }, CA = { 0.046, 0.085, -0.160 }, FF = { 0.046, 0.022, -0.172 }, TOEF = { 0.0, -0.008, -0.042 },
        HP = { 0.050, 0.345, 0.175 }, ST = { 0.058, 0.235, 0.120 }, HK = { 0.052, 0.120, 0.215 }, HF = { 0.052, 0.022, 0.185 }, TOEH = { 0.0, -0.008, -0.045 },
        neck = { base = { 0.0, 0.020, -0.045 }, l1 = 0.075, l2 = 0.075, a1 = 0.75, a2 = 0.60, steady = 0.5 }, headA = -0.12,
        ear = { base = { 0.033, 0.042, -0.014 }, back = 0.10, out = 0.30, len = 0.100, twist = 0.65 },
        tail = { base = { 0.0, -0.015, 0.060 }, a = { -0.62, -0.40, -0.14 }, l = { 0.14, 0.15, 0.14 }, follow = 0.6 },
    }
    local Qd = Q.quad(S)
    local K = { id = "fox", Q = Qd, NB = Q.QNB, scale = 1.25, tex = { 3.4, 0.85, 0.34, -0.37 }, eyeL = { 0.0318, 0.0230, -0.0790, 0.0096 },
        eyeCol = { 0.50, 0.24, 0.035 }, pupil = { 0.34, 1.25 }, soft = 0.016 }
    K.bind = Qd.solve(Q.newPose())
    do local e = K.bind.J.inHd(K.eyeL[1], K.eyeL[2], K.eyeL[3]); K.eye = { e[1], e[2], e[3], K.eyeL[4] } end

    -- three ways of going. walk: easy, each foot in its turn, head low, brush hanging; jog: the trot it leaves at when
    -- nothing presses (v, f: the pace and strides a second each is drawn for); gait: the gallop it runs for the trees at
    K.walk = { duty = 0.63, lag = 0.25, fMax = 0.32, hMax = 0.32, fMid = 0.008, hMid = 0.0, fLift = 0.040, hLift = 0.034, my0 = -0.004, bob = 0.004, bobAt = 0.6, pit0 = 0, pit = 0.008, neck = -0.24, nod = 0.035, head = -0.10, tail = -0.22, tail1 = -0.08, tail2 = 0.08, wag = 0.05, ear = 0, v = 1.1, f = 1.8 }
    K.jog = { duty = 0.48, lag = 0.0, fMax = 0.33, hMax = 0.33, fMid = 0.005, hMid = 0.0, fLift = 0.055, hLift = 0.045, my0 = -0.006, bob = 0.007, bobAt = 0.6, pit0 = 0, pit = 0.012, neck = -0.20, nod = 0.03, head = -0.12, tail = 0.18, tail1 = 0.10, tail2 = 0.04, wag = 0.035, ear = 0, v = 2.8, f = 3.2 }
    K.gait = { gather = 0.20, flex = 0.40, flexBias = 0.75, flexC = 0.35, flexH = 0.9, pit = 0.07, pitAt = 0.28, pit0 = 0.0, bob = 0.035, bobAt = 0, arch = 0.030, my0 = -0.015, surge = 0.0,
        fOn = 0.0, fDur = 0.24, sF = 0.11, fLand = 0.21, fSweep = 0.34, fOver = 0.04, fBack = 0.05, fLift = 0.11,
        hOn = 0.36, hDur = 0.26, sH = 0.09, hLand = 0.20, hSweep = 0.38, hBack = 0.06, hTrail = 0.13, hLift = 0.05, splay = 0.012,
        neck = -0.26, neckSw = 0.05, head = 0.05, headLevel = 0.6, ear = 0.55, earSw = 0.06, earOut = 0.0, tail = 0.62, tail1 = 0.40, tailSw = 0.10 }
    -- stood where it stopped. yaw: where its head is turned; up: 0 looking idly about .. 1 head high, watching; paw: a
    -- fore foot held off the snow as it was caught in mid-step (> 0 the right one, < 0 the left)
    function K.look(yaw, up, paw, o)
        Q.zeroPose(o)
        o.nA = lerp(-0.10, 0.22, up); o.nB = lerp(-0.06, 0.20, up); o.hA = lerp(-0.05, 0.10, up); o.hY = yaw; o.eB = -0.08 - 0.10 * up; o.eO = -0.06 * up
        o.my = 0.004 * up; o.aC = 0.03 * up; o.t0 = lerp(-0.16, 0.08, up); o.t1 = -0.06 * (1 - up); o.t2 = 0.06 * (1 - up)
        local lg = o.lg
        lg[1] = 0.02; lg[6] = -0.03; lg[11] = -0.02; lg[16] = 0.03
        if paw ~= 0 and not MU.isnan(paw) then          -- (JS `if (paw)`; `paw == paw` is no NaN test on this VM)
            local k = paw > 0 and 5 or 0
            local q = abs(paw)
            lg[k + 1] = lg[k + 1] + 0.04 * q; lg[k + 2] = 0.10 * q; lg[k + 4] = 0.8 * q
        end
        return o
    end
    function K.anim(p, o)
        if o.anim == "stand" then return Q.zeroPose(p) end
        if o.anim == "walk" then return Q.trot(K.walk, orv(o.ph, 0), K.walk.v / K.scale, 1 / K.walk.f, 1, p) end
        if o.anim == "trot" then return Q.trot(K.jog, orv(o.ph, 0), K.jog.v / K.scale, 1 / K.jog.f, 1, p) end
        if o.anim == "look" then return K.look(o.look == nil and 0.7 or o.look, orv(o.up, 0), orv(o.paw, 0), p) end
        if o.anim == "alert" then return K.look(o.look == nil and 0.9 or o.look, 1, orv(o.paw, 0), p) end
        return Q.leap(K.gait, orv(o.ph, 0), o.v == nil and 9 or o.v, 1 / orv(o.freq, 2.9), 1, p)
    end
    F.sp.fox = K

    local foxStep
    F.EV.fox = {
        ok = function(s)
            return F.along(s, function(c)
                return c.forest >= 0.4 and c.hw >= 20 and orv(c.glade, 0) < 0.2 and orv(c.gul, 0) < 0.3 and orv(c.ridge, 0) < 0.3 and orv(c.mog, 0) < 0.4
            end)
        end,
        begin = function(ev)
            local Sg = G.s
            local sS = -Sg.p[3]
            local vs = max(-Sg.v[3], 0)
            local still = vs < 4
            local s = sS + (still and 16 or clamp(vs * 5.4, 80, 135))
            local c = Course.at(s, pc)
            local uS = Sg.p[1] - Course.at(sS, pc2).cx
            -- (the patch it wanders lies between the skier's line and the trees on the nearer side of the run)
            local side
            if abs(uS) > 2 then side = sign(uS) else side = F.rnd() < 0.5 and -1 or 1 end
            local room = c.hw - 3 - side * uS
            if room < 6.5 then side = -side; room = c.hw - 3 - side * uS end
            local h0
            if still then h0 = uS + side * 6.5
            else
                -- (JS evaluates the two draws left to right; Lua does not promise an order for arguments)
                local r1 = F.rnd()
                local r2 = F.rnd()
                h0 = uS + side * clamp(room - 1.5 * r1, 6.5, 8.5 + 3 * r2)
            end
            local dir = -side * (1.5 + 0.35 * F.rnd())
            local o = { ev = ev, step = foxStep, s = s - 2.6 * cos(dir), off = h0 - 2.6 * sin(dir), h0 = h0, s0 = s, tx = h0, tz = s, legT = 5, side = side,
                st = 0, ts = 0, v = K.walk.v, dir = dir, yaw = dir, trees = 0.9, tilt = 0.85, look = 0, lookT = 0, lookN = 0, up = 0, paw = 0, pawS = 1 }
            o.ph = F.rnd()
            o.d1 = 2.3 + 0.4 * F.rnd()
            o.stay = 9 + 4 * F.rnd()
            o.fadeT = 1
            local a = F.actor(K, o)
            if not a then return false end
            ev.actors[#ev.actors + 1] = a
        end,
    }

    -- where it goes next: somewhere within a few lengths of its patch, a walk away and clear of the trunks
    local function foxLeg(a)
        for _ = 1, 5 do
            a.tx = a.h0 + (F.rnd() * 2 - 1) * 2.5
            a.tz = a.s0 + (F.rnd() * 2 - 1) * 2.4
            if hyp2(a.tx - a.off, a.tz - a.s) >= 1.6 then
                Course.nearTree(Course.at(a.tz, pc2).cx + a.tx, -a.tz, tn)
                if not (tn.ok and tn.d < 1.7) then break end
            end
        end
        a.legT = 2.4 + 2.2 * F.rnd()
    end
    K.leg = foxLeg

    local wrap = function(x) return atan(sin(x), cos(x)) end
    local LAND = { { K.gait.fOn, 1 }, { K.gait.hOn + 0.05, 0 } }

    foxStep = function(a, dt, t, ev)
        local Sg = G.s
        local sS = -Sg.p[3]
        local vs = max(-Sg.v[3], 0)
        local still = vs < 4
        local c = Course.at(a.s, pc)
        local ds = a.s - sS
        local uS = Sg.p[1] - Course.at(sS, pc2).cx
        local W, T = K.walk, K.jog
        local tau = still and 9 or ds / max(vs - 1, 4)       -- seconds until the skier is level with it
        local lat = a.off - uS
        local dist = hyp2(ds, lat)
        a.ts = a.ts + dt
        a.ud = damp(orv(a.ud, 0), (dt > 0 and a.uP ~= nil) and (uS - a.uP) / dt or 0, 5, dt)
        a.uP = uS
        -- (how near the skier's line will pass, if they go on turning as now)
        local latP = lat - a.ud * clamp(tau, 0, 1.5)
        local near = lat * latP <= 0 and 0 or min(abs(lat), abs(latP))
        if a.st == 4 then
            if lat * a.side < 0 then a.side = -a.side end      -- (it never comes back across the skis)
        elseif abs(lat) > 0.8 then a.side = sign(lat) end
        -- it runs when the skier is not a second away (or, from a slow one, a dozen metres), sooner if they come straight
        -- at it; from a skier who will pass well wide, or one who has stopped, it only trots off
        local coming = not still and tau > -0.3 and ds > -2
        local close = smooth(3, 6.5, near)
        if a.st < 4 and ((coming and near < 16 and (tau < lerp(1.7, 0.9, close) or ds < lerp(22, 12, close))) or (dist < 8.5 and ds > -3)) then
            a.st = 4; a.ts = 0; a.ph = 0.3; a.trees = 2.0
        elseif a.st < 3 and ((coming and near >= 16 and tau < 1.4) or (ev.leave and a.t > 0.5) or (still and a.t > a.stay)) then
            a.st = 3; a.ts = 0
        elseif a.st < 2 and coming and (tau < a.d1 or dist < 26) then
            a.st = 2; a.ts = 0
            local b = sign(F.bearing(a, Sg))
            a.pawS = b ~= 0 and b or 1
        elseif a.st == 2 and (still or not coming) and a.ts > 2.2 then
            a.st = 0; a.ts = 0; foxLeg(a)                    -- (nothing came of it)
        elseif a.st == 0 and (a.ts > a.legT or hyp2(a.tx - a.off, a.tz - a.s) < 0.45) then
            a.st = 1; a.ts = 0; a.legT = 1.2 + 1.6 * F.rnd(); a.lookN = 0
        elseif a.st == 1 and a.ts > a.legT then
            a.st = 0; a.ts = 0; foxLeg(a)
        end
        -- pace, and where it is headed. Walking, it turns as it goes (an arc, never a pivot); running, it swings round and
        -- away from the skier's line, across and down the hill to the trees on its own side
        local vT
        if a.st == 0 then vT = W.v elseif a.st == 3 then vT = T.v
        elseif a.st == 4 then vT = still and 8 or clamp(vs * 0.42, 7.5, 10.5) else vT = 0 end
        a.v = a.v + clamp((vT - a.v) * (a.st == 4 and 4 or 5), a.st == 4 and -14 or -3.5, a.st == 4 and 13 or 2.5) * dt
        local turn = 0
        if a.st == 0 then turn = clamp(wrap(atan(a.tx - a.off, a.tz - a.s) - a.dir) * 2.4, -1.9, 1.9) * sat(a.v / 0.5)
        elseif a.st == 3 then turn = clamp(wrap(a.side * 1.3 - a.dir) * 2.4, -1.9, 1.9) * sat(a.v / 0.5)
        elseif a.st == 4 then turn = clamp(wrap(a.side * lerp(0.95, 1.3, smooth(0.8, 2.0, a.ts)) - a.dir) * 5, -8.5, 8.5)
        elseif a.st == 2 and a.v < 0.3 then
            -- (what it watches has gone round behind its shoulder: it shuffles round after it)
            local b = F.bearing(a, Sg)
            turn = sign(b) * clamp((abs(b) - 0.95) * 2.2, 0, 1.5) * smooth(0.3, 0.1, a.v)
        end
        a.dir = a.dir + turn * dt
        a.off = a.off + a.v * sin(a.dir) * dt
        a.s = a.s + a.v * cos(a.dir) * dt
        if a.st == 4 then       -- never under the skis (once they are past, it is left in peace)
            local g2 = (a.off - uS) * a.side
            if ds > -4 and ds < 14 and g2 < 3.2 then a.off = a.off + a.side * min(3.2 - g2, 8 * dt) end
        end
        if a.st == 4 then
            F.onGround(a, dt, c, 8, 1.3, 0.22)
        else
            -- (at a walk it faces the way it steps)
            a.yaw = atan(sin(a.dir) + (Course.at(a.s + 1, pc2).cx - c.cx) * cos(a.dir), cos(a.dir))
            F.onGround(a, dt, c, 0, 0, 0)
        end
        -- how it carries itself: the head comes up and round to the skier when it has seen them; looking idly about, it
        -- turns from one side to the other (a skier standing near by is one of the things it looks at)
        if a.st == 1 then
            a.lookN = a.lookN - dt
            if a.lookN <= 0 then
                a.atS = (not a.atS) and still and dist < 40
                a.lookN = (a.atS and 1.0 or 0.7) + 0.8 * F.rnd()
                a.lookT = (a.lookT > 0 and -1 or 1) * (0.35 + 0.65 * F.rnd())
            end
        end
        local seen = a.st == 2 or (a.st == 1 and a.atS)
        local lookTarget
        if seen then lookTarget = clamp(F.bearing(a, Sg), -1.35, 1.35) elseif a.st == 1 then lookTarget = a.lookT else lookTarget = 0 end
        a.look = damp(a.look, lookTarget, seen and 4.5 or 3, dt)
        a.up = damp(a.up, a.st == 2 and 1 or (seen and 0.7 or (a.st == 1 and 0.3 or 0)), 6, dt)
        a.paw = damp(a.paw, (a.st == 2 and a.v < 0.25 and abs(turn) < 0.05) and a.pawS or 0, 5, dt)
        if a.st == 4 then
            a.freq = lerp(2.3, 3.2, sat((a.v - 4) / 9))
            local ph0 = a.ph
            a.ph = math.fmod(a.ph + a.freq * dt, 1)
            Q.leap(K.gait, a.ph, max(a.v, 3) / a.scale, 1 / a.freq, 1, P1)
            P1.hY = a.look           -- (its eye stays on the skier a moment longer as it swings away)
            -- each landing throws a little snow
            if a.R then
                for li = 1, 2 do
                    local p, fore = LAND[li][1], LAND[li][2] ~= 0
                    if F.crossed(ph0, a.ph, p) then
                        local w0 = F.toWorld(a, { 0, 0.01, fore and -0.2 or 0.18 })
                        local d = hyp2(w0[1] - Sg.p[1], w0[3] - Sg.p[3])
                        local f = a.fwd
                        if d < 80 then
                            IO.kick(t, w0, { f[1] * a.v * (fore and 0.35 or -0.2), 0.5, f[3] * a.v * (fore and 0.35 or -0.2) }, (fore and 0.3 or 0.45) * (0.7 + 0.8 * orv(c.powder, 0.3)))
                        end
                        if d < 22 then IO.sound({ type = "hoof", d = d * 1.4, side = F.sideOf(w0, Sg), k = fore and 0.18 or 0.28 }) end
                    end
                end
            end
            if abs(a.off) - c.hw > 4.5 or ds < -14 or a.ts > 7 then a.fadeT = 0 end      -- (gone into the trees, or left behind)
        else
            -- walk and trot are one cycle whose feet change their order as it quickens; stopping, its steps shorten
            local k = smooth(1.4, 2.3, a.v)
            local step = a.st == 2 and sat(abs(turn) / 0.9) or 0
            a.ph = math.fmod(a.ph + (lerp(W.f / W.v, T.f / T.v, k) * a.v + 1.5 * step) * dt, 1)
            K.look(a.look, a.up, a.paw, P1)
            if a.v > 0.02 then
                Q.trot(W, a.ph, W.v / a.scale, 1 / W.f, 1, P2)
                if k > 0 then Q.trot(T, a.ph, T.v / a.scale, 1 / T.f, 1, P3); Q.mixPose(P2, P2, P3, k) end
                P2.hY = a.look * 0.6
                Q.mixPose(P1, P1, P2, smooth(0.03, 0.55, a.v))
            end
            if step > 0 then       -- (shuffling round where it stands: its feet step, its head stays up)
                Q.trot(W, a.ph, 0.3 / a.scale, 1 / W.f, 1, P2)
                local l1, l2 = P1.lg, P2.lg
                for i = 1, 20 do l1[i] = l1[i] + (l2[i] - l1[i]) * 0.6 * step end
            end
            if a.st == 3 and (abs(a.off) - c.hw > 3 or ds < -16 or a.ts > 12) then a.fadeT = 0
            elseif ds < -22 then a.fadeT = 0 end          -- (left behind, still at its wandering)
        end
        F.chase(a, P1, dt)
        if ds < 60 and ds > -12 then F.rider(a, 0.4, 0.95) end
    end
    K.step = foxStep
    return K
end
