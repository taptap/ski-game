-- The snow in the air: diamond dust, the flakes of heavy snow and the veil of the snow falling beyond them.
-- Port of Cold Smoke's src/11_dust.js (D.fx, D.veil; FLAKE_VS / FLAKE_FS / veilFS), drawn by
-- assets/Shaders/BLGL/Air/{Dust,Flake,SnowVeil}.shader.
--
-- Nothing is simulated: every crystal and flake is a pure function of (its number, game time), worked out in the
-- vertex shader. Lua only chooses how many of each layer to draw and hands over where the wind has carried the air
-- (Weather.off). All of it slows with the game clock (u_time.x is game time; Weather.off advances with game dt).
--
-- Mesh: one shared static quad mesh (QUADS quads, 4 vertices each, VERTEX = (number in the layer, corner x, corner
-- y)); every layer is its own Geometry over it with its own draw range and material (the original's instancing:
-- instance index = number in the layer, M.p.w = first number). Air.quadGeometry(n) gives the other air modules
-- (fx/Wind.lua, fx/Shafts.lua) geometries over the same buffers.
--
-- API (scripts/main.lua):
--   Air.init(scene, camera)          once, after SkyRenderer.init (materials are bound through SkyRenderer.bindMaterial)
--   Air.update(dt, t)                every frame after SkyRenderer.update (Weather has run) and before Globals.push
--   Air.onOriginShift()              the floating origin moved (nothing to do: the particles are stateless)
--   Air.setQuality(k)                the original's Quality.k('dust') (1 / 0.75 / 0.5)
--   Air.enabled                      false hides everything
--   Air.stats                        { dust, flakes, veil } drawn counts of the last update
-- Render orders (alpha pass, docs/port/05 section 3.6): veil 200, flakes 240, dust 245.

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local Globals = require("render.Globals")

local optional = function(name)
    local ok, m = pcall(require, name)
    if ok then return m end
    return nil
end
local Weather = optional("sky.Weather")
local SkyLight = optional("sky.SkyLight")
local SkyRenderer = optional("sky.SkyRenderer")
local CameraOut = optional("camera.CameraOut")
local Terrain = optional("terrain.Terrain")

local max, min, floor, ceil = math.max, math.min, math.floor, math.ceil
local fmod = math.fmod

