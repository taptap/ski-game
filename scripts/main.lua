-- Cold Smoke (雪迹) for UrhoX — entry point and the per-frame order.
--
-- Ported from https://github.com/huiskylabs/cold-smoke (MIT, Copyright (c) 2026 Huisky).
-- docs/port/00-plan.md holds the conventions; the frame order below follows the original's
-- 99_main.js tick(): input -> simulation -> cameras -> origin/terrain/figures -> clock/sky -> events.
--
-- Modules still being ported are loaded through optional(): a missing one falls back to something simple.

-- UrhoX's require keeps its own module cache and leaves package.loaded empty; several modules look up optional
-- neighbours (without loading them) through package.loaded, so record every module there as it is required.
do
    local engineRequire = require
    function require(name)
        local m = engineRequire(name)
        if package.loaded[name] == nil and m ~= nil then package.loaded[name] = m end
        return m
    end
end

local UI = require("urhox-libs/UI")
local UIApp = require("ui.App")
local MU = require("core.MathUtil")
local Course = require("core.Course")

-- Optional modules: phase 1 is assembled while these are still being ported, so a missing one
-- falls back to something simple instead of stopping the game.
local function optional(name)
    local ok, mod = pcall(require, name)
    if ok then return mod end
    print("[main] module not available yet: " .. name .. " (" .. tostring(mod):sub(1, 160) .. ")")
    return nil
end

local G = optional("core.Game")
local Input = optional("core.Input")
local Clock = optional("core.Clock")
optional("core.Physics")
optional("core.Flight")
optional("core.Pose")
local CameraOut = optional("camera.CameraOut")
optional("camera.ChaseCam")
optional("camera.Views")
local Feel = optional("camera.Feel")
local SkierPose = optional("figures.SkierPose")
local SkierView = optional("figures.SkierView")
local Fpv = optional("figures.Fpv")   -- FPV: the first-person arms, gloves, poles and skis (07d_fpv.js)
local Headlamp = optional("figures.Headlamp")
local Audio = optional("audio.Audio")
-- the ported GPU clipmap terrain (same API as the phase-1 placeholder, which stays as a fallback)
local DebugTerrain = optional("terrain.Terrain") or require("dev.DebugTerrain")
-- the phase-1 block figure (scripts/dev, not shipped): loaded only when the ported figure is missing
local PlaceholderSkier = nil
local Globals = require("render.Globals")
local Post = require("render.Post")
local SkyRenderer = require("sky.SkyRenderer")
local Trees = optional("trees.Trees")   -- the forest, cards, life (scripts/trees)
local Gates = optional("trees.Gates")   -- jump flags, lanterns, dye
local Cliffs = optional("terrain.Cliffs")   -- CLIFFS: the red-rock massifs of 丹崖谷 (14c_cliffs.js)
local Tracks = optional("terrain.Tracks")   -- the skier's own ski tracks (GPU height maps read by the terrain)
local Vista = optional("sky.Vista")
local Rings = optional("modes.Rings")         -- ring challenge (92_rings.js)
local Replay = optional("modes.Replay")       -- replay of the last challenge run (93_replay.js)
local RouteCard = optional("modes.RouteCard") -- route card (94_routecard.js)
local Fauna = optional("figures.Fauna.Fauna")   -- the animals: deer, hare, fox, ibex, eagle and when they come by
local Air = optional("fx.Air")         -- diamond dust, heavy-snow flakes, the snow veil
local Wind = optional("fx.Wind")       -- smoke off the crests, its crystals, drift along the ground
local Shafts = optional("fx.Shafts")   -- the headlamp's beam in the air (and the sun's shafts in heavy snow)
local Spray = optional("fx.Spray")     -- SPRAY: thrown snow, its crystals and clumps (10_spray.js, 10b_grains.js)
local SunDepth = optional("render.SunDepth")   -- SUNDEPTH: the sun's depth map for the effects (D3-A)
local PostFx = optional("fx.PostFx")   -- motion blur and the lens (09_post.js)
local Quality = optional("core.Quality") -- QUALITY: levels, render scale, governor (00c_quality.js, 99_main.js)
local GcPace = optional("core.GcPace")   -- GC: the Lua collector paced by the frame (no stop-the-world spikes)
local Photo = optional("modes.Photo")   -- PHOTO: photo mode, the world held still (19d_photo.js)

