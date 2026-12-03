-- What lies beyond the mountain: the far ranges, the cloud deck below the horizon, the city standing in it with its
-- lights, a bolt of lightning far off - or, on the alpine mountains (天脊峰 / 丹崖谷), the photo vistas.
-- Port of Cold Smoke's src/16_vista.js (Vista.init / updateShadow / drawLights), the vista tail of the sky pass
-- (05_sky.js pipeSky L94-L108, Sky.draw L260-L290) and src/16c_tianji_depth.js.
--
-- The deterministic panoramas are baked offline by tools/gen/gen_vista.js (the original's generators, run unchanged)
-- into assets/Textures/Sky/ (Far, City, CityZ, CityGlow, CityFaces/Spots/Beams, CityShadow) + sky/VistaData.lua.
-- The vista is a band mesh of directions round the camera, drawn in the alpha pass right after the Skybox, pushed to
-- the far plane and depth-tested (assets/Shaders/BLGL/Vista.shader; VistaAlpine.shader on the alpine mountains).
-- The city's lights are sky/CityLights.lua.
--
-- Use:
--   Vista.init(scene)                 once, after SkyRenderer.init (needs its LUT, detail texture and Globals)
--   Vista.update(t, dt, U, K)         every frame: called by SkyRenderer.update after the sky's own uniforms
--                                     (U = SkyShow.uniforms, K = Weather.sky); nothing to do in main.lua
--   Vista.setMountain()               after Course.setSeed changed the mountain (re-picks the vista; init does it once)
-- Render order (alpha pass, lower first): Vista 2, city glow 3, beams 4, walls 5, lamps 6; the cumulus go after (>= 8).
-- Read by others: Vista.cityAz (0.14).

local VD = require("sky.VistaData")
local SkyLight = require("sky.SkyLight")
local SkyRenderer = require("sky.SkyRenderer")
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local Textures = require("render.Textures")

local sin, cos, max, min, floor = math.sin, math.cos, math.max, math.min, math.floor

local M = {
    cityAz = 0.14,
    ready = false,
    RENDER_ORDER = 2,
    mode = 0,                 -- 0 Cold Smoke's own ranges + deck + city, 2 Red Rock photo, 3 Grand Crest photo + depth
    stats = { ms = 0.0, n = 0, avgMs = 0.0 },
}

---@type Node|nil
local node_
---@type Material|nil
local mat_
---@type Material|nil
local alpMat_
---@type StaticModel|nil
local model_
---@type Model|nil
local band_
local CityLights_ = nil       -- sky/CityLights.lua once init has loaded it
local Clouds_ = nil           -- sky/Clouds.lua (another port: the cloud sea's keys), if present
local shadowE_ = nil          -- the key light's elevation the tower shadows are drawn for
local seaBound_ = false

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(mat, name, a, b, c, d)
    V4S.x, V4S.y, V4S.z, V4S.w = a, b, c, d
    mat:SetShaderParameter(name, V4S)
end
local function v4t(mat, name, t)
    V4S.x, V4S.y, V4S.z, V4S.w = t[1], t[2], t[3], t[4]
    mat:SetShaderParameter(name, V4S)
end

-- the textures the original mipmaps (16_vista.js mkT, glowTex: gfx.genMips); the cache path gives them one level,
-- so Vista.shader's / CityGlow.shader's textureLod(..., lod) would read full-resolution texels
local MIPPED = { ["Far.png"] = true, ["City.png"] = true, ["CityGlow.png"] = true }

---@param name string
---@param filter integer|nil
---@return Texture2D|nil
local function tex(name, filter)
    local t
    if MIPPED[name] then
        t = Textures.mipmapped("Textures/Sky/" .. name, { clamp = true })
    else
        t = cache:GetResource("Texture2D", "Textures/Sky/" .. name)
    end
    if not t then
        print("[Vista] ERROR: Textures/Sky/" .. name .. " missing")
        return nil
    end
    t:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    t:SetAddressMode(COORD_V, ADDRESS_CLAMP)
    if filter then t:SetFilterMode(filter) end
    return t
end
M.texture = tex

-- the band: directions round the eye (engine space) from just short of straight down to 0.56 rad up, denser at the
-- horizon; its vertices are directions * 1000 m (the vertex stage adds the camera and pushes them to the far plane)
local EL = { -1.55, -1.2, -0.9, -0.62, -0.42, -0.28, -0.18, -0.11, -0.06, -0.03, -0.012, 0.0, 0.015, 0.04, 0.08,
    0.13, 0.2, 0.29, 0.4, 0.56 }
local NAZ = 96
local function buildBand()
    local nv = (NAZ + 1) * #EL
    local vb = VertexBuffer:new()
    vb:SetSize(nv, { VertexElement(TYPE_VECTOR3, SEM_POSITION) })
    local d = VectorBuffer()
    for j = 1, #EL do
        local ce, se = cos(EL[j]), sin(EL[j])
        for i = 0, NAZ do
            local a = i / NAZ * 2 * math.pi
            d:WriteFloat(sin(a) * ce * 1000); d:WriteFloat(se * 1000); d:WriteFloat(cos(a) * ce * 1000)
        end
    end
    vb:SetData(d)
    local id = VectorBuffer()
    local n = 0
    for j = 0, #EL - 2 do
        for i = 0, NAZ - 1 do
            local a = j * (NAZ + 1) + i
            local b = a + NAZ + 1
            id:WriteUShort(a); id:WriteUShort(b); id:WriteUShort(a + 1)
            id:WriteUShort(a + 1); id:WriteUShort(b); id:WriteUShort(b + 1)
            n = n + 6
        end
    end
    local ib = IndexBuffer:new()
    ib:SetSize(n, false)
    ib:SetData(id)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, 0, n, false)
    local model = Model:new()
    model.numGeometries = 1
    model:SetGeometry(0, 0, geom)
    model.boundingBox = BoundingBox(Vector3(-1500, -1500, -1500), Vector3(1500, 1500, 1500))
    return model
end

---@param shader string
---@return Material|nil
local function makeMaterial(shader)
    local m = Material:new()
    if not m:SetSurfaceShader(shader) then
        print("[Vista] ERROR: " .. shader .. " failed")
        return nil
    end
    m.renderOrder = M.RENDER_ORDER
    local det = SkyRenderer.detailTexture()
    if det then m:SetSurfaceTexture("detail", det) end
    SkyRenderer.bindMaterial(m)
    return m
end

--- Once, after SkyRenderer.init.
---@param scene Scene
function M.init(scene)
    local t0 = os.clock()
    band_ = buildBand()
    node_ = scene:CreateChild("Vista")
    model_ = node_:CreateComponent("StaticModel")
    model_.model = band_
    model_.castShadows = false
    M.setMountain()
    CityLights_ = require("sky.CityLights")
    CityLights_.init(scene)
    CityLights_.setEnabled(M.mode == 0)
    -- SkyRenderer.update calls Vista.update from now on; the cumulus take the town's light from M.cityUp
    SkyRenderer.vista = M
    local ok, Clouds = pcall(require, "sky.Clouds")
    if ok and Clouds then Clouds.cityUp = M.cityUp end
    M.ready = true
    print(string.format("[Vista] init %.1f ms (mode %d)", (os.clock() - t0) * 1000, M.mode))
end

-- the Cold Smoke vista's material (made on first use)
local function mainMaterial()
    if mat_ then return mat_ end
    mat_ = makeMaterial("Shaders/BLGL/Vista.shader")
    if not mat_ then return nil end
    local far, city, sh = tex("Far.png"), tex("City.png"), tex("CityShadow.png", FILTER_BILINEAR)
    if far then mat_:SetSurfaceTexture("far_tex", far) end
    if city then mat_:SetSurfaceTexture("city_tex", city) end
    if sh then mat_:SetSurfaceTexture("city_sh", sh) end
    -- until Clouds.lua hands over its keys the sea samplers hold any texture (v_sea.x = 0: unused)
    local det = SkyRenderer.detailTexture()
    if det then
        mat_:SetSurfaceTexture("sea_a", det)
        mat_:SetSurfaceTexture("sea_b", det)
    end
    v4(mat_, "v_sea", 0, 0, 0, 0)
    return mat_
end

-- the alpine mountains' material (16c tianjiDepthPhoto / 05_sky.js alpinePhoto)
local alpStyle_ = nil
local alpPhoto_ = false       -- the painting of alpStyle_ is loaded (the original's Vista.activeBgTex())
local function alpineMaterial(style)
    if alpMat_ and alpStyle_ == style then return alpMat_ end
    alpMat_ = alpMat_ or makeMaterial("Shaders/BLGL/VistaAlpine.shader")
    if not alpMat_ then return nil end
    alpStyle_ = style
    local photo = tex(style == "redrock" and "RedrockVista.jpg" or "TianjiVista.jpg")
    alpPhoto_ = photo ~= nil
    if photo then
        alpMat_:SetSurfaceTexture("photo", photo)
        v4(alpMat_, "v_photo", style == "redrock" and 2 or 3, 0, 1 / photo.width, 1 / photo.height)
    end
    local depth = tex("TianjiDepth.jpg")
    if depth then alpMat_:SetSurfaceTexture("depth", depth) end
    return alpMat_
end

--- Pick the vista for the current mountain (Course.style): Cold Smoke's own (hanyan) or a photo (alpine / redrock).
function M.setMountain()
    if not model_ then return end
    local st = Course.style
    local photo = false
    if Course.alpine then
        M.mode = (st == "redrock") and 2 or 3
        local m = alpineMaterial(st)
        if m then model_.material = m end
        photo = m ~= nil and alpPhoto_
    else
        M.mode = 0
        local m = mainMaterial()
        if m then model_.material = m end
    end
    if CityLights_ then CityLights_.setEnabled(M.mode == 0) end
    shadowE_ = nil
    -- the painting stands where the cumulus would hang: the original draws none in front of it (13_clouds.js
    -- Clouds.draw returns on Course.alpine with alpbg 'b' and Vista.activeBgTex(); the sun texel still counts them)
    local ok, Clouds = pcall(require, "sky.Clouds")
    if ok and Clouds then Clouds.behindPhoto = photo end
end

-- ---------------------------------------------------------------- the town's light on the cumulus' bases

-- the city's quarters [u, w, radius, tallest] and their lamps' colours (16_vista.js CORES / FAMC)
local CORES = { { 250, 150, 950, 1060 }, { -1650, 650, 760, 770 }, { 1750, -350, 680, 660 }, { -350, 1750, 820, 540 },
    { 900, -1300, 520, 430 } }
local FAMC = { { 1.0, 0.60, 0.26 }, { 1.0, 0.50, 0.16 }, { 1.0, 0.64, 0.32 }, { 1.0, 0.54, 0.20 }, { 1.0, 0.47, 0.14 } }
local up_ = { { 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0 } }

--- Clouds.cityUp hook (13_clouds.js cityUp col, before its x Sky.lights x night glow, which Clouds applies): the
--- town's light under a cumulus' base at bearings az + (j - 2) * w * 0.4 (left, middle, right), sodium wide and low
--- and each quarter's own cast over it. nil on the alpine mountains (no city).
---@param cloud table the cumulus (field w: how wide it looks, rad)
---@param az number its bearing (rad)
function M.cityUp(cloud, az)
    if Course.alpine then return nil, nil, nil end
    local exp = math.exp
    for j = 1, 3 do
        local du = (az + (j - 2) * cloud.w * 0.4 - M.cityAz) * 11500
        local town = exp(-((du + 200) / 5200) ^ 2) * 0.26 * 1.4
        local r, g, b = town, 0.54 * town, 0.19 * town
        for i = 1, 5 do
            local q, f = CORES[i], FAMC[i]
            local k = exp(-((du - q[1]) / (q[3] * 2.4)) ^ 2) * 0.20 * (0.3 + q[4] / 1000) * 3.0
            r, g, b = r + f[1] * k, g + f[2] * k, b + f[3] * k
        end
        local o = up_[j]
        o[1], o[2], o[3] = r, g, b
    end
    return up_[1], up_[2], up_[3]
end

-- ---------------------------------------------------------------- tower shadow slices

-- the slices either side of the key light's elevation e: atlas offsets and channel weights (gen_vista.js layout)
local SE = VD.shadowE
local TX, TY = VD.shadowTiles[1], VD.shadowTiles[2]
local sh = { 0.0, 0.0, 0.0, 0.0 }
local m0, m1 = { 0.0, 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0, 0.0 }
local function sliceAt(e)
    local n = #SE
    local i, f = 1, 0.0
    if e <= SE[1] then
        i, f = 1, 0.0
    elseif e >= SE[n] then
        i, f = n - 1, 1.0
    else
        for k = 1, n - 1 do
            if e < SE[k + 1] then
                i = k
                local span = SE[k + 1] - SE[k]
                f = span > 0 and (e - SE[k]) / span or 0.0
                break
            end
        end
    end
    local function place(s, w, out, o)
        local tile, ch = (s - 1) // 4, (s - 1) % 4
        sh[o], sh[o + 1] = (tile % TX) / TX, (tile // TX) / TY
        out[1], out[2], out[3], out[4] = 0.0, 0.0, 0.0, 0.0
        out[ch + 1] = w
    end
    place(i, 1.0 - f, m0, 1)
    place(i + 1, f, m1, 3)
end
M.sliceAt = sliceAt

-- ---------------------------------------------------------------- per frame

--- Every frame, from SkyRenderer.update (after the sky material's own uniforms).
---@param t number game time (s)
---@param dt number game frame time (s)
---@param U table SkyShow.uniforms output (fr = sunFar under the overcast, ...)
---@param K table Weather.sky (wa .. wg)
function M.update(t, dt, U, K)
    if not M.ready or not model_ then return end
    local t0 = os.clock()
    -- (the mesh is placed by its vertex stage; the node only has to sit at the camera for culling)
    local cp = CameraOut.R.cam.pos
    node_.position = CameraOut.toUrho(cp[1], cp[2], cp[3])
    local mat = model_.material
    if mat then
        v4t(mat, "m_fr", U.fr); v4t(mat, "m_wa", K.wa); v4t(mat, "m_wf", K.wf); v4t(mat, "m_we", K.we)
    end
    if M.mode == 0 and mat_ then
        -- the towers' shadows on the deck follow the key light (sun, or the moon at night) once it is clear of the
        -- range; below 0.015 rad the last map stays (Vista.updateShadow)
        local S = SkyLight.state
        if shadowE_ == nil or S.elev >= 0.015 then shadowE_ = S.elev end
        sliceAt(shadowE_)
        v4t(mat_, "v_shT", sh); v4t(mat_, "v_shM0", m0); v4t(mat_, "v_shM1", m1)
        -- the cloud sea's keys (Clouds.lua, another port): poll until it offers them
        if Clouds_ == nil then
            local ok, mod = pcall(require, "sky.Clouds")
            Clouds_ = ok and mod or false
        end
        local keys = Clouds_ and Clouds_.seaKeys and Clouds_.seaKeys() or nil
        if keys and keys.A and keys.B then
            -- (the keys rotate between three textures: rebind both every frame)
            mat_:SetSurfaceTexture("sea_a", keys.A)
            mat_:SetSurfaceTexture("sea_b", keys.B)
            if not seaBound_ then
                seaBound_ = true
                v4(mat_, "v_sea", 1, 0, 0, 0)
            end
            v4(mat_, "m_cs", keys.f or 0, keys.oA or 0, keys.oB or 0, 0)
        else
            v4(mat_, "m_cs", 0, 0, 0, 0)
        end
        if CityLights_ then CityLights_.update(t, dt, keys) end
    elseif M.mode ~= 0 and alpMat_ then
        v4(alpMat_, "m_cs", 0, 0, 0, M.mode)
    end
    local st = M.stats
    st.ms = (os.clock() - t0) * 1000
    st.n = st.n + 1
    st.avgMs = st.avgMs + (st.ms - st.avgMs) / min(st.n, 120)
end

return M
