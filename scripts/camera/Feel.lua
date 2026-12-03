-- Feel: what the skiing does to the lens and to the air. Port of Cold Smoke's src/07c_feel.js. Nothing is drawn
-- here. Once a frame (Feel.update, after the cameras and before the frame is drawn) it works out what the post
-- effects read (Feel.post, the original's Post.* fields: speed, slow, shutter, blurMax, radial, radIn, radC, wet*,
-- chat), the air of each kind of run (CameraOut.state drift / dust / fogDensity, the original's App.state hooks),
-- snow thrown onto the glass, the flinch of the lens past a tree (Feel.roll, Feel.dip, read by the cameras next
-- frame), the wind the skier meets (Feel.wind, for the sound) and the wind's push on the lens (Feel.buffet), which
-- turns the render camera last. Feel.pass(dt), once a frame after the events are dealt with, says when a tree has
-- gone by close: a 'near' event for the next frame.
--
-- Only the variants players see are ported (docs/port/01-gameplay-core.md Appendix A): edge b, chatter a (off: the
-- tremble's spring simulation, which only fed Post.chat, is not ported; Feel.chatter, how hard the skis rub, is
-- still worked out for the sound), buffet b, lens b. Coordinates are the original's; arrays are 1-based {x, y, z}.
--
-- Time: everything runs on the game's time (dt, slow-motion scaled) except what the original runs on real time
-- (rdt = dt / (timeScale * resumeK)).

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local U = require("camera.CamUtil")
local CO = require("camera.CameraOut")

local sin, cos, tan, sqrt, exp = math.sin, math.cos, math.tan, math.sqrt, math.exp
local abs, max, min = math.abs, math.max, math.min
local clamp, sat, lerp, smooth, damp, sign = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp, MU.sign
local hypot, vnoise1 = MU.jshypot, MU.vnoise1
local isnan, jseq = MU.isnan, MU.jseq
local E2 = math.exp(1) * math.exp(1)

local F = {
    speed = 0.0, slow = 0.0, timeK = 1.0, air = { 1.0, 1.0, 1.0 }, base = { 1.0, 1.0, 0.00016 }, wrote = {}, goal = 0.0,
    pend = nil, since = 99.0, runT = 0.0, px = 0.0, pz = 0.0, init = false, t = 0.0,
}

--- The post effects' inputs (the original's Post fields written here), for the render port to read each frame.
--- radC / wetC: the point the lens is heading for, 0..1 across and down; wetBias: where the snow on the glass came
--- from (-1 left .. 1 right, 0..1 from below); chat: the skis' tremble (pixels across, down, turn): always 0 (chatter a).
F.post = {
    speed = 0.0, slow = 0.0, shutter = 1 / 90, blurMax = 0.045, radial = 0.0, radIn = 0.6, radC = { 0.5, 0.5 },
    wet = 0.0, wetAge = 0.0, wetSeed = 0, wetBias = { 0.0, 0.0 }, wetNew = 0.0, wetBlow = 0.0, wetLook = 1, wetC = { 0.5, 0.5 },
    chat = { 0, 0, 0 },
}
local P = F.post

--- The interface's resume factor (the original's App.resumeK: the world's speed as it is taken up again after a
--- pause, 0.3..1). main.lua sets it when it has one; it only turns game time back into real time here.
F.resumeK = 1.0
--- The weather's wind strength (the original's Weather.wind, 1 on a day like today's); the weather port sets it.
F.weatherWind = 1.0

-- the speeds (m/s) between which the lens goes from calm to flat out, the camera tremor at full speed (off), how
-- long a wet glass takes to dry (s)
F.v0 = 22; F.v1 = 40; F.shake = 0; F.dry = 1.5
-- the shutter (s) and the longest streak it may leave (picture heights), calm and flat out
F.shut = { 1 / 90, 1 / 50 }; F.blur = { 0.045, 0.11 }
-- the corners drawn out toward where the lens is heading (edge b): the speeds (m/s) between which it grows, and
-- [streak at the very corner, where it begins (0 the middle, 1 the middle of a side, 1.41 a corner)]
F.rad = { 19, 35 }; F.radK = 0.0; F.radC = { 0.5, 0.5 }
local RAD_B = { 0.045, 0.6 }
F.radL = { RAD_B[1], RAD_B[2] }
-- the air of each kind of run, in multiples of the plain day's: [drifting snow, glitter, haze]
F.AIR = { ridge = { 5, 1, 1 }, glade = { 1, 2.5, 1 }, powder = { 1, 2.5, 1 }, gully = { 1, 1, 4 } }
local PLAIN, HOOK, DAY = { 1, 1, 1 }, { "drift", "dust", "fogDensity" }, { 1, 1, 0.00016 }
-- how hard the skis rub on the snow, 0..1 (for the sound; the picture's tremble is off, chatter a)
F.chatter = 0.0
local CH = { lv = 0.0, con = 0.0, rough = 0.0 }
F.chat = CH

-- a tree gone by close (see Feel.pass): the lens tips (roll, rad, ADDED to the camera's roll) and ducks (dip, m,
-- taken OFF its height); nearGap / nearV / nearEvery / nearLead / flinch as in the original
F.roll = 0.0; F.dip = 0.0; F.nearGap = 1.2; F.nearV = 12.5; F.nearEvery = 1.5; F.nearLead = 0.1; F.flinch = { 0.007, 0.02, 0.1 }
local NM = { tn = {}, x = 0 / 0, z = 0 / 0, d = 0.0, com = false, t = 9.0, q = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 } }
F.nm = NM

