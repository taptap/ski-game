-- The render camera and the floating origin: the camera half of the original's 90_render.js (R.cam, setCamera,
-- updateOrigin), plus the one place where the game's coordinates meet the engine's.
--
-- Inside Lua everything stays in the original frame (right-handed: x right, y up, downhill = -z) and in double
-- precision. The engine is left-handed with +Z forward, and its node transforms are float32, so positions are
-- written relative to a floating origin and with z negated (docs/port/00-plan.md 2.1/2.2):
--     toUrho(x, y, z) = Vector3(x - O.x, y - O.y, -(z - O.z)),   directions (x, y, -z).
-- Negating z is a reflection, so the original's camera basis (right, up, fwd), which is left-handed as a set of
-- columns (right x up = -fwd), becomes a proper rotation once each axis has its z negated. That rotation is the
-- camera node's world rotation (engine cameras look along local +Z with +X right and +Y up).
--
-- Per frame: G.update runs the cameras (camera/ChaseCam.lua, camera/Views.lua), which call setCamera; then
-- CO.apply() moves the floating origin by R.cam.pos (broadcast to onShift subscribers) and writes the engine camera;
-- camera/Feel.lua's update turns the lens last (the wind's buffet) and writes the node again (CO.writeNode).
-- CO.state stands in for the original's App.state (focus, drift, dust, fogDensity written here; wind read).

local MU = require("core.MathUtil")
local U = require("camera.CamUtil")

local floor, abs, deg = math.floor, math.abs, math.deg

local CO = {}

CO.CAM_NEAR = 0.25       -- the original's CAM_NEAR (02_shaderlib.js L132)
CO.CAM_FAR = 14000       -- CAM_FAR

--- Renderer-side state, named as in 90_render.js: W/H (pixels; only their ratio is used by the cameras),
--- origin (the floating origin, original frame) and cam (the render camera, original frame).
local R = {
    W = 1280, H = 720,
    origin = { 0.0, 0.0, 0.0 },
    cam = { pos = { 0.0, 2.0, 0.0 }, fwd = { 0.0, 0.0, -1.0 }, up = { 0.0, 1.0, 0.0 }, right = { 1.0, 0.0, 0.0 },
            fovY = 1.0, near = CO.CAM_NEAR, far = CO.CAM_FAR, roll = 0.0 },
}
CO.R = R

--- The equivalent of the original's App.state for what the cameras write and read: focus (07b), drift, dust,
--- fogDensity (07c, multiplied per kind of run), wind (read by 07c, {x, y, z} m/s; nil = the default breeze).
--- main.lua may adopt this table as its App.state, or hand its own over with bindState().
CO.state = {}

---@param t table
function CO.bindState(t) CO.state = t end

---@type Node|nil
local node_ = nil
---@type Camera|nil
local camera_ = nil
local fixedW, fixedH = nil, nil
local subs = {}

-- ---------------------------------------------------------------- screen size

--- Fix the size the cameras frame for (tests, golden runs). Pass nil to follow the window again.
---@param w number|nil
---@param h number|nil
function CO.setSize(w, h)
    fixedW, fixedH = w, h
    if w and h then R.W, R.H = w, h end
end

--- Read the window size into R.W / R.H (graphics:GetWidth / GetHeight, physical pixels). Called once a frame by
--- the chase camera before it frames anything.
function CO.refreshSize()
    if fixedW then R.W, R.H = fixedW, fixedH; return end
    if graphics then
        local w, h = graphics:GetWidth(), graphics:GetHeight()
        if w and h and w > 0 and h > 0 then R.W, R.H = w, h end
    end
end

--- Width over height, as the cameras use it (Render.W / max(1, Render.H)).
---@return number
function CO.aspect() return R.W / math.max(1, R.H) end

-- ---------------------------------------------------------------- the render camera

--- Set the render camera as 90_render.js does: fwd from pos toward target, right = fwd x up, up = right x fwd,
--- then both turned by roll about fwd. New tables are made for every axis (Feel tells a fresh set from the one
--- it turned itself by identity, as the original does).
---@param pos number[] {x, y, z}
---@param target number[] {x, y, z}
---@param up number[] {x, y, z}
---@param fovY number vertical field of view (radians)
---@param roll number|nil radians
function CO.setCamera(pos, target, up, fovY, roll)
    local c = R.cam
    c.pos = { pos[1], pos[2], pos[3] }
    c.fovY = fovY
    local f = U.norm(U.sub(target, pos))
    local r = U.norm(U.cross(f, up))
    local u = U.cross(r, f)
    if MU.truthy(roll) then                          -- (JS `if (roll)`: nil, 0 and NaN are no roll)
        local cs, sn = math.cos(roll), math.sin(roll)
        local r2 = U.add(U.mul(r, cs), U.mul(u, sn))
        u = U.sub(U.mul(u, cs), U.mul(r, sn))
        r = r2
    end
    c.fwd, c.right, c.up = f, r, u
    c.roll = roll or 0
