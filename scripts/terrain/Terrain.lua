-- The endless mountain: port of Cold Smoke's 04_terrain.js (with 04b_snow.js's look switches). Data and streaming are
-- terrain/Clipmap.lua (course heights evaluated on the GPU, ClipGenCS + terrain/CourseGpu.lua; or in Lua with
-- Clipmap.GPU = false -> compute -> clip atlases); this module draws them: one material per level
-- (assets/Shaders/BLGL/Terrain.shader), 16 tile nodes per level over the shared 129 x 129 grid (terrain/
-- TerrainMeshes.lua; the ring index lists for levels 1..7 by the finer level's parity), each tile with a bounding box
-- from the heights under it so the engine's frustum culling works on the displaced surface, and the fine patch under
-- the skier when the tracks ask for it.
--
-- API (the same as dev/DebugTerrain.lua, so main.lua can swap it in):
--   Terrain.init(scene)              materials, nodes, compute; call once after the scene exists
--   Terrain.fill(camX, camZ, ms)     the first fill (or a re-seed): up to ms milliseconds now, update() goes on with
--                                    the rest at Terrain.FILL_BUDGET_MS per frame; the terrain shows when the part
--                                    the meshes draw is complete (GPU texels: all of it, ~0.2 s; Lua texels: part A,
--                                    the outer rings follow as part B)
--   Terrain.reset()                  the course was seeded again: hide and drop every level (then fill() again)
--   Terrain.update(camX, camZ)       every frame (camera, original frame, absolute)
--   Terrain.onOriginShift(...)       the floating origin moved (arguments ignored: CameraOut.origin() is read)
--   Terrain.ready()                  the terrain is shown (nothing is drawn before)
--   Terrain.pending()                strips still queued (+ 1 while part A runs)
--   Terrain.stats()                  { texels, ms, genMs, queue, fillMs, progress } of the last update
--   Terrain.materials()              the registered materials (level 0..7, patch)
--   Terrain.tracks                   hook for the tracks port: a table with frame() returning the original's
--                                    Tracks.frame() fields (on, pc, D, tk, tb, sa0..2, sb0..2, la0..1, lb0..1, deep);
--                                    the track maps go to the samplers tTrk / tTrkL / tTrkF of Terrain.shader once its
--                                    SKI_TRACKS block is switched on (docs/port/verify-terrain.md)
--   Terrain.sunBinding(lvl), Terrain.heightBinding(lvl)  the atlases + mappings for other shaders (shafts, particles)
--   Terrain.lift                     { D * amp, deep }: the same lift for whatever else lies on the snow (Gates)

local Course = require("core.Course")
local MU = require("core.MathUtil")
local CM = require("terrain.Clipmap")
local TM = require("terrain.TerrainMeshes")
local SnowLook = require("terrain.SnowLook")

local Globals = nil
do
    local ok, mod = pcall(require, "render.Globals")
    if ok then Globals = mod end
end
local CameraOut = nil
do
    local ok, mod = pcall(require, "camera.CameraOut")
    if ok then CameraOut = mod end
end
-- the sky port binds its LUT (sky_lut) to materials that include SceneAtmo.shaderinc
local SkyRenderer = nil
do
    local ok, mod = pcall(require, "sky.SkyRenderer")
    if ok then SkyRenderer = mod end
end

local max, min, abs = math.max, math.min, math.abs
local clock = os.clock

local T = {}
T.FILL_BUDGET_MS = 12.0      -- per frame while part A of the first fill runs on after fill()
-- Quality tiers (core/Quality.lua): shLv and the half-density patch through T.setQuality, tsh / tier through
-- SnowLook. TODO(port): the second-start cache (00e_cache.js) is not ported.
T.SHADOW_LEVELS = 2          -- Quality 'shLv' (高 / 均衡: 2, 流畅: 1): levels 0..shLv cast into the sun's map
T.halfPatch = false          -- Quality 'patch' 1, or a picture under 600 rows: the patch at PATCH.sub / 2
T.sheen = 0.55
T.rock = { 1.0, 0.0 }        -- Variants 'rock' b: [blend toward bands, extra rock]
T.lift = { 0.0, 0.0 }        -- (D * amp, tb.w): the same lift for whatever else lies on the snow (Gates)
---@type table|nil
T.tracks = nil

local SHADER = "Shaders/BLGL/Terrain.shader"
local HREF = CM.HREF
local LEVELS, N = CM.LEVELS, CM.N

---@type Scene
local scene_
local mats = {}          -- [l + 1] level materials, [LEVELS + 1] patch
local tilesOf = {}       -- [l + 1] = { {node, model, geom, sm, tx, tz}, ... }
local variantOf = {}     -- [l + 1] = current index-list variant
local boxRev = {}        -- [l + 1] = level revision the boxes were made for
---@type Node
local root_
---@type Node
local patchNode_
---@type StaticModel
local patchSm_
local patchModels_ = {}  -- { fine, half }
local patchHalfOn_ = false
local visible_ = false
local origin_ = { 0.0, 0.0, 0.0 }
local originRev_ = 0
local stats_ = { texels = 0, ms = 0.0, genMs = 0.0, queue = 0, fillMs = nil, progress = 0.0 }
local ctBuf_ = VectorBuffer()

local function getOrigin()
    if CameraOut and CameraOut.origin then return CameraOut.origin() end
    return origin_[1], origin_[2], origin_[3]
end

-- (per-frame parameters without Lua garbage: v4 fills a scratch Vector4 for an immediate SetShaderParameter, which
-- copies it; what drawState sets on every material has its own persistent Vector4, refilled each frame by pv4)
local V4S = Vector4()
local function v4(x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    return V4S
end
local function pv4(q, x, y, z, w)
    q.x, q.y, q.z, q.w = x, y, z, w
    return q
end
local P_SF, P_SG, P_SN, P_PT, P_PK = Vector4(), Vector4(), Vector4(), Vector4(), Vector4()
local SKY_OK = { [true] = Variant(1.0), [false] = Variant(0.0) }

-- ---------------------------------------------------------------- textures

---@type Texture2DArray
local snowArr_

--- tSnow, tSnowF, tDetail as one array (layers 0, 1, 2): saves two of the material's 8 samplers. Mips by the engine.
local function makeSnowArray()
    local arr = Texture2DArray:new()
    arr:SetLayers(3)
    arr:SetSRGB(false)
    arr:SetNumLevels(0)
    local names = { "Snow", "SnowFine", "Detail" }
    for i = 1, 3 do
        local img = cache:GetResource("Image", "Textures/Terrain/" .. names[i] .. ".png")
        if not img then
            print("[Terrain] ERROR: missing Textures/Terrain/" .. names[i] .. ".png (node tools/gen/gen_terrain_textures.js)")
            return nil
        end
        arr:SetData(i - 1, img, true)
    end
    arr:SetFilterMode(FILTER_TRILINEAR)
    arr:SetAddressMode(COORD_U, ADDRESS_WRAP)
    arr:SetAddressMode(COORD_V, ADDRESS_WRAP)
    return arr
end

-- ---------------------------------------------------------------- init

local function newMaterial(name)
    local m = Material:new()
    if not m:SetSurfaceShader(SHADER) then
        print("[Terrain] ERROR: failed to load " .. SHADER)
        return nil
    end
    m:SetSurfaceTexture("clipH", CM.atlasH())
    m:SetSurfaceTexture("clipNS", CM.atlasNS())
    if snowArr_ then m:SetSurfaceTexture("snowTex", snowArr_) end
    if SkyRenderer then SkyRenderer.bindMaterial(m) elseif Globals then Globals.register(m) end
    m.name = name
    return m
end

--- Create everything. Call once after the scene exists (and after CameraOut.init when it is used).
---@param scene Scene
function T.init(scene)
    scene_ = scene
    if not CM.initGpu() then return end
    TM.build()
    snowArr_ = makeSnowArray()
    root_ = scene:CreateChild("Terrain")
    for l = 0, LEVELS - 1 do
        local m = newMaterial("TerrainL" .. l)
        mats[l + 1] = m
        local list = {}
        local tl = TM.tiles.full
        for ti = 1, #tl do
            local tile = tl[ti]
            local model, geom = TM.model(TM.vb, TM.ib, tile.start, tile.count)
            local node = root_:CreateChild("T" .. l .. "_" .. ti)
            local sm = node:CreateComponent("StaticModel")
            sm.model = model
            sm:SetMaterial(m)
            sm.castShadows = l <= T.SHADOW_LEVELS
            sm.occluder = false
            list[ti] = { node = node, model = model, geom = geom, sm = sm, tx = tile.tx, tz = tile.tz }
        end
        tilesOf[l + 1] = list
        variantOf[l + 1] = (l == 0) and "full" or nil
        boxRev[l + 1] = -1
    end
    -- the fine patch (drawn only while the tracks ask for it)
    local pm = newMaterial("TerrainPatch")
    mats[LEVELS + 1] = pm
    local pmodel = TM.model(TM.patch.vb, TM.patch.ib, 0, TM.patch.count)
    patchModels_[1] = pmodel
    patchModels_[2] = TM.model(TM.patchHalf.vb, TM.patchHalf.ib, 0, TM.patchHalf.count)
    patchNode_ = root_:CreateChild("TerrainPatch")
    patchSm_ = patchNode_:CreateComponent("StaticModel")
    patchSm_.model = pmodel
    patchHalfOn_ = false
    patchSm_:SetMaterial(pm)
    patchSm_.castShadows = false
    patchNode_.enabled = false
    root_:SetDeepEnabled(false)
    visible_ = false
end

function T.materials() return mats end

--- Quality (core/Quality.lua): how many levels cast into the sun's map (levels 0..shLv; the original's drawShadow
--- level count) and whether the patch under the skier is drawn at half density.
---@param shLv integer
---@param halfPatch boolean
function T.setQuality(shLv, halfPatch)
    T.halfPatch = halfPatch and true or false
    if shLv == T.SHADOW_LEVELS then return end
    T.SHADOW_LEVELS = shLv
    for l = 0, LEVELS - 1 do
        local list = tilesOf[l + 1]
        if list then
            for _, t in ipairs(list) do t.sm.castShadows = l <= shLv end
        end
    end
end

-- ---------------------------------------------------------------- per level

local function styleK()
    if Course.style == "redrock" then return 2 end
    if Course.alpine then return 1 end
    return 0
end

-- the original's setLevelUniforms (04_terrain.js:444-451)
local function setLevelUniforms(m, L, ox, oy, oz)
    local l, c = L.l, L.cell
    local last = l == LEVELS - 1
    local Lc = CM.levels[min(LEVELS, l + 2)]
    m:SetShaderParameter("u_lv", v4(c, L.cx - ox / c, L.cz - oz / c, last and 0 or 1))
    local tcx, tcz = L.cx & 255, L.cz & 255
    m:SetShaderParameter("u_tc", v4(tcx, tcz, last and tcx or ((L.cx // 2) & 255), last and tcz or ((L.cz // 2) & 255)))
    m:SetShaderParameter("u_p", v4(HREF * oz - oy, l, last and 1 or 0.5, T.sheen))
    m:SetShaderParameter("u_alp", v4(styleK(), 0, 0, 0))
    m:SetShaderParameter("u_atl", v4(l * N, Lc.l * N, 0, 0))
end

-- which ring a level draws: the hole follows the finer level's window (ringFor, 04_terrain.js:452-456)
local function variantFor(l)
    if l == 0 then return "full" end
    local L, f = CM.levels[l + 1], CM.levels[l]
    local ox = MU.clamp(f.cx // 2 - L.cx, 0, 1)
    local oz = MU.clamp(f.cz // 2 - L.cz - 12, 0, 1)
    return ox .. "," .. oz
end

-- bounding boxes of a level's tiles from the heights under them (engine space)
local function placeTiles(l, ox, oy, oz)
    local L = CM.levels[l + 1]
    local c = L.cell
    local pad = 2 * c + 2.0
    for _, t in ipairs(tilesOf[l + 1]) do
        local gx0 = L.cx + t.tx * 32 - 64
        local gz0 = L.cz + t.tz * 32 - 64
        local lo, hi = CM.heightRange(L, gx0, gx0 + 32, gz0, gz0 + 32)
        local x0, x1 = gx0 * c - ox, (gx0 + 32) * c - ox
        local z0, z1 = gz0 * c, (gz0 + 32) * c
        local y0 = lo + HREF * z0 - oy - pad
        local y1 = hi + HREF * z1 - oy + pad
        local ez0, ez1 = -(z1 - oz), -(z0 - oz)
        t.node.position = Vector3((x0 + x1) * 0.5, (y0 + y1) * 0.5, (ez0 + ez1) * 0.5)
        t.node.scale = Vector3(max((x1 - x0) * 0.5, 0.01), max((y1 - y0) * 0.5, 0.01), max((ez1 - ez0) * 0.5, 0.01))
    end
end

local function setVariant(l, key)
    if variantOf[l + 1] == key then return end
    variantOf[l + 1] = key
    local tl = TM.tiles[key]
    for i, t in ipairs(tilesOf[l + 1]) do
        local tile = tl[i]
        if tile.count > 0 then
            t.geom:SetDrawRange(TRIANGLE_LIST, tile.start, tile.count, false)
            t.node.enabled = visible_
        else
            t.node.enabled = false
        end
    end
end

-- ---------------------------------------------------------------- tracks hook

local zero4 = { 0.0, 0.0, 0.0, 0.0 }
local TRACK_NAMES = { "tk", "tb", "sa0", "sa1", "sa2", "sb0", "sb1", "sb2", "la0", "la1", "lb0", "lb1" }
local TRACK_UNI, TRACK_V = {}, {}
for i, n in ipairs(TRACK_NAMES) do TRACK_UNI[i], TRACK_V[i] = "u_" .. n, Vector4() end

local function trackFrame()
    if T.tracks and T.tracks.frame then return T.tracks.frame() end
    return nil
end

-- ---------------------------------------------------------------- per frame

local function drawState(camX, camZ)
    local ox, oy, oz = getOrigin()
    -- the patch (04_terrain.js:495-505): snapped to the cells of level 0; fades out when the camera has taken the
    -- terrain far from the skier
    local Tu = trackFrame()
    local L0 = CM.levels[1]
    local pc = TM.PATCH.m * 2
    local amp, X0, Z0 = 0.0, 0, 0
    if Tu and Tu.on and L0.valid then
        X0 = MU.round(Tu.pc[1] / 0.5) - pc // 2
        Z0 = MU.round(Tu.pc[2] / 0.5) - pc // 2
        amp = MU.smooth(43, 37, max(abs(X0 - L0.cx), abs(X0 + pc - L0.cx), abs(Z0 - L0.cz), abs(Z0 + pc - L0.cz)))
    end
    local D = Tu and Tu.D or 0.0
    T.lift[1] = D * amp
    T.lift[2] = (Tu and Tu.tb) and Tu.tb[4] or 0.0
    SnowLook.frame(ox, oz, camZ)
    -- the run table as one float array
    ctBuf_:Clear()
    for i = 1, SnowLook.N do
        local u = SnowLook.ct[i]
        ctBuf_:WriteFloat(u[1]); ctBuf_:WriteFloat(u[2]); ctBuf_:WriteFloat(u[3]); ctBuf_:WriteFloat(u[4])
    end
    local sf, sg, sn = SnowLook.sf, SnowLook.sg, SnowLook.sn
    local vsf = pv4(P_SF, sf[1], sf[2], sf[3], sf[4])
    local vsg = pv4(P_SG, sg[1], sg[2], sg[3], sg[4])
    local vsn = pv4(P_SN, sn[1], sn[2], sn[3], sn[4])
    local vpt = pv4(P_PT, T.rock[1], T.rock[2], X0 * 0.5 - ox, Z0 * 0.5 - oz)
    local pcx, pcz = 0.0, 0.0
    if Tu and Tu.pc then pcx, pcz = Tu.pc[1], Tu.pc[2] end
    local vpk = pv4(P_PK, pcx - ox, pcz - oz, D, amp)
    local skyOk = SKY_OK[(SkyRenderer and SkyRenderer.ready and SkyRenderer.lutTexture()) and true or false]
    -- (the terrain reads the sky LUT from its NS atlas, SKI_SKY_LUT_FETCH: its own sampler went to the sun's map)
    if SkyRenderer and SkyRenderer.lutTexture then CM.copySky(SkyRenderer.lutTexture()) end
    local trk = TRACK_V
    for i, n in ipairs(TRACK_NAMES) do
        local a = (Tu and Tu.on and Tu[n]) or zero4
        pv4(trk[i], a[1] or 0, a[2] or 0, a[3] or 0, a[4] or 0)
    end
    for k = 1, LEVELS + 1 do
        local m = mats[k]
        if m then
            m:SetShaderParameter("u_sf", vsf)
            m:SetShaderParameter("u_sg", vsg)
            m:SetShaderParameter("u_sn", vsn)
            m:SetShaderParameter("u_ct", ctBuf_)
            m:SetShaderParameter("u_pt", vpt)
            m:SetShaderParameter("u_pk", vpk)
            m:SetShaderParameter("u_skyOk", skyOk)
            for i = 1, #TRACK_UNI do m:SetShaderParameter(TRACK_UNI[i], trk[i]) end
        end
    end
    -- levels: uniforms, ring variant, tile boxes
    for l = 0, LEVELS - 1 do
        local L = CM.levels[l + 1]
        setLevelUniforms(mats[l + 1], L, ox, oy, oz)
        setVariant(l, variantFor(l))
        local rev = L.rev * 1000003 + originRev_
        if boxRev[l + 1] ~= rev then
            placeTiles(l, ox, oy, oz)
            boxRev[l + 1] = rev
        end
    end
    -- the patch: level 0's uniforms, its corner texel and quad size, level -1
    local pm = mats[LEVELS + 1]
    if pm then
        -- (the fine or the half-density mesh: Quality 'patch', or a picture under 600 rows; T.setQuality)
        if patchHalfOn_ ~= T.halfPatch then
            patchHalfOn_ = T.halfPatch
            patchSm_.model = patchModels_[patchHalfOn_ and 2 or 1]
            patchSm_:SetMaterial(pm)
        end
        local pmesh = patchHalfOn_ and TM.patchHalf or TM.patch
        setLevelUniforms(pm, L0, ox, oy, oz)
        pm:SetShaderParameter("u_lv", v4(L0.cell, L0.cx - ox / L0.cell, L0.cz - oz / L0.cell, pmesh.step))
        pm:SetShaderParameter("u_p", v4(HREF * oz - oy, -1, 0.5, T.sheen))
        pm:SetShaderParameter("u_ptc", v4(X0 & 255, Z0 & 255, 0, 0))
        local show = amp > 0 and visible_
        patchNode_.enabled = show
        if show then
            local cx, cz = X0 * 0.5 + TM.PATCH.m * 0.5, Z0 * 0.5 + TM.PATCH.m * 0.5
            local y = CM.bil(L0, cx, cz) + HREF * cz
            patchNode_.position = Vector3(cx - ox, y - oy, -(cz - oz))
            patchNode_.scale = Vector3(TM.PATCH.m * 0.5 + 0.5, 4.0, TM.PATCH.m * 0.5 + 0.5)
        end
    end
end

local function setVisible(v)
    if v == visible_ then return end
    visible_ = v
    root_:SetDeepEnabled(v)
    -- SetDeepEnabled re-enables empty tiles and the patch: put them back
    for l = 0, LEVELS - 1 do
        local key = variantOf[l + 1]
        if key then
            local tl = TM.tiles[key]
            for i, t in ipairs(tilesOf[l + 1]) do t.node.enabled = v and tl[i].count > 0 end
        end
    end
    patchNode_.enabled = false
end

--- The first fill (or a fill round a new place): up to ms milliseconds now; update() carries on with the rest.
---@param camX number
---@param camZ number
---@param ms number|nil
function T.fill(camX, camZ, ms)
    if not root_ then return end
    if not CM.rebuilding() and not CM.ready() then CM.rebuild(camX, camZ) end
    if CM.rebuilding() then
        local done = CM.rebuildStep(ms or 1e9)
        stats_.progress = CM.rebuildProgress()
        if done then
            stats_.fillMs = CM.fillMs
            print(string.format("[Terrain] first fill (part A) done: %.0f ms (%d texels)", CM.fillMs or -1, CM.stat.texels))
            drawState(camX, camZ)
            setVisible(true)
        end
    end
end

--- Every frame: follow the camera (original frame, absolute).
---@param camX number
---@param camZ number
function T.update(camX, camZ)
    if not root_ then return end
    local t0 = clock()
    if CM.rebuilding() then
        T.fill(camX, camZ, T.FILL_BUDGET_MS)
        stats_.ms = (clock() - t0) * 1000
        return
    end
    if not CM.ready() then return end
    CM.update(camX, camZ)
    stats_.texels = CM.stat.frameTexels
    stats_.queue = CM.stat.queue
    stats_.genMs = CM.stat.frameMs
    drawState(camX, camZ)
    setVisible(true)
    stats_.ms = (clock() - t0) * 1000
end

--- Re-make the terrain round a new place (another mountain was seeded, the skier was set down far away).
function T.rebuild(camX, camZ)
    if not root_ then return end
    setVisible(false)
    CM.rebuild(camX, camZ)
end

--- The course was seeded again (main.lua's newMountain hook calls reset() and then fill()): hide the terrain and drop
--- every level, so the next fill() makes them round the given place from the new course.
function T.reset()
    if not root_ then return end
    setVisible(false)
    CM.invalidate()
end

--- The floating origin moved (arguments ignored when CameraOut is there: its origin is read; without it the
--- arguments are taken as the new absolute origin). Everything is placed again on the next update.
function T.onOriginShift(ox, oy, oz)
    if not CameraOut and ox then origin_[1], origin_[2], origin_[3] = ox, oy, oz end
    originRev_ = originRev_ + 1
end

function T.ready() return CM.ready() and visible_ end
function T.pending() return CM.queued() + (CM.rebuilding() and 1 or 0) end
function T.stats() return stats_ end

--- Level 3's S tile and its mapping for other shaders (T.sunBinding): uv = world xz * xf.x + xf.yz inside the level's
--- 256 x 256 tile, which starts at column 256 lvl, row 256 of the NS atlas (x: horizon tangent, z: ground height minus
--- the reference plane: ground y in render space = z + HREF * z_render + xf.w).
function T.sunBinding(lvl)
    lvl = lvl or 3
    local L = CM.levels[lvl + 1]
    local c = L.cell
    local ox, oy, oz = getOrigin()
    return { tex = CM.atlasNS(), col = lvl * N, row = N,
        xf = { 1 / (c * 256), (ox / c + 0.5) / 256, (oz / c + 0.5) / 256, HREF * oz - oy } }
end

--- Level 1's heights and their mapping for other shaders (T.heightBinding): texel = world xz * xf.x + xf.yz, column
--- 256 lvl of the H atlas (x channel).
function T.heightBinding(lvl)
    lvl = lvl or 1
    local L = CM.levels[lvl + 1]
    local c = L.cell
    local ox, oy, oz = getOrigin()
    return { tex = CM.atlasH(), col = lvl * N, xf = { 1 / c, ox / c, oz / c, HREF * oz - oy } }
end

return T
