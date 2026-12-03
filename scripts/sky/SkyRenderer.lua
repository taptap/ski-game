-- The sky on screen and the scene's light from it: runs the CPU sky in the original's frame order, draws the sky
-- (a Skybox with assets/Shaders/BLGL/Sky.shader), re-bakes the 128 x 64 atmosphere LUT (SkyLutCS.shader) when the sun
-- or moon has moved, drives the engine's directional light (the sun by day, the moon by night), fills the sky's slots
-- of the shared shader globals (render/Globals.lua) and hands the exposure / white balance to render/Post.lua.
-- Port of the per-frame half of Cold Smoke's 99_main.js L200-L202 (clock, airliner, weather), 90_render.js
-- computeGlobals L63-L86 (the sky's globals) and renderShared L140-L150 (Sky.bakeLut), and Sky.draw (05_sky.js L260-L291).
--
-- Use (main.lua, once per frame AFTER the cameras have been written - CameraOut.apply / Feel.update - and BEFORE
-- Globals.push / Post.apply):
--   SkyRenderer.init(scene, zoneNode, sunLightNode, cameraNode [, opts])   once, after the scene and camera exist
--   Globals.update(gameTime, gameDt, realTime, camera)                     (the camera-derived globals)
--   SkyRenderer.update(gameTime, gameDt, realTime)                         clock, sky, weather, light, LUT, globals
--   ... other modules set their Globals slots ...
--   Globals.push(); Post.apply()
-- SkyRenderer.update advances the day clock itself (Clock.advance), so main must not call Clock.advance or move the
-- sun light any more (set SkyRenderer.advanceClock = false to keep main's own Clock.advance).
--
-- Other materials that include lib/SceneAtmo.shaderinc: SkyRenderer.bindMaterial(material) once (registers it with
-- Globals and binds the LUT; may be called before init, it is bound when the LUT exists).
--
-- opts: { initPost = bool (call Post.init(zone) here; default false: main owns the post chain) }
--
-- What it writes to Globals each frame: u_sunDir, u_sunCol, u_ambSky (w = exposure), u_ambGnd (w = CameraOut.state.drift
-- or 1), u_twi (w = overcast), u_fogA, u_skyP, u_cloudP, u_sunScr, u_fx.x (diamond dust), u_lamp.w / u_lampDir (when
-- CameraOut.state.lampPos / lampDir are set: the figure port's headlamp).
-- Read by others: SkyRenderer.G (the frame's SkyGlobals after the weather), SkyRenderer.lutTexture(),
-- SkyRenderer.material, SkyRenderer.light.
--
-- Also drives the night's show in Sky.shader (nebula: NebulaA/B.png + SkyShow.nebShow; aurora: SkyShow.aurora) and the
-- clouds (sky/Clouds.lua: init at the end of init, update every frame after the LUT - the cumulus patches, the
-- cloud-sea keys for the Vista port, the 1x1 sun-through-cumulus texture for the post group).
--
-- TODO(port): SkyLightCapture (MANUAL, 04 §3.3 item 3) for engine-standard PBR materials, and zone.fogColor from the
-- horizon sky.

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local MU = require("core.MathUtil")
local Clock = require("core.Clock")
local SkyLight = require("sky.SkyLight")
local SkyShow = require("sky.SkyShow")
local Weather = require("sky.Weather")
local Globals = require("render.Globals")
local Post = require("render.Post")
local CameraOut = require("camera.CameraOut")
local Clouds = require("sky.Clouds")
local SkyTextures = require("sky.SkyTextures")
local Course = require("core.Course")

local sin, cos, max = math.sin, math.cos, math.max
local PI = math.pi

local M = {
    advanceClock = true,      -- false: main.lua keeps calling Clock.advance itself
    G = SkyLight.G,
    ready = false,
}

---@type Scene|nil
local scene_
---@type Node|nil
local sunNode_
---@type Light|nil
local light_
---@type Node|nil
local cameraNode_
---@type Camera|nil
local camera_
---@type Zone|nil
local zone_
---@type Material|nil
local skyMat_
---@type ComputeDispatch|nil
local lutCS_
---@type Texture2D|nil
local lut_
---@type Texture2D|nil
local detail_
---@type Texture2D|nil
local nebA_
---@type Texture2D|nil
local nebB_
local NSKY_B = { 0.62, 0.85 }  -- 12_nebula.js NSKY b: teal -> grey violet, nebula saturation
local pending = {}            -- materials bound before init
local U = {}                  -- SkyShow.uniforms output (reused)

-- ---------------------------------------------------------------- the nebula's patch of sky (12_nebula.js basis)
-- Only its forward axis is used yet (the stars turn about it); the nebula port takes this over.
local NEB = { wide = { az = 0.40, el = 0.215, half = 0.47, roll = 0.55 }, tall = { az = 0.17, el = 0.31, half = 0.50, roll = -0.20 },
    gain = 1, stars = 0.45 }

-- (the basis depends only on the picture's shape: made once per shape, not every frame; read only)
local nebCache = {}

--- The nebula basis { nr, nu, nf } (original frame) for the current picture shape (wide: W >= H). Read only.
---@return table
function M.nebulaBasis()
    local R = CameraOut.R
    local b = (R.W >= R.H) and NEB.wide or NEB.tall
    local c = nebCache[b]
    if c then return c end
    local ce = cos(b.el)
    local f = { sin(b.az) * ce, sin(b.el), -cos(b.az) * ce }
    -- r = norm(f x up), u = r x f
    local rx, ry, rz = -f[3], 0.0, f[1]
    local rl = math.sqrt(rx * rx + rz * rz)
    rx, rz = rx / rl, rz / rl
    local ux, uy, uz = ry * f[3] - rz * f[2], rz * f[1] - rx * f[3], rx * f[2] - ry * f[1]
    local c, s = cos(b.roll), sin(b.roll)
    local r2 = { rx * c + ux * s, ry * c + uy * s, rz * c + uz * s }
    local u2 = { ux * c - rx * s, uy * c - ry * s, uz * c - rz * s }
    local out = { nr = { r2[1], r2[2], r2[3], 1 / b.half }, nu = { u2[1], u2[2], u2[3], NEB.gain }, nf = { f[1], f[2], f[3], NEB.stars } }
    nebCache[b] = out
    return out
end

-- ---------------------------------------------------------------- materials

--- Register a material that includes lib/SceneAtmo.shaderinc: shared globals every frame + the sky LUT on `sky_lut`.
---@param material Material
function M.bindMaterial(material)
    Globals.register(material)
    if lut_ then
        material:SetSurfaceTexture("sky_lut", lut_)
    else
        pending[#pending + 1] = material
    end
end

--- The 128 x 64 RGBA16F atmosphere LUT (nil before init or without compute).
---@return Texture2D|nil
function M.lutTexture() return lut_ end

--- The 512^2 detail noise (the original's Tex.detail), shared with whoever needs it.
---@return Texture2D|nil
function M.detailTexture() return detail_ end

local function bakeLut()
    if not lutCS_ then return end
    local p, q = SkyLight.state.lutP, SkyLight.state.lutQ
    lutCS_:SetShaderParameter("p", Vector4(p[1], p[2], p[3], p[4]))
    lutCS_:SetShaderParameter("q", Vector4(q[1], q[2], q[3], q[4]))
    if not lutCS_:DispatchThreads(128, 64) then
        print("[SkyRenderer] LUT dispatch failed: " .. tostring(lutCS_:GetLastError()))
    end
end

-- ---------------------------------------------------------------- init

---@param scene Scene
---@param zoneNode Node
---@param sunLightNode Node
---@param cameraNode Node
---@param opts table|nil
function M.init(scene, zoneNode, sunLightNode, cameraNode, opts)
    opts = opts or {}
    scene_, sunNode_, cameraNode_ = scene, sunLightNode, cameraNode
    camera_ = cameraNode:GetComponent("Camera")
    zone_ = zoneNode and zoneNode:GetComponent("Zone") or nil
    if opts.initPost and zone_ then Post.init(zone_) end

    -- the key light: radiance sunCol, run at brightness PI so engine PBR (albedo / PI) matches the original's
    -- albedo * sunCol * ndl; custom light() uses LIGHT_COLOR / PI (SKI_SUN_RADIANCE) - docs/port/verify-render.md task 5
    light_ = sunLightNode:GetComponent("Light")
    if not light_ then light_ = sunLightNode:CreateComponent("Light") end
    light_.lightType = LIGHT_DIRECTIONAL
    light_.brightness = PI
    M.light = light_

    -- the atmosphere LUT
    if graphics and graphics:GetComputeShaderSupport() then
        local cs = ComputeDispatch:new()
        if cs:SetShader("Shaders/BLGL/SkyLutCS.shader") then
            lut_ = cs:CreateImage2D("lut", 128, 64)
            if lut_ then
                lutCS_ = cs
            else
                print("[SkyRenderer] ERROR: LUT image: " .. tostring(cs:GetLastError()))
            end
        else
            print("[SkyRenderer] ERROR: SkyLutCS.shader: " .. tostring(cs:GetLastError()))
        end
    else
        -- TODO(port): no-compute fallback (CPU bake over frames, 04 §3.5) - devices without compute are out of scope
        print("[SkyRenderer] ERROR: no compute shaders on this device: the sky LUT cannot be baked")
    end
    if lut_ then
        lut_:SetFilterMode(FILTER_BILINEAR)
        lut_:SetAddressMode(COORD_U, ADDRESS_CLAMP)
        lut_:SetAddressMode(COORD_V, ADDRESS_CLAMP)
    end
    -- the detail noise (assets/Textures/Sky/Detail.png, scripts/dev/sky/GenDetail.lua; linear data, repeat, and the
    -- full mip chain of the original's genMips: a cache-loaded PNG has one level only - sky/SkyTextures.lua)
    detail_ = SkyTextures.mipmapped("Textures/Sky/Detail.png")
    if not detail_ then print("[SkyRenderer] ERROR: Textures/Sky/Detail.png missing") end

    -- the sky itself
    skyMat_ = Material:new()
    if not skyMat_:SetSurfaceShader("Shaders/BLGL/Sky.shader") then print("[SkyRenderer] ERROR: Sky.shader failed") end
    if detail_ then skyMat_:SetSurfaceTexture("detail", detail_) end
    -- the nebula (12_nebula.js, baked offline by scripts/dev/sky/GenNebula.lua: A mipmapped, both linear + clamped)
    -- TODO(port): phones below the original's maxTex 4096 / 4 GB get the 768 bake there (GenNebula -res=768, 04 R10)
    nebA_ = SkyTextures.mipmapped("Textures/Sky/NebulaA.png")
    nebB_ = cache:GetResource("Texture2D", "Textures/Sky/NebulaB.png")
    if nebA_ and nebB_ then
        nebB_:SetFilterMode(FILTER_BILINEAR)
        for _, t in ipairs({ nebA_, nebB_ }) do
            t:SetAddressMode(COORD_U, ADDRESS_CLAMP)
            t:SetAddressMode(COORD_V, ADDRESS_CLAMP)
        end
        skyMat_:SetSurfaceTexture("neb_a", nebA_)
        skyMat_:SetSurfaceTexture("neb_b", nebB_)
        skyMat_:SetShaderParameter("m_nt", sv4(nebA_:GetWidth(), nebA_:GetHeight(), 0, 0))
    else
        print("[SkyRenderer] ERROR: Textures/Sky/NebulaA.png / NebulaB.png missing: no nebula")
        nebA_, nebB_ = nil, nil
    end
    M.material = skyMat_
    M.bindMaterial(skyMat_)
    local skyNode = scene:CreateChild("Sky")
    local skybox = skyNode:CreateComponent("Skybox")
    skybox.model = cache:GetResource("Model", "Models/Box.mdl")
    skybox.material = skyMat_
    M.skybox = skybox

    for i = 1, #pending do pending[i]:SetSurfaceTexture("sky_lut", lut_) end
    pending = {}
    -- first frame: the LUT must exist before anything samples it
    SkyLight.state.lutSun = -99
    -- the light colours' recomputes as the sun and moon creep: ~1 ms of them a frame, applied when whole (a jump of
    -- the clock is still computed at once); verify-perf.md
    if opts.sliceLight ~= false then SkyLight.sliceMs = 1.0 end
    M.ready = true
    -- the cumulus and the cloud sea's keys (13_clouds.js; their patches bind the LUT through bindMaterial)
    Clouds.init(scene)
end

-- ---------------------------------------------------------------- per frame

local camPos, camFwd = { 0.0, 0.0, 0.0 }, { 0.0, 0.0, -1.0 }
local fogA = { 0.0, 0.0, 0.0, 0.0 }

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
-- the sky material's parameters as last written: a value that has not changed is not written again (the weather's
-- seven are zeros in a clear sky, the nebula basis and the night colour never change, ...); this module is their only
-- writer
local sent = {}
local function v4s(mat, name, a, b, c, d)
    local s = sent[name]
    if s then
        if s[1] == a and s[2] == b and s[3] == c and s[4] == d then return end
        s[1], s[2], s[3], s[4] = a, b, c, d
    else
        sent[name] = { a, b, c, d }
    end
    V4S.x, V4S.y, V4S.z, V4S.w = a, b, c, d
    mat:SetShaderParameter(name, V4S)
end
local function v4(mat, name, t) v4s(mat, name, t[1], t[2], t[3], t[4]) end

--- Once per frame (see the header for where).
---@param gameTime number game time (s), slowed by the slow motion
---@param dt number game frame time (s)
---@param realTime number|nil real time (s), unused for now
function M.update(gameTime, dt, realTime)
    if not M.ready then return end
    local t = gameTime
    local cam = CameraOut.R.cam
    camPos[1], camPos[2], camPos[3] = cam.pos[1], cam.pos[2], cam.pos[3]
    camFwd[1], camFwd[2], camFwd[3] = cam.fwd[1], cam.fwd[2], cam.fwd[3]
    local state = CameraOut.state

    -- the original's tick: the clock, the airliner, the weather; then computeGlobals: the light, the weather's say
    if M.advanceClock then Clock.advance(dt) end
    SkyShow.updatePlane(t, dt, camPos, camFwd)
    Weather.camFwd = camFwd
    Weather.update(dt, t)
    local G = SkyLight.frame(t, dt)
    Weather.globals(G, dt)
    M.G = G
    local S = SkyLight.state
    if SkyLight.lutBake() then bakeLut() end
    -- the original's renderShared: the cumulus / cloud-sea keys a few rows a frame, the sun through the cumulus
    Clouds.update(t, cameraNode_ and cameraNode_.worldPosition or nil)

    -- the key light (sun by day, moon by night: G.sunDir is toward it, original frame)
    local sd, sc = G.sunDir, G.sunCol
    if sunNode_ then sunNode_.direction = Vector3(-sd[1], -sd[2], sd[3]) end
    if light_ then light_.color = Color(sc[1], sc[2], sc[3], 1.0) end

    -- shared globals (engine space: z negated)
    Globals.set("u_sunDir", sd[1], sd[2], -sd[3], G.milk)
    Globals.set("u_sunCol", sc[1], sc[2], sc[3], G.discK)
    Globals.set("u_ambSky", G.ambSky[1], G.ambSky[2], G.ambSky[3], G.exposure)
    Globals.set("u_ambGnd", G.ambGnd[1], G.ambGnd[2], G.ambGnd[3], state.drift ~= nil and state.drift or 1)
    Globals.set("u_twi", G.twi[1], G.twi[2], G.twi[3], G.overcast)
    local oy = select(2, CameraOut.origin())
    SkyLight.fog(cam.pos[2] - oy, state.fogDensity, Course.alpine, fogA)  -- (x 0.22 on the alpine mountains)
    Globals.set("u_fogA", fogA[1], fogA[2], fogA[3], fogA[4])
    local p = G.skyP
    Globals.set("u_skyP", p[1], p[2], p[3], p[4])
    local cp = G.cloudP
    Globals.set("u_cloudP", cp[1], cp[2], cp[3], cp[4])
    do
        local fx1, fx2, fx3, fx4 = Globals.get("u_fx")
        local dust = (state.dust ~= nil and state.dust or 1) * (1 - 0.6 * S.night)
        Globals.set("u_fx", dust, fx2, fx3, state.microShadow ~= nil and state.microShadow or fx4)
    end
    -- the sun on screen (uv, top-left origin; in front 0/1; the light's elevation)
    if camera_ and cameraNode_ then
        local se = Vector3(sd[1], sd[2], -sd[3])
        local wp = cameraNode_.worldPosition + se * 10000.0
        local sp = camera_:WorldToScreenPoint(wp)
        local front = se:DotProduct(cameraNode_.worldDirection) > 0 and 1 or 0
        Globals.set("u_sunScr", sp.x, sp.y, front, G.sunElev)
    end
    -- the headlamp (position and aim from the figure port through CameraOut.state, as the original's App.state)
    do
        local lp, ld = state.lampPos, state.lampDir
        local lk = (state.lamp ~= nil and state.lamp or 1) * G.lamp
        local _, _, _, still = Globals.get("u_lampDir")
        if lp and ld and lk > 0.001 then
            Globals.setPos("u_lamp", lp[1], lp[2], lp[3], lk)
            Globals.setDir("u_lampDir", ld[1], ld[2], ld[3], still)
        else
            Globals.set("u_lamp", 0, 0, 0, 0)
            Globals.set("u_lampDir", 0, -1, 0, still)
        end
    end

    -- the sky material's own parameters
    U = SkyShow.uniforms(t, camPos, U)
    local nb = M.nebulaBasis()
    local mat = skyMat_
    if mat then
        v4(mat, "m_au", U.au); v4(mat, "m_p", U.p); v4(mat, "m_sd", U.sd); v4(mat, "m_mo", U.mo)
        v4(mat, "m_hi", U.hi); v4(mat, "m_fr", U.fr); v4(mat, "m_pa", U.pa); v4(mat, "m_pb", U.pb)
        v4(mat, "m_pc", U.pc); v4(mat, "m_ab", U.ab)
        v4(mat, "m_nr", nb.nr); v4(mat, "m_nf", nb.nf)
        -- the nebula's gain x its share of tonight's sky (0 without its textures: no nebula, stars unsunk)
        v4s(mat, "m_nu", nb.nu[1], nb.nu[2], nb.nu[3], nebA_ and nebB_ and nb.nu[4] * U.nebShow or 0.0)
        -- the cloud sea's key blend (cs.w = 0: Cold Smoke's own mountain); the sky itself only reads cs.w
        local sk = Clouds.seaKeys()
        -- (cs.w: the mountain's vista mode from sky/Vista.lua - 2 Red Rock, 3 Grand Crest - for the horizon's milk)
        v4s(mat, "m_cs", sk.f, sk.oA, sk.oB, M.vista and M.vista.mode or 0)
        -- the night sky's colour (12_nebula.js NSKY, Variants nsky b, held: teal threads toward grey violet 0.62,
        -- nebula saturation 0.85)
        v4s(mat, "m_ns", NSKY_B[1], NSKY_B[2], 0, 0)
        local K = Weather.sky
        v4(mat, "m_wa", K.wa); v4(mat, "m_wb", K.wb); v4(mat, "m_wc", K.wc); v4(mat, "m_wd", K.wd)
        v4(mat, "m_we", K.we); v4(mat, "m_wf", K.wf); v4(mat, "m_wg", K.wg)
    end
    -- the far vista and the city's lights (sky/Vista.lua), once Vista.init has run
    -- (Vista.init registers itself as M.vista; package.loaded is not filled by the engine's require)
    if M.vista and M.vista.ready then M.vista.update(t, dt, U, Weather.sky) end

    -- the lens: exposure and how much of the cool white balance applies (09_post.js P.wbK)
    Post.setExposure(G.exposure)
    Post.setWhiteBalanceK(max(S.milk or 0, S.night or 0))
end

return M
