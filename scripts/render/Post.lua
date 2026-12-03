-- Engine post-processing set up to reproduce the grading tail of the original's composite (09_post.js:458-504):
--   bloom (6% lerp) -> white balance -> exposure -> path to white / satPre / film curve / satPost (LUT) -> vignette.
--
-- Mapping (docs/port/05 section 3.5, measured in docs/port/verify-render.md):
--   * Scene colour RGBA16F: fixed-target auto exposure (min = max = 0, bias 0, forceTarget) gives an exposure scale of
--     exactly 1 and switches the forward scene colour from RG11B10 to RGBA16F (View.cpp GetSceneColorFormat).
--   * Exposure: zone.tonemapExposure = log2(exposure * (1 - bloomMix) * Post.CALIBRATION), applied the same frame.
--   * Bloom: UE mode, no threshold, all six tints white, sizes fitted to the original's 6-level mip pyramid, intensity
--     m / (1 - m) with m = 0.06 + 0.04 * slow; the engine adds bloom (col + bloom) where the original lerps
--     (mix(col, bloom, m)), so the (1 - m) goes into the exposure.
--   * Grading: assets/Textures/ColdSmokeFilm.cube (tools/gen/gen_tonemap_lut.py): the original's chain after exposure,
--     with the day/night white balance (0.93, 1, 1.10) baked in. Around sunset (wbK < 1) the part of the white balance
--     that has to go is undone with zone.colorGain (ACES AP1 fit, exact on white, <= 5% off on saturated colours; the
--     engine then rebakes a 32^3 LUT in the background, a few frames late). wbK = 1 keeps the grading identity and the
--     64^3 LUT is sampled directly.
--   * Vignette: a texture generated from the original formula 1 - 0.34 * smoothstep(0.20, 0.95, 2 |uv - 0.5|^2),
--     applied by the engine after the LUT and before sRGB, as in the original.
-- Not here (ported elsewhere): lens flare / ghosts / snow on the lens / motion blur / speed blinkers (fx group).

local Post = {}

--- Exposure constant between the original's linear exposure and the engine's (verified by dev/render/GreyCard.lua).
Post.CALIBRATION = 1.0
--- The original's constants (09_post.js:3).
Post.EXPOSURE_DAY = 0.145
Post.LUT = "Textures/ColdSmokeFilm.cube"
--- UE bloom sizes (percent of the view width, sizeScale 1): Gaussian sigmas that, added to the engine's own
--- downsample blur, give the per-level spread of the original pyramid (13-tap / 5-tap downsample, tent upsample):
--- sigma_k = 1.2, 3.4, 7.2, 14.5, 29, 58 px at 1280 px wide (verify-render.md, task 2).
Post.BLOOM_SIZES = { 1.01, 2.43, 5.05, 10.2, 20.4, 40.8 }

-- AP1 colorGain that undoes the baked white balance (0.93, 1, 1.10) completely (wbK = 0), fitted exactly on white
-- by tools/gen/gen_tonemap_lut.py.
local WB_UNDO_AP1 = { 1.04184, 1.00406, 0.92248 }

local state = {
    zone = nil,
    exposure = Post.EXPOSURE_DAY,
    slow = 0.0,
    wbK = 1.0,
    appliedWbK = nil,
    bloomMix = 0.06,
}

local function smoothstep(a, b, x)
    local t = (x - a) / (b - a)
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return t * t * (3 - 2 * t)
end

--- Vignette texture from the original's formula (no aspect correction: the original uses uv - 0.5). A 2-bit ordered
--- dither on the 8-bit values keeps the faint gradient from banding.
---@param size integer|nil
---@return Texture2D
function Post.makeVignetteTexture(size)
    size = size or 256
    local img = Image:new()
    img:SetSize(size, size, 4)
    local bayer = { 0.0, 0.5, 0.75, 0.25 }
    for y = 0, size - 1 do
        local v = (y + 0.5) / size - 0.5
        for x = 0, size - 1 do
            local u = (x + 0.5) / size - 0.5
            local k = 1.0 - 0.34 * smoothstep(0.20, 0.95, (u * u + v * v) * 2.0)
            local d = (bayer[(x % 2) + 2 * (y % 2) + 1] - 0.375) / 255.0
            local c = math.min(1.0, math.max(0.0, k + d))
            img:SetPixel(x, y, Color(c, c, c, 1.0))
        end
    end
    local tex = Texture2D:new()
    tex:SetNumLevels(1)
    tex:SetSRGB(false)
    tex:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    tex:SetAddressMode(COORD_V, ADDRESS_CLAMP)
    tex:SetData(img, false)
    return tex
