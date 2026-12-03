-- PostFx: the screen-space half of Cold Smoke's post (src/09_post.js) that the engine's post chain does not do:
-- camera motion blur with the speed fringe (and, in the same full-screen quad, the water beads and the lens ghosts),
-- plus the lens quads of fx/Lens.lua (sun visibility, glare veil, starburst, slow-motion streak, beams, snow on the
-- glass, speed / slow-motion blinkers). Exposure, white balance, the film-curve LUT, UE bloom and the vignette stay in
-- render/Post.lua; this module feeds it the slow-motion bloom (Post.setSlow).
--
-- Use (main.lua):
--   PostFx.init(scene, camera)   once, after SkyRenderer.init (the cumulus sun texture) and the figure / fauna init
--   PostFx.update(dt, realDt)    once a frame, after Feel.update / Feel.pass, Fauna.update and SkyRenderer.update, and
--                                before Globals.push() / Post.apply() (dt: game time step; realDt: unscaled)
--   PostFx.setQuality(tier)      'high' | 'balanced' | 'smooth' ('smooth' = the original's 流畅: no motion blur)
--
-- Inputs read each frame (all optional; a missing one turns its part off): camera/Feel.lua Feel.post (the original's
-- Post fields set by 07c_feel.js), camera/CameraOut.lua (floating origin, R.cam), core/Game.lua (G.root.pos: the
-- skier's body ball), figures/SkierPose.lua world.seg via G.skierWorld() (skis and poles kept sharp), figures/Fauna
-- riders (deer keeping pace), sky/SkyRenderer.G (flare / burst / ghosts / exposure), sky/Clouds.sunTexture().
--
-- Render set-up: full-screen quads on Models/Plane.mdl under the camera node, vertex() writes POSITION. The screenread
-- quad (Shaders/BLGL/Post/PostScreen.shader) declares hint_screen_texture + hint_depth_texture and so is drawn in the
-- screenread pass of RenderPaths/SkiForward.xml: after opaque + alpha-tested geometry, before the alpha pass (particles),
-- as the original orders its motion blur. Drawables use view mask bit 31 (PostFx.VIEW_BIT) only: aux views (spray, sun
-- depth ...) must keep that bit out of their camera's viewMask, or the quads would cover their targets.
-- At init three copy commands (tag PostFxGlow) are inserted after the screenread command of viewport 0's render path:
-- the picture at 1/4 and 1/16 (the glow behind the glass) and SceneDepthCopy at 1/2 (fx/Lens.lua's eased sun
-- visibility). Re-call PostFx.init after replacing the viewport's render path.
--
-- TODO(port): bloom - the engine's UE bloom has no Karis weighting in its first downsample (the original's bloomDown0
-- does); single glints are small in it (6 % spread over sigma >= 1.2 px), not seen to flicker in the test runs, but
-- not measured frame by frame. Engine change E7 (Karis-weighted first downsample in BloomUE) if it shows.

local Globals = require("render.Globals")
local Post = require("render.Post")

local max, min, abs, sqrt = math.max, math.min, math.abs, math.sqrt

local PostFx = {}

--- view mask bit carried by the post / lens drawables (the main camera sees every bit by default)
PostFx.VIEW_BIT = 0x80000000
--- shader debug view of the screenread quad: 0 off, 1 view depth, 2 streak length + keep mask
PostFx.debug = 0
--- the original's constants (09_post.js:3) and default variants (mbtap b)
PostFx.BLUR_FAR = 0.3
PostFx.MBTAP_ADAPTIVE = 1
PostFx.FRINGE = 0.005

local state = {
    ready = false,
    blur = true,               -- quality: motion blur on (false on 'smooth', the original's 流畅)
    prevView = nil,            -- Matrix4 the last frame was drawn with
    prevOrigin = nil,          -- {x, y, z} its floating origin
    stats = { cpuMs = 0.0 },
}
PostFx.stats = state.stats

---@type Node|nil
local cameraNode_
---@type Camera|nil
local camera_
---@type Material|nil
local screenMat_
---@type Node|nil
local screenNode_

-- optional neighbours (looked up lazily: UrhoX's require cache is not package.loaded)
local function opt(name)
    local m = package.loaded[name]
    if m ~= nil then return m end
    local ok, mod = pcall(require, name)
    if ok then return mod end
    return nil
end
local Feel, CameraOut, Game, Lens

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(mat, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    mat:SetShaderParameter(name, V4S)
end

--- A full-screen quad (Models/Plane.mdl, POSITION written by the shader) under the camera node.
---@param name string
---@param shader string
---@param order integer|nil render order inside its pass
---@return Node, Material
function PostFx.makeQuad(name, shader, order)
    local node = cameraNode_:CreateChild(name)
    -- (in front of the lens, facing it, big enough that its box always meets the view frustum)
    node.position = Vector3(0.0, 0.0, 2.0)
    node.rotation = Quaternion(-90.0, 0.0, 0.0)
    node.scale = Vector3(400.0, 1.0, 400.0)
    local sm = node:CreateComponent("StaticModel")
    sm.model = cache:GetResource("Model", "Models/Plane.mdl")
    local mat = Material:new()
    if not mat:SetSurfaceShader(shader) then print("[PostFx] ERROR: " .. shader .. " failed to load") end
    if order then mat.renderOrder = order end
    sm.material = mat
    sm.viewMask = PostFx.VIEW_BIT
    sm.castShadows = false
    Globals.register(mat)
    return node, mat
end

-- ---------------------------------------------------------------- the glow behind the glass
-- The original lights the snow and the water on the lens with its bloom (the scene's own glow). The alpha pass cannot
-- read the scene, so right after the screenread pass two quad commands (engine ScreenSpace/CopyTexture, bilinear)
-- copy the picture down to 1/4 and then 1/16 of the viewport; the lens quads sample the small one with a wide kernel
-- (the water beads in the screenread quad read the previous frame's). Render-path quad outputs are looked up by name
-- among the path's render targets and then among resources already in the cache (View::FindNamedTexture), and a
-- material needs a Texture object: so the targets are two tiny PNGs from the cache, re-made as render targets.
-- The lens's eased sun visibility (fx/Lens.lua, an aux view drawn before the main one) reads the LAST frame's depth:
-- a third copy, SceneDepthCopy -> half resolution R32F.
PostFx.COPIES = {
    { name = "Textures/Post/GlowA.png", div = 4, src = "viewport", float32 = false, filter = FILTER_BILINEAR },
    { name = "Textures/Post/GlowB.png", div = 16, src = "Textures/Post/GlowA.png", float32 = false, filter = FILTER_BILINEAR },
    { name = "Textures/Post/DepthH.png", div = 2, src = "SceneDepthCopy", float32 = true, filter = FILTER_NEAREST },
}
local copies_ = {}         -- the Texture2D of each entry of PostFx.COPIES
local glow_ = {}           -- { GlowA, GlowB }
local copySize = { 0, 0 }

local function sizeCopies()
    local w, h = Globals.renderSize()   -- (the scene's drawn size: core/Quality render scale)
    if w == copySize[1] and h == copySize[2] then return end
    copySize[1], copySize[2] = w, h
    for i, c in ipairs(PostFx.COPIES) do
        local t = copies_[i]
        if t then
            local fmt = c.float32 and Graphics:GetFloat32Format() or Graphics:GetRGBAFloat16Format()
            t:SetNumLevels(1)
            t:SetSize(max(2, math.ceil(w / c.div)), max(2, math.ceil(h / c.div)), fmt, TEXTURE_RENDERTARGET)
            t:SetFilterMode(c.filter)
            t:SetAddressMode(COORD_U, ADDRESS_CLAMP)
            t:SetAddressMode(COORD_V, ADDRESS_CLAMP)
        end
    end
end

local function insertCopies(viewport)
    for i, c in ipairs(PostFx.COPIES) do copies_[i] = cache:GetResource("Texture2D", c.name) end
    if not (copies_[1] and copies_[2] and copies_[3]) then
        print("[PostFx] ERROR: copy targets missing (assets/Textures/Post)"); copies_ = {}; return
    end
    glow_ = { copies_[1], copies_[2] }
    sizeCopies()
    local rp = viewport:GetRenderPath()
    if not rp then return end
    local at = nil
    for i = 0, rp:GetNumCommands() - 1 do
        local c = rp:GetCommand(i)
        if c and c.type == CMD_SCENEPASS and c.pass == "screenread" then at = i end
    end
    if not at then print("[PostFx] ERROR: no screenread command in the render path: no glow / depth copies"); return end
    rp:RemoveCommands("PostFxGlow")
    for i, c in ipairs(PostFx.COPIES) do
        local cmd = RenderPathCommand()
        cmd.tag = "PostFxGlow"
        cmd.type = CMD_QUAD
        cmd.vertexShaderName = "ScreenSpace/CopyTexture"
        cmd.pixelShaderName = "ScreenSpace/CopyTexture"
        cmd:SetTextureName(TU_DIFFUSE, c.src)
        cmd:SetNumOutputs(1)
        cmd:SetOutput(0, c.name, FACE_POSITIVE_X)
        rp:InsertCommand(at + i, cmd)
    end
end

--- The half-resolution copy of last frame's scene depth (R32F raw depth; nil before init).
---@return Texture2D|nil
function PostFx.depthTexture() return copies_[3] end

--- The 1/16 copy of the picture made after the screenread pass (nil before init).
---@return Texture2D|nil
function PostFx.glowTexture() return glow_[2] end

--- Once, after the sky and the figures exist.
---@param scene Scene
---@param camera Camera
function PostFx.init(scene, camera)
    camera_ = camera
    cameraNode_ = camera:GetNode()
    Feel = opt("camera.Feel")
    CameraOut = opt("camera.CameraOut")
    Game = opt("core.Game")
    local vp = renderer:GetViewport(0)
    if vp then insertCopies(vp) end
    screenNode_, screenMat_ = PostFx.makeQuad("PostScreen", "Shaders/BLGL/Post/PostScreen.shader", nil)
    if glow_[2] then screenMat_:SetSurfaceTexture("glow_tex", glow_[2]) end
    Lens = opt("fx.Lens")
    if Lens and Lens.init then Lens.init(PostFx, scene, camera) end
    state.ready = true
end

---@param tier string 'high' | 'balanced' | 'smooth'
function PostFx.setQuality(tier)
    state.blur = tier ~= "smooth"
    if Lens and Lens.setQuality then Lens.setQuality(tier) end
end

--- Everything of this module on or off (the quads and the glow copies; tests, benches, a photo mode without lens).
---@param on boolean
function PostFx.setEnabled(on)
    state.enabled = on
    if screenNode_ then screenNode_.enabled = on end
    if Lens and Lens.setEnabled then Lens.setEnabled(on) end
    local vp = renderer:GetViewport(0)
    local rp = vp and vp:GetRenderPath()
    if rp then rp:SetEnabled("PostFxGlow", on) end
end

-- ---------------------------------------------------------------- per-frame helpers

local function origin()
    if CameraOut and CameraOut.origin then return CameraOut.origin() end
    return 0.0, 0.0, 0.0
end

-- original absolute -> engine
local function toEngine(x, y, z)
    local ox, oy, oz = origin()
    return x - ox, y - oy, -(z - oz)
end

local ZERO4 = Variant(Vector4(0.0, 0.0, 0.0, 0.0))

-- the previous frame's view matrix in this frame's engine space (09_post.js: U.prevViewProj; 90_render.js:57-58).
-- Taken here, at the end of the frame, so the lens buffet (Feel.update turns the camera last) is in it.
local function prevViewMatrix()
    local cur = camera_:GetView():ToMatrix4()
    local ox, oy, oz = origin()
    local pv = cur
    if state.prevView then
        pv = state.prevView
        local po = state.prevOrigin
        if po[1] ~= ox or po[2] ~= oy or po[3] ~= oz then
            local t = Matrix4()
            t:SetTranslation(Vector3(ox - po[1], oy - po[2], -(oz - po[3])))
            pv = pv * t
        end
    end
    state.prevView = cur
    state.prevOrigin = { ox, oy, oz }
    return pv
end

--- Whoever turns or moves the camera after PostFx.update (tests, a photo mode) calls this so the next frame's blur
--- starts from the view actually drawn.
function PostFx.cameraMoved()
    if camera_ then state.prevView = camera_:GetView():ToMatrix4() end
end

--- Forget the previous frame (a cut: no streak from the last picture). The next frame starts afresh.
function PostFx.cut()
    state.prevView = nil
    if Lens and Lens.cut then Lens.cut() end
end

--- Once a frame (see the header).
---@param dt number game time step (slow motion included)
---@param realDt number|nil
function PostFx.update(dt, realDt)
    if not state.ready or state.enabled == false then return end
    local t0 = os.clock()
    if copies_[1] then sizeCopies() end
    local P = Feel and Feel.post or nil
    local mat = screenMat_
    local pv = prevViewMatrix()

    -- motion blur (pMB)
    local speed = P and P.speed or 0.0
    local slow = P and P.slow or 0.0
    local shutter = P and P.shutter or (1 / 90)
    local blurMax = P and P.blurMax or 0.045
    local blurOn = state.blur and dt > 0
    mat:SetShaderParameter("m_pv", Variant(pv))
    v4(mat, "m_p", shutter / max(dt, 1e-4), blurMax, PostFx.BLUR_FAR, PostFx.MBTAP_ADAPTIVE)
    local fringe = speed > 0.004 and PostFx.FRINGE * speed or 0.0
    v4(mat, "m_q", blurOn and 1 or 0, fringe, PostFx.debug, 0)
    if P then
        v4(mat, "m_rd", P.radC[1], P.radC[2], P.radial, P.radIn)
    else
        v4(mat, "m_rd", 0.5, 0.5, 0.0, 0.6)
    end

    -- what rides with the lens: the skier's body ball, the skis and poles, a deer alongside
    local root = Game and Game.root
    if root and root.pos then
        local p = root.pos
        local x, y, z = toEngine(p[1], p[2] + 0.85, p[3])
        v4(mat, "m_sc", x, y, z, 1)
    else
        mat:SetShaderParameter("m_sc", ZERO4)
    end
    local W = Game and Game.skierWorld and Game.skierWorld() or nil
    local sg = W and W.seg
    for i = 1, 4 do
        local q = sg and sg[i]
        local ka, kb = "m_k" .. (2 * (i - 1)), "m_k" .. (2 * (i - 1) + 1)
        if q then
            -- render space (original frame minus the origin) -> engine: z negated
            local a, b = q[1], q[2]
            v4(mat, ka, a[1], a[2], -a[3], i <= 2 and 0.13 or 0.06)
            v4(mat, kb, b[1], b[2], -b[3], 0)
        else
            mat:SetShaderParameter(ka, ZERO4)
            mat:SetShaderParameter(kb, ZERO4)
        end
    end
    local Fauna = package.loaded["figures.Fauna.Fauna"] or package.loaded["figures.Fauna.IO"]
    local riders = Fauna and Fauna.riders
    for i = 1, 2 do
        local r = riders and riders[i]
        if r and r[4] > 0 then
            local x, y, z = toEngine(r[1], r[2], r[3])
            v4(mat, "m_d" .. (i - 1), x, y, z, r[4])
        else
            mat:SetShaderParameter("m_d" .. (i - 1), ZERO4)
        end
    end

    -- water beads (what is left of the snow on the glass as it melts)
    if P and P.wet > 0.004 then
        local SR = opt("sky.SkyRenderer")
        local flare = SR and SR.G and SR.G.flare or 1.0
        v4(mat, "m_w", P.wet, P.wetAge, P.wetSeed, P.wetLook)
        v4(mat, "m_wb", P.wetBias[1], P.wetBias[2], P.wetNew, flare)
        local eased = (Lens and Lens.EASED and Lens.visTexture and Lens.visTexture()) and 1.0 or 0.0
        v4(mat, "m_wm", 1.0 / (1.0 - (Post.bloomMix and Post.bloomMix() or 0.06)), eased, 0.0, 0.0)
    else
        mat:SetShaderParameter("m_w", ZERO4)
    end

    -- the lens quads
    if Lens and Lens.update then Lens.update(dt, realDt or dt, P) end

    -- bloom: slow motion blooms a touch more (09_post.js L462: 0.06 + 0.04 slow)
    Post.setSlow(slow)
    state.stats.cpuMs = (os.clock() - t0) * 1000.0
end

--- The main camera (nil before init).
---@return Camera|nil
function PostFx.camera() return camera_ end

--- The screenread quad's material (tests).
---@return Material|nil
function PostFx.screenMaterial() return screenMat_ end

return PostFx
