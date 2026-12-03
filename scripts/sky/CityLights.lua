-- The far city's lights: every source is a piece of geometry standing where it stands (walls of windows, screens, LED
-- strips, floodlit crowns, signs, lamps, strobes, glints of the sun in glass, searchlights), plus the city's glow on
-- the deck and the lit haze over its quarters. Port of Cold Smoke's 16_vista.js initLights / drawLights (L590-L628)
-- and the cityOut dimming of 05b_weather.js (L186-L191).
--
-- Data: the original's buildLights output, baked by tools/gen/gen_vista.js into float records (CityFaces / CitySpots /
-- CityBeams.png: float32 bytes per RGBA8 texel, read with texelFetch) and CityGlow.png (+ VistaData.glowEnc). Each
-- kind is one Model of quads whose vertices carry only (record, corner x, corner y); the shaders (CityFace / CitySpot /
-- CityBeam / CityGlow.shader) place them from the records, at the far plane, additively, depth-tested.
-- Driven by sky/Vista.lua (init, update, setEnabled); render orders 3..6 (glow, beams, walls, lamps - the original's
-- draw order, straight after the vista).

local VD = require("sky.VistaData")
local SkyLight = require("sky.SkyLight")
local SkyRenderer = require("sky.SkyRenderer")
local Weather = require("sky.Weather")
local Globals = require("render.Globals")
local CameraOut = require("camera.CameraOut")

local sin, cos, max, min, atan, tan, sqrt = math.sin, math.cos, math.max, math.min, math.atan, math.tan, math.sqrt

local M = {
    enabled = true,
    -- the lights' strengths after dark, and how many times brighter each kind runs by day (Vista.lit, 16_vista.js L15)
    lit = { on = 1, win = 0.72, screen = 0.95, strip = 2.2, flood = 1.0, sign = 1.7, spot = 1, glint = 16, beam = 1,
        deck = 1.25, dome = 1, dayWin = 4.5, dayLed = 4.2, dayFlood = 3.6, dayGlow = 5 },
    -- the night sky's colour setting (12_nebula.js NSKY, Variants nsky b): [3] the city lights' saturation at night,
    -- [4] the share of the odd searchlights kept, [5] strength
    nsky = { 0.62, 0.85, 0.62, 0.0, 1.0 },
    shown = false,
    stats = { draws = 0 },
}

local CORES_H = { 1060, 770, 660, 540, 430 }
local FAMC = { { 1.0, 0.60, 0.26 }, { 1.0, 0.50, 0.16 }, { 1.0, 0.64, 0.32 }, { 1.0, 0.54, 0.20 }, { 1.0, 0.47, 0.14 } }

---@type Node|nil
local node_
local parts = {}              -- name -> { model = StaticModel, mat = Material }

local function lerp(a, b, t) return a + (b - a) * t end
local function sat(x) return x < 0 and 0 or (x > 1 and 1 or x) end
local function smooth(a, b, x)
    local t = sat((x - a) / (b - a))
    return t * t * (3 - 2 * t)
end

-- n quads, vertex (record, cx, cy) with corners (0,0) (1,0) (0,1) (1,1); bounding box round the eye
local function quads(n)
    local vb = VertexBuffer:new()
    vb:SetSize(n * 4, { VertexElement(TYPE_VECTOR3, SEM_POSITION), VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 0),
        VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 1) })
    local d = VectorBuffer()
    for r = 0, n - 1 do
        for c = 0, 3 do
            d:WriteFloat(r); d:WriteFloat(c % 2); d:WriteFloat(c // 2)
            d:WriteFloat(0); d:WriteFloat(0); d:WriteFloat(0); d:WriteFloat(0)
        end
    end
    vb:SetData(d)
    local id = VectorBuffer()
    for r = 0, n - 1 do
        local a = r * 4
        id:WriteUShort(a); id:WriteUShort(a + 1); id:WriteUShort(a + 2)
        id:WriteUShort(a + 2); id:WriteUShort(a + 1); id:WriteUShort(a + 3)
    end
    local ib = IndexBuffer:new()
    ib:SetSize(n * 6, false)
    ib:SetData(id)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, 0, n * 6, false)
    local model = Model:new()
    model.numGeometries = 1
    model:SetGeometry(0, 0, geom)
    model.boundingBox = BoundingBox(Vector3(-20000, -3000, -20000), Vector3(20000, 3000, 20000))
    return model
end

local function part(name, shader, n, order, recs)
    if n <= 0 then return end
    local m = Material:new()
    if not m:SetSurfaceShader(shader) then
        print("[CityLights] ERROR: " .. shader .. " failed")
        return
    end
    m.renderOrder = order
    local det = SkyRenderer.detailTexture()
    if det then m:SetSurfaceTexture("detail", det) end
    local Vista = require("sky.Vista")
    local z = Vista.texture("CityZ.png", FILTER_NEAREST)
    if z then m:SetSurfaceTexture("city_z", z) end
    local r = Vista.texture(recs or "CityBeams.png", FILTER_NEAREST)
    if r then m:SetSurfaceTexture("recs", r) end
    Globals.register(m)
    local nd = node_:CreateChild(name)
    local sm = nd:CreateComponent("StaticModel")
    sm.model = quads(n)
    sm.material = m
    sm.castShadows = false
    parts[name] = { model = sm, mat = m, node = nd }
    return m
end

