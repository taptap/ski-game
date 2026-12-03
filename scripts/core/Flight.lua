-- The flight: what a jump is going to be, worked out as the skis leave the snow (and a little before): how long in
-- the air, what to do with it, how slow the clock runs. Port of Cold Smoke's src/07_game.js L661-L1044 (airLeft,
-- scanLip, the trick shapes and tables for skis and board, pickTrick / planFor / startTrick, updateFlight with its
-- smoothing and the slow motion). Installs G.updateFlight(dt, n) and G.trickSeed(n) on the Game table and fills
-- G.flight (the same table Game.lua created; its identity never changes).
--
-- Only the Variants defaults players see are ported (docs/port/01-gameplay-core.md Appendix A): solver b (a spin
-- is thrown on the snow: fl.pre), spin b (every jump may turn), land b, mo4 a. The 'ride' setting stays live
-- (G.ride == 'b': the board's own trick list and shapes). LabRide (08i) is not ported: pickTrick never defers to it.
--
-- JS truthiness: every `if (x)` on a number of the original is written as an explicit test here (0 is true in
-- Lua). Trick randomness: unseeded in the original (Math.random); here seeded from the clock, G.trickSeed(n)
-- reseeds it (replays). The candidate tricks are walked in the original's object-key order (integer-like keys
-- first, ascending, then insertion order), so a seeded run picks the same tricks as the original would.
--
-- Coordinates are the original's (x right, y up, downhill = -z); vectors are 1-based arrays {x, y, z}.

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")

