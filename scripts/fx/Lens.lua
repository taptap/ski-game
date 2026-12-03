-- Lens: the lens quads of the alpha pass (Cold Smoke src/09_post.js composite, the parts drawn over the finished
-- scene): the snow on the glass with the speed / slow-motion blinkers (Shaders/BLGL/Post/LensSnow.shader, premultiplied
-- blend) and the sun inside the lens - glare veil, 14-ray starburst, slow-motion streak, beams
-- (Shaders/BLGL/Post/LensAdd.shader, additive). Both come after every particle (render orders 252 / 254; the rings
-- are 250), in the original's order: snow mixed in, then the flare added, all of it darkened by the blinkers.
-- Owned by fx/PostFx.lua (PostFx.init calls Lens.init, PostFx.update calls Lens.update); not used on its own.
--
-- Hooks:
--   Lens.sprayTexture   a texture whose x channel is the thrown snow's optical depth at a uv (the original's
--                       Spray.accTex, half resolution); by default fx/Spray.lua `Spray.textures().acc` when that module
--                       is loaded (x = tau, signed float, as the original).
--   Lens.visOverride    tests: force the sun's visibility (nil = the depth taps)
--
-- The sun's visibility (09_post.js pVis) is eased from frame to frame as in the original: a 1x1 auxiliary view (its
-- own tiny scene, assets/RenderPaths/PostVis.xml, Shaders/BLGL/Post/SunVis.shader) blends this frame's estimate over
-- the last at 0.3, reading the half-resolution copy of the LAST frame's depth (PostFx.depthTexture(); aux views render
-- before the main view). The lens quads read the 1x1 texture in vertex(). Without it (no copy) they fall back to
-- their own un-eased depth taps of this frame (Lens.EASED = false does the same).

local Globals = require("render.Globals")

local max, min = math.max, math.min

