-- SunDepth: the sun's depth map for the self-written (unlit / additive) effects, decision D3-A
-- (docs/port/05-render-post-particles.md section 3.4; log and numbers: docs/port/verify-shadow.md).
--
-- The original renders one sun shadow map (90_render.js L88-101: ortho box +-62 m along the light, centred 0.62 x 62 m
-- ahead of the camera, snapped to its texels in absolute space with the grid's phase carried as the light turns) and
-- every effect shader reads it (shadowFast). The lit materials of the port get the engine's cascades through light();
-- the effects cannot read those, so this module renders the same box as an auxiliary view before the main view:
--   - an orthographic camera placed exactly as the original's shadow matrix (near 1, far 1200),
--   - render path RenderPaths/SkiSunDepth.xml: clear + scene pass "shadow" (the casters' own shadow pass, alpha
--     scissor included) into a depth-stencil texture (sampled later by assets/Shaders/lib/SkiShadow.shaderinc),
--   - the casters are the engine cascades' casters: every geometry drawable in the box with castShadows keeps view
--     mask bit SunDepth.VIEW_BIT, every other one has it cleared (checked each frame, so per-frame castShadows
--     changes such as the near tree cards follow).
--
-- API:
--   SunDepth.init(scene)            once, after the scene and the sun light exist (any time before the first update)
--   SunDepth.update()               every frame after the camera, the sky (u_sunDir) and the trees are final, before
--                                   Globals.push (main.lua: right before it)
--   SunDepth.setSize(n)             quality tier: 2048 / 1536 / 1024 texels across the 124 m box (the original's shadow
--                                   2048 / 1536 / 1024); takes effect at once
--   SunDepth.setEnabled(on)         false: nothing is rendered and every reader gets "in the sun" (SkiShadow returns 1)
--   SunDepth.bind(material)         give a material the map and its rows every frame. Not needed for materials
--                                   registered with render/Globals.lua: those that declare `sun_depth` are found and
--                                   bound automatically.
--   SunDepth.texture(), SunDepth.rows()   the depth texture; the box rows {X, Y, Z} (engine space, see SkiShadow)
--   SunDepth.stats                  { casters, bound, cpuMs }

local Globals = require("render.Globals")
local MU = require("core.MathUtil")

local sqrt, floor, fmod = math.sqrt, math.floor, math.fmod

local SD = {
    VIEW_BIT = 0x40000000,        -- view mask bit of the casters (PostFx uses bit 31)
    size = 2048,                  -- texels across the box (Quality 'shadow')
    range = 62,                   -- half width of the box (m), the original's R.shadowRange
    near = 1.0, far = 1200.0,     -- the original's ortho(-rng, rng, -rng, rng, 1, 1200), eye 600 m up the light
    enabled = true,
    casterEvery = 3,              -- frames between two walks of the drawables in the box (castShadows -> view mask)
    stats = { casters = 0, bound = 0, cpuMs = 0.0 },
}

---@type Scene|nil
local scene_ = nil
---@type Octree|nil
local octree_ = nil
---@type Node|nil
local node_ = nil
---@type Camera|nil
local camera_ = nil
---@type Viewport|nil
local viewport_ = nil
---@type Texture2D|nil
local depthTex_ = nil
---@type Texture2D|nil
local colorTex_ = nil
local valid_ = false             -- the map holds a rendered box (cleared by setEnabled(false))
local snapP = nil                -- the shadow grid's carried phase (90_render.js R.snapP)
local rows = { { 0.0, 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0, 0.0 } }

local bound = {}                 -- materials that declare sun_depth (array)
local tried = setmetatable({}, { __mode = "k" })   -- material -> true (bound) / false (no sun_depth sampler)
local explicit = {}              -- materials bound with SD.bind (array, kept across rescans)
local lastCount, rescanIn, casterIn = -1, 0, 0
local cleared = setmetatable({}, { __mode = "k" })   -- drawables whose bit this module cleared

local CameraOut = nil
local function opt(name)
    local m = package.loaded[name]
    if m ~= nil then return m end
    local ok, mod = pcall(require, name)
    if ok then return mod end
    return nil
end

-- ---------------------------------------------------------------- targets

local function makeTargets(n)
    local depth = Texture2D:new()
    depth:SetNumLevels(1)
    if not depth:SetSize(n, n, Graphics:GetDepthStencilFormat(), TEXTURE_DEPTHSTENCIL) then
        print("[SunDepth] cannot create a " .. n .. "^2 depth texture")
        return nil, nil
    end
    depth:SetFilterMode(FILTER_NEAREST)
    depth:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    depth:SetAddressMode(COORD_V, ADDRESS_CLAMP)
    -- (a view needs a colour target; the shadow pass writes 1 into this small one, nobody reads it)
    local color = Texture2D:new()
    color:SetNumLevels(1)
    if not color:SetSize(n, n, Graphics:GetLuminanceFormat(), TEXTURE_RENDERTARGET) then
        print("[SunDepth] cannot create a " .. n .. "^2 colour target")
        return nil, nil
    end
    color:GetRenderSurface():SetLinkedDepthStencil(depth:GetRenderSurface())
    return depth, color
end

local NAMES = { "u_sdX", "u_sdY", "u_sdZ", "u_sdP" }
local vars = {}
local function makeVars()
    local on = (SD.enabled and valid_ and not SD._noRead) and 1 or 0   -- (_noRead: dev cost split)
    for k = 1, 3 do
        local r = rows[k]
        vars[k] = Variant(Vector4(r[1], r[2], r[3], r[4]))
    end
    vars[4] = Variant(Vector4(on, SD.size, SD.far, 1 / SD.size))
end
local function pushTo(m)
    makeVars()
    for k = 1, 4 do m:SetShaderParameter(NAMES[k], vars[k]) end
end
local function pushAll()
    makeVars()
    for i = 1, #bound do
        local m = bound[i]
        for k = 1, 4 do m:SetShaderParameter(NAMES[k], vars[k]) end
    end
end

local function attach()
    if not (colorTex_ and viewport_) then return end
    local surf = colorTex_:GetRenderSurface()
    surf:SetViewport(0, viewport_)
    surf:SetUpdateMode(SD.enabled and SURFACE_UPDATEALWAYS or SURFACE_MANUALUPDATE)
end

-- ---------------------------------------------------------------- binding

local function tryBind(m)
    local t = tried[m]
    if t == nil then
        t = depthTex_ ~= nil and m:SetSurfaceTexture("sun_depth", depthTex_) or false
        tried[m] = t
        if t then pushTo(m) end
    end
    return t
end

-- every Globals material that declares sun_depth, plus the explicit ones
local function rescan()
    local list = Globals.materials and Globals.materials() or {}
    local seen = {}
    local n = 0
    for i = 1, #list do
        local m = list[i]
        if tryBind(m) then n = n + 1; bound[n] = m; seen[m] = true end
    end
    for i = 1, #explicit do
        local m = explicit[i]
        if not seen[m] then n = n + 1; bound[n] = m; seen[m] = true end
    end
    for i = #bound, n + 1, -1 do bound[i] = nil end
    lastCount = #list
    rescanIn = 120
    SD.stats.bound = n
    -- lights are drawables too: keep them out of this view (a light query would build light batches for nothing)
    if octree_ then
        local lights = octree_:GetAllDrawables(DRAWABLE_LIGHT)
        for i = 1, #lights do
            local d = lights[i].drawable
            if d and d.viewMask & SD.VIEW_BIT ~= 0 then d.viewMask = d.viewMask & ~SD.VIEW_BIT end
        end
    end
end

--- Give a material the depth map and its rows every frame (materials registered with Globals are found by
--- themselves). Returns false if the material has no `sun_depth` sampler.
---@param material Material
---@return boolean
function SD.bind(material)
    if not material then return false end
    tried[material] = nil
    if not tryBind(material) then return false end
    for i = 1, #explicit do if explicit[i] == material then return true end end
    explicit[#explicit + 1] = material
    bound[#bound + 1] = material
    return true
end

-- ---------------------------------------------------------------- set-up

--- Create the camera, the targets and the auxiliary view. Call once after the scene exists.
---@param scene Scene
function SD.init(scene)
    scene_ = scene
    CameraOut = opt("camera.CameraOut")
    octree_ = scene:GetComponent("Octree") --[[@as Octree]]
    node_ = scene:CreateChild("SunDepth")
    camera_ = node_:CreateComponent("Camera") --[[@as Camera]]
    camera_.orthographic = true
    camera_.orthoSize = 2 * SD.range
    camera_.autoAspectRatio = false
    camera_.aspectRatio = 1.0
    camera_.nearClip = SD.near
    camera_.farClip = SD.far
    camera_.viewMask = SD.VIEW_BIT
    -- no cascades or occlusion for this view of the scene
    camera_.viewOverrideFlags = VO_DISABLE_SHADOWS | VO_DISABLE_OCCLUSION
    depthTex_, colorTex_ = makeTargets(SD.size)
    if not depthTex_ then return end
    viewport_ = Viewport:new(scene, camera_)
    viewport_:SetRenderPath(cache:GetResource("XMLFile", "RenderPaths/SkiSunDepth.xml"))
    viewport_:SetViewClusterEnabled(false)
    attach()
    rescan()
end

--- Quality tier: texels across the box (2048 / 1536 / 1024).
---@param n integer
function SD.setSize(n)
    n = floor(n + 0.5)
    if n == SD.size then return end
    SD.size = n
    if not viewport_ then return end
    local d, c = makeTargets(n)
    if not d then return end
    if colorTex_ then
        local old = colorTex_:GetRenderSurface()
        old:SetUpdateMode(SURFACE_MANUALUPDATE)
        old:SetViewport(0, nil)
    end
    depthTex_, colorTex_ = d, c
    valid_ = false
    attach()
    -- every bound material gets the new texture
    for m, t in pairs(tried) do
        if t then m:SetSurfaceTexture("sun_depth", depthTex_); pushTo(m) end
    end
end

--- Turn the map on / off (off: no render, every reader is in the sun).
---@param on boolean
function SD.setEnabled(on)
    on = on and true or false
    if on == SD.enabled then return end
    SD.enabled = on
    if not on then valid_ = false end
    attach()
    pushAll()
end

---@return Texture2D|nil
function SD.texture() return depthTex_ end
---@return number[][]
function SD.rows() return rows end

-- ---------------------------------------------------------------- per frame

-- the shadow box (90_render.js L88-101), original render frame: returns eye and the light's axes lx, ly, lz
local function box(o, cam, lz)
    local rng = SD.range
    local e1, e2, e3 = cam.pos[1] - o[1], cam.pos[2] - o[2], cam.pos[3] - o[3]
    local fx, fz = cam.fwd[1], cam.fwd[3]
    local fl = sqrt(fx * fx + fz * fz); if fl == 0 then fl = 1 end
    fx, fz = fx / fl, fz / fl
    local ctr = { e1 + fx * rng * 0.62, e2, e3 + fz * rng * 0.62 }
    -- lx = norm(cross({0, 1, 0}, lz)), ly = cross(lz, lx)
    local lx = { lz[3], 0.0, -lz[1] }
    local ll = sqrt(lx[1] * lx[1] + lx[3] * lx[3])
    if ll < 1e-6 then lx = { 1.0, 0.0, 0.0 } else lx[1], lx[3] = lx[1] / ll, lx[3] / ll end
    local ly = { lz[2] * lx[3] - lz[3] * lx[2], lz[3] * lx[1] - lz[1] * lx[3], lz[1] * lx[2] - lz[2] * lx[1] }
    local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
    local tex = 2 * rng / SD.size
    local cz = dot(ctr, lz)
    local ox, oy = dot(o, lx), dot(o, ly)
    -- snapped in absolute space, the grid's phase carried along when the light turns
    local P = snapP
    if not P then P = { lx = lx, ly = ly, x = 0.0, y = 0.0 }; snapP = P end
    local a = { ctr[1] + o[1], ctr[2] + o[2], ctr[3] + o[3] }
    P.x = fmod(P.x + dot(a, { lx[1] - P.lx[1], lx[2] - P.lx[2], lx[3] - P.lx[3] }), tex)
    P.y = fmod(P.y + dot(a, { ly[1] - P.ly[1], ly[2] - P.ly[2], ly[3] - P.ly[3] }), tex)
    P.lx, P.ly = lx, ly
    local cx = MU.round((dot(ctr, lx) + ox - P.x) / tex) * tex - ox + P.x
    local cy = MU.round((dot(ctr, ly) + oy - P.y) / tex) * tex - oy + P.y
    local h = cz + 600.0
    local eye = { lx[1] * cx + ly[1] * cy + lz[1] * h, lx[2] * cx + ly[2] * cy + lz[2] * h,
        lx[3] * cx + ly[3] * cy + lz[3] * h }
    return eye, lx, ly
end

-- view mask bit = castShadows for every geometry drawable in the box
local function refreshCasters()
    if not (octree_ and camera_) then return end
    local list = octree_:GetDrawables(camera_:GetFrustum(), DRAWABLE_GEOMETRY)
    local n = 0
    local bit = SD.VIEW_BIT
    for i = 1, #list do
        local d = list[i].drawable
        if d then
            local m = d.viewMask
            if d.castShadows then
                if m & bit == 0 and cleared[d] then m = m | bit; d.viewMask = m; cleared[d] = nil end
                if m & bit ~= 0 then n = n + 1 end
            elseif m & bit ~= 0 then
                d.viewMask = m & ~bit
                cleared[d] = true
            end
        end
    end
    SD.stats.casters = n
end

local sunTmp = { 0.0, 0.0, 0.0 }
--- Every frame, after the camera, u_sunDir and the trees' castShadows are final; before Globals.push.
function SD.update()
    if not camera_ then return end
    local t0 = os.clock()
    -- materials registered since the last scan
    rescanIn = rescanIn - 1
    if (Globals.count and Globals.count() ~= lastCount) or rescanIn <= 0 then rescan() end
    if SD.enabled then
        local o = { 0.0, 0.0, 0.0 }
        if CameraOut and CameraOut.origin then o[1], o[2], o[3] = CameraOut.origin() end
        local cam = CameraOut and CameraOut.R and CameraOut.R.cam or { pos = { 0, 2, 0 }, fwd = { 0, 0, -1 } }
        -- toward the light (the moon by night, as the original's Sky.sunDir), original frame
        local sx, sy, sz = Globals.get("u_sunDir")
        local sl = sqrt(sx * sx + sy * sy + sz * sz); if sl == 0 then sl = 1 end
        sunTmp[1], sunTmp[2], sunTmp[3] = sx / sl, sy / sl, -sz / sl
        local eye, lx, ly = box(o, cam, sunTmp)
        local lz = sunTmp
        -- engine camera: right lx, up ly, looking down the light (-lz); engine = (x, y, -z)
        node_.position = Vector3(eye[1], eye[2], -eye[3])
        local q = Quaternion()
        q:FromAxes(Vector3(lx[1], lx[2], -lx[3]), Vector3(ly[1], ly[2], -ly[3]), Vector3(-lz[1], -lz[2], lz[3]))
        node_.rotation = q
        -- rows in engine space: x = right . (p - eye) / rng, y = up . (p - eye) / rng, z = forward . (p - eye)
        local rng = SD.range
        local ex, ey, ez = eye[1], eye[2], -eye[3]
        local R = { { lx[1], lx[2], -lx[3] }, { ly[1], ly[2], -ly[3] }, { -lz[1], -lz[2], lz[3] } }
        for k = 1, 3 do
            local r = R[k]
            local s = k < 3 and 1 / rng or 1
            local row = rows[k]
            row[1], row[2], row[3] = r[1] * s, r[2] * s, r[3] * s
            row[4] = -(r[1] * ex + r[2] * ey + r[3] * ez) * s
        end
        -- (the casters' flags change slowly: the near tree cards as the lens moves; the walk costs ~0.25 ms in a forest)
        casterIn = casterIn - 1
        if casterIn <= 0 then refreshCasters(); casterIn = SD.casterEvery end
        valid_ = true
    end
    pushAll()
    SD.stats.cpuMs = (os.clock() - t0) * 1000
end

-- (dev measurements: scripts/dev/shadow/CpuSun.lua)
SD._refreshCasters = refreshCasters
function SD._octree() return octree_ end
function SD._camera() return camera_ end

return SD