end

-- ---------------------------------------------------------------- floating origin

--- Subscribe to origin shifts: fn(dx, dy, dz) with the step the origin moved by (original frame). Everything placed
--- in the engine with toUrho must move by (-dx, -dy, +dz) in engine coordinates, or be re-placed.
---@param fn fun(dx: number, dy: number, dz: number)
function CO.onShift(fn) subs[#subs + 1] = fn end

--- Move the origin when p (original frame) is more than 640 m from it across or 400 m in height: to the nearest
--- multiple of 1024 m across and 64 m in height (90_render.js L33-41). Returns true when it moved.
---@param p number[]
---@return boolean
function CO.updateOrigin(p)
    local o = R.origin
    if abs(p[1] - o[1]) > 640 or abs(p[3] - o[3]) > 640 or abs(p[2] - o[2]) > 400 then
        local n = { MU.round(p[1] / 1024) * 1024.0, MU.round(p[2] / 64) * 64.0, MU.round(p[3] / 1024) * 1024.0 }
        local dx, dy, dz = n[1] - o[1], n[2] - o[2], n[3] - o[3]
        R.origin = n
        for i = 1, #subs do subs[i](dx, dy, dz) end
        return true
    end
    return false
end

--- The floating origin, original frame.
---@return number, number, number
function CO.origin() local o = R.origin; return o[1], o[2], o[3] end

--- The origin modulo 1024 per axis (shaders add it to keep periodic noise continuous: u_origin, 00-plan 2.1).
---@return number, number, number
function CO.originMod1024()
    local o = R.origin
    return o[1] % 1024, o[2] % 1024, o[3] % 1024
end

--- A point of the original frame as an engine position (relative to the floating origin, z negated).
---@param x number
---@param y number
---@param z number
---@return Vector3
function CO.toUrho(x, y, z)
    local o = R.origin
    return Vector3(x - o[1], y - o[2], -(z - o[3]))
end

--- A direction of the original frame as an engine direction.
---@return Vector3
function CO.dirToUrho(x, y, z) return Vector3(x, y, -z) end

--- An engine position back in the original frame.
---@param v Vector3
---@return number, number, number
function CO.fromUrho(v)
    local o = R.origin
    return v.x + o[1], v.y + o[2], -v.z + o[3]
end

-- ---------------------------------------------------------------- the engine camera

--- Hand over the engine camera this module writes to (a node directly under the scene, and its Camera).
---@param node Node
---@param camera Camera
function CO.init(node, camera)
    node_, camera_ = node, camera
end

--- The engine rotation of the current render camera (its basis with z negated).
---@return Quaternion
function CO.rotation()
    local c = R.cam
    local r, u, f = c.right, c.up, c.fwd
    return Quaternion(Vector3(r[1], r[2], -r[3]), Vector3(u[1], u[2], -u[3]), Vector3(f[1], f[2], -f[3]))
end

--- Write R.cam as it stands into the engine camera node (no origin update): position relative to the origin,
--- rotation, vertical fov in degrees, clip planes and aspect ratio. Feel.update calls this again after it has
--- turned the lens (buffet), so the order of CO.apply and Feel.update in the frame does not matter.
function CO.writeNode()
    if not node_ or not camera_ then return end
    local c = R.cam
    local p = c.pos
    node_.worldPosition = CO.toUrho(p[1], p[2], p[3])
    node_.worldRotation = CO.rotation()
    camera_.fov = deg(c.fovY)
    camera_.nearClip = c.near
    camera_.farClip = c.far
    CO.refreshSize()
    camera_.aspectRatio = R.W / math.max(1, R.H)
end

--- Once a frame after G.update (the cameras have set R.cam): move the floating origin if the lens has gone far
--- enough (the original's Render.updateOrigin(Render.cam.pos) in tick, broadcast to onShift subscribers), then
--- write the engine camera. The argument (the real frame time) is accepted and unused.
---@param _realDt number|nil
function CO.apply(_realDt)
    CO.updateOrigin(R.cam.pos)
    CO.writeNode()
end

return CO