---@type Scene
local scene_
---@type Node
local zoneNode_
---@type Node
local cameraNode_
---@type Camera
local camera_
---@type Node
local sunNode_
---@type Light
local sun_

local App = { t = 0.0, rt = 0.0, resumeK = 1.0, frame = 0 }   -- t: game time (slow motion), rt: real time
local figureOrigin = { 0.0, 0.0, 0.0 }

-- Fallback floating-origin transform used until camera/CameraOut.lua exists.
local origin = { 0.0, 0.0, 0.0 }
local function toUrho(x, y, z)
    if CameraOut and CameraOut.toUrho then return CameraOut.toUrho(x, y, z) end
    return Vector3(x - origin[1], y - origin[2], -(z - origin[3]))
end
local function dirToUrho(x, y, z)
    if CameraOut and CameraOut.dirToUrho then return CameraOut.dirToUrho(x, y, z) end
    return Vector3(x, y, -z)
end

-- ---------------------------------------------------------------- setup

local function createScene()
    scene_ = Scene()
    scene_:CreateComponent("Octree")
    scene_:CreateComponent("DebugRenderer")

    -- Sun (moon at night): direction, colour (= the original sunCol) and brightness (pi) are written by SkyRenderer.
    sunNode_ = scene_:CreateChild("Sun")
    sun_ = sunNode_:CreateComponent("Light")
    sun_.lightType = LIGHT_DIRECTIONAL
    sun_.castShadows = true
    -- cascaded shadows: the custom materials take only the shadow from the light (colour comes from u_sunCol)
    sun_.shadowCascade = CascadeParameters(10.0, 30.0, 80.0, 200.0, 0.85)
    sun_.shadowBias = BiasParameters(0.00005, 0.5, 0.0)
    renderer.shadowMapSize = 2048
    renderer.shadowQuality = SHADOWQUALITY_PCF_24BIT

    zoneNode_ = scene_:CreateChild("Zone")
    local zone = zoneNode_:CreateComponent("Zone")
    zone.boundingBox = BoundingBox(-1e6, 1e6)
    -- ambient light comes from the original's hemisphere formula inside the custom materials (Globals u_ambSky/Gnd)
    zone.ambientColor = Color(0, 0, 0)
    zone.fogColor = Color(0.62, 0.72, 0.86)
    zone.fogStart = 300.0
    zone.fogEnd = 2600.0

    cameraNode_ = scene_:CreateChild("Camera")
    camera_ = cameraNode_:CreateComponent("Camera")
    camera_.nearClip = 0.25
    camera_.farClip = 14000.0
    camera_.fov = 60.0
    -- forward renderer (custom light() and FOG outputs), engine post chain set up by render/Post.lua
    local vp = Viewport:new(scene_, camera_)
    vp:SetRenderPath(cache:GetResource("XMLFile", "RenderPaths/SkiForward.xml"))
    renderer:SetViewport(0, vp)
    Post.init(zone, { vignette = true })
end

