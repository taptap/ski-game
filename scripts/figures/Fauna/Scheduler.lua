-- The other animals of the mountain, and who decides which one comes past (Cold Smoke src/08c_fauna.js L779-L895,
-- L1146-L1163): the actors (an animal in the world, its slot, its bones this frame), the meeting scheduler (one at a
-- time, the first 26-38 s into a run, then every 60-105 s, each kind once before any comes again, each only where its
-- kind would be), and the helpers every animal's step uses (onGround, chase, plantFeet, bearing, rider ...).
-- The kinds themselves live in Hare.lua, Fox.lua, Ibex.lua, Eagle.lua (each a function(F) that adds its K to F.sp and
-- its meeting to F.EV); the deer in Deer.lua (they come through the same scheduler, EV.deer).
--
-- Random numbers: one stream with the original's fixed seed, RNG(4177), shared by the scheduler and every kind's step
-- (in the original's order of calls), independent of the mountain's seed. The deer have their own, RNG(90210).
-- Coordinates: the original's; actor.R is absolute (the original's place() with Render.origin = 0), so
-- toWorld(a, p) = R * p.

local V = require("figures.Fauna.FaunaMath")
local Q = require("figures.Fauna.Quadruped")
local IO = require("figures.Fauna.IO")
local Deer = require("figures.Fauna.Deer")
local MU = require("core.MathUtil")
local Course = require("core.Course")
local G = require("core.Game")

local sin, cos, atan, abs, min, max, exp, floor = math.sin, math.cos, math.atan, math.abs, math.min, math.max, math.exp, math.floor
local clamp, lerp, smooth, damp, sign = MU.clamp, MU.lerp, MU.smooth, MU.damp, MU.sign
local hyp2, orv = V.hyp2, V.orv

local F = {
    enabled = true,
    kinds = { { id = "deer", name = "鹿" }, { id = "hare", name = "雪兔" }, { id = "fox", name = "狐狸" }, { id = "ibex", name = "北山羊" }, { id = "eagle", name = "金雕" } },
    sp = {}, live = {}, EV = {},
    -- the meetings in the original's order of definition (Object.keys(EV) order: deer, hare, fox, ibex, eagle)
    EVK = { "deer", "hare", "fox", "ibex", "eagle" },
    gap = { 60, 105 }, first = { 26, 38 }, count = {},
    deck = {}, tryT = 0, next = 0,
}
F.Q, F.V, F.IO, F.Deer, F.Course, F.G = Q, V, IO, Deer, Course, G
local EV = F.EV
local SLOT, NSLOT = 32, 8
local slots = {}
for i = 1, NSLOT do slots[i] = false end

local rnd = MU.RNG(4177)
--- the scheduler's stream (shared by the kinds' steps, as the original's one `rnd`)
function F.rnd() return rnd() end
--- (tests: the same chances again)
function F.seed(n) rnd = MU.RNG(n) end

F.pc, F.pc2, F.tn = {}, {}, {}
local pc, pc2, tn = F.pc, F.pc2, F.tn
F.P1, F.P2, F.P3 = Q.newPose(), Q.newPose(), Q.newPose()

