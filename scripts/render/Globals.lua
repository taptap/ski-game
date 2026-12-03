-- Per-frame shared shader parameters (the original's global uniform block U, 02_shaderlib.js:2-28, filled by
-- 90_render.js computeGlobals L51-107), pushed to every registered material. The shader side is
-- assets/Shaders/lib/Globals.shaderinc (same names). Engine built-ins replace viewProj / invViewProj / camPos.xyz /
-- res (VIEW_MATRIX, PROJECTION_MATRIX, INV_PROJECTION_MATRIX, CAMERA_POSITION_WORLD, VIEWPORT_SIZE).
--
-- Use:
--   Globals.register(material)          -- every self-written material (unregister when it is dropped)
--   Globals.set("u_sunCol", r, g, b, w) -- owners fill their slots each frame (sky: sun/amb/twi/fog, fx: dof, ...)
--   Globals.setPos("u_lamp", x, y, z, w) / Globals.setDir("u_wind", x, y, z, w)   -- original-frame vectors
--   Globals.update(gameTime, gameDt, realTime)  -- once per frame after the camera is final: camera, origin, time,
--                                                 previous view matrix
--   Globals.push()                      -- once per frame, last: writes every slot that changed since the last push
--                                          (and u_prevView) to every registered material; nothing else may write
--                                          these names on a registered material
--
-- Cost (scripts/dev/render/TestGlobals.lua): see docs/port/verify-render.md task 3.

local Globals = {}

--- Slot names in push order (must match Globals.shaderinc).
Globals.NAMES = {
    "u_time", "u_camBasis", "u_origin", "u_res", "u_sunDir", "u_sunCol", "u_ambSky", "u_ambGnd", "u_twi", "u_fogA",
    "u_misc", "u_wind", "u_player", "u_sunScr", "u_fx", "u_skyP", "u_dof", "u_cloudP", "u_sprayT", "u_lamp",
    "u_lampDir", "u_eye",
}

local values = {}      -- name -> {x, y, z, w}
for _, n in ipairs(Globals.NAMES) do values[n] = { 0.0, 0.0, 0.0, 0.0 } end
-- defaults that make an unlit scene sane before the sky port fills them (original day values)
values.u_sunDir = { 0.0, 0.2, 0.98, 1.0 }
values.u_sunCol = { 5.742, 4.305, 2.936, 260.0 }
values.u_ambSky = { 0.0, 0.0, 0.0, 0.145 }
values.u_ambGnd = { 0.0, 0.0, 0.0, 1.0 }
values.u_fogA = { 0.00016, 1.0 / 900.0, -700.0, 9000.0 }
values.u_misc = { 0.0, 0.0, 0.0, 62.0 }
values.u_wind = { 1.2, 0.0, -0.4, 0.0 }
values.u_fx = { 1.0, 1.0, 1.0, 1.0 }
values.u_skyP = { 1.0, 0.0, 0.0, 0.0 }
values.u_dof = { 7.5, 9.0, 44.0, 1.0 / 800.0 }
values.u_cloudP = { 0.0, 0.0, 0.86, 0.60 }
values.u_lampDir = { 0.0, -1.0, 0.0, 0.0 }

local prevView = nil          -- Matrix4: view matrix of the previous frame (engine space)
local prevOrigin = nil        -- {x, y, z} original frame
local prevViewMat4 = Matrix4()
local materials = {}          -- array of registered materials
local slotOf = {}             -- material -> index in `materials`
local frame = 0
local sent = {}               -- [slot index] the {x, y, z, w} last pushed (Globals.push writes only what changed)
local forceAll = true         -- the next push writes every slot (first push; a material registered since)

---@type table|nil
local CameraOut = nil
do
    local ok, mod = pcall(require, "camera.CameraOut")
    if ok then CameraOut = mod end
end

-- ---------------------------------------------------------------- registry