--- Once (from Vista.init).
---@param scene Scene
function M.init(scene)
    node_ = scene:CreateChild("CityLights")
    part("glow", "Shaders/BLGL/CityGlow.shader", 1, 3, "CityBeams.png")
    part("beam", "Shaders/BLGL/CityBeam.shader", VD.nBeam, 4, "CityBeams.png")
    part("face", "Shaders/BLGL/CityFace.shader", VD.nFace, 5, "CityFaces.png")
    part("spot", "Shaders/BLGL/CitySpot.shader", VD.nSpot, 6, "CitySpots.png")
    local g = parts.glow
    if g then
        local Vista = require("sky.Vista")
        local city, glow = Vista.texture("City.png"), Vista.texture("CityGlow.png")
        if city then g.mat:SetSurfaceTexture("city_tex", city) end
        if glow then g.mat:SetSurfaceTexture("glow_tex", glow) end
        local det = SkyRenderer.detailTexture()
        if det then g.mat:SetSurfaceTexture("sea_b", det) end
    end
    print(string.format("[CityLights] faces %d, spots %d, beams %d", VD.nFace, VD.nSpot, VD.nBeam))
end

--- Show or hide the whole city's lights (off on the alpine mountains).
---@param on boolean
function M.setEnabled(on)
    M.enabled = on
    if node_ then node_:SetDeepEnabled(on) end
    M.shown = on
end

local function show(on)
    if node_ and M.shown ~= on then
        node_:SetDeepEnabled(on)
        M.shown = on
    end
end

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(mat, name, a, b, c, d)
    V4S.x, V4S.y, V4S.z, V4S.w = a, b, c, d
    mat:SetShaderParameter(name, V4S)
end

local L = {}
local seaOn_ = false
local C_D = { "c_d0", "c_d1", "c_d2", "c_d3", "c_d4" }   -- (the quarters' glow colours: no name built a frame)

--- Every frame (from Vista.update).
---@param t number game time (s)
---@param dt number
---@param keys table|nil the cloud sea's keys (Clouds.seaKeys()) for the glow's deck distances
function M.update(t, dt, keys)
    if not M.enabled or not node_ then return end
    local lit = M.lit
    -- nothing to do while the camera looks somewhere else
    local R = CameraOut.R
    local c = R.cam
    local th = tan(c.fovY / 2)
    local half = atan(th * sqrt(1 + (R.W / max(1, R.H)) ^ 2))
    local az = 0.14
    if c.fwd[1] * sin(az) - c.fwd[3] * cos(az) < cos(min(math.pi, half + 0.6)) or lit.on == 0 then
        show(false)
        return
    end
    show(true)
    -- heavy snow dims the lot by 1 - cityOut (05b_weather.js patches drawLights the same way)
    local k = 1 - (Weather.cityOut or 0)
    for n, v in pairs(lit) do L[n] = (k < 0.995) and v * k or v end
    local S = SkyLight.state
    local e = S.sunElev
    -- how much it is day: lamps that hold against daylight are turned up as the exposure is turned down; ek keeps them
    -- from flaring up with the last of the twilight's wide-open exposure
    local dk = sat((1 / S.exposure - 1 / 1.2) / (1 / S.expDay - 1 / 1.2))
    local ek = min(1, 1.2 / S.exposure)
    local moon = S.isMoon and 1 or 0
    local nk = M.nsky
    local cs = lerp(1, nk[3], S.lights)
    -- the glow of the streets gathers through the last of the afternoon and is full by dusk
    local gl = (0.25 * (1 - smooth(0.03, 0.14, e)) + 0.75 * (1 - smooth(-0.085, 0.04, e))) * (1 + (L.dayGlow - 1) * dk) * ek
    local p = parts.glow
    if p then
        p.model.enabled = gl > 0.001
        if gl > 0.001 then
            local m = p.mat
            v4(m, "c_p", e, dk, gl, t)
            v4(m, "c_q", 0, VD.glowEnc / 1.2 * L.deck, L.dome, 0)
            local hasSea = keys and keys.B and 1 or 0
            if keys and keys.B then m:SetSurfaceTexture("sea_b", keys.B) end
            v4(m, "c_r", hasSea, 0, 0, 0)
            for i = 1, 5 do
                local kk = 0.5 + 0.5 * sin(t * (0.09 + 0.017 * (i - 1)) + (i - 1) * 2.1)
                local a = FAMC[i]
                local s = 0.3 * CORES_H[i] / 1000
                v4(m, C_D[i], lerp(a[1], 1.0, kk) * s, lerp(a[2], a[2] + 0.07, kk) * s, lerp(a[3], a[3] + 0.07, kk) * s, 0)
            end
        end
    end
    p = parts.beam
    if p then
        p.model.enabled = e < 0 and L.beam > 0
        v4(p.mat, "c_p", e, dk, ek, moon)
        v4(p.mat, "c_q", L.beam * nk[5], cs, nk[4], 0)
    end
    p = parts.face
    if p then
        v4(p.mat, "c_p", e, dk, ek, moon)
        v4(p.mat, "c_q", L.win, L.screen, L.strip, L.flood)
        v4(p.mat, "c_r", L.sign, L.dayWin, L.dayLed, L.dayFlood)
        v4(p.mat, "c_s", cs, 0, 0, 0)
    end
    M.stats.draws = M.stats.draws + 1
    p = parts.spot
    if p then
        v4(p.mat, "c_p", e, dk, ek, moon)
        v4(p.mat, "c_q", L.spot, L.glint, 0, 0)
    end
end

return M
