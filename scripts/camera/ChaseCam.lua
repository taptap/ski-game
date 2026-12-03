-- The chase camera: behind and above, looking down the mountain past the skier. Port of updateCamera in
-- Cold Smoke's src/07_game.js (L1403-1622), installed on the Game table as G.updateCamera; G.update calls it
-- last, after the flight and the pose. It frames by the snow under the skis (fl.fr, fl.sg), rides a weighted
-- floor over the snow, closes up among trees, stands higher on steep pitches, idles on the title page with the
-- sun a fifth of the way down and the skier on the right third, and hands over to the other views (G.viewCam,
-- camera/Views.lua) at its very end. Course.nearLift is the last word on the height of every lens.
--
-- Only the variants players see are ported (docs/port/01-gameplay-core.md Appendix A: pcue c, wood b, shots c),
-- landscape only (the project is locked to landscape: the portrait branches are gone). Removed as dead code, as
-- the spec asks: the jump swing (cam.jw / cam.ja were forced to 0 every frame), the tree dodge (cam.dodge = 0),
-- the glance (cam.pull = 0) and the lost-lens turn toward the run (cam.ryaw was multiplied by 0). With those at
-- zero every remaining formula is evaluated in the original's order, so the numbers match it.
--
-- Coordinates are the original's (x right, y up, downhill -z); arrays are 1-based {x, y, z}.

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local U = require("camera.CamUtil")
local CO = require("camera.CameraOut")
local Feel = require("camera.Feel")

local sin, cos, tan, atan, asin, sqrt = math.sin, math.cos, math.tan, math.atan, math.asin, math.sqrt
local abs, max, min = math.abs, math.max, math.min
local clamp, sat, lerp, smooth, damp = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp
local hypot, vnoise1 = MU.jshypot, MU.vnoise1
local spring, bell, smax, smin, cmax, weighted = U.spring, U.bell, U.smax, U.smin, U.cmax, U.weighted

local CC = {}

-- ---------------------------------------------------------------- settings (07_game.js L238-287)

-- the chase camera when the picture is wide: how low the skier sits in the frame, lens, distance, height
-- (wd, wh, wf: among trees it comes that much nearer (m), lower (m) and wider (rad): see cam.wood)
G.camL = G.camL or { k = 0.52, kf = 0.74, f0 = 0.98, f1 = 1.18, d0 = 4.3, d1 = 3.8, h0 = 1.35, h1 = 1.1, wd = 1.3, wh = 0.25, wf = 0.06 }