-- the wind the skier meets: v (m/s through the air, gust included), g (the gust, -1..1), k (how hard the air
-- presses), b (the eddies' blow); gust and buf as in the original; buffet: what the lens is turned by now
F.wind = { v = 0.0, g = 0.0, b = 0.0, k = 0.0, ph = 0.0, amp = 0.0, on = 0.0, pc = {}, lp = 0.0 }
F.gust = { 3, 5, 2.5 }; F.buf = { 0.0019, 0.0015, 0.0009 }; F.bufC = 1.9; F.buffet = { 0.0, 0.0, 0.0 }
local WD = F.wind
local WIND0 = { 1.2, 0, 0.4 }
local function eddy(o, sd) return 1.75 * (vnoise1(WD.ph + o, sd) + 0.5 * vnoise1(2.13 * WD.ph + o, sd + 1)) end
local function swell(o, sd) return 1.6 * vnoise1(WD.lp + o, sd) end

-- what the snow does on the glass (lens b): [look, seconds to melt, seconds for all of it to go standing still,
-- and at 25 m/s of air]
local LENS_B = { 1, 14, 9, 2.6 }

-- views whose lens sweeps the snow far faster than the chase: half the shutter there
local HALF_SHUT = { front = true, left = true, right = true, low = true }

local function sum3(ax, ay, az, b) return ax * b[1] + ay * b[2] + az * b[3] end

-- ---------------------------------------------------------------- snow on the glass

--- Snow reaches the glass: how much (0..1), from which side (-1 left .. 1 right) and how much of it from below.
---@param a number
---@param x number|nil
---@param y number|nil
function F.splash(a, x, y)
    if not (F.goal > ((P.wetLook ~= 0) and 0.03 or 0.02)) then
        P.wetSeed = (P.wetSeed + 1) % 61; P.wetAge = 0; P.wetBlow = 0
        P.wetBias[1] = U.orNum(x, 0); P.wetBias[2] = U.orNum(y, 0)
    end
    F.goal = max(F.goal, sat(a)); P.wetNew = 1
end

-- ---------------------------------------------------------------- a tree gone by close (07c_feel.js L63-76)

--- Once a frame, after the frame's events have been dealt with (and cleared): watches the trunk nearest the
--- point the skier will reach in nearLead seconds; the frame that point begins to recede from it, it has just been
--- at its closest, and a 'near' event is pushed for the next frame (the trees and the lens hear it).
---@param dt number game frame time
function F.pass(dt)
    local S = G.s
    local L = F.nearLead
    local qx, qz = S.p[1] + S.v[1] * L, S.p[3] + S.v[3] * L
    local tn = Course.nearTree(qx, qz, NM.tn)
    -- (JS ===: NM.x is NaN after a frame with no trunk, and on this VM `x == NaN` is TRUE, so a plain == took the
    -- trunk that reappears for the one last seen; MU.jseq is false for a NaN on either side)
    local same = tn.ok and jseq(tn.x, NM.x) and jseq(tn.z, NM.z)
    NM.t = NM.t + dt
    if same and NM.com and tn.d > NM.d then
        local gap = NM.d - 0.20 * tn.h
        local v = hypot(S.v[1], S.v[3])
        if G.mode == "run" and not tn.soft and gap > 0.1 and gap < F.nearGap and v > F.nearV and (S.e or 0) < 2.5
            and not ((S.brush or 0) > 0) and not ((S.crash or 0) > 0) and NM.t > F.nearEvery then
            NM.t = 0
            local sd = sign((tn.z - qz) * S.v[1] - (tn.x - qx) * S.v[3])
            if sd == 0 then sd = 1 end
            local E = G.events
            E[#E + 1] = {
                type = "near", x = tn.x, z = tn.z, h = tn.h, r = tn.r, side = sd,
                ux = (qx - tn.x) / tn.d, uz = (qz - tn.z) / tn.d, vx = S.v[1], vz = S.v[3], lead = L, d = NM.d,
                k = (1 - gap / F.nearGap) * smooth(F.nearV, 1.6 * F.nearV, v),
            }
        end
    end
    NM.com = same and tn.d < NM.d
    NM.x = tn.ok and tn.x or 0 / 0; NM.z = tn.z; NM.d = tn.d
end

-- ---------------------------------------------------------------- once a frame (07c_feel.js L115-272)

---@param dt number game frame time (slow-motion scaled)
function F.update(dt)
    local S, st, R = G.s, CO.state, CO.R
    local rc = R.cam
    local run = G.mode == "run" or G.mode == "replay"
    local ts = clamp(U.orNum(G.timeScale, 1), 0.05, 1)
    local tk = ts * clamp(U.orNum(F.resumeK, 1), 0.05, 1)
    local rdt = dt / tk
    F.t = F.t + dt          -- (the original's App.t: the game's clock since start)
    -- a new run, or the skier set down somewhere else: a cut
    local cut = not F.init or G.runT < F.runT or hypot(S.p[1] - F.px, S.p[3] - F.pz) > 15
    F.init = true; F.runT = G.runT; F.px = S.p[1]; F.pz = S.p[3]
    local vl3 = hypot(S.v[1], S.v[2], S.v[3])

    -- ---- speed (the speed through the air, as it looks: slowed with the world in slow motion)
    local kv = run and smooth(F.v0, F.v1, vl3 * ts) or 0
    F.speed = cut and kv or damp(F.speed, kv, kv > F.speed and 2.5 or 5, dt); P.speed = F.speed
    if run then G.shake = max(G.shake, F.shake * F.speed * (1 - WD.on)) end

    -- ---- slow motion: its look follows the time scale itself
    F.slow = cut and smooth(1, 0.4, ts) or damp(F.slow, smooth(1, 0.4, ts), 14, rdt)
    F.timeK = cut and tk or damp(F.timeK, tk, 14, rdt)
    P.slow = F.slow

    -- ---- the shutter: longer and further-streaking at speed, as much shorter as time is slower
    P.shutter = lerp(F.shut[1], F.shut[2], F.speed) * F.timeK; P.blurMax = lerp(F.blur[1], F.blur[2], F.speed)
    F.viewShut = damp(U.orNum(F.viewShut, 1), HALF_SHUT[G.view] and 0.5 or 1, 6, rdt)
    P.shutter = P.shutter * F.viewShut; P.blurMax = P.blurMax * F.viewShut
    -- ...and fast, the corners drawn out toward the point the lens is heading for (kept near the middle, eased)
    do
        local v = S.v
        local kr = run and smooth(F.rad[1], F.rad[2], vl3) or 0
        F.radK = cut and kr or damp(F.radK, kr, kr > F.radK and 2.5 or 5, dt)
        local x, y, al = 0.5, 0.5, 0
        if vl3 > 1 then
            local z = sum3(v[1], v[2], v[3], rc.fwd) / vl3
            local T, A = tan(rc.fovY / 2), R.W / max(R.H, 1)
            al = abs(z)
            if al > 0.05 then
                x = 0.5 + 0.5 * sum3(v[1], v[2], v[3], rc.right) / vl3 / (z * T * A)
                y = 0.5 - 0.5 * sum3(v[1], v[2], v[3], rc.up) / vl3 / (z * T)
            end
        end
        x = clamp(x, 0.32, 0.68); y = clamp(y, 0.34, 0.66)
        F.radC[1] = cut and x or damp(F.radC[1], x, 6, dt); F.radC[2] = cut and y or damp(F.radC[2], y, 6, dt)
        F.radL[1] = damp(F.radL[1], RAD_B[1], 8, rdt); F.radL[2] = damp(F.radL[2], RAD_B[2], 8, rdt)
        -- (the ski-tips view tears its edges harder: G.viewEdge 1..1.6, from camera/Views.lua)
        local ve = max(1, U.orNum(G.viewEdge, 1))
        P.radial = F.radL[1] * ve * F.radK * F.timeK * smooth(0.5, 0.85, al) * smooth(0.35, 0.8, rc.fovY)
        P.radIn = F.radL[2] - 0.25 * (ve - 1); P.radC[1] = F.radC[1]; P.radC[2] = F.radC[2]
    end

    -- ---- each kind of run has its own air, looked for a second ahead (the shared hooks: a value another hand wrote
    -- since my last frame is the plain day mine multiplies; cleared, it is the renderer's default)
    do
        local sg = Course.segAt(-S.p[3] + S.speed)
        local a = (sg and F.AIR[sg.type]) or PLAIN
        for i = 1, 3 do
            local k = HOOK[i]
            local v = st[k]
            if v == nil then F.base[i] = DAY[i] elseif v ~= F.wrote[i] then F.base[i] = v end
            F.air[i] = cut and a[i] or damp(F.air[i], a[i], 0.7, dt)
            local w = F.base[i] * F.air[i]
            st[k] = w; F.wrote[i] = w
        end
    end

    -- ---- snow on the glass: a landing harder than 5 m/s throws it up from below, a bough or a trunk from its side;
    -- the lens meets it a moment later, and a lens well off stays dry
    if cut then F.goal = 0; F.pend = nil; F.since = 99; P.wet = 0; P.wetNew = 0 end
    do
        local c = rc.pos
        local E = G.events
        for i = 1, #E do
            local e = E[i]
            local w, x, y = 0, 0, 0
            if e.type == "land" and (e.v or 0) > 5 then
                w = lerp(0.5, 1, sat((e.v - 5) / 9)); y = 1
            elseif e.type == "brush" or e.type == "crash" then
                local r = rc.right
                x = sign(((e.x or S.p[1]) - S.p[1]) * r[1] + ((e.z or S.p[3]) - S.p[3]) * r[3])
                w = (e.type == "crash") and 1 or 0.55; y = 0.25
            end
            w = w * smooth(16, 9, hypot(c[1] - S.p[1], c[2] - S.p[2], c[3] - S.p[3]))
            if w > 0 and (not F.pend or w >= F.pend.w) then
                F.pend = { t = clamp(hypot(c[1] - S.p[1], c[3] - S.p[3]) / max(S.speed, 3), 0.03, 0.3), w = w, x = x, y = y }
            end
        end
    end
    F.since = F.since + rdt
    if F.pend then
        F.pend.t = F.pend.t - dt
        if F.pend.t <= 0 then
            local w = F.pend.w
            F.splash(w * lerp(lerp(0.45, 1, smooth(1.5, 7, F.since)), 1, smooth(0.75, 1, w)), F.pend.x, F.pend.y)
            F.since = 0; F.pend = nil
        end
    end
    do
        local LV = LENS_B
        P.wetLook = LV[1]
        local air = smooth(2, 25, WD.v or 0)
        local dry = (LV[1] ~= 0) and lerp(LV[3], LV[4], air) or F.dry
        F.goal = max(0, F.goal - dt / dry)
        P.wet = (P.wet < F.goal) and min(F.goal, P.wet + dt / 0.07) or F.goal
        if P.wet > 0 then P.wetAge = P.wetAge + dt end
        P.wetNew = max(0, P.wetNew - dt / LV[2])
        if P.wet > 0 then P.wetBlow = P.wetBlow + dt * (0.05 + 1.25 * air * air) else P.wetBlow = 0 end
        P.wetC[1] = lerp(0.5, P.radC[1], 0.6); P.wetC[2] = lerp(0.5, P.radC[2], 0.6)
    end

    -- ---- snow chatter: how hard the skis rub (for the sound). The picture's tremble is off (chatter a): Post.chat
    -- stays 0 and its spring simulation is not ported.
    do
        local g = 9.81
        local on = run and S.contact ~= false and not S.air
        local pw = sat((U.orNum(S.powder, 0) - 0.3) / 0.7)
        local sg = Course.segAt(-S.p[3])
        local rg = (sg and sg.type == "rollers") and 1 or Course.bumps(S.p[1], S.p[3])
        local fS = U.orNum(S.aSkid, 0) * abs(sin(U.orNum(S.beta, 0))) / g
        local fC = abs(U.orNum(S.aCarve, 0)) / g
        local fN = min(U.orNum(S.load, 0) / g, 1.5)
        local drive = on and sat(smooth(1, 15, vl3) * (1.6 * fS + 0.45 * fC) + 0.06 * smooth(5, 30, vl3) * fN * (1 - 0.7 * pw) * (1 + 1.5 * CH.rough)) or 0
        if cut then CH.lv = 0; CH.con = 0 end
        CH.rough = cut and rg or damp(CH.rough, rg, 3, dt)
        CH.lv = damp(CH.lv, drive, drive > CH.lv and 25 or 6.7, dt); CH.con = damp(CH.con, on and 1 or 0, on and 40 or 28, dt)
        F.chatter = (CH.lv * CH.con > 1e-3) and CH.lv * CH.con or 0
        P.chat[1] = 0; P.chat[2] = 0; P.chat[3] = 0
    end

    -- ---- the flinch: every 'near' gives the lens a push it rides out like a head on its neck (three soft links)
    do
        local q = NM.q
        local x = 2 / F.flinch[3] * dt
        local E = exp(-x)
        if cut then for i = 1, 6 do q[i] = 0 end end
        local ev = G.events
        for i = 1, #ev do
            local e = ev[i]
            if e.type == "near" then
                local a = 0.5 * E2 * (0.6 + 0.4 * U.orNum(e.k, 0))
                q[1] = q[1] + a * (e.side or 1); q[4] = q[4] + a
            end
        end
        for i = 1, 4, 3 do
            q[i + 2] = (q[i + 2] + x * q[i + 1] + 0.5 * x * x * q[i]) * E
            q[i + 1] = (q[i + 1] + x * q[i]) * E
            q[i] = q[i] * E
        end
        F.roll = F.flinch[1] * q[3]; F.dip = F.flinch[2] * q[6]
    end

    -- ---- the wind: speed through the air, the gust fronts that cross the hill, the eddies; the lens is pushed by
    -- the slow swell only (buffet b), and turned (never moved) after whichever view set the camera this frame
    do
        local W = st.wind or WIND0
        local wl = hypot(W[1], W[3]); if wl == 0 or isnan(wl) then wl = 1 end
        local c = Course.at(-S.p[3], WD.pc)
        local rd, gl = U.orNum(c.ridge, 0), U.orNum(c.glade, 0)
        local ww = max(U.orNum(F.weatherWind, 1), 0.2)
        local v = run and vl3 or 0
        WD.g = vnoise1(F.t * 0.31 - (S.p[1] * W[1] + S.p[3] * W[3]) / wl * 0.06, 7)
        WD.v = abs(hypot(v, 6 * max(ww - 1, 0)) + max(F.gust[1] * (0.6 + v / 40) + F.gust[2] * rd - F.gust[3] * gl, 0.3) * clamp(wl / 1.26, 0.5, 2.5) * ww * WD.g)
        local q = WD.v * WD.v / 1111
        WD.k = 1.25 * q / (1 + 0.25 * q) * min((1 + 0.6 * rd - 0.4 * gl) * (0.75 + 0.25 * ww), 2) * (1 - 0.35 * max(U.orNum(S.tuck, 0), U.orNum(S.tuckIn, 0)))
        WD.ph = WD.ph + dt * (5 + 0.09 * WD.v); WD.b = eddy(0, 21)
        WD.lp = WD.lp + dt * (0.5 + 0.006 * WD.v)
        local amp = 1      -- (buffet b)
        WD.amp = cut and amp or damp(WD.amp, amp, 5, dt); WD.on = min(WD.amp, 1)
        local B = F.buffet
        local a = WD.amp * WD.k
        B[1] = F.buf[1] * a * swell(0, 21); B[2] = F.buf[2] * a * swell(31.7, 23); B[3] = F.buf[3] * a * swell(77.1, 25)
        -- (a frame in which no view set the camera starts from what the last one set, not from what was turned here:
        -- rc.fwd still being the table written below says so)
        if rc.fwd ~= WD.f then WD.c0 = { rc.fwd, rc.right, rc.up } end
        local f0, r0, u0 = WD.c0[1], WD.c0[2], WD.c0[3]
        local ka = 2 * tan(rc.fovY / 2)
        local ax, ay = B[1] * ka, B[2] * ka
        local cs, sn = cos(B[3]), sin(B[3])
        local f = U.norm({ f0[1] + r0[1] * ax + u0[1] * ay, f0[2] + r0[2] * ax + u0[2] * ay, f0[3] + r0[3] * ax + u0[3] * ay })
        local r = U.norm(U.sub(r0, U.mul(f, U.dot(r0, f))))
        local u = U.cross(r, f)
        rc.fwd = f; WD.f = f
        rc.right = U.add(U.mul(r, cs), U.mul(u, sn)); rc.up = U.sub(U.mul(u, cs), U.mul(r, sn))
    end
    -- (the engine camera gets the turned lens whether CameraOut.apply ran before or after this)
    CO.writeNode()
end

G.feel = F
return F