-- ---------------------------------------------------------------- actors (L779-L788)
-- a: { K (its kind), slot, pos (on the snow), yaw, lean, pitch, lift, scale, tilt (how far the body follows the lie of
-- the ground), pose, fade, fadeT, ... } plus whatever the kind's begin() gives it
function F.actor(K, o)
    local s = -1
    for i = 1, NSLOT do if not slots[i] then s = i - 1; break end end
    if s < 0 then return nil end
    local a = { K = K, kind = K.id, slot = s, pos = { 0.0, 0.0, 0.0 }, yaw = 0.0, lean = 0.0, pitch = 0.0, lift = 0.0, scale = K.scale, tilt = 0.85,
        pose = Q.newPose(), fade = 0.0, fadeT = 1, snow = 0.6, nrm = { 0.0, 1.0, 0.0 }, init = false, gone = false, t = 0.0, ph = 0.0, v = 0.0,
        off = 0.0, s = 0.0, dodge = 0.0, shadow = true, powder = 0 }
    for k, v in pairs(o) do a[k] = v end
    slots[s + 1] = a
    F.live[#F.live + 1] = a
    return a
end
local function drop(a)
    local live = F.live
    for i = #live, 1, -1 do if live[i] == a then table.remove(live, i); break end end
    if slots[a.slot + 1] == a then slots[a.slot + 1] = false end
    a.gone = true
end
F.drop = drop
function F.clear()
    local copy = { table.unpack(F.live) }
    for i = 1, #copy do drop(copy[i]) end
    F.ev = nil
end

-- where its bones are this frame (L790-L801)
local function place(a)
    local K = a.K
    local s = K.solve(a.pose)
    local k, n = a.scale, a.nrm
    local f0 = { sin(a.yaw), 0.0, -cos(a.yaw) }
    local Y = V.norm(n)
    local fl = V.norm(V.sub(f0, V.mul(Y, V.dot(f0, Y))))
    local Z0 = V.mul(fl, -1)
    local X = V.norm(V.cross(Y, Z0))
    local Z = V.cross(X, Y)
    -- leaning into its turns about the line of travel, and tipped nose-up or down about its own middle
    local cl, sl = cos(a.lean), sin(a.lean)
    local Xr = { X[1] * cl + Y[1] * sl, X[2] * cl + Y[2] * sl, X[3] * cl + Y[3] * sl }
    local Yr = { Y[1] * cl - X[1] * sl, Y[2] * cl - X[2] * sl, Y[3] * cl - X[3] * sl }
    local cp, sp = cos(a.pitch), sin(a.pitch)
    local Yp = { Yr[1] * cp + Z[1] * sp, Yr[2] * cp + Z[2] * sp, Yr[3] * cp + Z[3] * sp }
    local Zp = { Z[1] * cp - Yr[1] * sp, Z[2] * cp - Yr[2] * sp, Z[3] * cp - Yr[3] * sp }
    local py = K.mid[2] * k
    local off = { py * (Yr[1] - Yp[1]), py * (Yr[2] - Yp[2]), py * (Yr[3] - Yp[3]) }      -- (the tip is about the middle of the back)
    a.R = V.fromBasis(V.mul(Xr, k), V.mul(Yp, k), V.mul(Zp, k),
        { a.pos[1] + off[1], a.pos[2] + a.lift - orv(K.sink, 0) * k + off[2], a.pos[3] + off[3] })
    a.J = s.J; a.F = s.F; a.fwd = fl
    return s
end
F.place = place

-- ---------------------------------------------------------------- who comes past, and when (L814-L870)
local function along(s, f)
    return f(Course.at(s + 40, pc2)) and f(Course.at(s + 90, pc2)) and f(Course.at(s + 150, pc2))
end
F.along = along
local function shuffle(a)
    for i = #a - 1, 1, -1 do
        local j = floor(rnd() * (i + 1))
        a[i + 1], a[j + 1] = a[j + 1], a[i + 1]
    end
    return a
end
local function keys() return { table.unpack(F.EVK) } end

-- start over: a new mountain, or a new run down this one (keep: animals stood somewhere by a test stay)
function F.reset(keep)
    local copy = { table.unpack(F.live) }
    for i = 1, #copy do local a = copy[i]; if not (keep and a.frozen) then drop(a) end end
    if Deer.herd then
        local h = {}
        for _, a in ipairs(Deer.herd) do if keep and a.frozen then h[#h + 1] = a end end
        Deer.herd = h
    end
    F.ev = nil; F.want = nil; F.deck = {}; F.tryT = 0
    F.next = G.runT + lerp(F.first[1], F.first[2], rnd())
    F._segs = Course.segs; F._runT = G.runT
end

local function begin(id)
    local e = EV[id]
    if not e then return false end
    local ev = { id = id, t = 0, leave = false, actors = {} }
    if e.begin(ev) == false then return false end
    F.ev = ev; F.last = id; F.count[id] = (F.count[id] or 0) + 1
    return true
end

-- send one past now (a kind by its id, or any). Whoever is here is hurried on its way first
function F.spawn(id)
    if not F.enabled or not Deer.enabled then return false end
    if not id or not EV[id] then
        local ks = keys()
        id = ks[min(#ks - 1, floor(rnd() * #ks)) + 1]
    end
    F.want = id
    if F.ev then F.ev.leave = true end
    return true
end

local function herdMoving()
    for _, a in ipairs(Deer.herd) do if not a.frozen then return true end end
    return false
end

--- The scheduler and every animal but the deer (whose herd step runs first, Deer.herdStep). dt, t: game time.
function F.update(dt, t)
    if Course.segs ~= F._segs then F.reset() elseif G.runT < F._runT - 1e-6 then F.reset(true) end
    F._runT = G.runT
    local S = G.s
    local sS = -S.p[3]
    local on = F.enabled and Deer.enabled
    local ev = F.ev
    if ev then
        ev.t = ev.t + dt
        if not on then ev.leave = true end
        if ev.leave and F.want then
            ev.goT = (ev.goT or 0) + dt
            -- (sent on its way because another has been asked for: it does not keep the other waiting)
            if ev.goT > 1.2 then for _, a in ipairs(ev.actors) do a.fadeT = 0 end end
        end
        if ev.id == "deer" then
            if ev.leave then Deer.leave() end
            if not herdMoving() then F.ev = nil end
        else
            local any = false
            for _, a in ipairs(ev.actors) do if not a.gone then any = true; break end end
            if not any then F.ev = nil end
        end
    end
    -- (deer sent straight through their own old door, Deer.spawn(): a meeting like any other)
    if not F.ev and Deer.herd and herdMoving() then
        F.ev = { id = "deer", t = 0, leave = false, actors = {} }
        F.last = "deer"; F.count.deer = (F.count.deer or 0) + 1
        F.next = max(F.next, G.runT + F.gap[1])
    end
    local copy = { table.unpack(F.live) }
    for i = 1, #copy do
        local a = copy[i]
        if a.frozen then
            place(a)
        else
            a.t = a.t + dt
            a.step(a, dt, t, a.ev)
            if a.fadeT > a.fade then a.fade = min(a.fadeT, a.fade + dt / 0.55) else a.fade = max(a.fadeT, a.fade - dt / 0.55) end
            if a.fadeT <= 0 and a.fade <= 0 then a.gone = true; drop(a) else place(a) end
        end
    end
    if not F.ev then
        if F.want then
            local id = F.want
            F.want = nil
            begin(id)
        elseif on and G.mode == "run" and G.runT > F.next and S.speed > 6 then
            F.tryT = F.tryT - dt
            if F.tryT <= 0 then
                F.tryT = 0.4
                if #F.deck == 0 then F.deck = shuffle(keys()) end
                local deck = F.deck
                for i = 1, #deck do
                    local id = deck[i]
                    if EV[id].ok(sS) then
                        table.remove(deck, i)
                        if begin(id) then F.next = G.runT + lerp(F.gap[1], F.gap[2], rnd()) end
                        break
                    end
                end
                -- none of those still to come belongs on this part of the mountain: after a while the others are dealt
                -- in behind them
                if not F.ev and G.runT > F.next + 25 then
                    local rest = {}
                    for _, k in ipairs(F.EVK) do
                        local inDeck = false
                        for _, d in ipairs(F.deck) do if d == k then inDeck = true; break end end
                        if not inDeck and k ~= F.last then rest[#rest + 1] = k end
                    end
                    shuffle(rest)
                    if #rest > 0 then
                        local nd = { table.unpack(F.deck) }
                        for _, k in ipairs(rest) do nd[#nd + 1] = k end
                        F.deck = nd
                    end
                    F.next = G.runT - 24
                end
            end
        end
    end
end

EV.deer = {
    ok = function(s) return Deer.room(s) end,
    begin = function() Deer.spawn(); return #Deer.herd > 0 end,
}

-- ---------------------------------------------------------------- what every animal on the ground does each step
-- where it is on the hill (how far along and across the run), the snow under it, and which way it faces: the way it is
-- going, turned to at the rate a body can turn, leaning into it (L872-L888)
function F.onGround(a, dt, c, turnRate, leanK, leanMax)
    local x = c.cx + a.off + a.dodge
    local z = -a.s
    if a.trees and a.trees ~= 0 then
        Course.nearTree(x, z, tn)
        local push = (tn.ok and tn.d < a.trees) and (x >= tn.x and 1 or -1) * (a.trees - tn.d) * 1.3 or 0
        a.dodge = damp(a.dodge, push, push ~= 0 and 8 or 1.5, dt)
        x = c.cx + a.off + a.dodge
    end
    local y = Course.height(x, z, 0.5)
    local px, pz = a.pos[1], a.pos[3]
    a.pos[1] = x; a.pos[2] = y; a.pos[3] = z
    if a.init and dt > 0 then
        local vx, vz = (x - px) / dt, (z - pz) / dt
        local sp = hyp2(vx, vz)
        if sp > 0.6 then
            local yawT = atan(vx, -vz)
            local dy = atan(sin(yawT - a.yaw), cos(yawT - a.yaw))
            a.lean = damp(a.lean, clamp(-dy * leanK, -leanMax, leanMax), 5, dt)
            a.yaw = a.yaw + dy * (1 - exp(-turnRate * dt))
        else
            a.lean = damp(a.lean, 0, 5, dt)
        end
    end
    a.init = true
    -- the body follows the fall of the ground along its own length, and only a little of the tilt across it
    local nx, ny, nz = Course.normal(x, z, 0.8)
    local fx, fz = sin(a.yaw), -cos(a.yaw)
    local nf = (nx * fx + nz * fz) * a.tilt
    local nr = (-nx * fz + nz * fx) * a.tilt * 0.35
    a.nrm = V.norm({ fx * nf - fz * nr, ny, fz * nf + fx * nr })
end

-- a pose is never switched: what the animal is doing now is chased by what it was doing, fast once it has caught up
function F.chase(a, P, dt, rate)
    local r = orv(rate, nil) or lerp(11, 80, smooth(0, 0.4, a.ts))
    return Q.mixPose(a.pose, a.pose, P, 1 - exp(-r * dt))
end
function F.toWorld(a, p) return V.tp(a.R, p) end
function F.crossed(p0, p1, p) return (p0 < p and p1 >= p) or (p0 > p1 and (p > p0 or p <= p1)) end
-- (how far to the animal's right the skier is, as an angle from where it faces)
function F.bearing(a, S)
    local dx, dz = S.p[1] - a.pos[1], S.p[3] - a.pos[3]
    local c, s = cos(a.yaw), sin(a.yaw)
    return atan(dx * c + dz * s, dx * s - dz * c)
end
-- the motion blur's "keep this sharp" sphere (Post.riders): the first free slot
function F.rider(a, h, r)
    for _, q in ipairs(IO.riders) do
        if q[4] == 0 then q[1] = a.pos[1]; q[2] = a.pos[2] + h; q[3] = a.pos[3]; q[4] = r; return end
    end
end
--- the side of the skier a point is on (the hoof sound's pan): sign(...) || 1
function F.sideOf(w0, S)
    local sd = sign((w0[1] - S.p[1]) * S.r[1] + (w0[3] - S.p[3]) * S.r[3])
    return sd ~= 0 and sd or 1
end

-- a standing animal has each foot on the snow under that foot, and its body let down as far as the lowest asks
local _w4 = { 0, 0, 0, 0 }
function F.plantFeet(a, P)
    if not a.R then return end
    local S = a.K.Q.S
    local lo = 0
    for i = 0, 3 do
        local r = i < 2 and S.FF or S.HF
        local w = F.toWorld(a, { ((i & 1) ~= 0 and 1 or -1) * r[1], 0, r[3] - P.lg[i * 5 + 1] })
        _w4[i + 1] = clamp((Course.height(w[1], w[3], 0.5) - w[2]) / a.scale, -0.16, 0.24)
        lo = min(lo, _w4[i + 1])
    end
    P.my = P.my + lo
    for i = 0, 3 do P.lg[i * 5 + 2] = P.lg[i * 5 + 2] + _w4[i + 1] end
end

-- ---------------------------------------------------------------- the kinds
require("figures.Fauna.Hare")(F)
require("figures.Fauna.Fox")(F)
require("figures.Fauna.Ibex")(F)
for _, id in ipairs({ "hare", "fox", "ibex" }) do
    local K = F.sp[id]
    K.solve = K.Q.solve; K.mid = K.Q.S.MID
end
require("figures.Fauna.Eagle")(F)

-- tests: stand one somewhere in a given pose. o: { pos, yaw, anim, up, ph, v, run, flat, scale, ... } (L1146-L1157)
function F.pose(i, id, o)
    o = o or {}
    local K = F.sp[id]
    local a
    for _, q in ipairs(F.live) do if q.test == i then a = q; break end end
    if a and a.K ~= K then drop(a); a = nil end
    if not a then a = F.actor(K, { test = i, frozen = true, fade = 1 }) end
    for k, v in pairs(o) do a[k] = v end
    a.frozen = true
    if o.pos and o.ground ~= false then a.pos[2] = Course.height(a.pos[1], a.pos[3], 0.5) end
    if not o.flat then
        local nx, ny, nz = Course.normal(a.pos[1], a.pos[3], 0.6)
        a.nrm = V.norm({ nx * a.tilt, ny, nz * a.tilt })
    else
        a.nrm = { 0.0, 1.0, 0.0 }
    end
    K.anim(a.pose, o)
    place(a)
    return a
end

return F