end

--- Configure a zone's post chain. Call once after the zone exists (before the first rendered frame, so the LUT is
--- built during loading).
---@param zone Zone
---@param opts table|nil  { vignette = bool (default true), bloom = bool (default true) }
function Post.init(zone, opts)
    opts = opts or {}
    state.zone = zone
    -- fixed-target auto exposure: scale 1 and an RGBA16F scene colour
    zone.autoExposureEnabled = true
    zone.autoExposurePlusEnabled = true
    zone.autoExposureMinBrightness = 0
    zone.autoExposureMaxBrightness = 0
    zone.autoExposureBias = 0
    zone.autoExposureForceTarget = true
    -- grading
    zone.tonemapMode = TONEMAP_MODE_LUT
    local lut = cache:GetResource("ColorLUT", Post.LUT)
    if lut then zone.tonemapLUT = lut else print("[Post] tonemap LUT missing: " .. Post.LUT) end
    zone.colorGain = Vector4(1, 1, 1, 1)
    -- bloom
    zone.bloomMode = BLOOM_MODE_UE
    zone.bloomUEThreshold = -1.0
    zone.bloomUESizeScale = 1.0
    for i = 1, 6 do
        zone:SetBloomUESize(i, Post.BLOOM_SIZES[i])
        zone:SetBloomUETint(i, Color(1, 1, 1, 1))
    end
    if opts.bloom == false then zone.bloomUEIntensity = 0.0 end
    state.bloomEnabled = opts.bloom ~= false
    -- vignette
    if opts.vignette ~= false then
        zone.vignetteTexture = Post.makeVignetteTexture(256)
        zone.vignetteIntensity = 1.0
        zone.vignetteEnabled = true
    else
        zone.vignetteEnabled = false
    end
    state.appliedWbK = nil
    Post.apply()
end

--- The original's linear exposure (Sky.exposure x Render.exposureBias; 0.145 by day).
---@param e number
function Post.setExposure(e) state.exposure = e end
---@return number
function Post.getExposure() return state.exposure end

--- Slow-motion amount 0..1 (07c_feel.js P.slow): blooms a touch more.
---@param s number
function Post.setSlow(s) state.slow = s end

--- How much of the cool white balance applies (09_post.js P.wbK: max(Sky.milk, Sky.night); 1 by day and night).
---@param k number
function Post.setWhiteBalanceK(k) state.wbK = k end

--- Push the per-frame values to the zone. Call once per frame after the sky / feel modules have set their inputs.
function Post.apply()
    local zone = state.zone
    if not zone then return end
    local m = math.min(0.06 + 0.04 * state.slow, 0.99)
    state.bloomMix = m
    if state.bloomEnabled then zone.bloomUEIntensity = m / (1.0 - m) end
    local e = math.max(state.exposure * (1.0 - m) * Post.CALIBRATION, 1e-6)
    zone.tonemapExposure = math.log(e, 2)
    -- white balance: only touch colorGain when it changes noticeably (each change rebakes the LUT in the background)
    local k = state.wbK
    if k > 0.999 then k = 1.0 end
    if state.appliedWbK == nil or math.abs(k - state.appliedWbK) > 0.01 or (k == 1.0 and state.appliedWbK ~= 1.0) then
        state.appliedWbK = k
        local u = 1.0 - k
        zone.colorGain = Vector4(1 + (WB_UNDO_AP1[1] - 1) * u, 1 + (WB_UNDO_AP1[2] - 1) * u,
            1 + (WB_UNDO_AP1[3] - 1) * u, 1)
    end
end

--- The bloom share currently applied (0.06 by default).
---@return number
function Post.bloomMix() return state.bloomMix end

return Post