local A = {}
A.enabled = true
A.QUADS = 14000            -- the largest layer (heavy snow 14000); every other air layer fits in it
A.quality = 1.0            -- Quality.k('dust')
-- (core/Quality.lua apply() calls Air.setQuality(Quality.k('dust')) and Wind.setQuality(Quality.k('wind')) whenever
-- the level or the governor's light load changes)
A.stats = { dust = 0, flakes = 0, veil = 0 }

-- the three dust boxes (W divides 1024 m, the floating origin's step)
A.layers = {
    { W = 32, n = 4600, power = 1.3, fall = 0.38 },
    { W = 8, n = 1700, power = 1.0, fall = 0.30 },
    { W = 2, n = 64, power = 1.5, fall = 0.22 },
}
-- the flakes of heavy snow: size = radius (m), fall (m/s), op = opacity, shut = streak (the dust's shutter times this);
-- the counts are the blizzard's, the snow showers draw three quarters of them (Weather.share)
A.heavy = {
    { W = 32, n = 14000, size = 0.015, fall = 1.15, op = 0.7, shut = 3.5 },
    { W = 16, n = 14000, size = 0.018, fall = 1.05, op = 1.0, shut = 3.5 },
    { W = 4, n = 160, size = 0.021, fall = 0.9, op = 0.6, shut = 1.6 },
}

A.ORDER = { veil = 200, flake = 240, dust = 245 }

local vb_, ib_
local scene_
local noise_
local dustMats_, flakeMats_ = {}, {}
local dustGeoms_, flakeGeoms_ = {}, {}
local veilMat_, veilGeom_
local mats_ = {}       -- every material made here (terrain binding refresh)

-- ---------------------------------------------------------------- shared mesh

local function buildBuffers()
    local n = A.QUADS
    local vb = VertexBuffer:new()
    vb:SetShadowed(false)
    vb:SetSize(n * 4, { VertexElement(TYPE_VECTOR3, SEM_POSITION) }, false)
    local buf = VectorBuffer()
    for i = 0, n - 1 do
        local x = i + 0.0
        buf:WriteFloat(x); buf:WriteFloat(-1.0); buf:WriteFloat(-1.0)
        buf:WriteFloat(x); buf:WriteFloat(1.0); buf:WriteFloat(-1.0)
        buf:WriteFloat(x); buf:WriteFloat(-1.0); buf:WriteFloat(1.0)
        buf:WriteFloat(x); buf:WriteFloat(1.0); buf:WriteFloat(1.0)
    end
    vb:SetData(buf)
    local ib = IndexBuffer:new()
    ib:SetShadowed(false)
    ib:SetSize(n * 6, false)
    local ibuf = VectorBuffer()
    for i = 0, n - 1 do
        local a = i * 4
        ibuf:WriteUShort(a); ibuf:WriteUShort(a + 1); ibuf:WriteUShort(a + 2)
        ibuf:WriteUShort(a + 1); ibuf:WriteUShort(a + 3); ibuf:WriteUShort(a + 2)
    end
    ib:SetData(ibuf)
    vb_, ib_ = vb, ib
end

--- A new Geometry over the shared quad buffers drawing quads [0, n).
---@param n integer
---@return Geometry
function A.quadGeometry(n)
    if not vb_ then buildBuffers() end
    local g = Geometry:new()
    g:SetVertexBuffer(0, vb_)
    g:SetIndexBuffer(ib_)
    g:SetDrawRange(TRIANGLE_LIST, 0, max(0, min(n, A.QUADS)) * 6, false)
    return g
end

--- Draw quads [0, n) of a geometry made by quadGeometry.
---@param g Geometry
---@param n integer
function A.setCount(g, n)
    n = max(0, min(floor(n), A.QUADS))
    g:SetDrawRange(TRIANGLE_LIST, 0, n * 6, false)
end

--- One node + StaticModel drawing the given geometries with the given materials (a huge box: never culled; the
--- render origin follows the lens, so everything drawn here stays within a few km of the engine origin).
---@param name string
---@param geoms Geometry[]
---@param mats Material[]
---@param scene Scene|nil defaults to the scene given to Air.init
---@return Node
function A.makeNode(name, geoms, mats, scene)
    local model = Model:new()
    model.numGeometries = #geoms
    for i, g in ipairs(geoms) do model:SetGeometry(i - 1, 0, g) end
    model.boundingBox = BoundingBox(Vector3(-6000, -6000, -6000), Vector3(6000, 6000, 6000))
    local node = (scene or scene_):CreateChild(name)
    local sm = node:CreateComponent("StaticModel")
    sm.model = model
    for i, m in ipairs(mats) do sm:SetMaterial(i - 1, m) end
    sm.castShadows = false
    sm.occludee = false
    return node
end

--- The original's tNoise (256^2, linear, repeat), shared with fx/Shafts.lua.
---@return Texture2D|nil
function A.noiseTexture()
    if not noise_ then
        noise_ = cache:GetResource("Texture2D", "Textures/Terrain/Noise.png")
        if noise_ then
            noise_:SetFilterMode(FILTER_BILINEAR)
            noise_:SetAddressMode(COORD_U, ADDRESS_WRAP)
            noise_:SetAddressMode(COORD_V, ADDRESS_WRAP)
        end
    end
    return noise_
end

--- Bind the terrain's NS atlas (mountain horizon / ground height) to a material that includes AirLib.shaderinc;
--- refreshed every frame by bindTerrain (the binding's offsets follow the floating origin).
local sb_ = { on = 0, col = 0, row = 0, xf = { 0, 0, 0, 0 } }
local function terrainBinding()
    if Terrain and Terrain.sunBinding and Terrain.ready and Terrain.ready() then
        local ok, b = pcall(Terrain.sunBinding, 3)
        if ok and b and b.tex then
            sb_.tex, sb_.col, sb_.row, sb_.xf, sb_.on = b.tex, b.col, b.row, b.xf, 1
            return sb_
        end
    end
    sb_.on = 0
    return sb_
end
A.terrainBinding = terrainBinding

local HREF = 0.36
do
    local Course = optional("core.Course")
    if Course and Course.HREF_SLOPE then HREF = Course.HREF_SLOPE end
end

local boundNs_ = setmetatable({}, { __mode = "k" })   -- material -> the NS atlas bound to it

---@param m Material
---@param b table
function A.bindTerrain(m, b)
    if b.on > 0 then
        if boundNs_[m] ~= b.tex then m:SetSurfaceTexture("air_ns", b.tex); boundNs_[m] = b.tex end
        m:SetShaderParameter("u_st", sv4(b.col, b.row, HREF, 1))
        local x = b.xf
        m:SetShaderParameter("u_sb", sv4(x[1], x[2], x[3], x[4]))
    else
        m:SetShaderParameter("u_st", sv4(0, 0, HREF, 0))
    end
end

--- A material for one of the air shaders: shared globals + sky LUT (SkyRenderer.bindMaterial), noise, render order.
---@param shader string
---@param order integer
---@return Material|nil
function A.makeMaterial(shader, order)
    local m = Material:new()
    if not m:SetSurfaceShader(shader) then
        print("[Air] ERROR: " .. shader .. " failed to load")
        return nil
    end
    m:SetRenderOrder(order)
    local nz = A.noiseTexture()
    if nz then m:SetSurfaceTexture("air_noise", nz) end
    m:SetShaderParameter("u_st", sv4(0, 0, HREF, 0))
    if SkyRenderer and SkyRenderer.bindMaterial then SkyRenderer.bindMaterial(m) else Globals.register(m) end
    return m
end

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(m, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    m:SetShaderParameter(name, V4S)
end

-- ---------------------------------------------------------------- init
-- TODO(port): heavy-snow flakes far off read as 3 px blobs, brighter than the 1 px specks of SRC docs/media/snowfall.jpg
-- (same formulas; the reference capture's dpr is unknown). Compare with the original run at 1280x720, dpr 1, before
-- tuning (docs/port/verify-fx.md, Air).

---@param scene Scene
---@param camera Camera|nil
function A.init(scene, camera)
    scene_ = scene
    if not vb_ then buildBuffers() end
    -- diamond dust: three layers
    local first = 0
    for i, L in ipairs(A.layers) do
        local m = A.makeMaterial("Shaders/BLGL/Air/Dust.shader", A.ORDER.dust)
        if m then
            v4(m, "u_p", L.W, L.power, L.fall, first)
            dustMats_[i] = m
            mats_[#mats_ + 1] = m
        end
        dustGeoms_[i] = A.quadGeometry(0)
        first = first + L.n
    end
    if #dustMats_ == #A.layers then A.dustNode = A.makeNode("AirDust", dustGeoms_, dustMats_) end
    -- heavy-snow flakes: three layers
    first = 0
    for i, L in ipairs(A.heavy) do
        local m = A.makeMaterial("Shaders/BLGL/Air/Flake.shader", A.ORDER.flake)
        if m then
            v4(m, "u_p", L.W, L.size, L.fall, first)
            flakeMats_[i] = m
            mats_[#mats_ + 1] = m
        end
        flakeGeoms_[i] = A.quadGeometry(0)
        first = first + L.n
    end
    if #flakeMats_ == #A.heavy then A.flakeNode = A.makeNode("AirFlakes", flakeGeoms_, flakeMats_) end
    -- the veil: one full-screen quad
    veilMat_ = A.makeMaterial("Shaders/BLGL/Air/SnowVeil.shader", A.ORDER.veil)
    veilGeom_ = A.quadGeometry(0)
    if veilMat_ then
        mats_[#mats_ + 1] = veilMat_
        v4(veilMat_, "u_city", A.cityAz(), 0, 0, 0)
        A.veilNode = A.makeNode("AirVeil", { veilGeom_ }, { veilMat_ })
    end
end

--- The city's bearing (the original's Vista.cityAz, compiled into the veil shader there; a uniform here).
---@return number
function A.cityAz()
    local Vista = optional("sky.Vista")
    if Vista and type(Vista.cityAz) == "number" then return Vista.cityAz end
    return 0.14
end

-- ---------------------------------------------------------------- per frame

local function smooth(a, b, x)
    local t = (x - a) / (b - a)
    t = t < 0 and 0 or (t > 1 and 1 or t)
    return t * t * (3 - 2 * t)
end

function A.setQuality(k) A.quality = k end

--- Every frame after SkyRenderer.update (Weather.update / Weather.globals have run) and before Globals.push.
---@param dt number game dt
---@param t number game time
function A.update(dt, t)
    local st = A.stats
    local on = A.enabled
    local o = Weather and Weather.off or { 1.2 * t, 0, 0.4 * t }
    local ow1, ow2, ow3 = fmod(fmod(o[1], 1024) + 1024, 1024), fmod(fmod(o[2], 1024) + 1024, 1024),
        fmod(fmod(o[3], 1024) + 1024, 1024)
    local b = terrainBinding()
    for _, m in ipairs(mats_) do A.bindTerrain(m, b) end
    -- diamond dust (Weather.dust: 晴 turns it down; 小雪 is 1)
    local dustK = (Weather and Weather.dust ~= nil) and Weather.dust or 1
    st.dust = 0
    for i, L in ipairs(A.layers) do
        local n = on and floor(L.n * A.quality * dustK + 0.5) or 0
        A.setCount(dustGeoms_[i], n)
        local m = dustMats_[i]
        if m and n > 0 then
            v4(m, "u_o", o[1], o[2], o[3], 0)
            v4(m, "u_w", ow1, ow2, ow3, 0)
        end
        st.dust = st.dust + n
    end
    -- heavy-snow flakes (Weather.share: how much of the snowfall is falling now)
    local sh = (Weather and (Weather.ks or 0) > 0.001) and (Weather.share or 0) or 0
    local night = SkyLight and SkyLight.state and SkyLight.state.night or 0
    local dayK = 1 - smooth(0.2, 0.8, night)
    st.flakes = 0
    for i, L in ipairs(A.heavy) do
        local n = 0
        if on and sh > 0.001 then n = min(L.n, ceil(L.n * (sh + 0.04) * A.quality)) end
        A.setCount(flakeGeoms_[i], n)
        local m = flakeMats_[i]
        if m and n > 0 then
            v4(m, "u_q", sh, L.shut, L.op, L.n)
            v4(m, "u_o", o[1], o[2], o[3], dayK)
        end
        st.flakes = st.flakes + n
    end
    -- the veil
    local u = Weather and Weather.veilU or nil
    st.veil = 0
    if veilMat_ and on and u then
        A.setCount(veilGeom_, 1)
        v4(veilMat_, "u_va", u.a[1], u.a[2], u.a[3], u.a[4])
        v4(veilMat_, "u_vb", u.b[1], u.b[2], u.b[3], u.b[4])
        v4(veilMat_, "u_vc", u.c[1], u.c[2], u.c[3], u.c[4])
        v4(veilMat_, "u_vd", u.d[1], u.d[2], u.d[3], u.d[4])
        v4(veilMat_, "u_ve", u.e[1], u.e[2], u.e[3], u.e[4])
        st.veil = 1
    else
        A.setCount(veilGeom_, 0)
    end
end

--- Shared globals the air needs and nobody else writes yet (the original's 90_render.js computeGlobals L72, L81):
--- u_wind = the game's wind (Weather.windNow, original frame) with the gust phase time * 0.2, and u_dof = (focus 7.5
--- or the camera's, aperture 9 px, max CoC 44 px, shutter timeK / 800 s). Call once a frame before Globals.push.
--- Also hands the wind to CameraOut.state.wind (the original's App.state.wind, read by Gates / Feel).
--- TODO(port): these two slots belong to the renderer (90_render.js computeGlobals); move them to render/Globals.lua
--- (or the post port) once someone owns them there, and drop this function.
---@param t number game time
---@param timeK number|nil camera/Feel.lua timeK (slow motion shortens the shutter)
function A.globals(t, timeK)
    local wn = Weather and Weather.windNow or { 1.2, 0, 0.4 }
    Globals.setDir("u_wind", wn[1], 0, wn[3], t * 0.2)
    local state = CameraOut and CameraOut.state or nil
    if state then state.wind = wn end
    local focus = state and state.focus or 7.5
    if not focus or focus <= 0 then focus = 7.5 end
    Globals.set("u_dof", focus, 9, 44, (timeK or 1) / 800)
end

function A.onOriginShift() end

return A
