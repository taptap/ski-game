-- Light in the air: the headlamp's beam in the ice haze after dark, and in heavy snow the sun's light in the falling
-- snow when a break lets it out. Port of Cold Smoke's src/15_shafts.js (S.offscreen + S.fx), drawn by
-- assets/Shaders/BLGL/Air/Shaft.shader as ONE full-resolution additive full-screen pass (the original: a half-res
-- march, a depth-aware 3x3 blur and a depth-aware upsample; at full resolution the blur and upsample are not needed).
--
-- Weather (sky/Weather.lua W.shafts) drives it as the original's 05b_weather.js rewrote Shafts' fields: lampAir
-- (x (1 + 3 ks): the beam stands out in falling snow, its first metres thinned at the lens), enabled (the sun march, on
-- in heavy snow while the sun is out in a break by day), gain.
--
-- API (scripts/main.lua):
--   Shafts.init(scene, camera)      once, after Air.init (uses fx/Air.lua's shared quad mesh and material helper)
--   Shafts.update(dt, t)            every frame after SkyRenderer.update, before Globals.push (game time)
--   Shafts.onOriginShift()          nothing to do (the wisp noise offset follows CameraOut.origin() every frame)
--   Shafts.enabled                  false = never draw (dev)
--   Shafts.sunMarch                 false = never draw the sun part (the lamp only); see Shaft.shader's TODO
--   Shafts.on                       drawn this frame

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local Air = require("fx.Air")

local optional = function(name)
    local ok, m = pcall(require, name)
    if ok then return m end
    return nil
end
local Weather = optional("sky.Weather")
local SkyLight = optional("sky.SkyLight")
local CameraOut = optional("camera.CameraOut")

local fmod = math.fmod

-- 15_shafts.js S (defaults): sun march range (m), haze scale height H0 (m), HG g, sigma, wisp noise scale / floor / gain,
-- the wisps' drift (m/s), the lamp's air
local S = {
    enabled = true, sunMarch = true, lamp = true, lampAir = 0.012, range = 170, sigma = 0.0030, H0 = 9, g = 0.80,
    wispScale = 0.085, wispLo = 0.28, wispHi = 1.55, drift = 1.6, gain = 1, on = false,
}
S.ORDER = 205

local mat_, geom_

local function wr(x) return fmod(fmod(x, 256) + 256, 256) end

---@param scene Scene
---@param camera Camera|nil
function S.init(scene, camera)
    mat_ = Air.makeMaterial("Shaders/BLGL/Air/Shaft.shader", S.ORDER)
    geom_ = Air.quadGeometry(0)
    if mat_ then S.node = Air.makeNode("AirShafts", { geom_ }, { mat_ }, scene) end
end

--- Every frame after SkyRenderer.update (Weather has written W.shafts), before Globals.push.
---@param dt number game dt
---@param t number game time
function S.update(dt, t)
    if not mat_ then return end
    local sh = Weather and Weather.shafts or nil
    local lampAir = sh and sh.lampAir or S.lampAir
    local sunOn = S.sunMarch and (sh and sh.enabled or false)
    local gain = sh and sh.gain or S.gain
    local lampK = SkyLight and SkyLight.state and SkyLight.state.lampK or 0
    local lampOn = S.lamp and lampK > 0.002
    S.on = S.enabled and (sunOn or lampOn)
    if not S.on then
        Air.setCount(geom_, 0)
        return
    end
    Air.setCount(geom_, 1)
    Air.bindTerrain(mat_, Air.terrainBinding())
    local ox, oy, oz = 0.0, 0.0, 0.0
    if CameraOut and CameraOut.origin then ox, oy, oz = CameraOut.origin() end
    local k = S.wispScale
    local tt = t * S.drift * k
    mat_:SetShaderParameter("u_sp", sv4(S.range, 1 / S.H0, S.g, S.sigma * gain))
    mat_:SetShaderParameter("u_sq", sv4(wr(ox * k - tt * 1.0), wr(oy * k - tt * 0.25), wr(oz * k - tt * 0.45), k))
    mat_:SetShaderParameter("u_sr", sv4(S.wispLo, S.wispHi, lampOn and lampAir or 0, sunOn and 1 or 0))
end

function S.onOriginShift() end

return S
