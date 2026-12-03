-- Input: keys, mouse and touch drag, and the phone's tilt, turned into what the skiing reads. Port of Cold Smoke's
-- src/07_game.js `Input` (L2-L180) plus the finger split of 07b_views.js (L86-L112: the first finger on the picture
-- steers, the others turn the view).
--
-- Outputs (read by Physics, Flight, Pose, UI, Views):
--   Input.u       steering -1..1 (+ right)
--   Input.faT     fore/aft -1..1 (+ the weight on the shovels, - on the tails)
--   Input.jump    jump held (Space, or the touch button Input.btn.jump)
--   Input.tuck    accelerate held (Shift, or Input.btn.tuck): double-pole slow, tuck fast
--   Input.fa      the fore/aft keys' own spring (0 when none held); Input.kb the steering keys' spring
--   Input.drag    the steering finger / left mouse drag { id, x0, y0, x, y } in logical pixels, or nil
--   Input.mode    'touch' | 'tilt' (what steered last)
--   Input.used    the player has steered (|u| > 0.25 once)
--   Input.keys    { ArrowLeft, ArrowRight, ArrowUp, ArrowDown, KeyA, KeyD, KeyW, KeyS, Space, ShiftLeft, ShiftRight }
--   Input.lookDX, Input.lookDY  this frame's view pull from the other fingers / right mouse drag (logical px, the
--                 original's pull(dx, dy) arguments); Input.lookTwo: some finger is turning the view; Input.lookDrag:
--                 the right mouse button is held on the picture
-- Writable by others:
--   Input.btn.jump / Input.btn.tuck   the touch buttons (UI)
--   Input.script / Input.faScript     override steering / fore-aft (tests, replays, the test pilot, ring braking)
--   Input.mute                         a key code still held after the UI used it: reads as up until released
--   Input.zeroPending = true          "straight ahead" for the tilt is wherever the phone is held next (run start)
--   Input.isOverUI(px, py)            optional: true where a touch / click lands on the UI (physical pixels)
--   Input.onTiltOn()                  optional: called once when the tilt first arrives
--
-- Call Input.update(realDt) once per frame BEFORE Game.update, with the real (not slow-motion) frame time.
--
-- Only the Variants defaults are ported: keys d (a steering key only ever carves; the skid is asked for with the
-- weight forward), feel b (keys come on through critically damped springs), fa b (Up/W shovels, Down/S tails, Space
-- jumps, Shift accelerates), tilt a (the tilt only steers). Not ported: XR, the 小红书 container's gyroscope
-- integration, the iOS native shell's gamepad (I.pad).

local MU = require("core.MathUtil")

local abs, min, max, exp = math.abs, math.min, math.max, math.exp
local clamp, sign = MU.clamp, MU.sign

---@class InputDrag
---@field id integer
---@field x0 number
---@field y0 number
---@field x number
---@field y number

---@class SkiInput
---@field drag InputDrag|nil
---@field script number|nil
---@field faScript number|nil
---@field mute integer|nil
---@field isOverUI (fun(px: number, py: number): boolean)|nil
---@field onTiltOn fun()|nil
local I = {
    u = 0.0, fa = 0.0, faV = 0.0, faT = 0.0, faScript = nil, btn = { jump = false, tuck = false },
    jump = false, tuck = false, mode = "touch", tiltOK = false, tiltSeen = -1e9, gx = 0.0, zero = 0.0,
    pitch = 0.0, pitch0 = 0.0, keys = {}, drag = nil, kb = 0.0, kbV = 0.0, kHeld = 0.0, kWas = 0, script = nil,
    used = false, mute = nil, zeroPending = false, now = 0.0,
    lookDX = 0.0, lookDY = 0.0, lookTwo = false, lookDrag = false,
    touches = {},           -- touchID -> { x, y, steer, t0, travel, ui } (logical px; t0 in Input.now seconds)
    isOverUI = nil, onTiltOn = nil, listening = false, lookX = 0.0, lookY = 0.0,
    tiltSign = 1,           -- TODO(port): calibrate on devices (iOS raw SDL axes may be mirrored against Android)
}

-- ---------------------------------------------------------------- keys

-- the original's KeyboardEvent.code names -> engine key constants (looked up lazily: the constants are globals)
local KEYMAP = {
    { "ArrowLeft", "KEY_LEFT" }, { "ArrowRight", "KEY_RIGHT" }, { "ArrowUp", "KEY_UP" }, { "ArrowDown", "KEY_DOWN" },
    { "KeyA", "KEY_A" }, { "KeyD", "KEY_D" }, { "KeyW", "KEY_W" }, { "KeyS", "KEY_S" },
    { "Space", "KEY_SPACE" }, { "ShiftLeft", "KEY_LSHIFT" }, { "ShiftRight", "KEY_RSHIFT" },
}

