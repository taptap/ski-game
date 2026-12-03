-- The other places to put the lens (first person, the ski tips, at snow level, above, either side, in front, far
-- off) and looking around. Port of Cold Smoke's src/07b_views.js, installed as G.viewCam: the chase camera
-- (camera/ChaseCam.lua) keeps running underneath and calls it at its very end; it may set the camera itself and
-- return true. Every third-person view is the same rig with a different handful of numbers, eased by critically
-- damped springs (W = 12.5, the angle round the figure wrapped, the distance eased as its log): a change of view is a
-- swing round the figure, never a straight line through it. A switch first adopts the picture on the screen. First
-- person is reached by rising over the helmet and settling into the eyes (fpc, 0.42 s); the ski tips through the
-- helmet and down (tpc, 0.36 s). Looking around (right-button drag, I J K L, a second finger) turns whichever view
-- shows and lets go by itself.
--
-- Only the variants players see are ported (tips a, fptuck a, fphand b; docs/port/01-gameplay-core.md Appendix A).
-- The original's DOM listeners: the view keys are polled from the engine's input once a frame (Views.pollInput, called
-- from G.viewCam); the pointers come from core/Input.lua (Input.lookDX / lookDY / lookTwo / lookDrag).
-- Coordinates are the original's (x right, y up, downhill -z); arrays are 1-based {x, y, z}.
--
-- Hooks this reads from the figure port (all optional; see the fallbacks in fpPose):
--   G.skierSolve(pose, board) -> { head = {x,y,z}, footL = m, footR = m } in the figure's own space (nil on the board,
--       as the original's Skier.solveBoard(pose) throws there)
--       (X right, Y along G.root.nrm, Z backward; m: a 4x4 column-major matrix as a 1-based array of 16, so
--       m[13..15] is the translation), solved for THIS frame's pose (the original's Skier.solve).
--   G.skierDrawnHead() -> {x,y,z}, figure space: the head as the figure was last drawn (the original's Skier.world).
--   G.fpvArmsOn() -> true while the first-person arms are drawn (07d_fpv.js Fpv.carryOn() && Fpv.vis).
--   G.fpvTick(dt, fpc, tk): the first-person arms / poles / skis (07d_fpv.js Fpv.tick).
-- Outputs: G.view, G.views, G.setView, G.nextView, G.look, G.viewEdge, G.fpBody, G.fpIn, CameraOut.state.focus,
-- CameraOut.R.cam.near (0.10 m inside the helmet).

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local U = require("camera.CamUtil")
local CO = require("camera.CameraOut")
local Feel = require("camera.Feel")

local sin, cos, tan, atan, asin, sqrt, exp, log = math.sin, math.cos, math.tan, math.atan, math.asin, math.sqrt, math.exp, math.log
local abs, max, min = math.abs, math.max, math.min
local PI = math.pi
local clamp, sat, lerp, smooth, damp = MU.clamp, MU.sat, MU.lerp, MU.smooth, MU.damp
local hypot, vnoise1 = MU.jshypot, MU.vnoise1
local wrap, orNum, smax, smin = U.wrap, U.orNum, U.smax, U.smin

local V = {}

local S, root = G.s, G.root

-- ---------------------------------------------------------------- the views (07b_views.js L13-52)

-- az: where the lens stands (0 behind, + to the skier's right, PI in front); d: how far off on the map; h: how high
-- over the snow; tf, th: the looked-at point (m ahead of the skier, m above the feet); fov; rk: how far it banks with
-- the lean; buzz: rattle at speed (m); mg: the least it keeps above the snow; al: how much of the skier's height in
-- the air it rises by (and stands back by up to a third again)
local VD = {
    low = { az = 0.82, d = 2.0, h = 0.27, tf = 3.2, th = 0.80, fov = 1.22, rk = 0.12, buzz = 0.006, mg = 0.20, al = 0.7 },
    high = { az = 0, d = 8.6, h = 5.6, tf = 8.5, th = 0.5, fov = 0.98, rk = 0.05, buzz = 0, mg = 0.5, al = 0.2 },
    left = { az = -1.36, d = 6.2, h = 1.05, tf = 1.6, th = 0.95, fov = 0.92, rk = 0, buzz = 0.002, mg = 0.4, al = 0.3 },
    right = { az = 1.36, d = 6.2, h = 1.05, tf = 1.6, th = 0.95, fov = 0.92, rk = 0, buzz = 0.002, mg = 0.4, al = 0.3 },
    front = { az = PI, d = 6.6, h = 0.9, tf = -0.4, th = 1.0, fov = 0.92, rk = -0.08, buzz = 0.002, mg = 0.4, al = 0.3 },
    far = { az = 2.6, d = 25, h = 1.8, tf = -0.6, th = 1.0, fov = 0.235, rk = 0, buzz = 0, mg = 0.8, al = 0.2 },
    -- first person: the lens at the centre of the head. tilt: how far below the snow ahead the eyes rest; tips: where
    -- the ski tips are held at the lowest (1 = the bottom edge); sky: where the horizon may climb to at most; fovK:
    -- how much the lens opens with speed; rollK: how much of the lean tips the horizon; follow: how far the eyes go
    -- with the skis; near: the near plane (m); arm / armT: hands carried higher and further forward (m: up, ahead;
    -- armT more again in a full tuck, fptuck a); turn: how far the lens leaves the middle of the helmet as it bows
    fp = { fov = 1.52, fovK = 0.10, tilt = -0.16, tips = 0.90, sky = 0.76, rollK = 0.34, follow = 0.8, up = 0.03, near = 0.10,
           arm = { 0.14, 0.14 }, armT = { -0.14, -0.03 }, turn = 0.15 },
    -- the ski tips (Variants 'tips' a: down among the knees, the tips large): the first-person numbers, and at0 / at1
    -- (m above the snow under the skier, m ahead of the boots), pk, side, centre, edge (how much harder the picture's
    -- edges tear: G.viewEdge), slideY / slideMax / close / gather / flat / lens / blur / sink (for 07d_fpv / 10_spray)
    tips = { fov = 1.64, fovK = 0.10, tilt = 0.0, tips = 0.56, sky = 0.80, rollK = 0.31, follow = 0.9, at0 = 0.44, at1 = 0.42, pk = 1,
             side = 0, centre = 0.8, edge = 1.6, slideY = -0.50, slideMax = 0.30, close = 0.04, gather = 1, flat = 0.55, lens = 0.06,
             blur = 0.04, sink = 0.020 },
}
G.viewDefs = VD
V.VD = VD
G.views = {
    { id = "chase", name = "追尾" }, { id = "fp", name = "第一人称" }, { id = "tips", name = "雪板尖" }, { id = "low", name = "贴雪" },
    { id = "high", name = "俯瞰" }, { id = "left", name = "左侧" }, { id = "right", name = "右侧" }, { id = "front", name = "正面" },
    { id = "far", name = "远摄" },
}
G.view = "chase"
G.viewEdge = 1

local W = 12.5        -- every number of the rig is a critically damped spring: all but there in 0.4 s
-- ld: log of d; ts: the looked-at point's sideways offset; ra: a bank carried over as it is
local KEYS = { "az", "ld", "h", "tf", "ts", "th", "fov", "rk", "ra", "buzz", "mg", "al" }
local cur, vel, to, tg = {}, {}, {}, {}
for _, k in ipairs(KEYS) do cur[k] = 0.0; vel[k] = 0.0; to[k] = 0.0; tg[k] = 0.0 end
local B = {
    init = false, px = 0.0, pz = 0.0, yaw = 0.0, cyaw = 0.0, lean = 0.0, kick = 0.0, gy = 0.0, gv = 0.0, gPrev = 0.0, gInit = true,
    pit = 0.0, pInit = true, res = { 0.0, 0.0, 0.0 }, focus = 7.5, near0 = 0.0, shk = 0.0, ak = 0.0, eA = 0.0, fl = 0.0, flV = 0.0,
    flOK = false, vT = nil,
}
V.B = B
-- looking around: yaw / pit as shown, ty / tp asked for, idle: seconds since the controls were last touched; keys
-- I J K L; drag: the right mouse button is held; two: a finger is turning the view
local look = { yaw = 0.0, pit = 0.0, ty = 0.0, tp = 0.0, idle = 9.0, hold = false, keys = {}, drag = nil, two = false, on = false }
G.look = look
-- what is wanted and where the rig has got to (07b_views.js L60-63)
local want, snap, tp, rigOn, tw, fpc, fpOn, tpc, tipOn = nil, false, "chase", false, 9.0, 0.0, false, 0.0, false
local function mk() return { p = { 0.0, 0.0, 0.0 }, f = { 0.0, 0.0, -1.0 }, fov = 1.0, roll = 0.0, yawRaw = 0.0, pitRaw = 0.0 } end
local D, R, C, O, CH, rel = mk(), mk(), mk(), mk(), mk(), mk()
local relOK = false
V.poses = { D = D, R = R, C = C, O = O, CH = CH }     -- (for tests)

--- Switch to the view `id` (eased; instant: cut straight to it). Returns the view now asked for.
---@param id string
---@param instant boolean|nil
---@return string
function G.setView(id, instant)
    local ok = false
    for _, v in ipairs(G.views) do if v.id == id then ok = true; break end end
    if not ok then return G.view end
    if instant then snap = true end
    if id ~= G.view then G.view = id; want = id end
    return id
end

--- The next view in the list (dir < 0: the previous one), as V and Shift+V do.
---@param dir number
---@return string
function G.nextView(dir)
    local n, i = #G.views, 0
    for j, v in ipairs(G.views) do if v.id == G.view then i = j - 1; break end end
    local k = ((i + (dir < 0 and -1 or 1)) % n + n) % n
    return G.setView(G.views[k + 1].id)
end

-- ---------------------------------------------------------------- keys and pointers (07b_views.js L75-112)
-- The pointers are core/Input.lua's: it splits the fingers as the original did (the first on the picture steers;
-- one added while it steers turns the view; two put down together both turn it and the steering lets go) and keeps
-- the right mouse button from steering. It hands over this frame's pull (Input.lookDX / lookDY, logical px),
-- Input.lookTwo (a finger is turning the view) and Input.lookDrag (the right button is held on the picture).
-- The keys that belong to the views (V, Shift+V, 1-9, I J K L) are read here.

--- Whether this module reads the view keys (the UI may switch it off while a menu is open).
V.inputOn = true

local function dpr()
    if graphics and graphics.GetDPR then
        local d = graphics:GetDPR()
        if d and d > 0 then return d end
    end
    return 1
end

-- the picture is taken hold of and pulled: drag right and the view turns left, drag down and it tips up (a whole
-- width is a little over half a turn). dx, dy and the width in logical pixels, as the original's CSS pixels.
local function pull(dx, dy)
    local w = ((graphics and graphics:GetWidth()) or CO.R.W) / dpr()
    local s = 3.6 / max(w, 320)
    look.ty = look.ty - dx * s; look.tp = look.tp + dy * s; look.idle = 0
end
V.pull = pull

local DIGITS, PAD = nil, nil

--- The original's key listeners as a poll of the engine's input, and the pointer pull handed over by core/Input.lua.
--- Called once a frame from G.viewCam (core/Input.lua has already run this frame).
function V.pollInput()
    local I = package.loaded["core.Input"]
    if type(I) == "table" then
        local dx, dy = I.lookDX or 0, I.lookDY or 0
        if dx ~= 0 or dy ~= 0 then pull(dx, dy) end
        I.lookDX = 0.0; I.lookDY = 0.0          -- (consumed: a frame without Input.update must not pull again)
        look.two = I.lookTwo and true or false
        look.drag = I.lookDrag and true or nil
    end
    if not V.inputOn or not input then return end
    local L = look
    L.keys.I = input:GetKeyDown(KEY_I); L.keys.J = input:GetKeyDown(KEY_J)
    L.keys.K = input:GetKeyDown(KEY_K); L.keys.L = input:GetKeyDown(KEY_L)
    if input:GetQualifierDown(QUAL_CTRL) or input:GetQualifierDown(QUAL_ALT) then return end
    if input:GetKeyPress(KEY_V) then
        G.nextView(input:GetQualifierDown(QUAL_SHIFT) and -1 or 1)
        return
    end
    if not DIGITS then
        DIGITS = { KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9 }
        PAD = { KEY_KP_1, KEY_KP_2, KEY_KP_3, KEY_KP_4, KEY_KP_5, KEY_KP_6, KEY_KP_7, KEY_KP_8, KEY_KP_9 }
    end
    for i = 1, 9 do
        if input:GetKeyPress(DIGITS[i]) or input:GetKeyPress(PAD[i]) then
            if G.views[i] then G.setView(G.views[i].id) end
            return
        end
    end
end

-- the view comes back by itself: held for 0.8 s after the last touch of the controls, then eased home
local function lookStep(rdt, fp)
    local L = look
    local kx = (L.keys.L and 1 or 0) - (L.keys.J and 1 or 0)
    local ky = (L.keys.I and 1 or 0) - (L.keys.K and 1 or 0)
    if kx ~= 0 or ky ~= 0 then L.ty = L.ty + kx * 1.9 * rdt; L.tp = L.tp + ky * 1.3 * rdt end
    if kx ~= 0 or ky ~= 0 or L.drag or L.two or L.hold then L.idle = 0 else L.idle = L.idle + rdt end
    -- (round the figure almost all the way; from inside the helmet as far as a neck turns, and no further down to
    -- the side than clears the shoulder)
    local my = fp and 0.95 or 2.9
    local up = fp and 0.7 or 0.95
    local dn = fp and 0.7 * sqrt(max(1 - L.ty * L.ty / 0.92, 0.02)) or 1.15
    L.ty = clamp(L.ty, -my, my); L.tp = clamp(L.tp, -dn, up)
    if L.idle > 0.8 then
        local r = 5.5 * smooth(0.8, 1.15, L.idle)
        L.ty = damp(L.ty, 0, r, rdt); L.tp = damp(L.tp, 0, r, rdt)
    end
    L.yaw = damp(L.yaw, L.ty, 16, rdt); L.pit = damp(L.pit, L.tp, 16, rdt)
    if L.idle > 0.8 and abs(L.ty) + abs(L.tp) + abs(L.yaw) + abs(L.pit) < 4e-4 then L.ty = 0; L.tp = 0; L.yaw = 0; L.pit = 0 end
    L.on = L.yaw ~= 0 or L.pit ~= 0
end

-- ---------------------------------------------------------------- small helpers (L129-142)

-- the snow under a lens: the highest of the fine surface there and a step either way
local function snow(x, z) return Course.snowTop(x, z) end
-- what the rig's height is counted from: the same, never under the broad lie of the slope
local function base(x, z) return max(Course.height(x, z, 2), snow(x, z)) end
-- y held above lo, with a smooth join k wide
local function over(y, lo, k)
    local d = y - lo
    if d >= k then return y elseif d <= -k then return lo end
    return lo + (d + k) * (d + k) / (4 * k)
end
local function setF(o, yaw, pit)
    local cp = cos(pit)
    o.f[1] = sin(yaw) * cp; o.f[2] = sin(pit); o.f[3] = -cos(yaw) * cp
end
local function copy(o, a)
    o.p[1] = a.p[1]; o.p[2] = a.p[2]; o.p[3] = a.p[3]; o.f[1] = a.f[1]; o.f[2] = a.f[2]; o.f[3] = a.f[3]; o.fov = a.fov; o.roll = a.roll
end
-- between two poses (directions are turned, not cut across)
local function mix(o, a, b, t)
    for i = 1, 3 do o.p[i] = a.p[i] + (b.p[i] - a.p[i]) * t end
    local ya, pa = atan(a.f[1], -a.f[3]), asin(clamp(a.f[2], -1, 1))
    local yb, pb = atan(b.f[1], -b.f[3]), asin(clamp(b.f[2], -1, 1))
    setF(o, ya + wrap(yb - ya) * t, pa + (pb - pa) * t)
    o.fov = a.fov + (b.fov - a.fov) * t; o.roll = a.roll + (b.roll - a.roll) * t
end

-- ---------------------------------------------------------------- the third-person rig (L144-217)

-- the numbers that would put the rig exactly where pose a is now
local function eqv(a, o)
    local sy, cy = sin(B.yaw), cos(B.yaw)
    local p = root.pos
    local ox, oz = a.p[1] - p[1], a.p[3] - p[3]
    local d = hypot(ox, oz)
    o.az = atan(ox * cy + oz * sy, -ox * sy + oz * cy); o.ld = log(max(d, 0.3)); o.h = a.p[2] - base(a.p[1], a.p[3])
    local L = d + 3
    local tx, tz = a.p[1] + a.f[1] * L - p[1], a.p[3] + a.f[3] * L - p[3]
    o.tf = tx * sy - tz * cy; o.ts = tx * cy + tz * sy; o.th = a.p[2] + a.f[2] * L - p[2]
    o.fov = a.fov - B.kick; o.rk = 0; o.ra = a.roll; o.buzz = 0; o.mg = 0; o.al = 0
end
local function rigXZ(o)
    local sy, cy = sin(B.yaw), cos(B.yaw)
    local d = exp(cur.ld) * (1 + 0.55 * cur.al * B.ak)
    local ca, sa = cos(cur.az), sin(cur.az)
    o[1] = root.pos[1] + (-sy * ca + cy * sa) * d; o[3] = root.pos[3] + (cy * ca + sy * sa) * d
end
-- where the rig stands and what it looks at, from its numbers as they are (nothing is advanced here)
local function rigPose(o)
    rigXZ(o.p)
    local x, z = o.p[1], o.p[3]
    local sy, cy = sin(B.yaw), cos(B.yaw)
    local p = root.pos
    -- (on its way from one view to another it arcs up a little, the more the faster it travels)
    local lift = 1.5 * (1 - exp(-exp(cur.ld) * hypot(vel.az, vel.ld) / 30))
    o.p[2] = over(B.gy + cur.h + lift + cur.al * B.eA, (B.flOK and B.fl or snow(x, z)) + cur.mg, 0.15)
    local tx = p[1] + sy * cur.tf + cy * cur.ts - x
    local tz = p[3] - cy * cur.tf + sy * cur.ts - z
    local ty = p[2] + cur.th - o.p[2]
    o.yawRaw = atan(tx, -tz); o.pitRaw = atan(ty, orNum(hypot(tx, tz), 1e-3))
    -- (no banking with the body in the air: a horizon that rolls with a lean nobody can see reads as falling over)
    o.fov = cur.fov + B.kick; o.roll = cur.ra - B.lean * cur.rk * (1 - B.ak)
end
-- take the rig to pose a as it stands (so whatever happens next starts from the picture on the screen)
local function adopt(a)
    eqv(a, cur)
    for _, k in ipairs(KEYS) do vel[k] = 0; tg[k] = cur[k] end
    B.flOK = false
    B.gy = base(a.p[1], a.p[3]); B.gv = 0; B.gPrev = B.gy; B.gInit = false; B.pit = asin(clamp(a.f[2], -1, 1)); B.pInit = false
    rigPose(R)
    for i = 1, 3 do B.res[i] = a.p[i] - R.p[i] end       -- (what the snow limit moved is let go of over a quarter second)
end
local function target(o)
    local v = VD[tp]
    o.az = v.az; o.ld = log(v.d); o.h = v.h; o.tf = v.tf; o.ts = 0; o.th = v.th; o.fov = v.fov; o.rk = v.rk; o.ra = 0
    o.buzz = v.buzz; o.mg = v.mg; o.al = v.al or 0
end
local _xz = { 0.0, 0.0, 0.0 }
local function rigStep(dt, rdt, o)
    if tp == "chase" then eqv(CH, to) else target(to) end
    -- in the air: how airborne (eased), and the skier's height over the snow as the flight takes it
    do
        local fl = G.flight or {}
        local ak = S.airK or 0
        B.ak = (dt > 0) and damp(B.ak, ak, ak > B.ak and 5 or 2.2, dt) or ak
        local eT = max(0, (fl.fr or 0) - (fl.sg or 0)) * sat(2 * ak)
        B.eA = (dt > 0) and damp(B.eA, eT, 9, dt) or eT
    end
    local e, el = exp(-W * rdt), exp(-26 * rdt)
    for _, k in ipairs(KEYS) do
        -- (what it is sent to arrives over a few frames: a spring let go all at once starts with a jolt)
        local q = tg[k] - to[k]
        if k == "az" then q = wrap(q) end
        local g = to[k] + q * el
        tg[k] = g
        local x = cur[k] - g
        if k == "az" then x = wrap(x) end
        local b = vel[k] + W * x
        cur[k] = g + (x + b * rdt) * e; vel[k] = (vel[k] - W * b * rdt) * e
    end
    cur.az = wrap(cur.az)
    -- height: the snow under the lens, followed by a spring that tracks a steady descent exactly and rounds bumps off
    -- (the snow's rate may change by no more than 4 g)
    rigXZ(_xz)
    local g = base(_xz[1], _xz[3])
    if B.gInit or dt <= 0 then
        B.gy = g; B.gv = 0; B.vT = nil; B.gInit = false
    else
        local vR = clamp((g - B.gPrev) / dt, -40, 40)
        local w = 7.5
        if B.vT == nil then B.vT = vR else B.vT = B.vT + clamp(vR - B.vT, -40 * dt, 40 * dt) end
        local vT = B.vT
        B.gv = B.gv + (w * w * (g - B.gy) + 2 * w * (vT - B.gv)) * dt; B.gy = B.gy + B.gv * dt
    end
    B.gPrev = g
    -- (the least height over the snow is kept from a floor that rises with the snow at once but falls after it
    -- like a thing dropped)
    do
        local fT = snow(_xz[1], _xz[3])
        if not B.flOK or dt <= 0 then
            B.fl = fT; B.flV = 0; B.flOK = true
        else
            local n = B.fl + (B.flV - 20 * dt) * dt
            -- (KNOWN, kept as the original: the rate taken here includes the rig's own sweep over the slope, so a fast
            -- swing uphill across a steep run (far -> chase) launches the floor at up to 40 m/s and it flies 10-20 m up;
            -- the hand-back to the chase camera is then held on it and drops in one frame at tw = 0.6. dev/TestCamera
            -- reports it as a warning. A fix would cap the carried upward rate; left to the lead / owner.)
            if n <= fT then B.flV = clamp((fT - B.fl) / dt, -40, 40); B.fl = fT else B.flV = B.flV - 20 * dt; B.fl = n end
        end
    end
    rigPose(o)
    do
        local e2 = exp(-9 * rdt)
        for i = 1, 3 do B.res[i] = B.res[i] * e2; o.p[i] = o.p[i] + B.res[i] end
    end
    -- it looks at a point that rides with the skier: the tilt that takes is eased
    if B.pInit then B.pit = o.pitRaw; B.pInit = false else B.pit = damp(B.pit, o.pitRaw, 5, dt) end
    -- ...but in the air the frame holds the skier, boots and head inside the middle three quarters, and short of that
    -- tips up no further than leaves the horizon in the lower part (rounded limits, let go of after the landing)
    local akM = max(B.ak, S.airK or 0)
    if akM > 1e-3 then
        local fl = G.flight or {}
        local p = root.pos
        local fy = (fl.fr ~= nil) and fl.fr or p[2]
        local hd = orNum(hypot(p[1] - o.p[1], p[3] - o.p[3]), 1)
        local th = tan(o.fov / 2)
        local a = atan(0.72 * th)
        local pMax = atan(fy - 0.15 - o.p[2], hd) + a
        local pMin = atan(fy + 1.75 - o.p[2], hd) - a
        local q = smax(smin(B.pit, atan(0.72 * th), 0.04), min(pMin, pMax), 0.03)
        local g2 = smin(q, pMax, 0.03)
        B.pit = B.pit + (g2 - B.pit) * smooth(0, 0.25, akM)
    end
    setF(o, o.yawRaw, B.pit)
end
-- put the rig straight where its view wants it (only ever done while none of it shows)
local function place()
    target(to)
    for _, k in ipairs(KEYS) do cur[k] = to[k]; tg[k] = to[k]; vel[k] = 0 end
    cur.az = wrap(cur.az); B.gInit = true; B.pInit = true; B.flOK = false; B.res[1] = 0; B.res[2] = 0; B.res[3] = 0
end

-- ---------------------------------------------------------------- first person (L219-291)

local F = { init = true, yaw = 0.0, pit = 0.0, roll = 0.0, hy = 0.0, hv = 0.0, hPrev = 0.0, cx = 0.0 }
V.F = F
local HEAD0 = { 0, 1.45, -0.2 }
local FV = {}
local FK = { "fov", "fovK", "tilt", "tips", "sky", "rollK", "follow" }
local fpBody = { yaw = 0.0, roll = 0.0 }
local UP = { 0, 1, 0 }
-- (no figure port yet: boots a stance apart under the hips, flat on the snow; only for the tips' framing below)
local FOOT0 = {
    { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -0.11, 0, 0, 1 },
    { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.11, 0, 0, 1 },
}

--- Where the head is with no figure to ask (figure space): the original's HEAD0, lowered by the crouch and the tuck.
--- TODO(port): approximate; replaced by G.skierSolve once the figure port provides it.
local function headFallback()
    local ps = G.pose
    return { HEAD0[1], HEAD0[2] - 0.30 * sat((ps.crouch or 0.2) - 0.2) - 0.25 * sat(ps.tuck or 0), HEAD0[3] }
end

local function fpPose(dt, o, cyw, vyaw, k, tk)
    local v, p = FV, root.pos
    for _, q in ipairs(FK) do v[q] = lerp(VD.fp[q], VD.tips[q], tk) end
    -- where the head is this frame (the figure is only posed after the camera, so it is solved here for this frame's
    -- pose; on a snowboard the board's own solver, and the board's nose is kept in the picture)
    local brd = G.boardOn and G.boardOn() or false
    local sv, J = nil, nil
    if G.skierSolve then
        local ok, r = pcall(G.skierSolve, G.pose, brd)
        if ok and type(r) == "table" and r.head then sv = r; J = r.head end
    end
    if not J then
        J = (G.skierDrawnHead and G.skierDrawnHead()) or headFallback()
        sv = nil
    elseif not brd and G.fpvArmsOn and G.fpvArmsOn() and G.skierDrawnHead then
        -- (fphand b: while these arms are drawn the head is taken where the figure was last drawn with it, in its own
        -- space: the drawn figure's lean and crouch come in a little late, and its head stood up to 0.43 m from the
        -- bare solve in a hard turn)
        local h = G.skierDrawnHead()
        if h then J = h end
    end
    local Y = U.norm(root.nrm)
    local X = U.norm(U.cross(Y, U.mul(root.fwd, -1)))
    local Z = U.cross(X, Y)
    -- (the place over the skis rides with the snow under the skier)
    local T = VD.tips
    local tq = tk * T.pk
    local tx = T.side * clamp(G.pose.lean or 0, -1.2, 1.2)
    local jx, jy, jz = lerp(J[1], tx, tq), lerp(J[2] + VD.fp.up, T.at0, tq), lerp(J[3], -T.at1, tq)
    local hx = p[1] + X[1] * jx + Y[1] * jy + Z[1] * jz
    local hy = p[2] + X[2] * jx + Y[2] * jy + Z[2] * jz
    local hz = p[3] + X[3] * jx + Y[3] * jy + Z[3] * jz
    -- the eyes look down the valley and go most of the way with the skis, a little late
    local yT = B.cyaw + clamp((vyaw - B.cyaw) * v.follow, -1.0, 1.0)
    -- ...and rest on the snow a few lengths ahead, further off the faster it goes
    local Lg = 10 + 0.3 * S.speed
    local qy = F.init and yT or F.yaw
    local gq = Course.height(hx + sin(qy) * Lg, hz - cos(qy) * Lg, 2)
    -- ...and no higher than keeps the ski tips just inside the bottom of the picture, as long as that leaves a band
    -- of sky along the top (the tips' angle below the level, along the way the eyes face)
    local ta, tn2 = 0, 0
    local fv = v.fov + v.fovK * k + B.kick
    local th = tan(fv / 2)
    local qs, qc = sin(qy), cos(qy)
    local first = F.init or dt <= 0
    local mt = { 0.0, 0.0, 0.0 }      -- half way between the two tips, from the lens
    for i = 0, 1 do
        local m
        if sv then
            if brd then m = sv.boardM else m = (i == 1) and sv.footR or sv.footL end
        else
            -- (on the board the original never has a solve here: its Skier.solveBoard(pose) without a sec throws, so
            -- each tip takes ta += 0.52 (07b_views.js L251); G.skierSolve(pose, true) gives nil for the same reason)
            m = (not brd) and FOOT0[i + 1] or nil
        end
        if not m then
            ta = ta + 0.52
        else
            local yo, zo = brd and 0.03 or 0.125, brd and 0.12 or 0.96
            local a = m[13] + m[5] * yo - m[9] * zo
            local b = m[14] + m[6] * yo - m[10] * zo
            local c = m[15] + m[7] * yo - m[11] * zo
            local dx = p[1] + X[1] * a + Y[1] * b + Z[1] * c - hx
            local dy = p[2] + X[2] * a + Y[2] * b + Z[2] * c - hy
            local dz = p[3] + X[3] * a + Y[3] * b + Z[3] * c - hz
            ta = ta + 0.5 * atan(-dy, max(dx * qs - dz * qc, 0.05))
            -- (the tips taken at the snow, on the skis' own lines)
            local ex, ey, ez = m[5] * yo, m[6] * yo, m[7] * yo
            mt[1] = mt[1] + 0.5 * (dx - X[1] * ex - Y[1] * ey - Z[1] * ez)
            mt[2] = mt[2] + 0.5 * (dy - X[2] * ex - Y[2] * ey - Z[2] * ez)
            mt[3] = mt[3] + 0.5 * (dz - X[3] * ex - Y[3] * ey - Z[3] * ez)
            tn2 = tn2 + 1
        end
    end
    local pT = clamp(max(min(atan(gq + 0.3 - hy, Lg) + v.tilt, atan(v.tips * th) - ta), -atan(v.sky * th)), -1.0, 0.3)
    local lean = G.pose.lean or 0
    if F.init or dt <= 0 then
        F.yaw = yT; F.pit = pT; F.roll = -lean * v.rollK; F.hy = hy; F.hv = 0; F.init = false
    else
        F.yaw = damp(F.yaw, yT, 4.5, dt); F.pit = damp(F.pit, pT, 3.2, dt); F.roll = damp(F.roll, -lean * v.rollK, 6, dt)
        -- the neck takes the last of the chatter out (never by more than stays inside the helmet)
        local vT = clamp((hy - F.hPrev) / dt, -40, 40)
        local w = 9
        F.hv = F.hv + (w * w * (hy - F.hy) + 2 * w * (vT - F.hv)) * dt
        F.hy = clamp(F.hy + F.hv * dt, hy - 0.05, hy + 0.05)
    end
    F.hPrev = hy
    -- (where the eyes face and how the lens is tipped, the looking about left out: 07d_fpv.js holds the hands in it)
    fpBody.yaw = F.yaw; fpBody.roll = F.roll
    G.fpBody = fpBody
    -- a helmet camera shivers at a jolt and takes a landing in the neck: turns of the head, not travel
    local sh, t = 0.28 * B.shk, G.t
    local ly = clamp(look.yaw, -0.95, 0.95)
    local al = abs(ly)
    -- (looking to the side the eyes come up off the snow; and the head bows with the drive of a double-pole stroke)
    local ps = G.pose
    local dq = ps.dp or 0
    local dip = 0
    if dq > 0 then dip = sin(PI * sat((dq - 0.20) / 0.50)) * (1 - sat(ps.tuck or 0)) * (1 - smooth(0.14, 0.5, abs(ps.lean or 0))) end
    local yw = F.yaw + ly + vnoise1(t * 15, 6) * sh
    local pt = clamp(F.pit * (1 - 0.5 * smooth(0.2, 0.95, al)) + look.pit + vnoise1(t * 17, 7) * sh - 0.045 * dip * (1 - tk), -1.3, 1.0)
    setF(o, yw, pt)
    -- a head that bows or turns carries the eyes out over the chest, so the collar and shoulders stay behind the lens
    local tn = VD.fp.turn * (1 - tq) * max(smooth(0.3, 0.85, asin(clamp(root.fwd[2], -1, 1)) - pt), smooth(0.05, 0.5, al))
    local fl = orNum(hypot(root.fwd[1], root.fwd[3]), 1)
    o.p[1] = hx + root.fwd[1] / fl * tn; o.p[2] = F.hy; o.p[3] = hz + root.fwd[3] / fl * tn
    o.fov = fv; o.roll = F.roll * (1 - 0.6 * smooth(0.3, 0.95, al)) + vnoise1(t * 13, 8) * sh * 0.6
    -- the lens over the skis rides between them: moved across until the two tips stand either side of the middle of
    -- the picture's foot (most of the way, a tenth of a second late)
    local cx = 0
    if tq > 0 and tn2 == 2 and T.centre > 0 then
        local f = o.f
        local rl = orNum(hypot(f[1], f[3]), 1)
        local r0 = { -f[3] / rl, 0, f[1] / rl }
        local u0 = U.cross(r0, f)
        local cr, sr = cos(o.roll), sin(o.roll)
        local r = { r0[1] * cr + u0[1] * sr, r0[2] * cr + u0[2] * sr, r0[3] * cr + u0[3] * sr }
        local den = U.dot(X, r)
        if abs(den) > 0.3 then cx = clamp((mt[1] * r[1] + (mt[2] + hy - F.hy) * r[2] + mt[3] * r[3]) / den, -0.5, 0.5) * T.centre * tq end
    end
    F.cx = first and cx or damp(F.cx or 0, cx, 10, dt)
    o.p[1] = o.p[1] + X[1] * F.cx; o.p[2] = o.p[2] + X[2] * F.cx; o.p[3] = o.p[3] + X[3] * F.cx
end

-- in first person the hands are carried where a helmet camera sees them: a little higher and further forward, in a
-- tuck out in front of the chin; added to what the pose asked this frame, nothing kept (and what was added the frame
-- before is first taken off again should a pose not be asked afresh). In the air they are kept in front.
-- (fphand b: the pushing of the hands away from the picture's corners, which read where the joints were drawn, is
-- multiplied by 0 in the original with this version and is not ported)
local AR = { { 0, 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0 } }
local armsOn = false
local function fpArms(w)
    local ps, v = G.pose, VD.fp
    local tk = sat(ps.tuck or 0)
    local ay = (v.arm[1] + v.armT[1] * tk) * w
    local az = -(v.arm[2] + v.armT[2] * tk) * w
    local ai = sat(max((ps.air or 0) / 0.5, G.flight and (G.flight.w or 0) or 0)) * w
    for i = 0, 1 do
        local a = (i == 1) and ps.armR or ps.armL
        local m = AR[i + 1]
        if a and #a >= 3 then
            if a[1] == m[5] and a[2] == m[3] and a[3] == m[4] then a[1] = m[6]; a[2] = m[1]; a[3] = m[2] end
            local gk = 1 - sat(((i == 1) and ps.grabR or ps.grabL) or 0)
            local g = ai * gk
            local sd = (i == 1) and 1 or -1
            -- (in: only by as much as the figure has flung the hand out by its own air)
            local gx = sat(ps.air or 0) * gk * w
            m[6] = a[1]; m[1] = a[2]; m[2] = a[3]
            a[1] = a[1] + sd * (-0.30 * gx); a[2] = a[2] + ay + 0.02 * g; a[3] = a[3] + az - 0.14 * g
            m[5] = a[1]; m[3] = a[2]; m[4] = a[3]
        end
    end
    armsOn = w > 0
end

local function reinit()
    B.init = true; B.cyaw = Course.yawAt(-S.p[3]); B.yaw = B.cyaw; B.lean = S.lean; B.kick = G.fovKick
    B.gInit = true; B.pInit = true; B.flOK = false; B.res[1] = 0; B.res[2] = 0; B.res[3] = 0
    F.init = true; relOK = false
    if rigOn and tp ~= "chase" then place() else rigOn = false; tw = 9 end
end

-- ---------------------------------------------------------------- the view, at the end of the chase camera (L340-451)

--- Called by the chase camera at its end with its own lens (pos, f, cam.fov, cam.roll). Returns true when this
--- module has set the render camera itself.
---@param dt number game frame time
---@param cam table G.cam
---@param pos number[]
---@param f number[]
---@return boolean
local function viewCam(dt, cam, pos, f)
    local p, sp = root.pos, S.speed
    local k = smooth(6, 30, sp)
    local tsc = G.timeScale or 1
    local rdt = min(dt / (tsc > 0.02 and tsc or 1), 0.1)
    V.pollInput()
    if not B.init or hypot(p[1] - B.px, p[3] - B.pz) > 15 then reinit() end     -- the first frame, or a teleport
    B.px = p[1]; B.pz = p[3]
    -- the frame the third-person views are laid out in: down the valley, a little over half way with the turns
    local cyw = Course.yawAt(-S.p[3])
    local vyaw = (sp > 1.5) and atan(S.v[1], -S.v[3]) or cyw
    B.cyaw = damp(B.cyaw, cyw, 1.3, dt); B.yaw = damp(B.yaw, B.cyaw + clamp((vyaw - B.cyaw) * 0.55, -0.7, 0.7), 2.4, dt)
    B.lean = damp(B.lean, S.lean, 5, dt); B.kick = damp(B.kick, G.fovKick, 3, dt); B.shk = damp(B.shk, G.shake, 30, dt)
    lookStep(rdt, fpOn)
    -- the chase camera as it stands this frame (one-off jolts only)
    local shc = G.shake
    CH.p[1] = pos[1]; CH.p[2] = pos[2]; CH.p[3] = pos[3]; CH.f[1] = f[1]; CH.f[2] = f[2]; CH.f[3] = f[3]
    CH.fov = (cam.fov > 0) and cam.fov or 1; CH.roll = (cam.roll or 0) + vnoise1(G.t * 13, 3) * shc * 0.5
    -- ---- a change of view asked for since the last frame
    if snap then
        want = G.view
        fpc = (want == "fp" or want == "tips") and 1 or 0
        tpc = (want == "tips") and 1 or 0
        F.init = true
    end
    if want then
        if want == "fp" or want == "tips" then
            if fpc <= 0 then F.init = true end
            fpOn = true; tipOn = want == "tips"
        else
            fpOn = false; tipOn = false
            if fpc >= 0.999 or snap then
                -- (from inside the helmet none of the rig shows: it is simply put where it is wanted)
                tp = want; rigOn = want ~= "chase"; tw = 9
                if rigOn then place() end
            elseif want == "chase" then
                if rigOn and tp ~= "chase" then tw = 0 end
                tp = "chase"
            else
                if not rigOn then
                    adopt(CH)
                elseif tp == "chase" and tw > 0.2 and relOK then
                    for i = 1, 3 do rel.p[i] = rel.p[i] + p[i] end
                    adopt(rel)
                end
                tp = want; rigOn = true
            end
        end
        want = nil
    end
    snap = false
    -- (down to the skis only once the lens is nearly in the helmet, and out of the helmet only once it is most of the
    -- way back up from them)
    tpc = clamp(tpc + ((tipOn and fpc > 0.6) and rdt or -rdt) / 0.36, 0, 1)
    fpc = clamp(fpc + ((fpOn or tpc > 0.35) and rdt or -rdt) / 0.42, 0, 1)
    local tk = smooth(0, 1, tpc)
    -- how much more than elsewhere this view has the picture's edges tear at speed (1 = as everywhere)
    G.viewEdge = 1 + (VD.tips.edge - 1) * tk * smooth(0.7, 1, fpc)
    local rc = CO.R.cam
    if not B.near0 or B.near0 == 0 then B.near0 = orNum(rc.near, 0.25) end
    if armsOn or fpc > 0 then fpArms(smooth(0, 1, fpc)) end
    -- (turned or tipped well away from the way the lens looks, mid-spin or riding switch, the figure is left out and
    -- only the skis are drawn: G.fpIn, with a margin either way so it does not flicker)
    do
        local fq = G.flight and G.flight.q
        local yw = fq and abs(atan(sin(fq.yaw or 0), cos(fq.yaw or 0))) or 0
        local fp = fq and abs(atan(sin(fq.flip or 0), cos(fq.flip or 0))) or 0
        local swv = G.flight and G.flight.sw
        local sw = (swv and swv ~= 0) and 1 or 0
        local r = max(yw / 0.6, fp / 0.35, sw)
        local was = G.fpIn and true or false
        G.fpIn = fpc > 0 and ((was and r > 0.65) or (not was and r > 1))
    end
    if G.fpvTick then G.fpvTick(dt, fpc, tk) end
    -- nothing of ours showing: the chase camera goes on as it was
    if not rigOn and fpc <= 0 and not look.on then
        CO.state.focus = 0; B.focus = 7.5; relOK = false; rc.near = B.near0
        return false
    end
    -- ---- third person: the chase camera, the rig, or (on the way home) the rig handing over to the chase camera
    if not rigOn then
        copy(D, CH)
    else
        rigStep(dt, rdt, R)
        -- (its own small rattle, and the same landing jolt the chase camera takes)
        local sh, t = B.shk, G.t
        local rx, rz = cos(R.yawRaw), sin(R.yawRaw)
        local ox, oy = vnoise1(t * 17, 4) * sh, vnoise1(t * 19, 5) * sh
        R.p[1] = R.p[1] + rx * ox; R.p[2] = R.p[2] + oy; R.p[3] = R.p[3] + rz * ox
        R.roll = R.roll + vnoise1(t * 13, 9) * sh * 0.5
        if tp == "chase" then
            tw = tw + rdt
            mix(D, R, CH, smooth(0.28, 0.6, tw))
            if tw >= 0.6 then rigOn = false end
        else
            copy(D, R)
        end
    end
    for i = 1, 3 do rel.p[i] = D.p[i] - p[i] end
    rel.f[1] = D.f[1]; rel.f[2] = D.f[2]; rel.f[3] = D.f[3]; rel.fov = D.fov; rel.roll = D.roll; relOK = true
    -- looking around: the whole pose is swung about the skier (the figure keeps its place, the world goes round)
    if look.on and fpc < 1 then
        local cx, cy, cz = p[1], p[2] + 0.9, p[3]
        local a = look.yaw
        local ca, sa = cos(a), sin(a)
        local x, y, z = D.p[1] - cx, D.p[2] - cy, D.p[3] - cz
        local fx, fy, fz = D.f[1], D.f[2], D.f[3]
        local q
        q = x * ca - z * sa; z = x * sa + z * ca; x = q
        q = fx * ca - fz * sa; fz = fx * sa + fz * ca; fx = q
        -- (tipping up swings the lens down behind the figure until the snow stops it; after that only the view tips)
        local p0 = asin(clamp(fy, -1, 1))
        local b = clamp(p0 + look.pit, -1.35, 1.2) - p0
        local cb, sb = cos(b), sin(b)
        local fl = orNum(hypot(fx, fz), 1)
        local ax, az = -fz / fl, fx / fl
        local function rot(vx, vy, vz, o)
            local d = (ax * vx + az * vz) * (1 - cb)
            o[1] = vx * cb + (-az * vy) * sb + ax * d
            o[2] = vy * cb + (az * vx - ax * vz) * sb
            o[3] = vz * cb + (ax * vy) * sb + az * d
        end
        rot(x, y, z, D.p); D.p[1] = D.p[1] + cx; D.p[2] = D.p[2] + cy; D.p[3] = D.p[3] + cz
        rot(fx, fy, fz, D.f)
    end
    -- ---- never under the snow, never in the figure
    do
        local lt = min(1, 6 * (abs(look.yaw) + abs(look.pit)))
        local lk = rigOn and 1 or lt
        local mg = rigOn and lerp(cur.mg, max(cur.mg, 0.35), lt) or 0.35
        if lk > 0 then
            -- (the rig's floor, which falls after a lip like a weight; once swung round by hand the snow where the lens
            -- now is counts as well)
            local sn = snow(D.p[1], D.p[3])
            local y = over(D.p[2], ((rigOn and B.flOK) and max(B.fl, lerp(B.fl, sn, lt)) or sn) + mg, 0.15)
            D.p[2] = D.p[2] + (y - D.p[2]) * lk
            local hx, hz = D.p[1] - p[1], D.p[3] - p[3]
            local hd = orNum(hypot(hx, hz), 1e-3)
            local need = over(hd, 1.0 * smooth(2.6, 2.0, D.p[2] - p[2]), 0.2)
            if need > hd then
                D.p[1] = p[1] + hx / hd * (hd + (need - hd) * lk); D.p[3] = p[3] + hz / hd * (hd + (need - hd) * lk)
            end
        end
        -- (and whatever stopped the lens, the view tips no further than leaves the skier's hips inside it)
        if look.on then
            local dx, dy, dz = p[1] - D.p[1], p[2] + 0.9 - D.p[2], p[3] - D.p[3]
            local e = atan(dy, hypot(dx, dz))
            local a = atan(0.78 * tan(D.fov / 2))
            local pv = asin(clamp(D.f[2], -1, 1))
            if pv > e + a or pv < e - a then setF(D, atan(D.f[1], -D.f[3]), clamp(pv, e - a, e + a)) end
        end
    end
    -- ---- first person, and the way into it: up over the helmet, then down into the eyes
    local out = D
    if fpc > 0 then
        fpPose(dt, C, cyw, vyaw, k, tk)
        if fpc >= 1 then
            out = C
        else
            local sa, sb, so, hov = smooth(0, 0.75, fpc), smooth(0.5, 1, fpc), smooth(0.15, 0.85, fpc), 0.42
            mix(O, D, C, so)
            for i = 1, 3 do
                local h = C.p[i] + ((i == 2) and hov or 0)
                local a = D.p[i] + (h - D.p[i]) * sa
                O.p[i] = a + (C.p[i] - a) * sb
            end
            out = O
        end
    end
    -- the thrown snow keeps its depth in a window round the distance the lens is focused at
    do
        local d = hypot(D.p[1] - p[1], D.p[2] - p[2] - 0.9, D.p[3] - p[3])
        B.focus = damp(B.focus, (rigOn and tp ~= "chase" and not fpOn) and max(d + 3.5, 5) or 7.5, 7, rdt)
        CO.state.focus = B.focus
    end
    -- (inside the helmet the picture is drawn from closer in; not before the lens is inside)
    rc.near = B.near0 + (VD.fp.near - B.near0) * smooth(0.7, 1, fpc)
    -- (and, as for every lens, the corners of the picture out of the snow; not from inside the helmet)
    if fpc < 1 then
        out.p[2] = out.p[2] + Course.nearLift(out.p[1], out.p[2], out.p[3], out.f[1], out.f[2], out.f[3], out.fov, CO.R.W / CO.R.H, rc.near, 0.05, out.roll)
    end
    -- (a tree gone by close tips the lens a little: the flinch, camera/Feel.lua)
    CO.setCamera(out.p, { out.p[1] + out.f[1], out.p[2] + out.f[2], out.p[3] + out.f[3] }, UP, out.fov, out.roll + (Feel.roll or 0))
    return true
end

G.viewCam = viewCam
V.viewCam = viewCam

--- Where the transitions stand (for tests and the UI): fpc 0..1 into the helmet, tpc 0..1 down to the tips, tp the
--- third-person view underneath, rigOn whether the rig shows.
function V.state() return { fpc = fpc, tpc = tpc, tp = tp, rigOn = rigOn, tw = tw } end

return V