function Start()
    graphics.windowTitle = "雪迹 Cold Smoke"
    createScene()
    if Quality then Quality.decide() end   -- QUALITY: before the modules are built (after the scene: shadow size)
    if GcPace then GcPace.init() end   -- GC: paces the Lua collector at the end of every frame from now on
    -- synthesised sound and music (baked materials + mixer buses); the UI reaches it for mute/volume
    if Audio then Audio.init(scene_) end
    UIApp.init({ app = App, hooks = {
        challenge = Rings and Rings.openPicker or nil,
        photo = Photo and Photo.enter or nil,   -- PHOTO: the menu's 拍照
        -- another mountain, under the closed veil (the UI resets the skier and pushes off again if a run was on)
        newMountain = function(seed)
            Course.setSeed(seed)
            if Vista and Vista.setMountain then Vista.setMountain() end   -- photo vistas for the alpine mountains
            if G and G.reset then G.reset() end
            if DebugTerrain.reset then DebugTerrain.reset() end   -- the terrain re-reads the new course
            local p = G and G.root and G.root.pos or { 0.0, 0.0, 0.0 }
            DebugTerrain.fill(p[1], p[3], 4000)
            if Trees then Trees.reset(); Trees.fill(p[1], p[3]) end
            if Gates then Gates.reset() end
            if Cliffs then Cliffs.reset() end   -- CLIFFS
            if Fauna then Fauna.clear() end
            if Tracks then Tracks.reset() end
            if Spray then Spray.reset() end   -- SPRAY
        end,
        -- back to the top of the same mountain: clear the traces of the run
        onReset = function()
            if Tracks then Tracks.reset() end
            if Spray then Spray.reset() end   -- SPRAY
        end,
    } })

    Course.setSeed(261111)
    if Input and Input.init then
        Input.init()
        -- a press on a HUD/menu widget is not a steering drag
        Input.isOverUI = UIApp.isOverUI
    end
    -- the figure's hooks (tipClear, first-person head, pelvis) must exist before the first step
    if SkierPose and G then SkierPose.install(G) end
    if G then
        G.reset()
        G.mode = "title"
    end
    if CameraOut and CameraOut.init then CameraOut.init(cameraNode_, camera_) end
    if CameraOut and CameraOut.onShift then
        CameraOut.onShift(function(ox, oy, oz)
            DebugTerrain.onOriginShift(ox, oy, oz)
            if Trees then Trees.onOriginShift() end
            if Gates then Gates.onOriginShift() end
            if Cliffs then Cliffs.onOriginShift() end   -- CLIFFS
        end)
    end

    SkyRenderer.init(scene_, zoneNode_, sunNode_, cameraNode_)
    -- far ranges, cloud sea and the city (updated by SkyRenderer every frame)
    if Vista and Vista.init then Vista.init(scene_) end
    DebugTerrain.init(scene_)
    -- tracks: sets G.tracks (pose lift/deep), Terrain.tracks and binds its maps to the terrain materials
    if Tracks then Tracks.init(scene_) end
    if Trees then Trees.init(scene_) end   -- after SkyRenderer.init
    if Gates then Gates.init(scene_) end   -- after Trees.init
    if Cliffs then Cliffs.init(scene_) end   -- CLIFFS: after SkyRenderer.init
    if Rings then Rings.init(scene_) end
    if Replay and Rings then Replay.init(Rings) end
    if RouteCard and Rings then RouteCard.init(Rings) end
    if SkierPose and SkierView then
        SkierView.init(scene_)
    else
        PlaceholderSkier = require("dev.PlaceholderSkier")
        PlaceholderSkier.init(scene_)
    end
    if Fpv and SkierPose and SkierView then Fpv.init(scene_) end   -- FPV
    if Fauna then
        Fauna.init(scene_)
        if Audio then Fauna.onSound = Audio.event end   -- hooves ({ type = "hoof", d, side, k })
    end
    -- snow in the air: after SkyRenderer.init (materials bound through SkyRenderer.bindMaterial) and the terrain
    if Air then Air.init(scene_, camera_) end
    if Wind then Wind.init(scene_, camera_) end
    if Shafts then Shafts.init(scene_, camera_) end
    if Spray and G then   -- SPRAY: after Terrain / Tracks / Trees / Fauna / the figure / CameraOut
        Spray.init(scene_, camera_, G)
        Spray.setClock(function() return App.t end)
    end
    local p = G and G.root and G.root.pos or { 0.0, 0.0, 0.0 }
    DebugTerrain.fill(p[1], p[3], 4000)
    if Trees then Trees.fill(p[1], p[3]) end   -- ~4 s, behind the loading page

    if PostFx then PostFx.init(scene_, camera_) end
    if SunDepth then SunDepth.init(scene_) end   -- SUNDEPTH
    if Quality then Quality.start() end   -- QUALITY: the level into every module, the render scale
    if Photo then Photo.init(camera_) end   -- PHOTO
    SubscribeToEvent("Update", "HandleUpdate")
    print("[main] started")
end

function Stop()
    UI.Shutdown()
end

-- ---------------------------------------------------------------- per frame