--- Register a material to receive the shared parameters every frame (idempotent).
---@param material Material
function Globals.register(material)
    if not material or slotOf[material] then return end
    materials[#materials + 1] = material
    slotOf[material] = #materials
    -- give it the current values at once, so it is right even before the next push
    for _, n in ipairs(Globals.NAMES) do
        local v = values[n]
        material:SetShaderParameter(n, Variant(Vector4(v[1], v[2], v[3], v[4])))
    end
    material:SetShaderParameter("u_prevView", Variant(prevViewMat4))
    -- (the next push writes every slot to every material once: what this one got may be a value the slot leaves again
    -- before the push). A flag, not a NaN in `sent`: this engine's Lua VM is built with fast floating point, where
    -- `x == 0/0` is TRUE, so a NaN sentinel made the slot look unchanged for ever (u_camBasis stuck after a late
    -- register: the whole picture smeared by the motion blur on 天脊峰 / 丹崖谷).
    forceAll = true
end

--- Stop pushing to a material (swap-remove).
---@param material Material
function Globals.unregister(material)
    local i = slotOf[material]
    if not i then return end
    local last = materials[#materials]
    materials[i] = last
    slotOf[last] = i
    materials[#materials] = nil
    slotOf[material] = nil
end

---@return integer
function Globals.count() return #materials end

--- The registered materials (read only: render/SunDepth.lua binds its map to those that declare `sun_depth`).
---@return Material[]
function Globals.materials() return materials end

-- ---------------------------------------------------------------- slots

--- Set a slot (engine-space values as they go to the shader).
---@param name string
function Globals.set(name, x, y, z, w)
    local v = values[name]
    if not v then error("Globals: unknown slot " .. tostring(name)) end
    v[1], v[2], v[3], v[4] = x or 0.0, y or 0.0, z or 0.0, w or v[4]
end

--- Set a slot from an original-frame position (subtracts the floating origin and negates z).
function Globals.setPos(name, x, y, z, w)
    local ox, oy, oz = 0.0, 0.0, 0.0
    if CameraOut then ox, oy, oz = CameraOut.origin() end
    Globals.set(name, x - ox, y - oy, -(z - oz), w)
end

--- Set a slot from an original-frame direction (negates z).
function Globals.setDir(name, x, y, z, w) Globals.set(name, x, y, -z, w) end

--- Current value of a slot (x, y, z, w).
function Globals.get(name)
    local v = values[name]
    return v[1], v[2], v[3], v[4]
end

-- ---------------------------------------------------------------- per-frame derived values

--- The size the main scene is drawn at (physical pixels): the window, or less while renderer:SetMaxRenderShortSide
--- scales viewport 0 (core/Quality.lua's render scale; the same rounding as the engine's Renderer::GetRenderSize).
--- Scene-sized targets (spray accumulation, post copies) and u_res follow it; the UI stays at the window size.
---@return integer, integer
function Globals.renderSize()
    local w, h = graphics:GetWidth(), graphics:GetHeight()
    local m = renderer and renderer:GetMaxRenderShortSide() or 0
    local s = math.min(w, h)
    if m > 0 and s > m then
        local k = m / s
        w, h = math.max(1, math.floor(w * k + 0.5)), math.max(1, math.floor(h * k + 0.5))
    end
    return w, h
end

--- Camera-derived values, origin, time and the previous view matrix (90_render.js:53-62, 69-70).
---@param gameTime number game clock (s), the original's U.camPos.w
---@param gameDt number
---@param realTime number|nil
---@param camera Camera|nil the engine camera (defaults to CameraOut's)
function Globals.update(gameTime, gameDt, realTime, camera)
    frame = frame + 1
    local fovY, near, far, aspect = 1.0, 0.25, 14000.0, 16 / 9
    local ox, oy, oz = 0.0, 0.0, 0.0
    if CameraOut then
        local c = CameraOut.R.cam
        fovY, near, far, aspect = c.fovY, c.near, c.far, CameraOut.aspect()
        ox, oy, oz = CameraOut.origin()
    elseif camera then
        fovY, near, far = math.rad(camera.fov), camera.nearClip, camera.farClip
        aspect = camera.aspectRatio
    end
    Globals.set("u_time", gameTime, gameDt, frame, realTime or gameTime)
    Globals.set("u_camBasis", math.tan(fovY * 0.5), aspect, near, far)
    Globals.set("u_origin", ox % 1024.0, oy % 1024.0, oz % 1024.0, frame)
    if graphics then
        local w, h = Globals.renderSize()
        if w > 0 and h > 0 then Globals.set("u_res", w, h, 1.0 / w, 1.0 / h) end
    end
    local m = values.u_misc
    m[3] = gameDt

    -- previous frame's view matrix in this frame's engine space: an origin step by d (original frame) moves every
    -- engine position by D = -(dx, dy, -dz), so prevView_new(p) = prevView_old(p - D) (90_render.js:57-58)
    if camera then
        local cur = camera:GetView():ToMatrix4()     -- a copy (GetView returns a reference)
        if prevView then
            local pv = prevView
            if prevOrigin and (prevOrigin[1] ~= ox or prevOrigin[2] ~= oy or prevOrigin[3] ~= oz) then
                local dx, dy, dz = ox - prevOrigin[1], oy - prevOrigin[2], oz - prevOrigin[3]
                local t = Matrix4()
                t:SetTranslation(Vector3(dx, dy, -dz))
                pv = pv * t
            end
            prevViewMat4 = pv
        else
            prevViewMat4 = cur
        end
        prevView = cur
        prevOrigin = prevOrigin or { 0.0, 0.0, 0.0 }
        prevOrigin[1], prevOrigin[2], prevOrigin[3] = ox, oy, oz
    end
end

-- ---------------------------------------------------------------- push

-- One Vector4 per slot, refilled in place when the slot changed: no Lua garbage a frame. Only the slots whose value
-- differs from the last push are written (a material registered since got every slot in register()); about half of
-- them hold still in a frame (u_res, u_sunDir, u_twi, u_dof ... while the light holds), and each skipped slot saves a
-- SetShaderParameter on every registered material (~0.55 us x ~100 materials). The values that arrive are the same.
local vecs, changed = {}, {}
local pvVar = Variant()
--- Write every slot that changed since the last push (and u_prevView) to every registered material. Returns the time
--- spent (s).
---@return number
function Globals.push()
    local t0 = os.clock()
    local names = Globals.NAMES
    local n = #names
    local nc = 0
    for i = 1, n do
        local v = values[names[i]]
        local s = sent[i]
        if not s then
            s = { 0.0, 0.0, 0.0, 0.0 }
            sent[i] = s
            vecs[i] = Vector4()
            forceAll = true       -- (a new slot: write it)
        end
        local x, y, z, w = v[1], v[2], v[3], v[4]
        if forceAll or x ~= s[1] or y ~= s[2] or z ~= s[3] or w ~= s[4] then
            s[1], s[2], s[3], s[4] = x, y, z, w
            local q = vecs[i]
            q.x, q.y, q.z, q.w = x, y, z, w
            nc = nc + 1
            changed[nc] = i
        end
    end
    forceAll = false
    pvVar:Set(prevViewMat4)
    local pv = pvVar
    for k = 1, #materials do
        local mat = materials[k]
        for j = 1, nc do
            local i = changed[j]
            mat:SetShaderParameter(names[i], vecs[i])
        end
        mat:SetShaderParameter("u_prevView", pv)
    end
    return os.clock() - t0
end

return Globals
