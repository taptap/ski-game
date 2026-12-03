-- SprayEmit: what throws snow, the CPU half of 10_spray.js (P.onStep, slap, fall, handDrag, poles, kick, sift).
-- A line-by-line port: same constants, same order of draws from the same RNG(977) stream (P.rnd), so a given run
-- throws the same snow as the original. Original frame (x right, y up, downhill -z), world coordinates.
-- Installed into the Spray table by fx/Spray.lua: require("fx.SprayEmit")(P).

local MU = require("core.MathUtil")
local Course = require("core.Course")

local floor, abs, sqrt, exp, min, max = math.floor, math.abs, math.sqrt, math.exp, math.min, math.max
local cos, sin, pow = math.cos, math.sin, function(a, b) return a ^ b end
local sat, clamp, lerp, smooth, damp = MU.sat, MU.clamp, MU.lerp, MU.smooth, MU.damp
local hypot, vnoise1, TAU = MU.hypot, MU.vnoise1, MU.TAU
local function jsign(x) return x < 0 and -1 or (x > 0 and 1 or 0) end
local function jround(x) return floor(x + 0.5) end      -- Math.round for the non-negative counts used here

return function(P)
    local rnd = P.rnd
    local function loaded(name) return package.loaded[name] end

    -- ---- emission: called once per physics substep (120 Hz) so trails stay continuous at any frame rate
    P.intensity = 0.0
    local was = { 0.0, 0.0, 0.0 }   -- the skier's velocity a moment ago (a fall throws snow on the way it WAS going)
    local airEnd = -9.0             -- when the skier was last in the air
    local accU, accB, faceT0, faceN = 0.0, 0.0, -9.0, 0
    P.accP, P.accG = 0.0, 0.0

    -- the lens lets the snow right up to it for a moment after a face shot: in a tenth of a second, held a third,
    -- gone in half a second more
    local function faceEnv(t)
        local a = t - faceT0
        if a < 0 then return 0 end
        return smooth(0, 0.1, a) * (1 - smooth(0.4, 0.95, a))
    end

    -- the edge throws a SHEET, not a cloud (see 10_spray.js): 0..1
    local function sheet(al, tj)
        local a = al * 5.0 + tj * 6.0
        local gust = 0.5 + 0.5 * sin(tj * 1.31 + 1.7 * sin(tj * 0.53 + 0.8))
        return clamp(0.5 + (0.30 * sin(a + 1.7 * sin(tj * 2.3 + al * 2.0)) + 0.20 * sin(a * 2.7 + tj * 9.0)) * (0.5 + 0.7 * gust)
            + 0.15 * sin(al * 21.0 + tj * 47.0 + 2.2 * sin(tj * 6.1 + al * 3.0)) * (1.2 - gust), 0, 1)
    end

    --- One physics sub-step. S: G.s, H: sub-step length, t: game time of this sub-step (App.t - (G.t - G.stepT)).
    function P.onStep(S, H, t)
        local G = P.game
        local sp = S.speed
        for i = 1, 3 do was[i] = damp(was[i], S.v[i], 12, H) end
        if S.air then airEnd = t end
        if not S.contact or sp < 1.2 then
            P.intensity = damp(P.intensity, 0, 12, H); P.face = faceEnv(t); return
        end
        local g = 9.81
        local N, lat, skid = S.load / g, abs(S.aReac) / g, abs(sin(S.beta))
        -- how hard the edges are moving snow: a whisper when gliding, a wall when the skis are thrown sideways
        local pw = 0.6 + 0.6 * S.powder
        local function inten(n_, lat_)
            return n_ * (0.05 * pw + 0.78 * pow(lat_, 1.3) + 1.25 * skid * (0.15 + 0.85 * sat(lat_))) * smooth(1.5, 13, sp) * pw
        end
        local I = inten(N, lat)
        P.intensity = damp(P.intensity, I, 30, H)
        local turn = S.aReac >= 0 and 1 or -1
        local n, tt, rr, cb, sb = S.n, S.t, S.r, cos(S.beta), sin(S.beta)
        -- ski axes on the snow: f along the skis, o across them toward the OUTSIDE of the turn (where the bases face)
        local fx, fy, fz = tt[1] * cb + rr[1] * sb, tt[2] * cb + rr[2] * sb, tt[3] * cb + rr[3] * sb
        local ox = -turn * (rr[1] * cb - tt[1] * sb)
        local oy = -turn * (rr[2] * cb - tt[2] * sb)
        local oz = -turn * (rr[3] * cb - tt[3] * sb)
        -- (the inside ski runs a little ahead of the outside one, as the figure and its tracks have it)
        local stance, lead, v = G.pose.stance * 0.5, -turn * (G.pose.lead or 0), S.v
        local Nq = min(N, 2.8)
        local latq = lat * Nq / max(N, 1e-3)
        local OK = P.oldK()
        local soft = smooth(0.25, 0.9, S.powder or 0)
        local ve = clamp(sp * (0.08 + lerp(lerp(0.22, 0.42, OK), 0.42, soft) * sat(latq / 1.5) + 0.85 * skid), 1.2, 15)
        local straight = sat(1 - latq / 0.22) * sat(1 - skid / 0.1)
        local tailP = smooth(0.2, 0.8, straight)
        -- touchdown: the impact's load goes out as the two fans of `slap`, not as the edge's sheet
        local Iq = inten(Nq, latq) * smooth(0.12, 0.5, t - airEnd)
        local hard = sat(Iq * 2.2)
        local Ie = min(Iq, 3.2)
        local X = 0.12 + 0.5 * hard + 0.55 * sat(Iq)
        local pwS = smooth(0.25, 0.9, S.powder or 0)
        local pwN, pwR = 1 / (1 + 1.6 * pwS), 1 + 0.6 * pwS
        local ch = vnoise1(t * 3.1, 71) * 0.5 + 0.5
        local chunk = 1.25 * (0.32 + 1.3 * ch * ch)
        P.accP = min(P.accP + (70 + 160 * smooth(8, 22, sp) * (1 - soft) + 1700 * pow(Ie, 0.9) * chunk * pwN
            + 13 * sp * tailP * smooth(5, 12, sp)) * H * P.gain, 60)
        P.accG = min(P.accG + (90 + 4600 * pow(Ie, 0.85) * (0.4 + 0.6 * chunk)) * H * P.gain, 160)
        local CK = P.curtainK(S.powder or 0)
        local hk, lk = CK[1], CK[2]
        local fogK = P.fogMul * lerp(1, lerp(0.3, 0.5, OK), smooth(10, 25, hypot(S.v[1], S.v[2], S.v[3])) * (1 - smooth(0.25, 0.9, S.powder or 0)))
        local pk = (1 - soft) * (1 - OK)
        local Ls = P.reach * (0.75 + 1.95 * pow(sat(Ie / 2.6), 0.7)) * hk
        local base = S.h
        local elBase = lerp(0.42, lerp(0.62, 0.92, sat(skid / 0.5)), hard) * lerp(0.62, 1, sat(hk))
        local alMax = lerp(0.42, 0.88, sat(skid / 0.3))
        if #P.onEmit > 0 and Ie > 0.004 then
            local el = elBase
            local ce, se, c, al = cos(el), sin(el), 0.15, 0.2
            local lx, lz = fx * al + ox * stance, fz * al + oz * stance
            local kind = S.powder > 0.5 and "powder" or (skid > 0.25 and "skid" or "carve")
            P.emit(kind, t, { S.p[1] + lx, base - (n[1] * lx + n[3] * lz) / n[2] + 0.04, S.p[3] + lz },
                { v[1] * c + (ox * ce + n[1] * se) * ve, v[2] * c + (oy * ce + n[2] * se) * ve, v[3] * c + (oz * ce + n[3] * se) * ve },
                0.35 + 0.5 * skid, min(Ie, 2), S.powder or 0, { rr[1], rr[3] }, { fx, fz })
        end
        while P.accP >= 1 do
            P.accP = P.accP - 1
            local u1, u2, u3, u4 = rnd(), rnd(), rnd(), rnd()
            local jt = rnd() * H
            local tail = rnd() < tailP
            local side
            if tail then side = rnd() < 0.5 and 1 or -1 else side = rnd() < 0.74 and 1 or -1 end
            local al = tail and (-0.78 - 0.14 * u1) or (lerp(-0.86, alMax, u1 * u1 * 0.4 + u1 * 0.6) + side * lead)
            local lo = side * stance + (tail and (u3 - 0.5) * 0.09 or 0.05)
            local lx, lz = fx * al + ox * lo - v[1] * jt, fz * al + oz * lo - v[3] * jt
            local px, pz = S.p[1] + lx, S.p[3] + lz
            local py = base - (n[1] * lx + n[3] * lz) / n[2] + 0.04
            if tail then
                local up = (0.5 + 0.085 * sp) * (0.45 + u4)
                local c = 0.08 + 0.2 * rnd()
                local sw = (u2 - 0.5) * 0.9
                local f = 0.7 + 0.3 * rnd()
                local r0 = lerp(0.05, 0.09, rnd())
                P.puff(t - jt, px, py, pz, v[1] * c + n[1] * up + ox * sw, v[2] * c + n[2] * up + oy * sw, v[3] * c + n[3] * up + oz * sw,
                    f, r0, (0.3 + 0.6 * smooth(8, 26, sp) + 2.0 * X) * max(fogK, 0.6), 1, 1, 0.8)
            else
                -- the sheet here and now: the angle it leaves at and the speed of its rim
                local fg = sheet(al, t - jt)
                local vr = ve * (0.55 + 0.6 * fg) * 1.1
                local elS = elBase + 0.34 * (fg - 0.5)
                local f, el, sv, dens, carry, r0, jit
                local lifeK, brake, vsO, LO, gK = 1, Ls, 0, 0, 1
                if u2 < 0.13 then
                    -- loose mist torn off the sheet: slow, any direction, soon stopped
                    f = 0.8 + 0.2 * rnd(); el = lerp(0.3, 1.3, u3); sv = vr * (0.15 + 0.4 * u4); carry = 0.10 + 0.25 * rnd()
                    dens = 1.5 * X * fogK * (1 - 0.4 * pk); r0 = lerp(0.07, 0.12, rnd()); jit = 1.2; brake = Ls * 0.6
                elseif u2 < 0.13 + P.clots * lerp(1, 1.8, OK) * hard then
                    -- the dense heart of the sheet: clots that fly true arcs, lead its rim and break up within the second
                    f = 0.4 * pow(rnd(), 0.9); el = elS + (u3 - 0.5) * 0.16; sv = vr * (0.5 + 0.5 * pow(u4, 0.45))
                    carry = 0.07 + 0.18 * fg * rnd() + 0.2 * skid * rnd()
                    dens = lerp(7.6, 4.6, f / 0.4) * X * lerp(0.2 + 0.4 * fogK, 0.4 + 0.6 * fogK, OK)
                    r0 = lerp(lerp(0.035, 0.04, OK), lerp(0.065, 0.075, OK), rnd()) * (0.75 + 0.55 * sat(Iq)); jit = 0.35
                    lifeK = lerp(0.38, 0.7, OK)
                else
                    -- its fine part, which is most of what is seen: thrown with the rest, braked by the air within a metre
                    -- or two, and left hanging: the curtain
                    f = max(0.62 + 0.38 * rnd(), 1 - hard); el = elS + (u3 - 0.5) * 0.30; sv = vr * (0.42 + 0.58 * pow(u4, 0.6))
                    carry = 0.07 + 0.18 * fg * rnd() + 0.2 * skid * rnd()
                    dens = lerp(4.2, 2.6, sat((f - 0.62) / 0.38)) * X * fogK
                    r0 = lerp(0.05, 0.09, rnd()) * (0.75 + 0.55 * sat(Iq)); jit = 0.5; brake = Ls * (0.75 + 0.5 * rnd())
                    if rnd() < pk * 0.85 then
                        -- sugar: on packed snow most of it, a low granular fan, not a curtain
                        f = 0.36 + 0.06 * rnd(); vsO = 0.9 + 1.1 * rnd(); LO = 0.25 + 0.35 * rnd(); lifeK = 0.42; r0 = r0 * 0.7
                        gK = 0.3; jit = 0.6
                        dens = lerp(4.2, 2.6, sat((f - 0.62) / 0.38)) * max(X, 0.7) * 0.4
                    end
                end
                local ce, se = cos(el), sin(el)
                local vx = v[1] * carry + (ox * ce + n[1] * se) * sv + (rnd() - 0.5) * jit
                local vy = v[2] * carry + (oy * ce + n[2] * se) * sv + rnd() * 0.4 * jit
                local vz = v[3] * carry + (oz * ce + n[3] * se) * sv + (rnd() - 0.5) * jit
                P.puff(t - jt, px, py, pz, vx, vy, vz, f, r0 * pwR, dens, 1,
                    lifeK * (f > 0.5 and lk * (0.4 + 0.6 * fogK) * (1 + 0.4 * pwS) or 1), brake, vsO, LO, gK)
            end
        end
        -- The plume: in soft snow a hard turn throws a wall of fine snow steeply up off the outside ski
        local plK = soft * smooth(0.35, 1.3, Iq) * P.plume
        accU = min(accU + 320 * plK * H * P.gain, 12)
        P.stats.plume = (P.stats.plume or 0) + 320 * plK * H
        while accU >= 1 do
            accU = accU - 1
            local jt = rnd() * H
            local al = lerp(-0.75, 0.45, rnd())
            local lo = stance + 0.08 + 0.1 * rnd()
            local lx, lz = fx * al + ox * lo - v[1] * jt, fz * al + oz * lo - v[3] * jt
            local px, pz = S.p[1] + lx, S.p[3] + lz
            local py = base - (n[1] * lx + n[3] * lz) / n[2] + 0.1
            local fg = sheet(al, t - jt)
            local el = lerp(0.5, 1.25, rnd()) - 0.15 * (1 - fg)
            local ce, se = cos(el), sin(el)
            local sv = ve * (0.7 + 0.5 * fg) * (0.6 + 0.6 * rnd())
            local c = 0.04 + 0.1 * rnd()
            local vx = v[1] * c + (ox * ce + n[1] * se) * sv + (rnd() - 0.5) * 0.8
            local vy = v[2] * c + (oy * ce + n[2] * se) * sv
            local vz = v[3] * c + (oz * ce + n[3] * se) * sv + (rnd() - 0.5) * 0.8
            local f = 0.9 + 0.1 * rnd()
            local r0 = lerp(0.2, 0.36, rnd())
            local br = Ls * (1.2 + 0.6 * rnd())
            P.puff(t - jt, px, py, pz, vx, vy, vz, f, r0, (2.4 + 1.8 * fg) * min(X, 1.2), 1, 1.25, br, 0, 0, 0.6)
        end
        while P.accG >= 1 do
            P.accG = P.accG - 1
            local u1, u3, u4 = rnd(), rnd(), rnd()
            local jt = rnd() * H
            local tail = rnd() < tailP
            local side
            if tail then side = rnd() < 0.5 and 1 or -1 else side = rnd() < 0.74 and 1 or -1 end
            local al = tail and (-0.78 - 0.14 * u1) or (lerp(-0.86, alMax + 0.08, u1) + side * lead)
            local lo = side * stance + (tail and (u3 - 0.5) * 0.09 or 0.05)
            local lx, lz = fx * al + ox * lo - v[1] * jt, fz * al + oz * lo - v[3] * jt
            local px, pz = S.p[1] + lx, S.p[3] + lz
            local py = base - (n[1] * lx + n[3] * lz) / n[2] + 0.03
            if tail then
                local up = (0.6 + 0.10 * sp) * (0.3 + 1.2 * u4)
                local c = 0.08 + 0.3 * rnd()
                local sw = (rnd() - 0.5) * 1.6
                local f = rnd()
                local power = 1.2 + 3.0 * rnd() * rnd()
                P.grain(t - jt, px, py, pz, v[1] * c + n[1] * up + ox * sw, v[2] * c + n[2] * up + oy * sw, v[3] * c + n[3] * up + oz * sw,
                    f, power, 1, 0.9)
            else
                -- grains ride the same sheet but scatter wider, and the heavy ones outrun it
                local f = rnd()
                local fg = sheet(al, t - jt)
                local el = elBase + 0.34 * (fg - 0.5) + (u3 - 0.5) * 0.7
                local ce, se = cos(el), sin(el)
                local sv = ve * (0.55 + 0.6 * fg) * 1.1 * (0.45 + 0.75 * pow(u4, 1.3))
                local carry = 0.10 + 0.4 * rnd() * rnd() + 0.2 * skid * rnd()
                local vx = v[1] * carry + (ox * ce + n[1] * se) * sv + (rnd() - 0.5) * 1.2
                local vy = v[2] * carry + (oy * ce + n[2] * se) * sv + rnd() * 0.8
                local vz = v[3] * carry + (oz * ce + n[3] * se) * sv + (rnd() - 0.5) * 1.2
                local power = 1.2 + 3.0 * rnd() * rnd()
                local br = Ls * (0.8 + 0.5 * rnd())
                P.grain(t - jt, px, py, pz, vx, vy, vz, f, power, 1, br)
            end
        end
        -- Deep powder boils round the boots
        local dp = smooth(0.45, 0.9, S.powder or 0)
        if dp > 0 and sp > 2.5 then
            local Tr = loaded("terrain.Tracks")
            local D = (Tr and Tr.D ~= nil) and Tr.D or 0.3 * dp
            local surf = base + 0.7 * D
            accB = min(accB + (30 + 70 * sat(sp / 14) + 160 * sat(Iq)) * dp * H * P.gain, 20)
            while accB >= 1 do
                accB = accB - 1
                local side = rnd() < 0.5 and 1 or -1
                local al = lerp(-0.35, 1.0, sqrt(rnd()))
                local lo = side * stance + (rnd() - 0.5) * 0.32
                local jt = rnd() * H
                local lx, lz = fx * al + ox * lo - v[1] * jt, fz * al + oz * lo - v[3] * jt
                local px, pz = S.p[1] + lx, S.p[3] + lz
                local py = surf - (n[1] * lx + n[3] * lz) / n[2] + 0.03 + 0.12 * rnd()
                local c = 0.55 + 0.3 * rnd()
                local up = 0.5 + 1.2 * rnd() + 0.8 * sat(Iq)
                local out = (rnd() - 0.5) * 1.2 + 0.6 * sat(Iq) * (side > 0 and 1 or 0.3)
                local f = 0.72 + 0.25 * rnd()
                local r0 = lerp(0.05, 0.10, rnd())
                local lifeK = 0.32 + 0.25 * rnd()
                P.puff(t - jt, px, py, pz, v[1] * c + n[1] * up + ox * out, v[2] * c + n[2] * up + oy * out, v[3] * c + n[3] * up + oz * out,
                    f, r0, (1.6 + 1.6 * sat(Iq)) * dp, 1, lifeK, 0.45)
            end
            -- and a face shot: from the skier's own eyes a hard turn in deep powder throws the snow into the face
            local fp = G.view == "fp" or G.view == "tips"
            if fp and dp > 0.5 and sp > 6 and Iq > 0.7 and t - faceT0 > 1.6 and rnd() < H * 5.0 * sat((Iq - 0.7) / 0.8) then
                faceT0 = t; faceN = jround(60 + 40 * sat(Iq - 0.7) * dp)
            end
            local cam = P.cam and P.cam()
            if fp and faceN > 0 and cam then
                local cf, cr, cu = cam.fwd, cam.right, cam.up
                local k = min(faceN, math.ceil(faceN * H / 0.18) + 1)
                for _ = 1, k do
                    local dz = 0.5 + 1.4 * rnd()
                    local dx = (rnd() - 0.5) * 1.5 * dz
                    local dy = (rnd() - 0.6) * 1.0 * dz
                    local px = cam.pos[1] + cf[1] * dz + cr[1] * dx + cu[1] * dy
                    local py = cam.pos[2] + cf[2] * dz + cr[2] * dx + cu[2] * dy
                    local pz = cam.pos[3] + cf[3] * dz + cr[3] * dx + cu[3] * dy
                    local c = 0.86 + 0.1 * rnd()
                    local up = 0.4 + 1.0 * rnd()
                    local f = 0.9 + 0.1 * rnd()
                    local r0 = lerp(0.12, 0.26, rnd())
                    local dens = 3 + 3 * rnd()
                    local lifeK = 0.5 + 0.4 * rnd()
                    P.puff(t, px, py, pz, v[1] * c - cf[1] * 1.2, v[2] * c + up, v[3] * c - cf[3] * 1.2, f, r0, dens, 0.4, lifeK, 0.4)
                    faceN = faceN - 1
                end
            end
        end
        P.face = faceEnv(t)
    end

    -- a landing, or a fall: two fans, one off each ski, and a ring in soft snow (see 10_spray.js P.slap).
    -- p: on the snow under the skier, v: the way the skis are travelling, n: slope normal, power: 0.3 a hop .. 2.2
    function P.slap(t, p, v, n, power)
        local G = P.game
        local vn = v[1] * n[1] + v[2] * n[2] + v[3] * n[3]
        local tx, ty, tz = v[1] - n[1] * vn, v[2] - n[2] * vn, v[3] - n[3] * vn
        local sp = hypot(tx, ty, tz)
        local fx, fy, fz = 0, 0, -1
        if sp > 0.3 then fx, fy, fz = tx / sp, ty / sp, tz / sp end
        local rx, ry, rz = fy * n[3] - fz * n[2], fz * n[1] - fx * n[3], fx * n[2] - fy * n[1]
        local rl = hypot(rx, ry, rz); if rl == 0 then rl = 1 end
        rx, ry, rz = rx / rl, ry / rl, rz / rl
        local stance = G.pose.stance * 0.5
        local base = Course.height(p[1], p[3], 0.5)
        local T = 0.08 + 0.04 * power
        local E = power * power
        local pw = (G.s and G.s.powder) or 0
        local soft = smooth(0.25, 0.9, pw)
        local CK = P.curtainK(pw)
        local np = jround(min(40 + 85 * E, 520))
        local ng = jround(min(80 + 150 * E, 900))
        local jet = 3.0 + 3.6 * power
        local reach = (0.9 + 0.75 * power) * lerp(0.75, 1.1, soft)
        local ring = lerp(0.25, 0.6, soft)
        -- (skis that come down on their edges have their bases turned outward: more of it goes that way)
        local lean = G.s.lean or 0
        local pOut = 0.5 - 0.3 * jsign(lean) * sat(abs(lean) / 0.5)
        P.emit(P.slapKind or "land", t, { p[1], base, p[3] },
            { tx * 0.3 + n[1] * jet * 0.3, ty * 0.3 + n[2] * jet * 0.3, tz * 0.3 + n[3] * jet * 0.3 }, 1.4, min(power, 2), pw,
            { rx, rz }, { fx, fz })
        for i = 0, np + ng - 1 do
            local pf = i < np
            local tau = T * pow(rnd(), 1.6)
            if rnd() < ring then
                -- the ring: out all round from under the skier, the front of it a dense sheet
                local a = rnd() * TAU
                local ca, sa = cos(a), sin(a)
                local rr = stance + 0.15 + 0.25 * rnd()
                local hs = (4 + 4 * rnd()) * sqrt(min(E, 5)) * 0.62
                local vu = (1 + 2 * rnd()) * lerp(0.35, 1.0, soft) * sqrt(power)
                local dx, dz, dy = rx * ca + fx * sa, rz * ca + fz * sa, ry * ca + fy * sa
                local lx, lz = dx * rr + tx * tau, dz * rr + tz * tau
                local px, pz = p[1] + lx, p[3] + lz
                local py = base - (n[1] * lx + n[3] * lz) / n[2] + 0.05
                local c = 0.25 + 0.2 * rnd()
                local vx, vy, vz = tx * c + dx * hs + n[1] * vu, ty * c + dy * hs + n[2] * vu, tz * c + dz * hs + n[3] * vu
                if pf then
                    local f = 0.5 + 0.45 * rnd()
                    local r0 = lerp(0.07, 0.13, rnd()) * (0.8 + 0.2 * power)
                    P.puff(t + tau, px, py, pz, vx, vy, vz, f, r0,
                        3.4 * (0.6 + 0.4 * min(power, 1.5)) * lerp(0.8, 1.2, soft), 1,
                        (f > 0.6 and CK[2] or 0.8) * lerp(0.9, 1.3, soft), reach * (0.5 + 0.5 * rnd()) * lerp(0.6, 1, CK[1]))
                else
                    local f = rnd()
                    local power2 = 0.6 + 1.6 * rnd() * rnd()
                    P.grain(t + tau, px, py, pz, vx * 1.1, vy * 1.2 + 0.3, vz * 1.1, f, power2, 1, reach * (0.8 + 0.6 * rnd()))
                end
            else
                local mid = rnd() < 0.15
                local side = rnd() < pOut and 1 or -1
                local u = rnd()
                -- where along the ski it comes out (tail .. shovel), and on which side of it
                local al = lerp(-0.8, 0.95, rnd())
                local lo = mid and (rnd() - 0.5) * stance * 1.6 or side * (stance + 0.05 + 0.04 * rnd())
                -- which way: across the ski and raked forward (the spurt in the middle straight ahead), low
                local az = mid and (1.57 - rnd() * 0.4) or lerp(0.15, 1.0, rnd())
                local el = mid and lerp(0.3, 0.8, u) or lerp(0.12, 0.62, u * (0.5 + 0.5 * u))
                local s = jet * (mid and 0.6 or 1) * (pf and (0.45 + 0.55 * sqrt(rnd())) or (0.4 + 0.9 * rnd()))
                local carry = (mid and 0.35 or 0.2) + 0.25 * rnd()
                local ce, se = cos(el), sin(el)
                local ca, sa = cos(az) * side * ce, sin(az) * ce
                local lx, lz = fx * al + rx * lo + tx * tau, fz * al + rz * lo + tz * tau
                local px, pz = p[1] + lx, p[3] + lz
                local py = base - (n[1] * lx + n[3] * lz) / n[2] + 0.04
                local vx = tx * carry + (rx * ca + fx * sa + n[1] * se) * s
                local vy = ty * carry + (ry * ca + fy * sa + n[2] * se) * s
                local vz = tz * carry + (rz * ca + fz * sa + n[3] * se) * s
                if pf then
                    local clot = rnd() < 0.35
                    local f = clot and 0.4 * rnd() or 0.6 + 0.4 * rnd()
                    local r0 = lerp(0.06, 0.11, rnd()) * (0.8 + 0.2 * power)
                    P.puff(t + tau, px, py, pz, vx, vy, vz, f, r0, (clot and 5.5 or 3.2) * (0.55 + 0.45 * min(power, 1.5)), 1,
                        clot and 0.7 or 0.9 * CK[2], reach * (0.7 + 0.6 * rnd()))
                else
                    local f = rnd()
                    local power2 = 0.6 + 1.6 * rnd() * rnd()
                    P.grain(t + tau, px, py, pz, vx * 1.15, vy * 1.3 + 0.3, vz * 1.15, f, power2, 1, reach * (0.9 + 0.6 * rnd()))
                end
            end
        end
    end
    P.burst = P.slap

    -- a fall (into a tree): the same two fans, thrown on the way the skier WAS going
    function P.fall(t, p, n, power)
        P.slapKind = "fall"
        local ok, err = pcall(P.slap, t, p, { was[1] * 0.6, was[2] * 0.6, was[3] * 0.6 }, n, power)
        P.slapKind = nil
        if not ok then error(err) end
    end

    -- a snowboarder's hand trailed on the snow deep in a carve: a thin rooster tail of fine snow and a few grains
    function P.handDrag(t, dt, p, v, k)
        local sp = hypot(v[1], v[2], v[3])
        if sp < 3 or k <= 0 then return end
        local y = Course.height(p[1], p[3], 0.5) + 0.02
        local n = min(6, floor(k * sp * dt * 9 + rnd()))
        for i = 0, n - 1 do
            local a = rnd() * TAU
            local c = 0.3 + 0.5 * rnd()
            local up = 0.6 + 1.2 * rnd()
            local tj = t - dt * rnd()
            local vx, vz = v[1] * 0.35 + cos(a) * c, v[3] * 0.35 + sin(a) * c
            if i % 2 == 0 then
                local f = 0.6 + 0.4 * rnd()
                P.puff(tj, p[1], y, p[3], vx, up, vz, f, lerp(0.03, 0.06, rnd()), 1.6 * k, 1, 0.45, 0.4)
            else
                local f = rnd()
                P.grain(tj, p[1], y, p[3], vx * 1.4, up * 1.5, vz * 1.4, f, 0.5 + 1.0 * rnd(), 0.6, 0.5)
            end
        end
    end

    -- a double-pole push: a pinch of snow at each basket, flicked back as it bites. root = G.root
    function P.poles(t, root, stance)
        local G = P.game
        local f, n = root.fwd, root.nrm
        local rx, rz = f[2] * n[3] - f[3] * n[2], f[1] * n[2] - f[2] * n[1]
        local d = (stance or 0.3) * 0.5 + 0.24
        for _, sd in ipairs({ -1, 1 }) do
            local x, z = root.pos[1] + f[1] * 0.25 + rx * sd * d, root.pos[3] + f[3] * 0.25 + rz * sd * d
            local y = Course.height(x, z, 0.5) + 0.03
            P.emit("pole", t, { x, y, z }, { -f[1] * 0.5 + rx * sd * 0.3, 0.9, -f[3] * 0.5 + rz * sd * 0.3 }, 1.2, 0.1,
                (G and G.s and G.s.powder) or 0, { rx, rz }, { f[1], f[3] })
            for i = 0, 19 do
                local a = rnd() * TAU
                local c = 0.25 + 0.5 * rnd()
                local up = 0.5 + 1.1 * rnd()
                local vx, vz = -f[1] * 0.5 + rx * sd * 0.3 + cos(a) * c, -f[3] * 0.5 + rz * sd * 0.3 + sin(a) * c
                if i < 5 then
                    local ff = 0.6 + 0.4 * rnd()
                    P.puff(t, x, y, z, vx, up, vz, ff, lerp(0.035, 0.06, rnd()), 2.4, 1, 0.4, 0.35)
                else
                    local ff = rnd()
                    P.grain(t, x, y, z, vx * 1.6, up * 1.6, vz * 1.6, ff, 0.5 + 1.2 * rnd(), 0.6, 0.5)
                end
            end
        end
    end

    -- a hoof driving into the snow: a small spurt thrown up and back
    function P.kick(t, p, v, power)
        local np, ng = jround(4 * power), jround(46 * power)
        for i = 0, np + ng - 1 do
            local a = rnd() * TAU
            local el = lerp(0.35, 1.15, rnd())
            local s = lerp(0.7, 3.0, rnd())
            local ce = cos(el)
            local dx, dz, dy = cos(a) * ce, sin(a) * ce, sin(el)
            local px, pz, py = p[1] + dx * 0.12, p[3] + dz * 0.12, p[2] + 0.04
            if i < np then
                local f = pow(rnd(), 0.6)
                P.puff(t, px, py, pz, v[1] + dx * s, v[2] + dy * s, v[3] + dz * s, f, lerp(0.05, 0.10, rnd()), 0.85, 0.6, 0.55)
            else
                local f = rnd()
                P.grain(t, px, py, pz, v[1] * 1.2 + dx * s * 1.4, v[2] + dy * s * 1.8, v[3] * 1.2 + dz * s * 1.4, f, 0.5 + 1.2 * rnd(), 0.8)
            end
        end
    end

    -- snow shaken off a bough: a thin veil of fine dust that hangs and sifts down, and a shower of sparkling grains
    function P.sift(t, p, v, power)
        local np, ng = jround(9 * power), jround(220 * power)
        P.emit("sift", t, { p[1], p[2], p[3] }, { v[1] * 0.25, -0.9, v[3] * 0.25 }, 3.14, min(power, 2), 1, { 1, 0 }, { 0, -1 })
        for i = 0, np + ng - 1 do
            local a = rnd() * TAU
            local rr = sqrt(rnd()) * 0.9
            local px, pz = p[1] + cos(a) * rr, p[3] + sin(a) * rr
            local py = p[2] + (rnd() - 0.3) * 1.4
            local vx = v[1] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.2
            local vz = v[3] * (0.15 + 0.25 * rnd()) + (rnd() - 0.5) * 1.2
            local vy = -0.3 - rnd() * 1.2
            if i < np then
                local f = 0.8 + 0.2 * rnd()
                P.puff(t, px, py, pz, vx, vy, vz, f, lerp(0.16, 0.30, rnd()), 0.45, 0.6, 1.3)
            else
                local f = 0.35 + 0.65 * rnd()
                P.grain(t, px, py, pz, vx * 1.4, vy * 1.6 + 0.6, vz * 1.4, f, 0.5 + 1.6 * rnd() * rnd(), 1.2)
            end
        end
    end
end