local function pollKeys(inp)
    local K = I.keys
    for i = 1, #KEYMAP do
        local name, code = KEYMAP[i][1], _G[KEYMAP[i][2]]
        local down = code ~= nil and inp:GetKeyDown(code) or false
        -- (I.mute: a key the interface has used, held down still: a space that confirmed a menu or started the run is
        -- not also a jump. It reads as up until it is let go)
        if I.mute ~= nil and code == I.mute then
            if not down then I.mute = nil end
            down = false
        end
        K[name] = down
    end
end

--- The UI used this key (engine key code, e.g. KEY_SPACE): while it stays held it is not a game key.
---@param code integer
function I.muteKey(code)
    I.mute = code
    for i = 1, #KEYMAP do
        if _G[KEYMAP[i][2]] == code then I.keys[KEYMAP[i][1]] = false end
    end
end

--- Forget every held key and finger (focus lost, pause, menus), as the original's blur handler and UI did.
function I.clear()
    for k in pairs(I.keys) do I.keys[k] = false end
    I.drag = nil
    for id in pairs(I.touches) do I.touches[id] = nil end
    I.lookTwo = false; I.lookDrag = false
end

-- ---------------------------------------------------------------- screen size (logical pixels)

-- The original measured drags in CSS pixels against View.w / View.h (CSS). Here positions come in physical
-- pixels; dividing by the DPR gives the same physical drag length for the same steering on every screen.
local function dprOf()
    if graphics and graphics.GetDPR then
        local d = graphics:GetDPR()
        if d and d > 0 then return d end
    end
    return 1
end
local function viewWH(dpr)
    if graphics and graphics.GetWidth then
        local w, h = graphics:GetWidth(), graphics:GetHeight()
        if w and w > 0 and h and h > 0 then return w / dpr, h / dpr end
    end
    return 1280, 720
end
-- how far across (logical px) is full steering: a fifth of the smaller of the width, 1.4 heights and 900
local function dragScale(dpr)
    local W, H = viewWH(dpr)
    return min(W, H * 1.4, 900) * 0.2
end

local function overUI(px, py)
    if I.isOverUI then return I.isOverUI(px, py) and true or false end
    local UI = package.loaded["urhox-libs/UI"]
    if type(UI) == "table" and UI.FindWidgetAt and UI.GetScale then
        local s = UI.GetScale()
        if s and s > 0 then return UI.FindWidgetAt(px / s, py / s) ~= nil end
    end
    return false
end

-- ---------------------------------------------------------------- pointers (07_game.js L69-L73, 07b_views.js L89-L112)

local seen = {}         -- touchIDs present this frame (reused)
local MOUSE_ID = -1

local function lookFingers()
    local n = 0
    for _, q in pairs(I.touches) do if not q.steer and not q.ui then n = n + 1 end end
    return n
end
I.lookFingers = lookFingers