local exp, sqrt, abs, min, max, floor, ceil = math.exp, math.sqrt, math.abs, math.min, math.max, math.floor, math.ceil
local sin = math.sin
local clamp, sat, lerp, smooth, damp, sign = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp, MU.sign
local isnan = MU.isnan      -- (exact: this VM's `x ~= x` and NaN comparisons are not IEEE, docs/port/verify-nan.md)
local PI, TAU = math.pi, math.pi * 2

local F = {}

-- ---------------------------------------------------------------- the physics' numbers this part reads (07_game.js L189, L208)
local GRAV, E_MAX, E_MIN, MOG_K, LEG_V, LEG_AIR, H, POP_T = 9.81, 0.22, -0.30, 0.45, 4, 0.18, 1 / 120, 0.14
-- (how fast a leg can be straightened, and how far the legs are reached out for a landing. The legs that are drawn
-- move no faster than 3.4 m/s, folding or straightening)
local V_LEG, L_AIR = min(LEG_V, 3.4), LEG_AIR
-- (mo4 b's numbers, still read by the default land b path in Pose.lua)
local L_R, ABS, AB_DEC, FOLD_MIN = 0.045, 0.22, 25, -0.25
F.GRAV, F.E_MAX, F.E_MIN, F.MOG_K, F.LEG_V, F.LEG_AIR, F.H, F.POP_T = GRAV, E_MAX, E_MIN, MOG_K, LEG_V, LEG_AIR, H, POP_T
F.V_LEG, F.L_AIR, F.L_R, F.ABS, F.AB_DEC, F.FOLD_MIN = V_LEG, L_AIR, L_R, ABS, AB_DEC, FOLD_MIN

-- ---------------------------------------------------------------- small helpers (07_game.js L678-L694)

-- (o[k .. "V"] / o[k .. "P"] without building a string on every call)
local KV = setmetatable({}, { __index = function(t, k) local v = k .. "V"; t[k] = v; return v end })
local KP = setmetatable({}, { __index = function(t, k) local v = k .. "P"; t[k] = v; return v end })
F.KV = KV

--- A critically damped spring stepped exactly (stable whatever the frame time): o[k] follows `to` at rate w,
--- o[k .. "V"] is its rate. Returns the new o[k].
---@param o table
---@param k string
---@param to number
---@param w number
---@param dt number
---@return number
local function spring(o, k, to, w, dt)
    local kv = KV[k]
    local x = (o[k] or 0) - to
    local v = o[kv] or 0
    local e = exp(-w * dt)
    local b = (v + w * x) * dt
    local r = to + (x + b) * e
    o[k] = r
    o[kv] = (v - w * b) * e
    return r
end
F.spring = spring

--- Up between a and b, held, down between c and d.
local function bell(a, b, c, d, x) return smooth(a, b, x) * (1 - smooth(c, d, x)) end
F.bell = bell
--- Soft max / min with a rounded corner of size r.
function F.smax(a, b, r) return 0.5 * (a + b + sqrt((a - b) * (a - b) + r * r)) end
function F.smin(a, b, r) return 0.5 * (a + b - sqrt((a - b) * (a - b) + r * r)) end
--- The greater of two with a corner that ends: more than r apart, the lesser has no say at all.
function F.cmax(a, b, r)
    local h = max(r - abs(a - b), 0)
    return max(a, b) + h * h / (4 * r)
end

--- A turn of the body: from rest, a steady rate, slowing as the skier opens up for the landing (0..1 over u 0..1).
---@param u number
---@param a number|nil
---@param d number|nil
local function turn(u, a, d)
    a = a or 0.14
    d = d or 0.24
    local vc = 1 / (1 - a / 2 - d / 2)
    if u <= 0 then return 0 elseif u >= 1 then return 1 end
    if u < a then return vc * u * u / (2 * a) end
    if u < 1 - d then return vc * (u - a / 2) end
    return 1 - vc * (1 - u) * (1 - u) / (2 * d)
end
F.turn = turn

--- A line that rides on the snow g and has weight (o[k], its rate o[k .. "V"]): up with rising snow at once, down
--- after falling snow like a thing dropped (never faster than lim m/s past vRef), braked onto the snow near it.
---@param o table
---@param k string
---@param g number
---@param vRef number
---@param w number
---@param dt number
---@param lim number|nil
function F.weighted(o, k, g, vRef, w, dt, lim)
    lim = lim or 6
    local kV, kP = KV[k], KP[k]
    local gR = clamp((g - o[kP]) / dt, -40, 40)
    local gap = o[k] - g
    local near = smooth(1, 0.1, gap) * smooth(-0.3, 0.3, gR - o[kV])
    o[kP] = g
    o[kV] = o[kV] + lerp(-w * w * gap + 2 * w * (clamp(gR, vRef - lim, vRef + lim) - o[kV]), -144 * gap + 24 * (gR - o[kV]), near) * dt
    o[k] = o[k] + o[kV] * dt
    if o[k] <= g then
        o[k] = g
        o[kV] = max(o[kV], gR)
    end
end

-- JS truthiness of a number / boolean / nil (0, NaN, nil and false are false)
local function T(x) return x ~= nil and x ~= false and x ~= 0 and not isnan(x) end
F.truthy = T

-- (the variants this part reads, fixed to their defaults; 'ride' is the player's setting)
local SOLV = true                                   -- Variants 'solver' b
local SPIN_OPEN = true                              -- Variants 'spin' b
local function BRD() return G.ride == "b" end
F.SOLV = SOLV

-- ---------------------------------------------------------------- state
local fl = G.flight

--- How far the physics has the legs folded (below 0) or reached out (above), in metres: its skis are at p.y - leg.
---@param S table
local function legP(S)
    if S.leg ~= nil then return S.leg end
    if T(S.contact) then return min(S.e, E_MAX) end
    return E_MAX
end
F.legP = legP

--- S.mogKe || MOG_K: how much of a mogul the body is told about
local function mogKe(S)
    local m = S.mogKe
    if m == nil or m == 0 or isnan(m) then return MOG_K end
    return m
end
F.mogKe = mogKe

-- ---------------------------------------------------------------- forecasts (L696-L727)

--- The rest of a flight: the body's path marched forward over the snow a thirtieth of a second at a time under the
--- acceleration a it has been seen to have. Returns the seconds until the legs meet the snow again (0: they never
--- really leave it). Sets Course.mogK while it runs and puts it back to 1.
---@param a number[]
local function airLeft(x, y, z, vx, vy, vz, a, maxT, leg)
    local h = 1 / 30
    local S = G.s
    local height = Course.height
    Course.mogK = mogKe(S)
    local ax, ay, az = a[1], a[2], a[3]
    local g0 = height(x, z, 0.5)
    local e0 = y - g0 - leg
    local left = e0 > 0.02
    local t, out = 0, maxT
    while t < maxT do
        x = x + (vx + 0.5 * ax * h) * h; y = y + (vy + 0.5 * ay * h) * h; z = z + (vz + 0.5 * az * h) * h
        vx = vx + ax * h; vy = vy + ay * h; vz = vz + az * h; t = t + h
        local g = height(x, z, 0.5)
        -- (on the way down from any real height the legs are reached out for the landing, as the physics has them do)
        if leg > L_AIR or (vy * h < g - g0 and y - g - leg > 0.25) then leg = leg + clamp((L_AIR - leg) * 6, -2, 2) * h end
        local e = y - g - leg
        if e > 0.02 then
            left = true
        elseif left and e <= 0 then
            out = t - h + h * sat(e0 / (e0 - e)); break
        elseif not left and t > 0.3 then
            out = 0; break
        end
        e0 = e; g0 = g
    end
    Course.mogK = 1
    return out
end
F.airLeft = airLeft

local _la = { 0, 0, 0 }

--- A lip ahead? The snow along the line being skied, sampled every twentieth of a second for the next half second:
--- where it falls away faster than a body can fall, the skis are about to leave it. fl.lipT = seconds until then,
--- fl.lipAir = the flight it promises.
---@param P number[]
---@param v number[]
---@param vh number
local function scanLip(P, v, vh)
    local S = G.s
    local height = Course.height
    local dx, dz = v[1] / vh, v[3] / vh
    local st = vh * 0.05
    local px, pz = P[1], P[3]
    Course.mogK = mogKe(S)
    local g0, g1 = height(px, pz, 0.5), height(px + dx * st, pz + dz * st, 0.5)
    local j, hit = 1, false
    while j <= 9 do
        local s2 = st * (j + 1)
        local g2 = height(px + dx * s2, pz + dz * s2, 0.5)
        if g2 - 2 * g1 + g0 < -1.15 * GRAV * 0.0025 then hit = true; break end
        g0 = g1; g1 = g2
        j = j + 1
    end
    if not hit then Course.mogK = 1; return end
    -- (where exactly, to a hand's breadth: the point past which the snow drops below the line it was keeping)
    local lo = st * j
    local hi = lo + st
    local sl = (g1 - g0) / st
    for _ = 0, 3 do
        local m = 0.5 * (lo + hi)
        if g1 + sl * (m - st * j) - height(px + dx * m, pz + dz * m, 0.5) > 0.03 then hi = m else lo = m end
    end
    Course.mogK = 1
    local s = 0.5 * (lo + hi)
    local lx, lz = px + dx * s, pz + dz * s
    local lip = fl.lip
    if fl.lipAge > 0.3 or MU.hypot(lx - lip[1], lz - lip[2]) > 2.5 then      -- a lip not seen before
        lip[1] = lx; lip[2] = lz
        local c = 0.0036 * vh
        _la[1] = -c * v[1]; _la[2] = -GRAV; _la[3] = -c * v[3]
        local e = clamp(S.e, -0.1, 0.1)
        fl.lipAir = airLeft(lx, g1 + sl * (s - st * j) + e, lz, v[1], sl * vh, v[3], _la, 4, S.leg ~= nil and e or E_MAX)
    end
    fl.lipT = ((lip[1] - px) * dx + (lip[2] - pz) * dz) / vh
    fl.lipAge = 0
end
F.scanLip = scanLip

-- ---------------------------------------------------------------- trick shapes (L729-L813)
-- Each is a shape the body takes and holds (legs, arms, skis) and perhaps a turn of the whole figure, laid out over
-- phase u = 0..1 of the usable air: set, into it, hold, spot the landing, open up. d = the side it goes to (-1 left,
-- +1 right). q: own = how much of the body the trick has taken over, c = knees up (the crouch it wants), yaw / flip
-- = turns of the whole figure (rad), dip = a sink on the snow, a* / b* = left / right hand offsets, the rest are
-- pose parameters to add.

local Q_KEYS = { "own", "c", "tuck", "sep", "head", "st", "lead", "lL", "lR", "pL", "pR", "gL", "gR", "rL", "rR", "air", "fore",
    "yaw", "flip", "roll", "dip", "ax", "ay", "az", "bx", "by", "bz", "gk", "gA" }
local function clearQ(q)
    for i = 1, #Q_KEYS do q[Q_KEYS[i]] = 0 end
    return q
end
F.clearQ = clearQ

local function hands(q, out, y, z, k)
    q.ax = q.ax - out * k; q.ay = q.ay + y * k; q.az = q.az + z * k
    q.bx = q.bx + out * k; q.by = q.by + y * k; q.bz = q.bz + z * k
end
local function hand(q, side, out, y, z, k)
    if side < 0 then
        q.ax = q.ax - out * k; q.ay = q.ay + y * k; q.az = q.az + z * k
    else
        q.bx = q.bx + out * k; q.by = q.by + y * k; q.bz = q.bz + z * k
    end
end

-- a hand on the ski (kind: 1 safety, 2 mute cross-ski, 3 tail, 4 nose/tip, 5 truckdriver both hands), knees drawn up
-- to meet it, free arm out for balance
local function grabShape(q, u, d, a, b, kind)
    kind = kind or 1
    local g = bell(a, a + 0.14, b - 0.14, b, u) * (fl.rem ~= nil and smooth(0.1, 0.25, fl.rem) or 1)
    local kn = bell(a - 0.14, a + 0.08, b - 0.06, b + 0.12, u)
    q.gk = kind
    if kind == 5 then
        q.gL = g; q.gR = g; q.lL = 0.12 * kn; q.lR = 0.12 * kn; q.pL = 0.28 * kn; q.pR = 0.28 * kn; q.st = q.st - 0.06 * kn
    else
        local pG = kind == 3 and -0.38 or kind == 4 and 0.44 or 0.30
        local pO = kind == 3 and 0.18 or -0.12
        if d < 0 then q.gL = g; q.lL = 0.12 * kn; q.pL = pG * kn; q.pR = pO * kn
        else q.gR = g; q.lR = 0.12 * kn; q.pR = pG * kn; q.pL = pO * kn end
        if kind == 2 then q.rL = 0.14 * kn; q.rR = -0.14 * kn; q.lead = d * 0.10 * kn end
        q.st = q.st - 0.05 * kn
        hand(q, -d, 0.22, 0.22, 0.06, kn)
    end
    q.c = max(q.c, 0.93); q.own = max(q.own, kn); q.tuck = max(q.tuck, 0.3 * kn)
end

-- (the least air a spin is done in, as a share of its own least (TRICKS, below): and the slowest it may be hurried to)
local SPIN_U = 0.85
local PIVOT_T = 1.15      -- seconds the pivot back from switch takes on the snow
local TRICKS, TRICKS_B    -- (below)
local function TRK() return BRD() and TRICKS_B or TRICKS end
local function firstId(id)
    local p = id:find("+", 1, true)
    return p and id:sub(1, p - 1) or id
end
local function spinMin(tr)
    local id = firstId(tostring(tr.id))
    local e = TRK()[id] or TRICKS[id]
    return e and e[1] or 0.5
end

-- a spin of n half turns about the body's own axis (base: half turns already made, i.e. starting from switch)
local function spinShape(q, u, d, n, base, c)
    -- (new solver, fl.pre: the turn was thrown on the snow, shoulders first. The skis leave already turning at the rate
    -- they keep, and the shoulders, ahead by the throw, are caught up by the hips through the first half)
    local th = T(fl.pre) and base == 0
    local a = (base + n * (th and turn(u, 0.12) or turn(u))) * PI
    local b = bell(0.02, 0.2, 0.7, 0.95, u)
    q.yaw = d * a; q.c = c; q.own = b; q.tuck = 0.12 * b
    q.sep = d * 0.38 * (th and (1 - smooth(0.28, 0.55, u)) or bell(0, 0.18, 0.28, 0.55, u))
    -- (the head leads the turn and finds the landing before the body comes round to it; landed switch, it looks back
    -- down the hill. new solver: at most 0.7 rad)
    q.head = d * min(ceil((base + n) / 2) * TAU - a, SOLV and 0.7 or 1.15)
        * (base ~= 0 and 1 or th and max(smooth(0, 0.12, u), 0.43) or smooth(0, 0.12, u))
end

local SHAPES = {}
-- skis and hips twisted off to one side under shoulders that keep facing down the hill, and back
SHAPES.shifty = function(q, u, d, tr)
    local b = bell(0.03, 0.36, 0.54, 0.94, u)
    q.yaw = d * tr.amp * b; q.sep = -0.92 * q.yaw; q.c = 0.5; q.own = bell(0, 0.2, 0.72, 1, u); q.air = 0.5 * b
end
-- the same, one way and then the other
SHAPES.twist = function(q, u, d, tr)
    local e = bell(0, 0.14, 0.86, 1, u)
    q.yaw = d * tr.amp * 0.9 * sin(TAU * u) * e; q.sep = -0.92 * q.yaw; q.c = 0.45; q.own = bell(0, 0.15, 0.8, 1, u); q.air = 0.45 * e
end
-- knees to the chest, hands on the shins
SHAPES.tuck = function(q, u)
    local b = bell(0.04, 0.34, 0.58, 0.93, u)
    q.c = 0.97; q.own = b; q.tuck = 0.3 * b; q.st = -0.06 * b; hands(q, -0.05, -0.16, -0.03, b)
end
-- legs and arms flung wide: an X against the sky
SHAPES.spread = function(q, u)
    local b = bell(0.05, 0.3, 0.6, 0.93, u)
    q.c = 0.03; q.own = b; q.st = 0.7 * b; q.air = b; q.fore = 0.25 * b; hands(q, 0.10, 0.26, 0.04, b)
end
-- the spread eagle: legs straight and flung apart in a wide V, each ski rolled up on its outer edge, chest up, arms
-- out and high; the legs drawn back together well before the snow (never chosen with the new solver)
SHAPES.eagle = function(q, u)
    local b = bell(0.06, 0.32, 0.56, 0.80, u)
    q.c = 0.02; q.own = bell(0, 0.22, 0.78, 0.97, u); q.st = 1.05 * b; q.lL = 0.06 * b; q.lR = 0.06 * b; q.rL = -0.62 * b; q.rR = 0.62 * b
    q.pL = 0.14 * b; q.pR = 0.14 * b; q.air = b; q.fore = -0.15 * b; hands(q, 0.24, 0.30, 0.10, b)
end
-- a stride in the air: one ski forward with its tip up, the other back with its tip down, arms opposite
SHAPES.daffy = function(q, u, d)
    local b = bell(0.05, 0.3, 0.6, 0.93, u)
    q.lead = d * 0.40 * b; q.c = 0.12; q.own = b; q.air = 0.3 * b
    if d > 0 then q.pR = 0.55 * b; q.pL = -0.7 * b; q.lL = 0.07 * b else q.pL = 0.55 * b; q.pR = -0.7 * b; q.lR = 0.07 * b end
    hand(q, -d, 0, 0.04, -0.18, b); hand(q, d, 0.04, 0, 0.2, b)
end
-- knees bent back until the tails of the skis reach for the shoulders, back arched, arms up
SHAPES.scratch = function(q, u)
    local b = bell(0.06, 0.32, 0.58, 0.92, u)
    q.pL = -0.8 * b; q.pR = -0.8 * b; q.c = 0.55; q.own = b; q.fore = 0.6 * b; q.air = 0.65 * b; hands(q, 0.06, 0.2, 0.12, b)
end
SHAPES.grab = function(q, u, d) grabShape(q, u, d, 0.18, 0.82, 1) end
SHAPES.mute = function(q, u, d) grabShape(q, u, d, 0.16, 0.84, 2) end
SHAPES.tail = function(q, u, d) grabShape(q, u, d, 0.16, 0.84, 3) end
SHAPES.nose = function(q, u, d) grabShape(q, u, d, 0.16, 0.84, 4) end
SHAPES.truck = function(q, u, d) grabShape(q, u, d, 0.16, 0.84, 5) end
SHAPES.japan = function(q, u, d) grabShape(q, u, d, 0.16, 0.84, 2); q.roll = d * 0.24 * bell(0.14, 0.34, 0.66, 0.86, u) end
SHAPES["180"] = function(q, u, d, tr) spinShape(q, u, d, 1, tr.base or 0, 0.5) end
SHAPES["360"] = function(q, u, d) spinShape(q, u, d, 2, 0, 0.68) end
SHAPES["540"] = function(q, u, d) spinShape(q, u, d, 3, 0, 0.8); grabShape(q, u, d, 0.24, 0.76, 1) end
SHAPES["720"] = function(q, u, d) spinShape(q, u, d, 4, 0, 0.84); grabShape(q, u, d, 0.22, 0.78, 2) end
SHAPES["360grab"] = function(q, u, d) spinShape(q, u, d, 2, 0, 0.7); grabShape(q, u, d, 0.24, 0.76, 2) end
-- backward & forward somersaults with smooth flip easing, plus off-axis freeski misty/rodeo/cork
SHAPES.flip = function(q, u)
    local b = bell(0.06, 0.28, 0.66, 0.93, u)
    q.flip = TAU * turn(u, 0.24, 0.24); q.c = 0.92; q.own = bell(0.02, 0.22, 0.7, 0.95, u); q.tuck = 0.3 * b; hands(q, -0.04, -0.14, -0.03, b)
end
SHAPES.front = function(q, u, d)
    local b = bell(0.06, 0.28, 0.66, 0.93, u)
    q.flip = -TAU * turn(u, 0.24, 0.24); q.c = 0.92; q.own = bell(0.02, 0.22, 0.7, 0.95, u); q.tuck = 0.3 * b; grabShape(q, u, d, 0.24, 0.76, 1)
end
SHAPES.flipgrab = function(q, u, d)
    SHAPES.flip(q, u); q.ax = 0; q.ay = 0; q.az = 0; q.bx = 0; q.by = 0; q.bz = 0; grabShape(q, u, d, 0.22, 0.78, 3)
end
SHAPES.misty540 = function(q, u, d)
    spinShape(q, u, d, 3, 0, 0.88); q.flip = -TAU * turn(u, 0.24, 0.24); q.roll = d * 0.42 * sin(PI * u); grabShape(q, u, d, 0.20, 0.80, 2)
end
SHAPES.rodeo540 = function(q, u, d)
    spinShape(q, u, d, 3, 0, 0.88); q.flip = TAU * turn(u, 0.24, 0.24); q.roll = -d * 0.46 * sin(PI * u); grabShape(q, u, d, 0.20, 0.80, 1)
end
SHAPES.cork720 = function(q, u, d)
    spinShape(q, u, d, 4, 0, 0.90); q.flip = -0.56 * PI * sin(PI * u); q.roll = d * 0.50 * sin(PI * u); grabShape(q, u, d, 0.18, 0.82, 2)
end
SHAPES.cork900 = function(q, u, d)
    spinShape(q, u, d, 5, 0, 0.92); q.flip = -0.62 * PI * sin(PI * u); q.roll = d * 0.54 * sin(PI * u); grabShape(q, u, d, 0.18, 0.82, 3)
end
-- (riding switch after a half turn: a pivot on the snow brings the skier round to face the hill again, PIVOT_T long:
-- a sink with shoulders and head going round first, the skis brought round under the body, a sink to take the bite)
SHAPES.pivot = function(q, u, d)
    local a = (1 + smooth(0.2, 0.84, u)) * PI
    local b = bell(0.02, 0.2, 0.7, 0.95, u)
    q.yaw = d * a; q.c = 0.3; q.own = b; q.tuck = 0.12 * b; q.sep = d * 0.38 * bell(0, 0.2, 0.34, 0.62, u)
    q.head = d * min(TAU - a, SOLV and 0.7 or 1.15)
    q.dip = 0.2 * bell(0, 0.2, 0.24, 0.46, u) - 0.05 * bell(0.26, 0.44, 0.56, 0.74, u) + 0.16 * bell(0.66, 0.84, 0.86, 1, u)
end
F.SHAPES = SHAPES

-- the least usable air each needs (s), how often it is chosen, how much spare air it bears, min takeoff speed (m/s)
TRICKS = {
    ["180"] = { 0.50, 1.8, 0.26, 8 }, ["360"] = { 0.68, 3.6, 0.42, 11 }, ["540"] = { 0.96, 2.8, 0.68, 14 }, ["720"] = { 1.18, 3.2, 0.88, 16 },
    ["360grab"] = { 0.84, 3.4, 0.70, 12 },
    shifty = { 0.34, 2.8, 0.22, 0 }, tuck = { 0.34, 1.6, 0.18, 0 }, spread = { 0.42, 2.0, 0.22, 0 }, daffy = { 0.50, 2.2, 0.24, 0 },
    scratch = { 0.50, 1.4, 0.22, 0 }, twist = { 0.64, 1.6, 0.26, 0 }, eagle = { 0.72, 2.4, 0.42, 0 },
    grab = { 0.56, 2.2, 0.28, 0 }, mute = { 0.56, 2.8, 0.32, 0 }, tail = { 0.58, 2.6, 0.32, 0 }, nose = { 0.58, 2.2, 0.30, 0 },
    truck = { 0.62, 2.6, 0.36, 0 }, japan = { 0.62, 2.4, 0.36, 0 },
    flip = { 0.98, 2.6, 0.68, 14 }, front = { 1.02, 2.2, 0.68, 14 }, flipgrab = { 1.12, 2.8, 0.88, 15 },
    misty540 = { 1.14, 3.2, 0.85, 16 }, rodeo540 = { 1.14, 3.4, 0.85, 16 }, cork720 = { 1.26, 3.8, 1.0, 18 }, cork900 = { 1.46, 4.0, 1.2, 21 },
}
-- (JS object-key order of TRICKS: integer-like keys first, ascending, then the rest as written)
local TRICK_ORDER = { "180", "360", "540", "720", "360grab", "shifty", "tuck", "spread", "daffy", "scratch", "twist", "eagle",
    "grab", "mute", "tail", "nose", "truck", "japan", "flip", "front", "flipgrab", "misty540", "rodeo540", "cork720", "cork900" }
local PAIRS = { "shifty", "tuck", "spread", "daffy", "scratch", "grab", "mute", "tail", "nose" }
F.TRICKS, F.TRICK_ORDER = TRICKS, TRICK_ORDER
G.tricks = TRICK_ORDER      -- (Object.keys(TRICKS))

-- ---------------------------------------------------------------- the board's tricks (L824-L862)
-- Small and tight in the air, knees drawn up, one hand on the board, held, the other out; spins and flips grabbed.
-- q.gk = which grab (08a_board.js GRB); regular stance, the left hand is the front one.
local GK = { indy = 1, mute = 2, melon = 3, method = 4, stalefish = 5, nose = 6, tail = 7, japan = 8 }
local GFRONT = { mute = true, melon = true, method = true, nose = true, japan = true }
local GSPIN = { "indy", "mute", "melon", "method", "stalefish", "nose", "tail", "japan" }
local function grabB(q, u, kind, a, b)
    local g = bell(a, a + 0.14, b - 0.14, b, u) * (fl.rem ~= nil and smooth(0.1, 0.25, fl.rem) or 1)
    local kn = bell(a - 0.14, a + 0.08, b - 0.06, b + 0.12, u)
    local fr = GFRONT[kind] == true
    if fr then q.gL = g else q.gR = g end
    q.gk = GK[kind] or 1
    q.gA = max(q.gA or 0, kn)      -- (gA: the legs drawn up ahead of the hand: 08a_board.js folds the knees on it)
    q.c = max(q.c, 0.95); q.own = max(q.own, kn); q.tuck = max(q.tuck, 0.3 * kn)
    hand(q, fr and 1 or -1, 0.22, 0.24, 0.04, kn)      -- (the free arm out for balance)
end
local function flipB(q, u, sg)
    local b = bell(0.05, 0.28, 0.68, 0.94, u)
    q.flip = sg * TAU * turn(u, 0.25, 0.25); q.c = 0.94; q.own = max(q.own, bell(0.02, 0.24, 0.72, 0.96, u)); q.tuck = max(q.tuck, 0.28 * b)
end
local SHAPES_B = {}
SHAPES_B.indy = function(q, u) grabB(q, u, "indy", 0.12, 0.86) end
SHAPES_B.mute = function(q, u) grabB(q, u, "mute", 0.12, 0.86) end
SHAPES_B.melon = function(q, u) grabB(q, u, "melon", 0.12, 0.86) end
SHAPES_B.method = function(q, u) grabB(q, u, "method", 0.12, 0.86); q.roll = -0.26 * bell(0.14, 0.34, 0.66, 0.86, u) end
SHAPES_B.japan = function(q, u) grabB(q, u, "japan", 0.12, 0.86); q.roll = 0.24 * bell(0.14, 0.34, 0.66, 0.86, u) end
SHAPES_B.stalefish = function(q, u) grabB(q, u, "stalefish", 0.12, 0.86) end
SHAPES_B.nose = function(q, u) grabB(q, u, "nose", 0.12, 0.86) end
SHAPES_B.tail = function(q, u) grabB(q, u, "tail", 0.12, 0.86) end
SHAPES_B["180"] = function(q, u, d, tr)
    spinShape(q, u, d, 1, tr.base or 0, 0.6); q.sep = q.sep * 1.25
    if (tr.base or 0) == 0 and tr.gk then grabB(q, u, tr.gk, 0.28, 0.74) end
end
SHAPES_B["360"] = function(q, u, d, tr) spinShape(q, u, d, 2, 0, 0.78); q.sep = q.sep * 1.3; grabB(q, u, tr.gk or "indy", 0.22, 0.78) end
SHAPES_B["540"] = function(q, u, d, tr) spinShape(q, u, d, 3, 0, 0.84); q.sep = q.sep * 1.3; grabB(q, u, tr.gk or "mute", 0.20, 0.80) end
SHAPES_B["720"] = function(q, u, d, tr) spinShape(q, u, d, 4, 0, 0.88); q.sep = q.sep * 1.3; grabB(q, u, tr.gk or "indy", 0.20, 0.80) end
SHAPES_B.shifty = function(q, u, d, tr)
    local b = bell(0.03, 0.34, 0.58, 0.94, u)
    q.yaw = d * max(tr.amp, 0.92) * b; q.sep = -0.92 * q.yaw; q.c = 0.75; q.own = bell(0, 0.18, 0.74, 1, u); q.air = 0.55 * b; q.roll = -d * 0.22 * b
end
SHAPES_B.back = function(q, u, d, tr) flipB(q, u, 1); q.roll = d * 0.20 * sin(PI * u); grabB(q, u, tr.gk or "indy", 0.22, 0.78) end
SHAPES_B.front = function(q, u, d, tr) flipB(q, u, -1); q.roll = -d * 0.18 * sin(PI * u); grabB(q, u, tr.gk or "mute", 0.22, 0.78) end
-- (off the axis: a flip and a spin at once; q.roll tilts the spin axis in mid-air and returns to 0 before touchdown)
SHAPES_B.misty540 = function(q, u, d, tr)
    spinShape(q, u, d, 3, 0, 0.9); flipB(q, u, -1); q.roll = d * 0.42 * sin(PI * u); grabB(q, u, tr.gk or "indy", 0.20, 0.80)
end
SHAPES_B.rodeo540 = function(q, u, d, tr)
    spinShape(q, u, d, 3, 0, 0.9); flipB(q, u, 1); q.roll = -d * 0.46 * sin(PI * u); grabB(q, u, tr.gk or "method", 0.20, 0.80)
end
SHAPES_B.cork720 = function(q, u, d, tr)
    spinShape(q, u, d, 4, 0, 0.92); q.flip = -0.58 * PI * sin(PI * u); q.roll = d * 0.52 * sin(PI * u); grabB(q, u, tr.gk or "stalefish", 0.18, 0.82)
end
SHAPES_B.cork900 = function(q, u, d, tr)
    spinShape(q, u, d, 5, 0, 0.94); q.flip = -0.65 * PI * sin(PI * u); q.roll = d * 0.55 * sin(PI * u); grabB(q, u, tr.gk or "indy", 0.18, 0.82)
end
F.SHAPES_B = SHAPES_B

-- ([minU, weight, spareU, minSpeed]: flips and big spins need enough air AND takeoff speed)
TRICKS_B = {
    indy = { 0.52, 2.0, 0.24, 0 }, mute = { 0.52, 1.8, 0.24, 0 }, melon = { 0.58, 2.0, 0.28, 0 }, method = { 0.60, 2.8, 0.36, 0 },
    japan = { 0.62, 2.4, 0.34, 0 }, stalefish = { 0.60, 1.8, 0.28, 0 }, nose = { 0.58, 2.0, 0.30, 0 }, tail = { 0.58, 2.0, 0.30, 0 },
    shifty = { 0.34, 2.8, 0.22, 0 }, tuck = { 0.34, 1.6, 0.18, 0 },
    ["180"] = { 0.50, 2.0, 0.28, 8 }, ["360"] = { 0.72, 3.6, 0.45, 11 }, ["540"] = { 0.96, 3.2, 0.65, 14 }, ["720"] = { 1.18, 3.4, 0.85, 16 },
    back = { 1.02, 2.8, 0.65, 14 }, front = { 1.02, 2.2, 0.65, 14 },
    misty540 = { 1.14, 3.2, 0.85, 16 }, rodeo540 = { 1.14, 3.4, 0.85, 16 }, cork720 = { 1.26, 3.8, 1.0, 18 }, cork900 = { 1.46, 4.0, 1.2, 21 },
}
local TRICK_ORDER_B = { "180", "360", "540", "720", "indy", "mute", "melon", "method", "japan", "stalefish", "nose", "tail", "shifty",
    "tuck", "back", "front", "misty540", "rodeo540", "cork720", "cork900" }
F.TRICKS_B, F.TRICK_ORDER_B = TRICKS_B, TRICK_ORDER_B
local HOP_B = { indy = true, mute = true, nose = true, tail = true, shifty = true, tuck = true, ["180"] = true }
local FPOK_B = { indy = true, mute = true, nose = true, tail = true, tuck = true }
local NB = { misty540 = 3, rodeo540 = 3, cork720 = 4, cork900 = 5 }
local function SHP() return BRD() and SHAPES_B or SHAPES end
local function TRK_ORDER() return BRD() and TRICK_ORDER_B or TRICK_ORDER end

-- ---------------------------------------------------------------- choosing (L864-L937)

local rnd = MU.RNG(((os.time() * 1000003) + floor(os.clock() * 1e6)) & 0xffffffff)
--- Reseed the trick randomness (replays, tests): the original's G.trickSeed.
---@param n number
function G.trickSeed(n)
    rnd = MU.RNG(MU.u32(n))
    fl.last = ""; fl.last2 = ""
end

local function trickShape(tr, u, q)
    clearQ(q)
    if not tr then return q end
    local SH = SHP()
    if tr.seq then
        local i = u < 0.5 and 0 or 1
        local id = tr.seq[i + 1]
        local f = SH[id] or SHAPES[id]
        f(q, u * 2 - i, i ~= 0 and -tr.dir or tr.dir, tr)
    else
        local f = SH[tr.id] or SHAPES[tr.id]
        f(q, u, tr.dir, tr)
    end
    -- (a tweak squeezed into a short hop is made smaller, not quicker. tr.k: how much of it)
    local k = tr.k
    if k and k < 1 then
        local c = q.c
        for key, val in pairs(q) do q[key] = val * k end
        q.c = c
    end
    return q
end
F.trickShape = trickShape

-- (big: 2 off a marked jump, 1 for any other flight forecast to last 0.8 s or more, 0 for a hop. Off the terrain there
-- is one trick at most every HOP_GAP seconds of the game's time)
local HOP = { grab = true, mute = true, tail = true, nose = true, scratch = true, spread = true, tuck = true, daffy = true }
local HOP_GAP = 6
local _kc = {}
-- (seen from inside the helmet, first person or the ski tips: only shapes that keep the body upright and facing the
-- way the lens looks)
local FPOK = { scratch = true, tuck = true, daffy = true }
local function fpView() return G.view == "fp" or G.view == "tips" end
local function fpOK(id)
    if not fpView() then return true end
    local ok = BRD() and FPOK_B or FPOK
    for k in tostring(id):gmatch("[^+]+") do if not ok[k] then return false end end
    return true
end
local function HOPS() return BRD() and HOP_B or HOP end

local function offKicker()
    local P = fl.P
    local s0 = -P[3]
    local feats = Course.feats
    for b = floor((s0 - 40) / 32), floor((s0 + 16) / 32) do
        local fb = feats[b]
        if fb then
            for i = 1, #fb do
                local f = fb[i]
                if (f.mark or (f.sz and SPIN_OPEN)) and f.kind == "kicker" then
                    local ds = s0 - f.s
                    if not (ds < -14 or ds > f.len + 8) then
                        if abs(P[1] - Course.at(f.s + f.len, _kc).cx - f.u) < f.wid * 0.5 + 2.5 then return true end
                    end
                end
            end
        end
    end
    return false
end
local function bigAir(pred)
    if offKicker() then return 2 end
    return pred >= 0.8 and 1 or 0
end
local function ODD(id)
    local h = id:sub(1, 3)
    return h == "180" or h == "540" or id:sub(1, 8) == "misty540" or id:sub(1, 8) == "rodeo540" or id:sub(1, 7) == "cork900"
end
local function oddOK(id, big) return big == 2 or (SPIN_OPEN and (big == 1 or id == "180")) end
local function hopOK(id) return HOPS()[id] == true or (id == "180" and SPIN_OPEN) end

local COOL = { ["360"] = true, ["360grab"] = true, ["540"] = true, ["720"] = true, back = true, front = true, flip = true, flipgrab = true,
    misty540 = true, rodeo540 = true, cork720 = true, cork900 = true, method = true, japan = true, truck = true, eagle = true }
local SPIN = { ["180"] = true, ["360"] = true, ["360grab"] = true, ["540"] = true, ["720"] = true, shifty = true, twist = true,
    misty540 = true, rodeo540 = true, cork720 = true, cork900 = true }
local BACK = { back = true, flip = true, flipgrab = true, rodeo540 = true }
local FRONT = { front = true, misty540 = true }

local _cand = {}

-- which trick for U seconds of usable air: something that fills the time (little air: a tweak; more: a grab, a half
-- or full turn; the most: two turns, a somersault, or two shapes one after the other), never the one just done
local function pickTrick(U, big)
    if U < 0.34 then return nil end
    local S = G.s
    if big < 2 and not G.forceTrick and fl.hopT ~= nil and G.t >= fl.hopT and G.t - fl.hopT < HOP_GAP
        and not (BRD() and G.t - (fl.popAt == nil and -9 or fl.popAt) < 1.5) then return nil end
    -- (a spin goes the way the rider steers or leans at takeoff)
    local st0 = abs(S.u) > 0.14 and S.u or (abs(S.lean) > 0.12 and S.lean or 0)
    local fa0 = S.fa or 0
    local function mk(id)
        local n = (tonumber(id:match("^%d+")) or 0) // 180 + (NB[id] or 0)
        local gk = nil
        if BRD() and (n > 1 or id == "back" or id == "front") then gk = GSPIN[floor(rnd() * #GSPIN) + 1] end
        local dir
        if abs(st0) > 0.12 then dir = sign(st0) else dir = rnd() < 0.5 and -1 or 1 end
        local amp = 0.72 + 0.33 * rnd()
        return { gk = gk, id = id, n = n, spin = n > 0, base = 0, dir = dir, amp = amp, min = TRICKS[id] and TRICKS[id][1] or 0 }
    end
    if G.forceTrick then
        local ids = {}
        for id in tostring(G.forceTrick):gmatch("[^+]+") do if SHP()[id] then ids[#ids + 1] = id end end
        if #ids == 2 then
            local t = mk(ids[1]); t.id = ids[1] .. "+" .. ids[2]; t.seq = ids; t.spin = false; t.n = 0; t.min = 0; return t
        end
        if #ids > 0 then local t = mk(ids[1]); t.min = 0; return t end
    end
    -- two shapes in a row when straight off a big jump
    if big ~= 0 and U >= 1.1 and not BRD() and abs(st0) < 0.14 and abs(fa0) < 0.22 and rnd() < 0.18 then
        local TT = TRK()
        local ok = {}
        for i = 1, #PAIRS do local id = PAIRS[i]; if TT[id][1] * 0.9 <= U / 2 and fpOK(id) then ok[#ok + 1] = id end end
        local a = ok[floor(rnd() * #ok) + 1]
        local rest = {}
        for i = 1, #ok do if ok[i] ~= a then rest[#rest + 1] = ok[i] end end
        local b = rest[floor(rnd() * #rest) + 1]
        if a and b and a .. "+" .. b ~= fl.last then
            local t = mk(a); t.id = a .. "+" .. b; t.seq = { a, b }; t.min = 1.0; return t
        end
    end
    local tot = 0
    local c, nc = _cand, 0
    local TT, ORDER = TRK(), TRK_ORDER()
    local v = S.v
    local sp0 = sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3])
    local hist = fl.hist or {}
    local steerK, backK, frontK = smooth(0.14, 0.45, abs(st0)), smooth(0.22, 0.65, -fa0), smooth(0.22, 0.65, fa0)
    for oi = 1, #ORDER do
        local id = ORDER[oi]
        local e = TT[id]
        local m, minSp = e[1], e[4] or 0
        if not (m > U or sp0 < minSp or (big == 0 and not hopOK(id)) or (ODD(id) and not oddOK(id, big)) or not fpOK(id)
                or (id == "eagle" and SOLV)) then
            local hiBoost = COOL[id] and lerp(1, 2.4, smooth(0.85, 1.35, U) * smooth(13, 21, sp0)) or 1
            local hiFade = not COOL[id] and lerp(1, 0.18, smooth(0.90, 1.25, U)) or 1
            local intent = 1
            if steerK > 0.01 then intent = intent * (SPIN[id] and lerp(1, 4.0, steerK) or lerp(1, 0.18, steerK))
            else intent = intent * (SPIN[id] and 0.72 or 1.35) end      -- (straight off the lip: slightly more grabs and tweaks)
            if backK > 0.01 and BACK[id] then intent = intent * lerp(1, 3.5, backK) end
            if frontK > 0.01 and FRONT[id] then intent = intent * lerp(1, 3.5, frontK) end
            -- (memory of the last four: the one just done hardly ever, the others less often)
            local idx = -1
            for i = 1, #hist do if hist[i] == id then idx = i - 1; break end end
            local rep = idx == 0 and 0.02 or idx == 1 and 0.18 or idx == 2 and 0.45 or idx == 3 and 0.7 or 1
            local wt = e[2] * hiBoost * hiFade * intent * sat((U - m) / 0.18 + 0.35) * exp(-max(0, U - m - 0.18) / e[3]) * rep
            c[nc + 1] = id; c[nc + 2] = wt; nc = nc + 2
            tot = tot + wt
        end
    end
    local r = rnd() * tot
    for i = 1, nc, 2 do
        r = r - c[i + 1]
        if r <= 0 then return mk(c[i]) end
    end
    if nc > 0 then return mk(c[nc - 1]) end
    return nil
end
F.pickTrick = pickTrick

local function matchesK(id) return id:find("%d") or id:find("flip", 1, true) or id:find("grab", 1, true) or id:find("front", 1, true) or id:find("back", 1, true) end

-- (what was planned on the way in stands while it suits the air there is: with too little for it, or a good deal more
-- than it was chosen to fill, something else is picked; a turn keeps the side it has been wound up to)
local function planFor(U, old, pred)
    local S = G.s
    local big = bigAir(pred)
    local stB = abs(S.u) > 0.14 and S.u or (abs(S.lean) > 0.14 and S.lean or 0)
    local keepOld = old and not (abs(stB) > 0.14 and (not old.spin or old.dir ~= sign(stB)))
    local force = G.forceTrick
    -- (JS `U - old.U < 0.25`: false when old.U is undefined or the difference is NaN, which compares true here)
    if keepOld and old.min <= U and old.U ~= nil and U - old.U < 0.25 and not isnan(U - old.U)
        and (big == 2 or (big ~= 0 and (not ODD(old.id) or oddOK(old.id, big))) or hopOK(old.id) or force)
        and (fpOK(old.id) or force) and (not force or old.id == tostring(force)) then
        return old
    end
    local t = pickTrick(U, big)
    if t then
        t.U = U; t.big = big
        t.k = matchesK(t.id) and 1 or clamp((t.seq and U / 2 or U) / 0.62, 0.5, 1)
        if old and old.spin and t.spin and not (abs(stB) > 0.14) then t.dir = old.dir end
    end
    return t
end
F.planFor = planFor

local PRE_T, PRE_U, SPIN_LEAN = 0.13, 0.10, 0.22      -- (SPIN_LEAN: a spin is thrown from a flat, square stance)
F.PRE_T, F.PRE_U, F.SPIN_LEAN = PRE_T, PRE_U, SPIN_LEAN

local function startTrick(tr)
    fl.tr = tr; fl.ph = 0; fl.swT = 0
    if tr.id ~= "pivot" and (tr.base or 0) == 0 then
        fl.last2 = fl.last; fl.last = tr.id
        local h, old = { tr.id }, fl.hist or {}
        for i = 1, #old do if old[i] ~= tr.id and #h < 4 then h[#h + 1] = old[i] end end
        fl.hist = h
        G.push({ type = "trick", id = tr.id, dir = tr.dir })
    end
end
F.startTrick = startTrick

local function flightReset()
    fl.air = false; fl.on = false; fl.t = 0; fl.rem = 0; fl.pred = 0; fl.big = 0; fl.w = 0; fl.wV = 0; fl.wu = 0; fl.wuV = 0
    fl.plL = 0; fl.plLV = 0; fl.plR = 0; fl.plRV = 0; fl.kc = 0; fl.kcV = 0; fl.lipT = 9; fl.lipAir = 0; fl.lipAge = 9
    fl.prepL = 0; fl.prepLV = 0; fl.prep = 0; fl.aK = 0; fl.mL = 0; fl.reach = 0; fl.reachV = 0; fl.soak = 0; fl.soakV = 0
    fl.hit = 0; fl.ph = 1; fl.tr = nil; fl.plan = nil; fl.took = false
    fl.swT = 0; fl.tOut = 0.2; fl.ts = 1; fl.tsV = 0; fl.since = 9; fl.fresh = 1; fl.dep = 0; fl.trick = ""; fl.sw = 0; fl.dpK = 0
    fl.vp = nil; fl.tk = 0; fl.tkV = 0; fl.lean = 0; fl.sepB = 0; fl.hy = 0; fl.hd = 0; fl.hdV = 0; fl.balG = 0; fl.gk = 1; fl.rl = 0
    fl.hold = 0; fl.loadP = 0; fl.stP = 0; fl.pump = 0; fl.crashK = 0; fl.fy = 0; fl.fr = 0; fl.Xs = 0; fl.sink = 0
    G.timeScale = 1
    clearQ(fl.q)
end
F.flightReset = flightReset

-- ---------------------------------------------------------------- the frame (L944-L1044)

local _vp = { 0, 0, 0 }
local spinMin180 = function() return spinMin({ id = "180" }) end

--- The flight, each frame after the physics: forecast, trick choice and phase, the eased weights the body and the
--- lens read, and the slow motion (G.timeScale, eased on the real clock). dt: game time; n: physics steps taken.
---@param dt number
---@param n integer
local function updateFlight(dt, n)
    fl = G.flight
    local S = G.s
    local P, p, v, q = fl.P, S.p, S.v, fl.q
    if not G.pose.init then flightReset() end
    local acc = G.acc or 0
    P[1] = p[1] + v[1] * acc; P[2] = p[2] + v[2] * acc; P[3] = p[3] + v[3] * acc      -- (where the body is at this instant)
    local vh = sqrt(v[1] * v[1] + v[3] * v[3])
    local sp = sqrt(vh * vh + v[2] * v[2])
    local sAir = S.air == true
    if sAir and not fl.air then            -- the skis have just left the snow
        local c = lerp(0.0036, 0.0025, S.tuck) * sp
        local a = fl.a
        a[1] = -c * v[1]; a[2] = -GRAV - c * v[2]; a[3] = -c * v[3]
        fl.on = true; fl.took = false; fl.vp = nil; fl.fresh = 0.45 + 0.55 * smooth(1, 5, fl.since)
    elseif not sAir and fl.air then        -- ...and have met it again
        fl.on = false; fl.pre = 0; fl.rem = 0; fl.plan = nil; fl.mL = 1
        if fl.dep > 0.15 then fl.since = 0 end
        -- (how heavy the landing is, 0..1: the legs soak it up, the lens dips, shakes a touch and opens for a moment)
        local h = sat((S.landV - 1.5) / 9) * (0.3 + 0.7 * fl.big)
        fl.hit = max(fl.hit, h); G.shake = max(G.shake or 0, 0.03 * h); G.fovKick = max(G.fovKick or 0, 0.08 * h)
    end
    fl.air = sAir
    if fl.on then
        -- (the acceleration the body really has, whatever step() does with gravity and drag: the forecast follows it)
        if n ~= 0 and fl.vp then
            local hs = G.hs
            if not T(hs) then hs = H end
            local hh = n * hs
            local r = 1 - exp(-8 * hh)
            local a, vp = fl.a, fl.vp
            for i = 1, 3 do a[i] = a[i] + ((v[i] - vp[i]) / hh - a[i]) * r end
        end
        if n ~= 0 then _vp[1] = v[1]; _vp[2] = v[2]; _vp[3] = v[3]; fl.vp = _vp end
        fl.t = S.airT + acc
        fl.rem = airLeft(P[1], P[2], P[3], v[1], v[2], v[3], fl.a, 4, legP(S))
        fl.pred = fl.t + fl.rem
        fl.big = smooth(0.25, 0.45, fl.pred)
        -- what to do with it: chosen once, in the first moments (what was planned on the way in, if the air is there)
        if not fl.took and fl.t < 0.25 then
            fl.tOut = clamp(0.2 * fl.pred, 0.2, 0.36)
            local U = fl.pred - 0.05 - fl.tOut
            local cur = fl.tr
            if cur and cur.id == "pivot" then
                fl.took = true                                                     -- (already coming round)
            elseif cur and T(fl.pre) and cur.spin and (cur.base or 0) == 0 and U < SPIN_U * spinMin(cur) then
                -- (a spin thrown on the snow that this flight cannot hold at its own pace is let go: the shoulders come back)
                fl.back = cur.dir * max(fl.thr or 0, 0.6); fl.tr = nil; fl.pre = 0; fl.thr = 0; fl.plan = nil; clearQ(q); fl.took = true
            elseif cur then
                -- riding switch: a half turn back to forward (a shape still being let go of off the last hop is finished)
                if not T(fl.pre) and U >= spinMin180() and cur.spin and (cur.base + cur.n) % 2 == 1 then
                    startTrick({ id = "180", dir = cur.dir, spin = true, n = 1, base = 1, amp = 1, min = 0, big = 2 })
                end
                fl.took = true
            else
                -- (new solver: a body in the air cannot start to turn: a spin is only done when it was begun before the skis
                -- left (fl.pre); found in the air with nothing thrown, the trick is one of the shapes that need no turn)
                local tr = planFor(U, fl.plan, fl.pred)
                local steered = abs(S.u) > 0.14 or abs(S.lean) > 0.14
                if SOLV and not BRD() and not steered and bigAir(fl.pred) < 2 and tr and tr.spin then
                    tr = nil
                    for _ = 0, 7 do
                        if tr then break end
                        local t2 = pickTrick(U, bigAir(fl.pred))
                        if t2 and not t2.spin then t2.U = U; tr = t2 end
                    end
                end
                if tr then
                    startTrick(tr); fl.took = true
                    if tr.big and tr.big < 2 then fl.hopT = G.t end
                end
            end
        end
    end
    -- the lip ahead, while on the snow and moving
    fl.lipAge = fl.lipAge + dt
    if not sAir and vh > 5 and G.mode == "run" then scanLip(P, v, vh) end
    if fl.lipAge > 0.12 then fl.lipT = 9 end
    local lip = not sAir and fl.lipT < 0.45 and fl.lipAir >= 0.42
    if lip and not fl.tr then fl.plan = planFor(fl.lipAir - 0.05 - clamp(0.2 * fl.lipAir, 0.2, 0.36), fl.plan, fl.lipAir) end
    if not lip and not sAir and fl.lipAge > 0.6 then fl.plan = nil end
    -- (new solver: a planned spin begins on the snow, in the last tenth of a second before the lip or through the push of
    -- a jump: the shoulders go first, and the body leaves the snow already turning at its full rate)
    local popT = S.popT or -1
    if popT >= 0 then fl.popAt = G.t end
    -- (JS Math.abs(fl.lb) < SPIN_LEAN is false while fl.lb is undefined or NaN; a NaN compares true on this VM)
    local lb = fl.lb
    if SOLV and not sAir and not fl.tr and fl.plan and fl.plan.spin and lb ~= nil and abs(lb) < SPIN_LEAN and not isnan(lb)
        and abs(lb + 0.3 * MU.orNum(fl.lbV, 0)) < SPIN_LEAN
        and T(S.contact) and S.crash <= 0 and ((lip and fl.lipT < PRE_T) or (popT >= 0 and fl.lipAir >= 0.42 and fl.lipAge < 0.6)) then
        startTrick(fl.plan); fl.pre = 1; fl.preT = 0; fl.thr = 0; fl.back = 0
    end
    -- the trick runs on the time there is: its phase moves so as to be done tOut before the skis touch
    local tr = fl.tr
    if tr then
        if tr.id == "pivot" then
            fl.ph = min(1, fl.ph + dt / PIVOT_T)
        elseif T(fl.pre) and not fl.on then
            fl.preT = fl.preT + dt
            local k = sat(max(fl.lipT < 9 and 1 - fl.lipT / PRE_T or 0, popT >= 0 and popT / POP_T or 0))
            fl.thr = max(fl.thr or 0, k * k * (3 - 2 * k)); fl.ph = 0
            -- (thrown, and the snow did not let go, or the skier banked into a turn: the shoulders are let back, below)
            if fl.preT > 0.45 or (fl.lb ~= nil and abs(fl.lb) > SPIN_LEAN * 1.3 and not isnan(fl.lb)) then
                fl.tr = nil; fl.pre = 0; fl.back = tr.dir * fl.thr; fl.thr = 0; clearQ(q)
            end
        elseif fl.on then
            -- (a spin turns at the pace it left the snow with: in the air nothing can hurry it)
            if fl.t > 0.05 or T(fl.pre) then
                fl.ph = min(1, fl.ph + dt * min((1 - fl.ph) / max(fl.rem - fl.tOut, 0.02), tr.spin and 1 / (SPIN_U * spinMin(tr)) or 6))
            end
        else
            -- (met the snow early: what is left of it is finished there, quickly; a turn is skidded round, not snapped)
            fl.ph = min(1, fl.ph + dt * (tr.spin and 2.5 or 6))
        end
        if fl.tr and T(fl.pre) and not fl.on then
            clearQ(q); q.sep = tr.dir * 0.38 * (fl.thr or 0); q.head = tr.dir * 0.5 * (fl.thr or 0)
        elseif fl.tr then
            trickShape(tr, fl.ph, q)
        end
        if fl.ph >= 1 and not fl.on then
            if not (tr.spin and (tr.base + tr.n) % 2 == 1) then
                fl.tr = nil; clearQ(q)
            else
                -- landed switch: ride it out for a moment, then pivot round on the snow
                fl.swT = fl.swT + dt
                if fl.swT > 0.6 and T(S.contact) and S.crash <= 0 then
                    startTrick({ id = "pivot", dir = tr.dir, spin = true, n = 1, base = 1, amp = 1, min = 0 })
                end
            end
        end
    end
    if not fl.tr and T(fl.back) then      -- (a throw taken back: the shoulders come round square again in a quarter second)
        local b0 = fl.back
        fl.back = abs(b0) < 0.02 and 0 or b0 * exp(-7 * dt)
        q.sep = 0.38 * fl.back; q.head = 0.5 * fl.back
    end
    local ftr = fl.tr
    fl.trick = ftr and ftr.id or ""
    fl.sw = (ftr and ftr.spin and fl.ph >= 1 and (ftr.base + ftr.n) % 2 == 1) and ftr.dir or 0
    -- how far the body has gone over to its flight shape: in over the first fifth of a second, out again before the
    -- skis touch (through a spring: a forecast that changes its mind for a step must not twitch the whole figure)
    fl.w = sat(spring(fl, "w", fl.on and fl.big * smooth(0, 0.22, fl.t) * smooth(0.02, 0.30, fl.rem) or 0, 30, dt))
    -- how airborne, where that alone is the question (the physics' own smooth count where it keeps one)
    if S.airK ~= nil then fl.aK = S.airK
    else fl.aK = damp(fl.aK, sAir and smooth(0.02, 0.2, S.airT) or 0, sAir and 14 or 16, dt) end
    fl.mL = damp(fl.mL, 0, 12, dt)
    -- sinking ahead of a lip, standing up through it (prepL: as deep as the flight the lip promises is long); prep adds
    -- the wind-up the player holds (S.charge)
    do
        local to = (lip and fl.lipT > 0.085) and 0.8 * smooth(0.42, 0.75, fl.lipAir) or 0
        spring(fl, "prepL", to, to > fl.prepL and 10 or 24, dt)
        fl.prep = 1 - (1 - sat(fl.prepL)) * (1 - (S.charge or 0))
    end
    -- (land b: on the snow the reach is let go at a pace set by how much of a landing it was, fl.rlK from Pose)
    spring(fl, "reach", fl.on and fl.big * smooth(0.40, 0.12, fl.rem) or 0, fl.on and 14 or lerp(22, 5, fl.rlK or 0), dt)
    -- the landing: a blow that the body and the lens take up and let go of
    fl.hit = damp(fl.hit, 0, 5, dt)
    spring(fl, "soak", fl.hit, 15, dt)
    -- the lens leaves the snow's lead a moment before the skis do and comes back to it after (asked for by degrees
    -- over the last third of a second of the approach)
    do
        local to
        if fl.on then to = smooth(0.4, 0.62, fl.pred)
        elseif lip then to = smooth(0.4, 0.62, fl.lipAir) * smooth(0.40, 0.12, fl.lipT)
        else to = 0 end
        spring(fl, "kc", to, to > 0 and 11 or 5.5, dt)
    end
    -- the clock: eased down just after takeoff, slowest at the top of the arc, back to full speed before the skis
    -- touch; deeper the higher the jump; half as deep when jumps come one on another (fl.fresh). Hpk: the top of the
    -- arc over the snow under it, forecast on the way up and held from there on (heights over the snow below: vr is
    -- how fast the body climbs from the snow under it)
    local vr = 0
    if fl.on then
        local height = Course.height
        local h0 = height(P[1], P[3], 0.5)
        local gx = (height(P[1] + 0.5, P[3], 0.5) - h0) / 0.5
        local gz = (height(P[1], P[3] + 0.5, 0.5) - h0) / 0.5
        vr = v[2] - gx * v[1] - gz * v[3]
        if vr > -0.5 then
            local hm = 0
            local Tm = min(fl.rem or 0, 3)
            local t = 0
            while t <= Tm do
                hm = max(hm, P[2] + v[2] * t - 4.905 * t * t - height(P[1] + v[1] * t, P[3] + v[3] * t, 0.5))
                t = t + 0.1
            end
            fl.Hpk = max(fl.Hpk or 0, hm)
        end
    else
        fl.Hpk = 0
    end
    local dep = fl.on and (G.slowMo or 1) * 0.215 * smooth(1.4, 5.5, fl.Hpk or 0) ^ 1.2 * smooth(0.8, 1.0, fl.pred) * fl.fresh or 0
    if fl.on then fl.dep = dep else fl.since = fl.since + dt end
    local vq = vr / 1.9
    local apex = exp(-(vq * vq))
    local tsT = (fl.on and S.crash <= 0) and 1 - dep * apex * smooth(0.0, 0.15, fl.t) * smooth(0.10, 0.35, fl.rem) or 1
    -- (eased on the real clock, so a crash or an early landing brings time back without a jolt)
    G.timeScale = clamp(spring(fl, "ts", tsT, 20, dt / G.timeScale), 0.15, 1)
end

G.updateFlight = updateFlight
F.updateFlight = updateFlight

return F