-- Simple chase camera used only while camera/ChaseCam.lua is missing.
local fallbackCam = { x = 0.0, y = 0.0, z = 0.0, init = false }
local function fallbackCamera(dt)
    if not (G and G.root and G.root.pos) then return end
    local p, f = G.root.pos, G.root.fwd or { 0, 0, -1 }
    local tx, ty, tz = p[1] - f[1] * 5.0, p[2] + 2.0, p[3] - f[3] * 5.0
    if not fallbackCam.init then
        fallbackCam.x, fallbackCam.y, fallbackCam.z, fallbackCam.init = tx, ty, tz, true
    end
    fallbackCam.x = MU.damp(fallbackCam.x, tx, 6, dt)
    fallbackCam.y = MU.damp(fallbackCam.y, ty, 6, dt)
    fallbackCam.z = MU.damp(fallbackCam.z, tz, 6, dt)
    cameraNode_.worldPosition = toUrho(fallbackCam.x, fallbackCam.y, fallbackCam.z)
    cameraNode_:LookAt(toUrho(p[1], p[2] + 1.0, p[3]))
end

local _sunDir = { 0.0, 0.0, 0.0 }
local function updateSun()
    if not (Clock and Clock.sunDir) then
        sunNode_.direction = Vector3(-0.2, -0.35, 1.0)
        return
    end
    -- Clock.sunDir gives the direction towards the sun in the original frame; light travels the other way
    local d = Clock.sunDir(_sunDir)
    sunNode_.direction = dirToUrho(-d[1], -d[2], -d[3])
end

-- PHOTO {: a frame of the photo mode (19d_photo.js App.photoFrame / drawFrozen). The world's clocks stand still (App.t
-- and App.rt are not advanced; the figure, animals, rings, tracks, wind plumes, Feel and sound are not stepped, the
-- floating origin is held); Photo.frame moves the lens, then what depends on where it stands is brought up to date
-- with dt = 0 (terrain and trees round the lens, sky / air / spray uniforms, Globals, the post chain: no motion blur)
local function photoFrame(real)
    Photo.frame(real)
    local cp = cameraNode_.worldPosition
    local ox, _, oz = origin[1], origin[2], origin[3]
    if CameraOut and CameraOut.origin then ox, _, oz = CameraOut.origin() end
    local cx, cz = cp.x + ox, -cp.z + oz
    DebugTerrain.update(cx, cz)
    if Trees then Trees.update(cx, cz, 0) end
    if Gates then Gates.update(cx, cz, 0) end
    if Cliffs then Cliffs.update(cx, cz) end   -- CLIFFS
    SkyRenderer.update(App.t, 0, App.rt)
    if Air then
        Air.globals(App.t, Feel and Feel.timeK or 1)
        Air.update(0, App.t)
    end
    if Shafts then Shafts.update(0, App.t) end
    Globals.update(App.t, 0, App.rt, camera_)
    if Spray then Spray.frame(App.t, 0) end
    if PostFx then PostFx.update(0, 0) end
    if SunDepth then SunDepth.update() end   -- SUNDEPTH
    Globals.push()
    Post.apply()
end
-- PHOTO }