local function pollPointers(inp, dpr)
    I.lookDX, I.lookDY = 0.0, 0.0
    local nt = inp:GetNumTouches()
    if nt > 0 or next(I.touches) ~= nil then
        for k in pairs(seen) do seen[k] = nil end
        for i = 0, nt - 1 do
            local ts = inp:GetTouch(i)
            if ts then
                local id = ts.touchID
                local px, py = ts.position.x, ts.position.y
                local x, y = px / dpr, py / dpr
                seen[id] = true
                local q = I.touches[id]
                if not q then
                    -- a finger comes down. On the UI: none of the game's business
                    if overUI(px, py) then
                        I.touches[id] = { x = x, y = y, steer = false, t0 = I.now, travel = 0, ui = true }
                    else
                        local fresh = true
                        for _, o in pairs(I.touches) do if not o.ui then fresh = false end end
                        -- (the first finger of a fresh touch: whatever was still on the books is gone)
                        if fresh then
                            for k, o in pairs(I.touches) do if not o.ui then I.touches[k] = nil end end
                        end
                        local st = nil
                        for _, o in pairs(I.touches) do if o.steer then st = o end end
                        q = { x = x, y = y, steer = st == nil, t0 = I.now, travel = 0, ui = false }
                        I.touches[id] = q
                        if q.steer then
                            I.drag = { id = id, x0 = x, x = x, y0 = y, y = y }
                        else
                            -- (two put down together, the first not yet a quarter of a second old and not yet moved:
                            -- both turn the view, and the steering is left to the tilt or the keys)
                            local n = 0
                            for _, o in pairs(I.touches) do if not o.ui then n = n + 1 end end
                            if n == 2 and I.now - st.t0 < 0.25 and st.travel < 14 then
                                st.steer = false; I.drag = nil
                            end
                        end
                        I.lookTwo = lookFingers() > 0
                    end
                elseif not q.ui and (x ~= q.x or y ~= q.y) then
                    q.travel = q.travel + abs(x - q.x) + abs(y - q.y)
                    if q.steer then
                        if I.drag and I.drag.id == id then I.drag.x = x; I.drag.y = y end
                    else
                        local n = lookFingers()
                        if n > 0 then
                            I.lookDX = I.lookDX + (x - q.x) / n
                            I.lookDY = I.lookDY + (y - q.y) / n
                        end
                    end
                    q.x = x; q.y = y
                end
            end
        end
        -- fingers lifted
        for id, q in pairs(I.touches) do
            if not seen[id] then
                I.touches[id] = nil
                if I.drag and I.drag.id == id then I.drag = nil end
                if not q.ui then I.lookTwo = lookFingers() > 0 end
            end
        end
        return
    end
    -- the mouse (only while no finger is down: a touch screen's own emulated mouse is not a second pointer)
    local mp = inp:GetMousePosition()
    local px, py = mp.x, mp.y
    local x, y = px / dpr, py / dpr
    if MOUSEB_LEFT ~= nil then
        if inp:GetMouseButtonPress(MOUSEB_LEFT) and not overUI(px, py) then
            I.drag = { id = MOUSE_ID, x0 = x, x = x, y0 = y, y = y }
        elseif I.drag and I.drag.id == MOUSE_ID then
            if inp:GetMouseButtonDown(MOUSEB_LEFT) then I.drag.x = x; I.drag.y = y else I.drag = nil end
        end
    end
    -- (the right button drags the view round, 07b_views.js; it never steers)
    if MOUSEB_RIGHT ~= nil then
        if inp:GetMouseButtonPress(MOUSEB_RIGHT) and not overUI(px, py) then
            I.lookDrag = true; I.lookX = x; I.lookY = y
        elseif I.lookDrag then
            if inp:GetMouseButtonDown(MOUSEB_RIGHT) then
                I.lookDX = I.lookDX + (x - (I.lookX or x)); I.lookDY = I.lookDY + (y - (I.lookY or y))
                I.lookX = x; I.lookY = y
            else
                I.lookDrag = false
            end
        end
    end
end

-- ---------------------------------------------------------------- tilt (07_game.js L77-L94, L133, L155)

local TC = nil          -- urhox-libs TouchController, once tilt is asked for
local function touchController()
    if TC == nil then
        local ok, m = pcall(require, "urhox-libs.Input.TouchController")
        TC = ok and type(m) == "table" and m or false
    end
    return TC or nil
end

--- Gravity in the picture's frame, a unit vector (x right, y up the picture, z out of the glass), however found.
--- Across: its sideways part; forward/back: asin(-z) (unused with Variants 'tilt' a).
---@param x number
---@param y number
---@param z number
function I.onGrav(x, y, z)
    I.gx = x
    I.pitch = math.asin(clamp(-z, -1, 1))
    -- (however the phone is held as the run starts is 'straight ahead')
    if I.zeroPending then I.zero = clamp(I.gx, -0.3, 0.3); I.pitch0 = I.pitch; I.zeroPending = false end
    I.tiltSeen = I.now
    if not I.tiltOK then
        I.tiltOK = true
        if I.onTiltOn then I.onTiltOn() end
    end
end

--- Start listening to the tilt (the original asked the browser; here it switches the accelerometer on). Returns
--- true when the platform can have one. Safe to call repeatedly; a no-op on desktop.
---@return boolean
function I.requestTilt()
    local tc = touchController()
    if not tc then return false end
    tc.EnableAccelerometer()
    I.listening = true
    local plat = GetPlatform and GetPlatform() or ""
    return plat == "Android" or plat == "iOS"
end

--- Whether the tilt is live (a reading within the last 0.6 s).
---@return boolean
function I.tiltLive() return I.tiltOK and I.now - I.tiltSeen < 0.6 end

-- TODO(port): UNCALIBRATED. The engine gives the accelerometer as SDL joystick axes (-1..1, about 1 g full scale):
-- Android normalised to the screen's rotation, iOS raw device axes (signs may differ). The original's gx is the
-- sideways part of gravity in screen space (DeviceOrientation: cos(beta) * sin(gamma)); here the first axis stands in
-- for it, times Input.tiltSign. Dead zone 0.025 and full scale 0.40 are the original's and need checking on devices.
local function pollTilt()
    if not I.listening then return end
    local tc = touchController()
    if not tc or not tc.IsAccelerometerAvailable() then return end
    local ax, ay = tc.ReadAccelerometer()
    local gx = clamp((ax or 0) * (I.tiltSign or 1), -1, 1)
    local gy = clamp(ay or 0, -1, 1)
    local gz = -math.sqrt(max(0, 1 - gx * gx - gy * gy))
    I.onGrav(gx, gy, gz)
end

-- ---------------------------------------------------------------- init / update

--- Set up: where the platform hands out tilt without asking (phones), listen from the start, as the original did on
--- Android. Call once from Start().
function I.init()
    local plat = GetPlatform and GetPlatform() or ""
    if plat == "Android" or plat == "iOS" then I.requestTilt() end
end

--- One frame of input. dt: the REAL frame time (s), not slowed by the slow motion.
---@param dt number
function I.update(dt)
    I.now = I.now + dt
    local inp = input
    local dpr = dprOf()
    if inp then
        -- (focus lost: everything held is let go, as the original's blur handler)
        if inp.HasFocus and not inp:HasFocus() then
            I.clear()
        else
            pollKeys(inp)
            pollPointers(inp, dpr)
        end
    end
    pollTilt()
    local K = I.keys
    local k = ((K.ArrowRight or K.KeyD) and 1 or 0) - ((K.ArrowLeft or K.KeyA) and 1 or 0)
    -- (keys d: a steering key only ever carves, however long it is held: far = 0, a full key asks for 0.66. The held
    -- time is kept as the original keeps it)
    I.kHeld = (k ~= 0 and k == I.kWas) and I.kHeld + dt or 0
    I.kWas = k
    -- (feel b: a key is a leg pressing, not a switch: a critically damped spring, nine tenths of the way in 0.35 s,
    -- letting go in 0.2 s)
    do
        local want = k * 0.66
        local on = abs(want) >= abs(I.kb) and want * I.kb >= 0
        local w = on and 11 or 19
        local x, vv, e = I.kb - want, I.kbV or 0, exp(-w * dt)
        local bb = (vv + w * x) * dt
        I.kb = want + (x + bb) * e
        I.kbV = (vv - w * bb) * e
    end
    local t = 0
    -- (the tilt and the thumb together: the phone tipped steers, and a thumb across adds to it)
    local tl = 0
    if I.tiltLive() then
        local d = I.gx - I.zero
        tl = clamp(sign(d) * max(0, abs(d) - 0.025) / 0.40, -1, 1)
    end
    local L = nil
    if I.drag then
        L = dragScale(dpr)
        t = clamp((I.drag.x - I.drag.x0) / L, -1, 1)
        t = sign(t) * max(0, abs(t) - 0.04) / 0.96
        t = clamp(t + tl, -1, 1)
        I.mode = "touch"
    elseif I.tiltLive() then
        t = tl
        I.mode = "tilt"
    end
    t = clamp(t + I.kb, -1, 1)
    if I.script ~= nil then t = I.script end
    if abs(t) > 0.25 then I.used = true end
    I.u = t
    -- (fa b: Space jumps, Shift accelerates; on a touch screen the UI's buttons set I.btn)
    I.jump = (K.Space or I.btn.jump) and true or false
    I.tuck = (K.ShiftLeft or K.ShiftRight or I.btn.tuck) and true or false
    -- (fore/aft: Up / W the shovels (+1), Down / S the tails (-1), through the same kind of spring; the steering
    -- finger's height from where it came down does the same at the same scale as across)
    local kf = ((K.ArrowUp or K.KeyW) and 1 or 0) - ((K.ArrowDown or K.KeyS) and 1 or 0)
    do
        local want = kf
        local w = (abs(want) >= abs(I.fa) and want * I.fa >= 0) and 11 or 15
        local x, vv, ee = I.fa - want, I.faV, exp(-w * dt)
        local bb = (vv + w * x) * dt
        I.fa = want + (x + bb) * ee
        I.faV = (vv - w * bb) * ee
    end
    local f = I.fa
    if I.drag and I.drag.y0 ~= nil then
        local dy = clamp((I.drag.y0 - I.drag.y) / (L or dragScale(dpr)), -1, 1)
        f = f + sign(dy) * max(0, abs(dy) - 0.08) / 0.92
    end
    I.faT = clamp(I.faScript ~= nil and I.faScript or f, -1, 1)
end

return I