local Lens = {
    RAY_BASE = 0.04, RAY_OCC = 0.85, RAY_FALL = 6.0, RAYS = 1.0,   -- 09_post.js:3
    BEAM_TAPS = 24,
    GHOST_NEW = 1.3,
    LSNOW = { 0.62, 0.55, 1.0 },   -- lsnow b: crumb size, how much it covers, softness (09_post.js P.lsnowV.b)         -- ghost c (09_post.js P.ghostV.c = [0, 1.3]); the delivered four discs (ghost a) are not ported          -- one sweep (the original: two of 12 at quarter resolution)
    ORDER_SNOW = 252, ORDER_ADD = 254,
    sprayTexture = nil,
    visOverride = nil,
    debugGlow = false,       -- tests: the snow quad shows the glow copy instead
    EASED = true,            -- the eased 1x1 visibility (false: each quad's own taps of this frame)
    EASE = 0.3,              -- 09_post.js: p.x = 0.3 a frame
}

---@type Material|nil
local addMat_
---@type Material|nil
local snowMat_
---@type Node|nil
local snowNode_
---@type Node|nil
local addNode_
local PF = nil            -- fx/PostFx (owner)
local bound = {}          -- material -> { cloud = tex, spray = tex } last bound
---@type Material[]
local mats_ = {}
-- the eased visibility: 1x1 target, its view's scene (kept alive here) and the quad's material
---@type Texture2D|nil
local visTex_
---@type Scene|nil
local visScene_
---@type Material|nil
local visMat_
local visCut = true

local function makeVisView()
    local dq = PF.depthTexture and PF.depthTexture() or nil
    if not dq then return end
    visScene_ = Scene()
    visScene_:CreateComponent("Octree")
    local camNode = visScene_:CreateChild("VisCamera")
    local cam = camNode:CreateComponent("Camera")
    cam.orthographic = true
    cam.orthoSize = 2.0
    cam.nearClip = 0.1
    cam.farClip = 10.0
    local qn = visScene_:CreateChild("VisQuad")
    qn.position = Vector3(0.0, 0.0, 2.0)
    qn.rotation = Quaternion(-90.0, 0.0, 0.0)
    qn.scale = Vector3(4.0, 1.0, 4.0)
    local sm = qn:CreateComponent("StaticModel")
    sm.model = cache:GetResource("Model", "Models/Plane.mdl")
    visMat_ = Material:new()
    if not visMat_:SetSurfaceShader("Shaders/BLGL/Post/SunVis.shader") then
        print("[Lens] ERROR: SunVis.shader failed"); visMat_ = nil; visScene_ = nil; return
    end
    sm.material = visMat_
    Globals.register(visMat_)
    visMat_:SetSurfaceTexture("depth_q", dq)
    visTex_ = Texture2D:new()
    visTex_:SetNumLevels(1)
    visTex_:SetSize(1, 1, Graphics:GetRGBAFloat16Format(), TEXTURE_RENDERTARGET)
    visTex_:SetFilterMode(FILTER_NEAREST)
    local vp = Viewport:new(visScene_, cam)
    vp:SetRenderPath(cache:GetResource("XMLFile", "RenderPaths/PostVis.xml"))
    local surf = visTex_:GetRenderSurface()
    surf:SetViewport(0, vp)
    surf:SetUpdateMode(SURFACE_UPDATEALWAYS)
end

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(mat, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    mat:SetShaderParameter(name, V4S)
end

local function opt(name)
    local m = package.loaded[name]
    if m ~= nil then return m end
    local ok, mod = pcall(require, name)
    if ok then return mod end
    return nil
end

---@param postFx table fx/PostFx
---@param scene Scene
---@param camera Camera
function Lens.init(postFx, scene, camera)
    PF = postFx
    addNode_, addMat_ = PF.makeQuad("LensAdd", "Shaders/BLGL/Post/LensAdd.shader", Lens.ORDER_ADD)
    snowNode_, snowMat_ = PF.makeQuad("LensSnow", "Shaders/BLGL/Post/LensSnow.shader", Lens.ORDER_SNOW)
    local glow = PF.glowTexture and PF.glowTexture() or nil
    if glow then snowMat_:SetSurfaceTexture("glow_tex", glow) end
    -- the materials that read the cumulus / spray textures (the screenread quad's beads too)
    mats_ = { addMat_, snowMat_ }
    local sm = PF.screenMaterial and PF.screenMaterial() or nil
    if sm then mats_[#mats_ + 1] = sm end
    makeVisView()
    if visMat_ then mats_[#mats_ + 1] = visMat_ end
    if visTex_ then
        for i = 1, #mats_ do
            if mats_[i] ~= visMat_ then mats_[i]:SetSurfaceTexture("vis_tex", visTex_) end
        end
    end
end

--- The eased 1x1 visibility texture (R: disc, G: open sky round it; nil without it).
---@return Texture2D|nil
function Lens.visTexture() return visTex_ end

--- Quality: fewer beam taps on the lowest tier.
---@param tier string
function Lens.setQuality(tier)
    Lens.BEAM_TAPS = (tier == "smooth") and 12 or 24
end

function Lens.cut() visCut = true end

---@param on boolean
function Lens.setEnabled(on)
    Lens.enabled = on
    if addNode_ then addNode_.enabled = on end
    if snowNode_ and not on then snowNode_.enabled = false end
end

---@param dt number
---@param rdt number
---@param P table|nil Feel.post
function Lens.update(dt, rdt, P)
    local mat = addMat_
    if not mat then return end
    local SR = opt("sky.SkyRenderer")
    local g = SR and SR.G or nil
    local flare = g and g.flare or 1.0
    local burst = g and g.burst or 1.0
    local slow = P and P.slow or 0.0
    local speed = P and P.speed or 0.0

    -- the cumulus in front of the sun (sky/Clouds.lua), the thrown snow (fx/Spray.lua when it exists)
    local Clouds = opt("sky.Clouds")
    local ct = Clouds and Clouds.sunTexture and Clouds.sunTexture() or nil
    local st = Lens.sprayTexture
    if not st then
        -- fx/Spray.lua: Spray.textures().acc, half-res RGBA16F, x = tau (the original Spray.accTex / Post.occTex)
        local Spray = package.loaded["fx.Spray"]
        if Spray and Spray.textures then
            local t = Spray.textures()
            st = t and t.acc or nil
        end
    end
    for i = 1, #mats_ do
        local m = mats_[i]
        local b = bound[m]
        if not b then b = {}; bound[m] = b end
        if ct ~= b.cloud then m:SetSurfaceTexture("cloud_sun", ct); b.cloud = ct end
        if st ~= b.spray then m:SetSurfaceTexture("spray_tau", st); b.spray = st end
    end

    v4(mat, "m_p", Lens.RAY_BASE * Lens.RAYS, Lens.RAY_OCC * Lens.RAYS, Lens.RAY_FALL, Lens.BEAM_TAPS)
    -- (the original adds the flare after its bloom mix, col = mix(col, bloom, m) + flare; here it goes in before the
    -- engine's bloom, whose exposure carries (1 - m): the thin starburst rays are lifted by 1 / (1 - m) so they come out
    -- at the original's strength (their own share of the bloom is a faint spread glow). The veil is left as it is: its
    -- 6 % in the bloom stays round the sun, and the halo measured the same as the original's, verify-atmo-fix.md)
    local Post = opt("render.Post")
    local m = Post and Post.bloomMix and Post.bloomMix() or 0.06
    v4(mat, "m_q", flare, burst / (1.0 - m), slow, speed)
    local eased = (Lens.EASED and visTex_) and 1.0 or 0.0
    v4(mat, "m_v", Lens.visOverride or -1.0, eased, st and 1.0 or 0.0, 0.0)
    -- the eased visibility's own quad: blend 0.3 (1 after a cut), the main camera's depth mapping (reverse-Z [0, 1]:
    -- d = A + B / z), the depth copy's size
    if visMat_ then
        local cam = PF.camera and PF.camera() or nil
        local n, f = 0.25, 14000.0
        local rev = true
        if cam then n, f = cam.nearClip, cam.farClip; rev = cam:GetReverseZ() end
        local A, B
        if rev then A, B = -n / (f - n), n * f / (f - n) else A, B = f / (f - n), -n * f / (f - n) end
        v4(visMat_, "m_p", visCut and 1.0 or Lens.EASE, A, B, 0.0)
        local dq = PF.depthTexture()
        if dq then v4(visMat_, "m_r", dq:GetWidth(), dq:GetHeight(), 0.0, 0.0) end
        visCut = false
    end
    -- ghost c: the new ghosts at 1.3 (09_post.js P.ghostV.c), from the moon 0.25 (SkyLight G.ghosts, x the weather)
    v4(mat, "m_g", (g and g.ghosts or 1.0) * Lens.GHOST_NEW / (1.0 - m), 0.0, 0.0, 0.0)

    -- the snow on the glass and the blinkers: drawn only while there is either
    local sm = snowMat_
    if sm and snowNode_ then
        local wet = P and P.wet or 0.0
        local on = wet > 0.004 or speed > 0.002 or slow > 0.002 or Lens.debugGlow
        snowNode_.enabled = on
        if on then
            P = P or (opt("camera.Feel") or {}).post
            local wb, wc = P.wetBias, P.wetC
            v4(sm, "m_w", wet, P.wetAge, P.wetSeed, 0.0)
            v4(sm, "m_wb", wb[1], wb[2], P.wetNew, 0.0)
            v4(sm, "m_ws", P.wetBlow, P.wetLook, wc[1], wc[2])
            v4(sm, "m_ls", Lens.LSNOW[1], Lens.LSNOW[2], Lens.LSNOW[3], 0.0)
            v4(sm, "m_q", flare, 0.0, slow, speed)
            v4(sm, "m_v", Lens.visOverride or -1.0, Lens.debugGlow and 1 or 0, eased, 0.0)
        end
    end
end

return Lens
