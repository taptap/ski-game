-- 拍照: the moment held dead still, and the lens in the player's own hands. Port of Cold Smoke's src/19d_photo.js
-- (https://github.com/huiskylabs/cold-smoke, MIT, Copyright (c) 2026 Huisky); the overlay is modes/PhotoUI.lua.
--
-- From the pause menu's 拍照 (the UIApp hook `photo`): nothing of the world steps any more - the skier, the snow in
-- the air, the thrown spray, the weather, the clouds, the animals, the sky's clock all stand where they are (main.lua
-- stops advancing App.t) - every word of the interface goes (the UI root is swapped for the overlay), and the player
-- moves the lens freely round the skier, turns it, zooms and takes the picture. The chase camera is untouched: on the
-- way out the game's lens is put back exactly as it was.
--
-- How the world is stopped: while Photo.on, scripts/main.lua hands its frames to photoFrame() instead of the game's
-- step (the original's App.photoFrame). Photo.frame(real) reads the hands and moves the lens; then main brings up to
-- date only what depends on where the lens stands, with dt = 0: the terrain and the trees round it, the sky / air /
-- spray uniforms, Globals (u_time frozen), the post chain (the motion blur draws nothing at dt = 0). The floating
-- origin is held still (the lens never goes more than 60 m from the skier).
--
-- The picture: the interface is switched off (UI.SetEnabled(false)) for a few frames and the back buffer read
-- (Graphics:TakeScreenShot), so no word or button is ever in it; it is written as a PNG into the game's own save
-- folder, Photos/ColdSmoke_<seed>_<YYYYMMDD-HHMMSS>.png, and the toast says where. The engine has no album or share
-- sheet (engine-docs/recipes/sdk.md: no share interface), so the original's phone card (保存到相册 / 继续拍) is not
-- offered: see docs/port/verify-photo.md for that gap.
--
-- API:
--   Photo.init(camera)        once in Start(), after CameraOut.init and UIApp.init
--   Photo.can()               the menu is up, the boot is done, no change of mountain under way (19d_photo.js P.can)
--   Photo.enter() / Photo.exit()
--   Photo.frame(realDt)       each frame while Photo.on, first thing of main.lua's photo frame
--   Photo.snap()              take the picture (the shutter, Enter / P)
--   Photo.reset()             the lens back where it started (R)
--   Photo.words(on)           the words and buttons shown / put away (H)
--   Photo.on, Photo.shots, Photo.lastFile (relative to the save folder), Photo.lens (pos, yaw, pit, roll, fov, v)
--   Photo.script              tests: { mf, mr, mu } added to the keys every frame (-1..1)

local UI = require("urhox-libs/UI")
local CO = require("camera.CameraOut")
local Course = require("core.Course")
local A = require("ui.Anim")
local I18N = require("ui.I18N")
local S = require("ui.Style")
local PU = require("modes.PhotoUI")

local sin, cos, tan, exp, atan, asin, sqrt, floor, max = math.sin, math.cos, math.tan, math.exp, math.atan, math.asin,
    math.sqrt, math.floor, math.max

local function clamp(x, a, b) return x < a and a or (x > b and b or x) end
local function hypot(x, y) return sqrt(x * x + y * y) end

local function opt(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == "table" then return m end
    return nil
end
-- (looked up on first use: UrhoX's require leaves package.loaded empty)
local mods = {}
local function mod(name)
    local m = mods[name]
    if m == nil then m = opt(name) or false; mods[name] = m end
    return m or nil
end

local P = { on = false, shots = 0, lastFile = nil, lens = nil, script = nil }

local REACH = 60              -- the farthest the lens may go from the skier (m): the scene is made round the skier
local GROUND = 0.3            -- the least it keeps above the snow (m)
local FOV0, FOV1 = 0.18, 1.75
local SR = 54                 -- how far the stick's knob goes (CSS px)
local DIR = "Photos"
local UP = { 0.0, 1.0, 0.0 }

---@type Camera|nil
local camera_ = nil
local saved, cam, start = nil, nil, nil
local overlay, stale = nil, nil
local hideW = false
local ptr = {}                -- touchID -> { id, x0, y0, x, y, t0, role = 'look' | 'stick' } or { ui = true }
local mouse = nil             -- the mouse's drag (role 'look')
local stick, pinch = nil, nil
local vbtn = 0                -- ▲ (1) / ▼ (-1) held
local shoot = nil             -- { n }: frames since the interface was switched off for the picture
local pending = nil           -- the picture read, written to disk the next frame (after the flash is up)
local busy = false
local now = 0.0
local lastMM = 0
local lastW, lastH = 0, 0

-- ---------------------------------------------------------------- the lens
-- where it stands, which way it looks (yaw from -z toward +x, pitch above the horizon), its tilt and field of view
local function fwd(c)
    local cp = cos(c.pit)
    return sin(c.yaw) * cp, sin(c.pit), -cos(c.yaw) * cp
end

local function fromRender()
    local c = CO.R.cam
    local f = c.fwd
    return { pos = { c.pos[1], c.pos[2], c.pos[3] }, yaw = atan(f[1], -f[3]), pit = asin(clamp(f[2], -1, 1)), roll = 0.0,
        fov = clamp(c.fovY, FOV0, FOV1), v = { 0.0, 0.0, 0.0 }, ty = 0.0, tp = 0.0 }
end

-- within REACH of the skier, and GROUND over the snow round the lens (not only under it: Course.snowTop)
local function keepIn(p)
    local G = mod("core.Game")
    local s = G and G.root and G.root.pos
    if s then
        local dx, dy, dz = p[1] - s[1], p[2] - s[2], p[3] - s[3]
        local d = sqrt(dx * dx + dy * dy + dz * dz)
        if d > REACH then
            local k = REACH / d
            p[1], p[2], p[3] = s[1] + dx * k, s[2] + dy * k, s[3] + dz * k
        end
    end
    local h = Course.snowTop(p[1], p[3]) + GROUND
    if p[2] < h then p[2] = h end
    return p
end
P.keepIn = keepIn

local function zoom(k) cam.fov = clamp(cam.fov * k, FOV0, FOV1) end

-- the keys held this frame (the original's keys[e.code])
local function held(...)
    for i = 1, select("#", ...) do
        local code = select(i, ...)
        if code ~= nil and input:GetKeyDown(code) then return true end
    end
    return false
end

-- one frame of the lens: moved by whatever the player is holding
local function steer(dt)
    local c = cam
    -- looking: eased a little, so a flick of the mouse is a turn of the head and not a jump
    local kl = 1 - exp(-dt * 22)
    c.yaw = c.yaw + c.ty * kl; c.pit = c.pit + c.tp * kl
    c.ty = c.ty - c.ty * kl; c.tp = c.tp - c.tp * kl
    c.pit = clamp(c.pit, -1.45, 1.45)
    -- moving: across the map the way the lens faces (a level move: looking down does not drive it into the snow), and
    -- up or down
    local mf, mr, mu = 0.0, 0.0, 0.0
    local fast = false
    if input and not input:GetQualifierDown(QUAL_CTRL) then
        if held(KEY_W, KEY_UP) then mf = mf + 1 end
        if held(KEY_S, KEY_DOWN) then mf = mf - 1 end
        if held(KEY_D, KEY_RIGHT) then mr = mr + 1 end
        if held(KEY_A, KEY_LEFT) then mr = mr - 1 end
        if held(KEY_E, KEY_SPACE, KEY_PAGEUP) then mu = mu + 1 end
        if held(KEY_Q, KEY_PAGEDOWN) then mu = mu - 1 end
        fast = held(KEY_LSHIFT, KEY_RSHIFT)
        -- the horizon's tilt and the zoom from the keys
        if held(KEY_Z) then c.roll = clamp(c.roll - 0.6 * dt, -0.7, 0.7) end
        if held(KEY_C) then c.roll = clamp(c.roll + 0.6 * dt, -0.7, 0.7) end
        if held(KEY_MINUS, KEY_KP_MINUS) then zoom(exp(0.9 * dt)) end
        if held(KEY_EQUALS, KEY_KP_PLUS) then zoom(exp(-0.9 * dt)) end
    end
    if stick then mr = mr + stick.vx; mf = mf - stick.vy end
    mu = mu + vbtn
    local sc = P.script
    if sc then mf = mf + (sc.mf or 0); mr = mr + (sc.mr or 0); mu = mu + (sc.mu or 0) end
    -- (a long lens moves slower, as the picture would race)
    local sp = 3.2 * (fast and 3.2 or 1) * (0.55 + 0.45 * c.fov)
    local sy, cy = sin(c.yaw), cos(c.yaw)
    local w1, w2, w3 = (sy * mf + cy * mr) * sp, mu * sp * 0.75, (-cy * mf + sy * mr) * sp
    local kv = 1 - exp(-dt * 7)
    local v, p = c.v, c.pos
    v[1] = v[1] + (w1 - v[1]) * kv; v[2] = v[2] + (w2 - v[2]) * kv; v[3] = v[3] + (w3 - v[3]) * kv
    p[1] = p[1] + v[1] * dt; p[2] = p[2] + v[2] * dt; p[3] = p[3] + v[3] * dt
    keepIn(p)
    -- (and the near corners of the picture clear of the snow, whichever way it looks: Course.nearLift)
    local fx, fy, fz = fwd(c)
    p[2] = p[2] + Course.nearLift(p[1], p[2], p[3], fx, fy, fz, c.fov, CO.aspect(), CO.R.cam.near, 0.05, c.roll)
end

local function place()
    local c = cam
    local fx, fy, fz = fwd(c)
    local p = c.pos
    CO.setCamera(p, { p[1] + fx, p[2] + fy, p[3] + fz }, UP, c.fov, c.roll)
    CO.writeNode()
end

-- (the field of view as a 35 mm lens would have it, shown small at the foot)
local function lens()
    local mm = floor(12 / tan(cam.fov / 2) + 0.5)
    if mm ~= lastMM then lastMM = mm; PU.setMM(mm .. " mm") end
end

--- The lens back where it started.
function P.reset()
    if not start or not cam then return end
    cam.pos = { start.pos[1], start.pos[2], start.pos[3] }
    cam.yaw, cam.pit, cam.fov, cam.roll = start.yaw, start.pit, start.fov, 0.0
    cam.v = { 0.0, 0.0, 0.0 }
    cam.ty, cam.tp = 0.0, 0.0
end

-- ---------------------------------------------------------------- the words over the scene
local function hint()
    PU.setHint(I18N.t(PU.desk() and "拖动鼠标转视角 · WASD 移动 · Q E 升降 · 滚轮缩放 · Z C 歪斜 · R 复位 · H 隐藏文字"
        or "右边拖动转视角 · 左边摇杆移动 · 双指缩放"))
end

--- The words and buttons shown, or put away for an empty frame to look through (a tap brings them back).
---@param on boolean
function P.words(on)
    hideW = not on
    PU.words(on)
    -- (on a desk the pointer goes too: #app.desk #photo.bare #ph-surf { cursor: none })
    if PU.desk() and input then pcall(function() input.mouseVisible = on end) end
end

-- ---------------------------------------------------------------- the stick (left 40 % of a phone's frame)
local function uiScale()
    local k = UI.GetScale()
    return (k and k > 0) and k or 1
end
local function stickOn(q)
    local k = uiScale()
    stick = { id = q.id, x0 = q.x0, y0 = q.y0, vx = 0.0, vy = 0.0 }
    PU.stick(true, q.x0 / k, q.y0 / k)
end
local function stickMove(q)
    if not stick then return end
    local k = uiScale()
    local dx, dy = (q.x - stick.x0) / k, (q.y - stick.y0) / k
    local l = hypot(dx, dy)
    if l > SR then dx = dx * SR / l; dy = dy * SR / l end
    stick.vx, stick.vy = dx / SR, dy / SR
    PU.knob(dx, dy)
end
local function stickOff()
    if stick then PU.stick(false) end
    stick = nil
end

-- ---------------------------------------------------------------- the hands: a finger or the mouse on the scene
local function overButton(px, py)
    local k = uiScale()
    return UI.FindWidgetAt(px / k, py / k) ~= nil
end

local function lookers()
    local a, b = nil, nil
    for _, o in pairs(ptr) do
        if not o.ui and o.role == "look" then
            if not a then a = o elseif not b then b = o end
        end
    end
    return a, b
end

local function move(q, x, y, isMouse)
    local dx, dy = x - q.x, y - q.y
    q.x, q.y = x, y
    if dx == 0 and dy == 0 then return end
    if q.role == "stick" then stickMove(q); return end
    if pinch and (q.id == pinch.a or q.id == pinch.b) then
        local a, b = ptr[pinch.a], ptr[pinch.b]
        if not a or not b then return end
        local d = max(hypot(a.x - b.x, a.y - b.y), 1)
        zoom(pinch.d / d)
        pinch.d = d
        return
    end
    -- drag right: the lens turns right. A drag across the frame's height turns it by about its own field of view, so
    -- the scene stays under the finger
    local H = graphics:GetHeight()
    local k = (isMouse and 1.15 or 1.0) * cam.fov / max(H, 1)
    cam.ty = cam.ty + dx * k
    cam.tp = cam.tp - dy * k
end

local function up(q)
    if q.role == "stick" then stickOff() end
    if pinch and (q.id == pinch.a or q.id == pinch.b) then pinch = nil end
    -- a tap (no drag) with the words put away brings them back
    if hideW and q.role == "look" and now - q.t0 < 0.3 and hypot(q.x - q.x0, q.y - q.y0) < 10 * uiScale() then P.words(true) end
end

local seen = {}
local function pollPointers()
    local nt = input:GetNumTouches()
    for k in pairs(seen) do seen[k] = nil end
    for i = 0, nt - 1 do
        local ts = input:GetTouch(i)
        if ts then
            local id = ts.touchID
            local x, y = ts.position.x, ts.position.y
            seen[id] = true
            local q = ptr[id]
            if not q then
                if overButton(x, y) then
                    ptr[id] = { ui = true }
                else
                    q = { id = id, x0 = x, y0 = y, x = x, y = y, t0 = now, role = "look" }
                    if x < graphics:GetWidth() * 0.4 and not stick then q.role = "stick"; stickOn(q) end
                    ptr[id] = q
                    local a, b = lookers()
                    if a and b then pinch = { a = a.id, b = b.id, d = max(hypot(a.x - b.x, a.y - b.y), 1) } end
                end
            elseif not q.ui then
                move(q, x, y, false)
            end
        end
    end
    for id, q in pairs(ptr) do
        if not seen[id] then
            ptr[id] = nil
            if not q.ui then up(q) end
        end
    end
    if nt > 0 or next(ptr) ~= nil then return end
    -- (no finger down: whatever ▲ / ▼ was held is let go, even if its release was missed)
    if vbtn ~= 0 then PU.holdShown(vbtn, false); vbtn = 0 end
    -- the mouse (only while no finger is down: a touch screen's own emulated mouse is not a second pointer)
    local mp = input:GetMousePosition()
    if input:GetMouseButtonPress(MOUSEB_LEFT) and not overButton(mp.x, mp.y) then
        mouse = { id = -1, x0 = mp.x, y0 = mp.y, x = mp.x, y = mp.y, t0 = now, role = "look" }
    elseif mouse then
        if input:GetMouseButtonDown(MOUSEB_LEFT) then move(mouse, mp.x, mp.y, true) else up(mouse); mouse = nil end
    end
    local wh = input:GetMouseMoveWheel()
    if wh ~= 0 then zoom(exp(clamp(-wh * 100, -120, 120) * 0.0016)) end
end

local function letGo()
    ptr = {}; mouse = nil; pinch = nil
    stickOff()
    if vbtn ~= 0 then PU.holdShown(vbtn, false) end
    vbtn = 0
end

local function pollKeys()
    if input:GetQualifierDown(QUAL_CTRL) then return end
    -- (Esc / Backspace, and a phone's own back key)
    if input:GetKeyPress(KEY_ESCAPE) or input:GetKeyPress(KEY_BACKSPACE) or (KEY_AC_BACK and input:GetKeyPress(KEY_AC_BACK)) then
        P.exit()
        return
    end
    if input:GetKeyPress(KEY_RETURN) or input:GetKeyPress(KEY_P) or input:GetKeyPress(KEY_KP_ENTER) then P.snap() end
    if input:GetKeyPress(KEY_H) then P.words(hideW) end
    if input:GetKeyPress(KEY_R) then P.reset() end
end

-- ---------------------------------------------------------------- the picture
local function fileName()
    local base = "ColdSmoke_" .. tostring(Course.seed or 0) .. "_" .. os.date("%Y%m%d-%H%M%S")
    local rel = DIR .. "/" .. base .. ".png"
    local n = 1
    while fileSystem and fileSystem:FileExists(rel) and n < 100 do
        n = n + 1
        rel = DIR .. "/" .. base .. "-" .. n .. ".png"
    end
    return rel
end

-- where the file went, as the toast says it: the whole path on a desk (the save folder's root), the folder's own
-- name in the hands (nothing outside the game can open it there)
local function where(rel)
    if PU.desk() then
        local root = nil
        local fn = rawget(_G, "GetSaveUserdataRoot")
        if type(fn) == "function" then
            local ok, r = pcall(fn)
            if ok and type(r) == "string" then root = r end
        end
        if root then return (root:gsub("\\", "/")) .. rel end
    end
    return rel
end

local function write(img)
    local rel = fileName()
    local ok = pcall(function() fileSystem:CreateDir(DIR) end) and img:SavePNG(rel)
    if ok then
        P.lastFile = rel
        PU.toast("已保存", where(rel))
        print(string.format("[Photo] saved %s (%d x %d)", rel, math.floor(img.width), math.floor(img.height)))
    else
        PU.toast("没能拍下来")
        print("[Photo] could not write " .. rel)
    end
end

local function grab()
    local img = Image()
    local ok = graphics ~= nil and graphics:TakeScreenShot(img)
    UI.SetEnabled(true)
    busy = false
    if not ok then
        PU.toast("没能拍下来")
        print("[Photo] TakeScreenShot failed")
        return
    end
    P.shots = P.shots + 1
    PU.flash()
    pending = img
end

--- Take the picture: the interface goes for three frames, then the back buffer is read and kept as a PNG.
function P.snap()
    if not P.on or busy then return end
    busy = true
    shoot = { n = 0 }
    UI.SetEnabled(false)
end

-- ---------------------------------------------------------------- in and out
local function build()
    if stale then stale:Destroy(); stale = nil end
    local old = overlay
    overlay = PU.build({
        back = function() P.exit() end,
        reset = function() P.reset() end,
        hide = function() P.words(false) end,
        shoot = function() P.snap() end,
        hold = function(v, down)
            if down then vbtn = v elseif vbtn == v then vbtn = 0 end
            PU.holdShown(v, down)
        end,
    })
    UI.SetRoot(overlay)
    -- (the old overlay may be the one whose button is being handled right now: destroyed on the next build)
    stale = old
    lastW, lastH = S.size()
    lastMM = 0
    letGo()
    P.words(not hideW)
    hint()
    lens()
end

---@param camera Camera
function P.init(camera)
    camera_ = camera
end

--- Whether the photo mode can be entered now (19d_photo.js P.can): the menu is up, the game has booted, no other
--- mountain is being laid out and the picture is not dipped to black.
---@return boolean
function P.can()
    if P.on then return false end
    local U = mod("ui.App")
    if not U or not U.state then return false end
    local st, open = U.state()
    if not open or st == "load" or st == "starting" or st == "leaving" then return false end
    if U.busy and U.busy() then return false end
    return true
end

---@return boolean
function P.enter()
    if not P.can() then return false end
    local c = CO.R.cam
    -- every parameter of the game's lens, kept as the very tables it was drawn with (camera/Feel.lua tells the set it
    -- turned itself by identity) and put back on the way out
    saved = { pos = c.pos, fwd = c.fwd, up = c.up, right = c.right, fovY = c.fovY, near = c.near, far = c.far,
        roll = c.roll, root = UI.GetRoot(), mouseVisible = input and input.mouseVisible }
    c.near = CO.CAM_NEAR
    -- the picture at its full sharpness while it holds still (the governor, core/Quality.lua, may have drawn it
    -- smaller to keep a run smooth; it waits while Photo.on)
    local Q = mod("core.Quality")
    if Q and type(Q.scale) == "number" and Q.scale ~= 1 and Q.fit then
        saved.scale = Q.scale
        Q.scale = 1.0
        pcall(Q.fit)
        if Q.applyScale then pcall(Q.applyScale) end
    end
    cam = fromRender()
    P.lens = cam
    start = { pos = { cam.pos[1], cam.pos[2], cam.pos[3] }, yaw = cam.yaw, pit = cam.pit, fov = cam.fov }
    -- (FPV: the first-person drawing kept while the lens is near where it started, figures/Fpv.lua; 19d_photo.js fpHere)
    local Fpv = mod("figures.Fpv")
    if Fpv and Fpv.photoEnter then Fpv.photoEnter(cam.pos) end
    shoot, pending, busy = nil, nil, false
    hideW = false
    P.on = true
    local In = mod("core.Input")
    if In and In.clear then In.clear() end
    build()
    return true
end

function P.exit()
    if not P.on then return end
    P.on = false
    if shoot then UI.SetEnabled(true) end
    shoot, busy = nil, false
    if pending then write(pending); pending = nil end
    letGo()
    local c, s = CO.R.cam, saved
    saved = nil
    local Fpv = mod("figures.Fpv")
    if Fpv and Fpv.photoExit then Fpv.photoExit() end   -- (FPV)
    if s then
        c.pos, c.fwd, c.up, c.right = s.pos, s.fwd, s.up, s.right
        c.fovY, c.near, c.far, c.roll = s.fovY, s.near, s.far, s.roll
        if s.mouseVisible ~= nil and input then pcall(function() input.mouseVisible = s.mouseVisible end) end
        local Q = mod("core.Quality")
        if s.scale and Q and Q.fit then
            Q.scale = s.scale
            pcall(Q.fit)
            if Q.applyScale then pcall(Q.applyScale) end
        end
    end
    CO.writeNode()
    -- the last frame's lens forgotten: no smear from where the photo lens stood (the streaks of the air and the spray
    -- reproject through Globals' previous view, the motion blur through PostFx's)
    local Gl = mod("render.Globals")
    if Gl and camera_ then
        local t, _, _, rt = Gl.get("u_time")
        Gl.update(t, 0, rt, camera_)
    end
    local PF = mod("fx.PostFx")
    if PF and PF.cut then PF.cut() end
    if s and s.root then UI.SetRoot(s.root) end
    if overlay then stale = overlay; overlay = nil end
    local In = mod("core.Input")
    if In and In.clear then In.clear() end
end

-- ---------------------------------------------------------------- one frame
--- Each frame while Photo.on (real dt): the picture's steps, the hands, the lens; main.lua then draws the scene
--- again with dt = 0.
---@param dt number
function P.frame(dt)
    if not P.on then return end
    now = now + dt
    if pending then write(pending); pending = nil end
    if shoot then
        shoot.n = shoot.n + 1
        if shoot.n >= 3 then shoot = nil; grab() end
    end
    local w, h = S.size()
    if math.abs(w - lastW) > 0.5 or math.abs(h - lastH) > 0.5 then build() end
    if input then
        -- (the window lost: whatever was held is let go, as the original's blur handler)
        if input.HasFocus and not input:HasFocus() then
            letGo()
        else
            pollKeys()
            if not P.on then return end
            pollPointers()
        end
    end
    steer(dt)
    place()
    local Fpv = mod("figures.Fpv")
    if Fpv and Fpv.photoAt then Fpv.photoAt(cam.pos) end   -- (FPV)
    A.update(dt)
    PU.frame(dt)
    lens()
end

return P