---@param eventType string
---@param eventData UpdateEventData
function HandleUpdate(eventType, eventData)
    local raw = eventData["TimeStep"]:GetFloat()
    if Quality then Quality.frame(raw) end   -- QUALITY: the governor (render scale, light load, level)
    if Photo and Photo.on then photoFrame(MU.clamp(raw, 1 / 240, 1 / 20)); return end   -- PHOTO
    local real = MU.clamp(raw, 1 / 240, 1 / 20) * App.resumeK
    local ts = (G and G.timeScale) or 1.0
    local dt = real * ts
    App.t = App.t + dt
    App.rt = App.rt + real
    App.frame = App.frame + 1

    UIApp.frame(MU.clamp(raw, 1 / 240, 1 / 20))
    if App.frame == 3 then UIApp.ready() end          -- TODO(port): after the boot steps (loading page)
    if Input and Input.update then Input.update(real) end
    if G and G.update then G.update(dt) end
    -- the original's Tracks.step(root, pose, S), right after the game and before the terrain reads Tracks.frame()
    if Tracks and G then Tracks.step(G.root, G.pose, G.s) end

    -- cameras: the ported chase camera writes R.cam through CameraOut; otherwise a simple follow camera
    if CameraOut and CameraOut.apply and G and G.updateCamera then
        CameraOut.apply(real)
    else
        fallbackCamera(real)
    end

    -- terrain around the camera (original frame: engine position plus the floating origin), placeholder figure
    local cp = cameraNode_.worldPosition
    local ox, _, oz = origin[1], origin[2], origin[3]
    if CameraOut and CameraOut.origin then ox, _, oz = CameraOut.origin() end
    DebugTerrain.update(cp.x + ox, -cp.z + oz)
    if Trees then Trees.update(cp.x + ox, -cp.z + oz, dt) end   -- before Globals.push
    if Gates then Gates.update(cp.x + ox, -cp.z + oz, dt) end
    if Cliffs then Cliffs.update(cp.x + ox, -cp.z + oz) end   -- CLIFFS
    if G and SkierPose and SkierView then
        -- the figure is solved in render space (world minus the same floating origin the camera uses)
        local oy
        ox, oy, oz = origin[1], origin[2], origin[3]
        if CameraOut and CameraOut.origin then ox, oy, oz = CameraOut.origin() end
        figureOrigin[1], figureOrigin[2], figureOrigin[3] = ox, oy, oz
        SkierPose.update(G.root, G.pose, figureOrigin, App.t)
        SkierView.update(SkierPose.world)
        -- the original's Tracks.pre: press / wipe / bake the maps with this frame's solved skis and legs
        if Tracks then Tracks.pre() end
        -- the headlamp follows the solved head; the sky reads its position/direction (CameraOut.state) this frame
        if Headlamp and Headlamp.update and CameraOut then
            Headlamp.update(SkierPose.world, G.root, G.s.speed, G.s.v, dt, CameraOut.state)
        end
    elseif G and PlaceholderSkier then
        PlaceholderSkier.update(G.root, G.pose, toUrho, dirToUrho)
    end
    -- the animals: who comes by and how they move (game time), then their models (floating origin from CameraOut)
    if Fauna and G then Fauna.update(dt, App.t) end
    if Fpv and G then Fpv.update(dt, App.t) end   -- FPV: pose the first-person kit (game dt, game time)

    -- the sky: it advances the day clock (only during a run), runs the CPU sky and weather, bakes the LUT when asked,
    -- and writes the sun/moon light, exposure and sky slots
    SkyRenderer.update(App.t, dt, App.rt)
    -- snow in the air: after the weather has run, before Globals.push; game time and game dt (slow motion)
    if Air then
        Air.globals(App.t, Feel and Feel.timeK or 1)
        Air.update(dt, App.t)
    end
    if Wind then Wind.update(dt, App.t) end
    if Shafts then Shafts.update(dt, App.t) end

    if Feel and Feel.update then
        Feel.resumeK = App.resumeK
        Feel.update(dt)
    end
    -- shared shader parameters (camera, origin, time, previous view): after Feel, whose wind buffet turns the lens
    -- last, so the motion-blur reprojection sees the camera as drawn
    Globals.update(App.t, dt, App.rt, camera_)
    -- events of this frame to their consumers (sound, trees; spray later), then cleared as the original
    if Audio and G and G.events then
        for _, ev in ipairs(G.events) do Audio.event(ev) end
    end
    if Trees and G and G.events then   -- read by the next update
        for _, ev in ipairs(G.events) do Trees.event(ev) end
    end
    if Spray and G then Spray.events(G.events, dt) end   -- SPRAY: hand drag, landing, poles, brush / crash
    if Audio then Audio.frame(dt, real) end
    if G and G.clearEvents then G.clearEvents() end
    if Feel and Feel.pass then Feel.pass(dt) end

    -- end of frame: shared parameters to every registered material, exposure / white balance to the post chain
    if Rings then Rings.frame(App.rt); Rings.draw() end
    if RouteCard then RouteCard.frame(real) end
    if G and G.root and G.root.pos then
        local p = G.root.pos
        Globals.setPos("u_player", p[1], p[2], p[3], 0)
    end
    -- motion blur, lens (sun visibility, veil, starburst, ghosts, lens snow and water), bloom tuning
    if Spray then Spray.frame(App.t, dt) end   -- SPRAY
    if PostFx then PostFx.update(dt, real) end
    if SunDepth then SunDepth.update() end   -- SUNDEPTH
    Globals.push()
    Post.apply()
    if Quality then Quality.frameEnd() end   -- QUALITY
end
