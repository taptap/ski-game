-- The golden eagle (a young bird, 2.15 m across the wings) of Cold Smoke src/08c_fauna.js: its skeleton and wing beat
-- (L615-L659, without the mesh, which tools/bake/bake_fauna.js bakes), its meeting (EV.eagle, L1101-L1112) and its
-- flight (eagleStep, L1113-L1144). It comes from behind, fast, its wings half drawn in; opens them as it comes level and
-- slides forward over the skier's shoulder, a few metres off and little faster than the skis; floats down the hill just
-- ahead, a look back at what follows; then a few deep beats, and it banks away and up. No eagle by night.
-- Bones (original indices, engine = original + 1): body 0, head 1, tail 2, left wing 3..6, right wing 7..10 (arm,
-- forearm, hand, the ends of the long feathers).
-- Loaded by Scheduler.lua: returns function(F) that adds F.sp.eagle and F.EV.eagle.

return function(F)
    local V, IO, Course, G = F.V, F.IO, F.Course, F.G
    local MU = require("core.MathUtil")
    local abs, min, max, sin, cos, atan, exp = math.abs, math.min, math.max, math.sin, math.cos, math.atan, math.exp
    local TAU = math.pi * 2
    local clamp, lerp, sat, smooth, damp, sign = MU.clamp, MU.lerp, MU.sat, MU.smooth, MU.damp, MU.sign
    local hyp2, orv, ahead, turn = V.hyp2, V.orv, V.ahead, V.turn
    local pc, pc2 = F.pc, F.pc2

    local EB, ENB = { body = 0, head = 1, tail = 2, wing = 3 }, 11
    local SH, EL, WR, HE = { 0.085, 0.035, -0.105 }, { 0.285, 0.040, -0.085 }, { 0.555, 0.040, -0.150 }, { 0.735, 0.036, -0.112 }
    local NK, TL = { 0.0, 0.028, -0.165 }, { 0.0, 0.004, 0.205 }
    local K = { id = "eagle", NB = ENB, scale = 1.0, mid = { 0.0, 0.0, 0.0 }, tex = { 3.0, 0.7, 0.2, -9 }, eye = { 0.0300, 0.0500, -0.2640, 0.0088 },
        eyeCol = { 0.34, 0.20, 0.05 }, pupil = { 0.62, 0.62 }, soft = 0.022, EB = EB }

    -- a wing bone turned from where it lies spread: raised (a), swept back (s), its leading edge twisted up (w)
    local function rot(sx, a, s, w)
        local cw, sw = cos(w), sin(w)
        local th = -sx * s
        local cs, ss = cos(th), sin(th)
        local ph = sx * a
        local ca, sa = cos(ph), sin(ph)
        local function col(x, y, z)
            local x1, z1 = x * cs + z * ss, -x * ss + z * cs
            return { x1 * ca - y * sa, x1 * sa + y * ca, z1 }
        end
        return { col(1, 0, 0), col(0, cw, sw), col(0, -sw, cw) }
    end
    local function app(R, v)
        return { R[1][1] * v[1] + R[2][1] * v[2] + R[3][1] * v[3], R[1][2] * v[1] + R[2][2] * v[2] + R[3][2] * v[3], R[1][3] * v[1] + R[2][3] * v[2] + R[3][3] * v[3] }
    end
    local X1, Y1, Z1 = { 1.0, 0.0, 0.0 }, { 0.0, 1.0, 0.0 }, { 0.0, 0.0, 1.0 }
    -- pose: by the body lifted; hY, hA the head turned and raised; tP, tR the tail lifted and twisted; a1..a3 arm,
    -- forearm and hand raised, a4 the long feathers bent up beyond the hand; s1..s3 swept back; w1..w3 twisted
    function K.solve(p)
        local function g(k) return orv(p[k], 0) end
        local Fm, J = {}, { w = {} }
        local B = { 0.0, g("by"), 0.0 }
        Fm[EB.body + 1] = V.fromBasis(X1, Y1, Z1, B)
        do
            local f = turn(ahead(g("hA")), g("hY"))
            local X = turn(X1, g("hY"))
            local Z = V.mul(f, -1)
            Fm[EB.head + 1] = V.fromBasis(X, V.cross(Z, X), Z, V.add(NK, B))
        end
        do
            local a, r = g("tP"), g("tR")
            local Y0 = { 0.0, cos(a), -sin(a) }
            local c, s = cos(r), sin(r)
            Fm[EB.tail + 1] = V.fromBasis({ c, s * Y0[2], s * Y0[3] }, { -s, c * Y0[2], c * Y0[3] }, { 0.0, sin(a), cos(a) }, V.add(TL, B))
        end
        for sx = -1, 1, 2 do
            local b0 = EB.wing + (sx > 0 and 4 or 0)
            local function mr(v) return { sx * v[1], v[2], v[3] } end
            local R1, R2, R3 = rot(sx, g("a1"), g("s1"), g("w1")), rot(sx, g("a2"), g("s2"), g("w2")), rot(sx, g("a3"), g("s3"), g("w3"))
            local R4 = rot(sx, g("a3") + g("a4"), g("s3"), g("w3"))
            local j0 = V.add(mr(SH), B)
            local j1 = V.add(j0, app(R1, mr(V.sub(EL, SH))))
            local j2 = V.add(j1, app(R2, mr(V.sub(WR, EL))))
            local j3 = V.add(j2, app(R3, mr(V.sub(HE, WR))))
            Fm[b0 + 1] = V.fromBasis(R1[1], R1[2], R1[3], j0)
            Fm[b0 + 2] = V.fromBasis(R2[1], R2[2], R2[3], j1)
            Fm[b0 + 3] = V.fromBasis(R3[1], R3[2], R3[3], j2)
            Fm[b0 + 4] = V.fromBasis(R4[1], R4[2], R4[3], j3)
            J.w[#J.w + 1] = { j0, j1, j2, j3 }
        end
        return { J = J, F = Fm }
    end
    K.bind = K.solve({})

    -- the wings. ph: where in the beat (0 the top of the stroke, 0.5 the bottom); amp: how much of a beat (0: gliding);
    -- tuck: drawn half in, for speed. A beat runs out along the wing as a wave; coming up, the wrist folds
    function K.fly(p, ph, amp, tuck, o)
        o = o or {}
        local w = TAU * ph
        local ps = w + 0.25 * sin(w)
        local up = max(0, -sin(ps - 0.35)) ^ 1.2 * amp
        local gg = 1 - amp
        local tk = orv(tuck, 0)
        p.a1 = 0.07 + 0.05 * amp + amp * 0.50 * cos(ps) + 0.12 * tk
        p.a2 = 0.10 + 0.05 * amp + amp * 0.66 * cos(ps - 0.45) - 0.14 * tk
        p.a3 = 0.15 * gg + 0.05 * amp + amp * 0.84 * cos(ps - 0.95) - 0.34 * tk
        p.a4 = 0.20 * gg + amp * (0.10 + 0.42 * sin(ps - 0.75)) - 0.12 * tk
        p.s1 = 0.34 * up + 0.42 * tk; p.s2 = -0.30 * up - 0.38 * tk; p.s3 = 0.80 * up + 0.85 * tk
        p.w1 = -0.06 * amp * sin(ps); p.w2 = -0.14 * amp * sin(ps) + 0.10 * up; p.w3 = -0.30 * amp * sin(ps - 0.3) + 0.22 * up
        p.by = -0.035 * amp * cos(ps - 0.5); p.tP = 0.05 * amp * cos(ps - 0.3) + orv(o.tP, 0); p.tR = orv(o.tR, 0); p.hY = orv(o.hY, 0); p.hA = orv(o.hA, 0)
        return p
    end
    function K.anim(p, o)
        if o.anim == "glide" or o.anim == "stand" then return K.fly(p, 0, 0, 0, o) end
        if o.anim == "tuck" then return K.fly(p, 0, 0, o.k == nil and 1 or o.k, o) end
        return K.fly(p, orv(o.ph, 0), o.amp == nil and 1 or o.amp, 0, o)
    end
    F.sp.eagle = K

    local eagleStep
    F.EV.eagle = {
        -- (not where the skier takes to the air as well; and an eagle does not fly by night)
        ok = function(s)
            if not F.along(s, function(c) return orv(c.glade, 0) < 0.3 and (c.hw >= 20 or orv(c.ridge, 0) >= 0.5) end) then return false end
            if Course.segAt(s + 30).type == "kickers" or Course.segAt(s + 330).type == "kickers" then return false end
            local el = IO.sunElevation()
            return not (el ~= nil and el < -0.03 and not MU.isnan(el))      -- (JS: NaN < -0.03 is false; here true)
        end,
        begin = function(ev)
            local Sg = G.s
            local sS = -Sg.p[3]
            local vs = max(-Sg.v[3], 0)
            local uS = Sg.p[1] - Course.at(sS, pc2).cx
            local side
            if abs(uS) > 3 then side = -sign(uS) else side = F.rnd() < 0.5 and -1 or 1 end
            local o = { ev = ev, step = eagleStep, s = sS - 26, off = uS + side * 3, alt = 5.6, uS = uS, side = side, st = 0, ts = 0,
                vf = max(vs, 9) + 11, latV = 0, vy = 0, amp = 0.3, tuck = 0.6, look = 0 }
            o.lead = 5 + 1.5 * F.rnd()
            o.glideFor = 4.4 + 1.2 * F.rnd()
            o.ph = 0; o.tilt = 0; o.snow = 0; o.fadeT = 1
            local a = F.actor(K, o)
            if not a then return false end
            ev.actors[#ev.actors + 1] = a
        end,
    }

    local flyOpt = {}
    eagleStep = function(a, dt, t, ev)
        local Sg = G.s
        local sS = -Sg.p[3]
        local vs = max(-Sg.v[3], 0)
        local ds = a.s - sS
        local c = Course.at(a.s, pc)
        local uS = Sg.p[1] - Course.at(sS, pc2).cx
        local v0 = max(vs, 9)
        a.ts = a.ts + dt
        if a.st == 0 and (ds > a.lead - 2 or (ev.leave and a.ts > 1.5)) then a.st = ev.leave and 2 or 1; a.ts = 0
        elseif a.st == 1 and (a.ts > a.glideFor or (ev.leave and a.ts > 0.5) or orv(c.glade, 0) > 0.5) then a.st = 2; a.ts = 0 end
        local vT, altT, offT, ampT, tuckT
        local latMax, lookT = 9, 0
        local room = max(c.hw - 6, 4)
        a.uS = damp(a.uS, uS, 1.3, dt)          -- (it keeps to the skier's line, not to every turn of the skis)
        if a.st == 0 then
            vT = v0 + lerp(11, 3.4, smooth(-18, -9, ds))
            altT = lerp(5.6, 4.8, smooth(-26, -6, ds)) - 1.3 * smooth(-1, 6, ds)
            offT = clamp(a.uS + a.side * lerp(3.0, 2.2, smooth(-20, 2, ds)), -room, room)
            ampT = 0.2; tuckT = 0.6 * smooth(-5, -14, ds)
        elseif a.st == 1 then
            vT = v0 + clamp((a.lead + 0.6 * a.ts - ds) * 0.8, -4, 5)
            altT = 3.4 + 0.3 * sin(a.t * 0.8)
            offT = clamp(a.uS + a.side * (2.2 + 0.5 * sin(a.t * 0.55)), -room, room)
            tuckT = 0
            ampT = (a.ts > 2.4 and a.ts < 3.6) and 0.9 or 0
            if a.ts > 0.7 and a.ts < 2.1 then lookT = clamp(F.bearing(a, Sg), -2.3, 2.3) end
        else
            vT = v0 + 9; altT = 4 + 26 * smooth(0, 4.5, a.ts); latMax = 2 + 11 * smooth(6, 16, a.alt); offT = a.off + a.side * 30; ampT = 1; tuckT = 0
        end
        a.vf = a.vf + clamp((vT - a.vf) * 1.6, -8, 9) * dt
        a.s = a.s + a.vf * dt
        local lv0 = a.latV
        a.latV = damp(a.latV, clamp((offT - a.off) * 0.9, -latMax, latMax), 2.2, dt)
        a.off = a.off + a.latV * dt
        if abs(ds) < 10 and a.alt < 3.3 then a.alt = min(3.3, a.alt + 4 * dt) end          -- (well clear of the skier's head)
        a.vy = damp(a.vy, clamp((altT - a.alt) * 1.2, -5, 6), 2.5, dt)
        a.alt = a.alt + a.vy * dt
        -- (its height is over the lie of the hill, not over each roll of it)
        local x, z = c.cx + a.off, -a.s
        local h = Course.height(x, z, 0.5)
        local p = a.pos
        local px, py, pz = p[1], p[2], p[3]
        p[1] = x
        p[2] = max(0.5 * h + 0.25 * (Course.height(x, z + 9, 0.5) + Course.height(x, z - 9, 0.5)) + a.alt, h + 1.8)
        p[3] = z
        if a.init and dt > 0 then
            local vx, vz = (x - px) / dt, (z - pz) / dt
            local sp = hyp2(vx, vz)
            local yawT = atan(vx, -vz)
            local dy = atan(sin(yawT - a.yaw), cos(yawT - a.yaw))
            -- nose along its path; banked into the turn it is making
            a.yaw = a.yaw + dy * (1 - exp(-6 * dt))
            a.v = sp
            a.pitch = damp(a.pitch, clamp(atan((p[2] - py) / dt, sp), -0.5, 0.6) * 0.8, 4, dt)
            a.lean = damp(a.lean, clamp(-atan((a.latV - lv0) / dt, 9.81) * 1.5, -0.95, 0.95) + 0.04 * sin(a.t * 1.3), 3.5, dt)
        else
            a.yaw = 0
        end
        a.init = true
        a.amp = damp(a.amp, ampT, 5, dt); a.tuck = damp(a.tuck, tuckT, 2.5, dt); a.look = damp(a.look, lookT, 5, dt)
        a.ph = math.fmod(a.ph + 2.7 * dt, 1)
        flyOpt.hY = a.look; flyOpt.hA = -a.pitch * 0.8; flyOpt.tR = -a.lean * 0.6 + 0.05 * sin(a.t * 2.1); flyOpt.tP = 0.10 * sat((a.vf - vT) / 4) - a.pitch * 0.3
        K.fly(a.pose, a.ph, a.amp, a.tuck, flyOpt)
        if abs(ds) < 70 then F.rider(a, 0, 1.6) end
        if (a.st == 2 and (a.ts > 5.5 or a.alt > 27 or abs(a.off) > c.hw + 25)) or ds < -45 or ds > 200 then a.fadeT = 0 end
    end
    K.step = eagleStep
    return K
end