-- each kind of run its own picture, version c (the owner's ask, 2026-11-12): the same chase camera everywhere, only
-- nudged per kind of run, gently: [lens higher (m), angle wider (rad), skier lower in the frame, swing (always 0)]
local SHOTS = {
    steeps = { -0.2, -0.08, 0, 0.06 }, ridge = { -0.35, 0.03, 0.12, 0.32 }, gully = { -0.3, 0.05, 0.03, 0 },
    glade = { 0, 0, 0, 0 }, bowl = { 0.15, -0.05, 0, 0.34 }, powder = { 0.3, -0.02, 0.05, 0.24 },
    rollers = { -0.2, 0.03, 0.08, 0.2 }, moguls = { 0.25, -0.03, -0.02, 0.14 }, kickers = { 0, 0, 0, 0.12 },
}
local SH0 = { 0, 0, 0, 0 }
local SHOTS_C = {}
for k, t in pairs(SHOTS) do SHOTS_C[k] = { t[1] * 0.35, t[2] * 0.5, t[3] * 0.5, 0 } end
CC.SHOTS_C = SHOTS_C

-- on the title page, with no sun ahead, the lens looks a little to the left of the valley
if G.titleYaw == nil then G.titleYaw = -0.05 end

if not G.cam then
    G.cam = { pos = { 0, 3, 8 }, yaw = 0, roll = 0, fov = 1.3, anchor = { 0, 0, 0 }, pitch = -0.2, side = 0, gy = 0, init = false, fwd = { 0, 0, -1 } }
end

-- ---------------------------------------------------------------- hooks

--- Where the light that lights the scene comes from (the original's Sky.sunDir(): the sun, or the moon once the
--- sun is well down), as a unit {x, y, z} in the original frame; nil when unknown. The sky port sets this. Until
--- then the clock's sun is used when core.Clock offers sunElev() (azimuth Clock.az, default -0.2).
---@type (fun(): number[]|nil)|nil
CC.sunDir = nil

local clockMod = nil
local _sun = { 0.0, 1.0, 0.0 }
local function sunDir()
    if CC.sunDir then return CC.sunDir() end
    if clockMod == nil then
        local ok, m = pcall(require, "core.Clock")
        clockMod = ok and type(m) == "table" and m or false
    end
    if clockMod and clockMod.sunDir then return clockMod.sunDir(_sun) end
    if clockMod and clockMod.sunElev then
        local el, az = clockMod.sunElev(), clockMod.az or -0.2
        local ce = cos(el)
        return { sin(az) * ce, sin(el), -cos(az) * ce }
    end
    return nil
end
CC.resolveSunDir = sunDir

--- Snowboard only (the player's 'ride' setting, b): whether the board is on (G.boardOn(), from the figure / board
--- port) and where the rider's pelvis is, in the original frame, ABSOLUTE (not origin-relative): G.skierPelvis().
--- On the snow the lens follows the hips across the picture (SBCAM, 07_game.js L1497-1506).
local function boardOn()
    local b = G.boardOn
    if type(b) == "function" then return b() and true or false end
    return b and true or false
end

-- ---------------------------------------------------------------- the camera

local _ca, _cb = {}, {}
local UP = { 0, 1, 0 }

--- Port of updateCamera(dt) (07_game.js L1405-1622). dt is the game's (slow-motion scaled) frame time.
---@param dt number
local function updateCamera(dt)
    local fl, S, cam, root = G.flight, G.s, G.cam, G.root
    local p, v = fl.P, S.v
    CO.refreshSize()
    local aspect = CO.aspect()
    local first = not cam.init
    cam.init = true
    local q = first and 1e6 or 1
    local dtq = dt * q
    -- (the speed the lens goes by is the body's own, through a spring: S.speed collapses for a few steps over a lip)
    if first then cam.sp = hypot(v[1], v[2], v[3]); cam.spV = 0 end
    local sp = spring(cam, "sp", hypot(v[1], v[2], v[3]), 16, dt)
    local k = smooth(6, 30, sp)
    local kc = fl.kc or 0
    -- the lens looks down the valley, and goes a little over half way with the skier's own turns
    local cyw = Course.yawAt(-p[3])
    local vyaw = lerp(cyw, atan(v[1], -v[3]), smooth(0.8, 2.5, hypot(v[1], v[3])))
    -- off the run and going slowly, the lens stands a little higher and further back: cam.lost 0..1
    -- (the turn toward the run's middle, cam.ryaw, was multiplied by 0 in the original: removed)
    do
        local s0 = -p[3]
        local eo
        if Course.rich then eo = Course.offRun(p[1], p[3])
        else local c = Course.at(s0, _ca); eo = abs(p[1] - c.cx) - c.hw end
        local to = 0
        if G.mode == "run" then to = smooth(3, 16, eo) * lerp(0.2, 1, smooth(8, 3.5, sp)) end
        spring(cam, "lost", first and 0 or to, to > (cam.lost or 0) and 1.6 or 1.0, dtq)
    end
    local lost = cam.lost or 0
    local cyl = cyw
    cam.cyaw = damp((cam.cyaw == nil or first) and cyl or cam.cyaw, cyl, 1.3, dtq)
    cam.yaw = damp(cam.yaw, cam.cyaw + clamp((vyaw - cam.cyaw) * 0.55 * (1 - 0.3 * lost), -0.7, 0.7), 2.4, dtq)
    -- drift toward the inside of the turn
    local sbs = S.sbStand
    cam.side = damp(cam.side, S.lean * 0.55 + ((sbs and sbs ~= 0) and 0 or S.beta) * 0.5, 2.2, dtq)
    cam.roll = damp(cam.roll, -S.lean * 0.20, 5, dtq)
    -- the camera rides low; in a hard turn it sinks a little more
    cam.low = damp(cam.low or 0, sat(abs(S.lean) / 0.8) * (1 - kc), 3, dtq)
    local CL = G.camL
    -- on a steep pitch the lens rides higher and nearer, and looks down the fall line
    do
        local s0 = -p[3]
        local sl = (Course.at(s0 - 14, _ca).baseY - Course.at(s0 + 14, _cb).baseY) / 28
        cam.steep = damp(cam.steep or 0, smooth(0.44, 0.58, sl), 1.2, dtq)
        cam.slA = damp((cam.slA == nil or first) and atan(max(0, sl)) or cam.slA, atan(max(0, sl)), 1.0, dtq)
    end
    -- (pcue c: on a pitch the lens may look down past the fifth-below-the-top line, and stands up to 1.6 m higher
    -- and 0.8 m further back)
    local slA = cam.slA or 0
    local slX = smooth(0.2, 0.55, slA) * 0.85 * max(0, slA - 0.12)
    local slH = smooth(0.2, 0.55, slA)
    -- among trees the lens closes up on the skier, sits lower and opens a touch: cam.wood 0..1 (wood b)
    do
        local s0 = -p[3]
        local c = Course.at(s0, _ca)
        local e = abs(p[1] - c.cx) - c.hw
        local to = max(smooth(0.15, 0.75, max(c.glade, Course.at(s0 + sp, _cb).glade)), smooth(4, 16, e) * smooth(0.3, 0.7, c.forest))
        spring(cam, "wood", to, to > (cam.wood or 0) and 2 or 0.9, dtq)
        if not MU.truthy(to) and cam.wood < 1e-4 then cam.wood = 0; cam.woodV = 0 end      -- (JS `!to`)
    end
    -- the picture of this kind of run (SHOTS_C), taken over through springs some three seconds long
    -- (version c never swings round the skier nor keeps low in a gully: cam.shO and cam.shG stay 0)
    do
        local sg = Course.segAt(-p[3])
        local T = (G.mode ~= "title") and SHOTS_C[sg.type] or SH0
        if not T then T = SH0 end
        local w = 1.3
        spring(cam, "shH", T[1], w, dtq); spring(cam, "shF", T[2], w, dtq); spring(cam, "shK", T[3], w, dtq)
        cam.shO = 0; cam.shG = 0
    end
    -- (the jump swing, cam.jw / cam.ja, is forced to 0 by the owner, 2026-11-12: removed)
    cam.jw = 0; cam.ja = 0
    -- the title page: the lens looks toward the sun or the moon (when it is up and somewhere ahead; else a little left
    -- of the valley), and is swung round the figure until the skier stands on the right third
    local idl = cam.idle == nil and 1 or cam.idle
    local sd = sunDir()
    do
        local look = cam.yaw + G.titleYaw
        if sd then
            local el = asin(clamp(sd[2], -1, 1))
            local da = atan(sd[1], -sd[3]) - look
            da = atan(sin(da), cos(da))
            look = look + da * smooth(-0.03, 0.03, el) * smooth(1.1, 0.7, abs(da))
        end
        local psi = look + atan(aspect * tan(cam.fov / 2) / 3)
        cam.tLook = first and look or damp(cam.tLook, look, 2, dt)
        cam.tPsi = first and psi or damp(cam.tPsi, psi, 2, dt)
    end
    local orb = cam.shO + idl * (cam.tPsi - cam.yaw)
    -- (each stroke of a double-pole push gives the lens a small pull; leaving the gate gives one such pull)
    local drvT
    if (S.dp or 0) > 0 then drvT = bell(0.22, 0.36, 0.5, 0.7, S.dp) else drvT = cam.launch or 0 end
    local drive = spring(cam, "drv", drvT, 9, dtq)
    cam.launch = damp(cam.launch or 0, 0, 3.5, dt)
    -- (in the air it draws back a little, the more the higher the skier is over the snow)
    spring(cam, "hA", first and 0 or max(0, fl.fr - fl.sg), 5, dtq)
    -- the lens: wider with speed (and in the air, on a stroke, among trees), then the section's own (cam.shF)
    local fovS = lerp(CL.f0, CL.f1, k) + 0.10 * smooth(29, 41, sp) + 0.05 * kc + 0.035 * drive + CL.wf * cam.wood
    local fovT = fovS + cam.shF
    -- the distance; the title page stands a metre further back
    local dist = lerp(CL.d0, CL.d1, k) - 0.75 * min(sp, 46) / 16 - 0.45 * cam.steep + 0.3 * kc + smin(0.3 * cam.hA, 1.4, 0.7)
        + 0.12 * drive - CL.wd * cam.wood + 0.7 * lost + 0.8 * slH
    dist = dist + 1.0 * idl
    -- (from 80 km/h up the distance gives back what the widening takes, so the figure holds about a fifth even tucked;
    -- a narrower lens for the section stands back by as much)
    do
        local lag = sp / 16
        local zc = (1 - tan(CL.f0 / 2) / tan(fovS / 2)) * smooth(22, 32, sp)
        dist = (dist + lag) * (1 - zc - 0.08 * smooth(25, 33, sp)) * tan(fovS / 2) / tan(fovT / 2) - lag
    end
    -- (on the title page the lens stands lower, so that pitched up to the sun it still has the skis in the picture)
    local hC = lerp(CL.h0, CL.h1, k) - 0.3 * cam.low + 0.6 * cam.steep - CL.wh * cam.wood + cam.shH - 0.95 * idl
        + 0.55 * lost + 1.6 * slH
    local yo = cam.yaw + orb
    local dx, dz, rx, rz = sin(yo), -cos(yo), cos(yo), sin(yo)
    local a = cam.anchor
    -- (snowboard: on the snow the lens follows the hips across the picture, SBCAM)
    local ax, az = p[1], p[3]
    do
        local on = boardOn() and G.skierPelvis ~= nil
        local sbT = 0
        if on and S.contact and not S.air then sbT = (G.sbCam == nil) and 1 or G.sbCam end
        cam.sbW = damp(cam.sbW == nil and 0 or cam.sbW, sbT, 3, dtq)
        if on and cam.sbW > 1e-3 then
            local w = G.skierPelvis()
            if w then
                local cx0, cz0 = cos(cam.yaw + orb), sin(cam.yaw + orb)
                local l = (w[1] - root.pos[1]) * cx0 + (w[3] - root.pos[3]) * cz0
                if MU.isfinite(l) and abs(l) < 2 then ax = ax + cx0 * l * cam.sbW; az = az + cz0 * l * cam.sbW end
            end
        end
    end
    a[1] = damp(a[1], ax, 16, dtq); a[3] = damp(a[3], az, 16, dtq); a[2] = damp(a[2], fl.fr, 9, dtq)
    -- before the run the lens idles: a slow drift from side to side, always turned back toward the figure
    cam.idle = damp(cam.idle == nil and 1 or cam.idle, G.mode == "title" and 1 or 0, 1.2, dt)
    local sway = cam.idle * 1.3 * sin(G.t * 0.12)
    local cx = a[1] - dx * dist + rx * (cam.side + sway)
    local cz = a[3] - dz * dist + rz * (cam.side + sway)
    -- (the tree dodge is off, the owner 2026-11-12: 14_trees.js fades what stands against the lens)
    cam.dodge = 0
    -- height: follow the snow under the camera with a spring that tracks a steady descent exactly but rounds off bumps
    local gy = Course.height(cx, cz, 2)
    local bm = Course.bumps(cx, cz)
    local mF = spring(cam, "mF", 0.8 * bm * smooth(0, 0.5, kc), 5, dtq)
    if first then cam.dip = 0; cam.dipV = 0; cam.fk = 0; cam.fkV = 0; cam.shk = 0 end
    if first or dt <= 0 then
        cam.gy = gy; cam.gv = 0; cam.tPrev = gy; cam.hOff = hC; cam.ys = p[2]; cam.yv = v[2]; cam.oS = gy + hC - p[2]
        cam.fl = gy + 0.7 + mF; cam.flP = cam.fl; cam.flV = 0; cam.hA = 0; cam.hAV = 0
    else
        -- (the floor the lens keeps above, cam.fl: 0.7 m over the snow, and a thing with weight)
        local g7 = gy + 0.7 + mF
        weighted(cam, "fl", g7, cam.flV, 4.5, dt, 3)
        local T = gy + smooth(0, 0.3, kc) * (cam.fl - g7)
        local w = 7.5
        local vT = clamp((T - cam.tPrev) / dt, -40, 40)
        cam.tPrev = T
        cam.gv = cam.gv + (w * w * (T - cam.gy) + 2 * w * (vT - cam.gv)) * dt
        cam.gy = cam.gy + cam.gv * dt
        -- (with the skier in the air a second spring follows the skier's own body, late)
        local ws = 3.6
        cam.yv = cam.yv + (ws * ws * (p[2] - cam.ys) + 2 * ws * (v[2] - cam.yv)) * dt
        cam.ys = cam.ys + cam.yv * dt
    end
    -- between banks (a gully, the trough of a turn in deep snow) the lens rides higher
    local bankT = clamp(0.45 * (max(Course.height(cx + rx * 7, cz + rz * 7, 2), Course.height(cx - rx * 7, cz - rz * 7, 2)) - gy - 0.5), 0, 2.4)
    cam.bank = damp(cam.bank or 0, bankT, 2.2, dtq)
    -- (and over a mogul field a hand higher)
    cam.hOff = damp(cam.hOff, hC + cam.bank + 0.25 * bm, 2.5, dtq)
    -- (in flight the lens follows the body late, and low: it sinks to about the level of the knees)
    cam.oS = damp(cam.oS, lerp(cam.gy + cam.hOff - cam.ys, lerp(1.25, 0.05, smooth(0.5, 2, fl.fr - fl.sg)), smooth(0.05, 0.6, kc)), 5, dtq)
    -- (a landing presses the lens down for a moment)
    spring(cam, "dip", fl.soak or 0, 12, dtq)
    -- ...and that flight line keeps clear of the snow under the lens, by a wide corner
    local fly = smax(cam.ys + cam.oS, cam.gy + 0.7 + mF, 1.2 + 0.2 * cam.hA)
    local cpos = cam.pos
    cpos[1] = cx; cpos[3] = cz
    cpos[2] = cmax(lerp(cam.gy + cam.hOff, fly, kc) - 0.3 * cam.dip, cam.fl, 0.4)
    -- and it never drops below the skier's knees (except through a jump: there the lens is late on purpose)
    do
        local lo = fl.fr + 0.55 - 4 * kc * kc
        local y = cpos[2]
        cpos[2] = 0.5 * (y + lo + sqrt((y - lo) * (y - lo) + 0.09))
    end
    -- (the lens kick, G.fovKick: a heavy landing sets it, the lens opens a touch and closes again)
    spring(cam, "fk", G.fovKick, 14, dt)
    cam.fovB = damp(first and fovT or cam.fovB, fovT, 3, dtq)
    cam.fov = cam.fovB + cam.fk
    -- frame the skier in the lower part of the picture, by the snow under the skis
    local hd = hypot(p[1] - cpos[1], p[3] - cpos[3])
    if hd == 0 or MU.isnan(hd) then hd = 1 end    -- (JS `|| 1`)
    local th = tan(cam.fov / 2)
    local eFeet = atan(fl.fr - 0.1 - cpos[2], hd)
    local eHead = atan(fl.fr + 1.85 - cpos[2], hd)
    local pitchT = atan(fl.sg - 0.1 - cpos[2], hd) + atan((CL.kf + cam.shK - 0.05 * cam.idle) * th)
    -- (on the title page the lens is pitched by the sun instead, so that it stands a fifth of the way down the frame)
    local pT = pitchT
    if cam.idle > 0.001 and sd then
        local el = asin(clamp(sd[2], -1, 1))
        local saz = atan(sd[1], -sd[3])
        local hh = atan(aspect * th)
        local da = saz - cam.tLook
        da = atan(sin(da), cos(da))
        pT = lerp(pitchT, el - atan(0.47 * th * cos(da)), cam.idle * smooth(-0.03, 0.03, el) * smooth(hh + 0.15, hh - 0.1, abs(da)))
    end
    -- (looking down a steep pitch the level line stays at least a fifth of the frame below the top edge)
    do
        local ph = -atan(0.62 * th) - slX * (1 - (cam.idle or 0))
        pT = lerp(pT, smax(pT, ph, 0.03), 1 - idl)
    end
    -- ...and the skis never leave by the lower edge, nor the head by the upper (rounded limits, shaping the aim
    -- before the ease; the eased value cam.pitchS is never written back by them)
    local pMax = eFeet + atan((0.90 - 0.2 * cam.idle) * th)
    local pMin = eHead - atan(0.74 * th)
    local pLo = min(pMin, pMax)
    local function lim(x) return smin(smax(x, pLo, 0.03), pMax, 0.03) end
    if first or cam.pitchS == nil then cam.pitchS = lim(pT) else cam.pitchS = damp(cam.pitchS, lim(pT), 4.5, dtq) end
    cam.pitch = lim(cam.pitchS)
    G.fovKick = damp(G.fovKick, 0, 3, dt)
    G.shake = damp(G.shake, 0, 5, dt)
    cam.shk = damp(cam.shk, G.shake, 30, dt)
    local sh, t = cam.shk, G.t
    -- (only the one-off jolts: a landing, a fall, a bough)
    local ox, oy = vnoise1(t * 17, 1) * sh, vnoise1(t * 19, 2) * sh
    -- (the glance at something beside us, cam.pull, is off: removed)
    cam.pull = 0
    -- (dA: never below half a metre, or an atan2 of nothing over less than nothing turns the lens round)
    local dA = max(dist, 0.5)
    local ly = yo + atan(-sway, dA) * 0.85 + (cam.tLook - cam.tPsi) * cam.idle
    local cp = cos(cam.pitch)
    local f = { sin(ly) * cp, sin(cam.pitch), -cos(ly) * cp }
    cam.fwd = f
    -- (a tree gone by close, untouched: the lens ducks a finger's breadth, Feel.dip)
    local pos = { cpos[1] + rx * ox, cpos[2] + oy - (Feel.dip or 0), cpos[3] + rz * ox }
    -- (the last word, the same for every lens: the corners of the picture stay out of the snow; it only lifts)
    pos[2] = pos[2] + Course.nearLift(pos[1], pos[2], pos[3], f[1], f[2], f[3], cam.fov, aspect, U.orNum(CO.R.cam.near, CO.CAM_NEAR), 0.05, cam.roll)
    -- other viewpoints (camera/Views.lua) take the lens over here; the chase camera keeps running underneath
    local viewOver = G.viewCam and G.viewCam(dt, cam, pos, f) or false
    G.hasViewOverride = viewOver
    if viewOver then return end
    CO.setCamera(pos, { pos[1] + f[1], pos[2] + f[2], pos[3] + f[3] }, UP, cam.fov, cam.roll + vnoise1(t * 13, 3) * sh * 0.5 + (Feel.roll or 0))
end

CC.updateCamera = updateCamera
G.updateCamera = updateCamera

return CC
