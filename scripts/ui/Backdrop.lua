-- The menu's backdrop: the picture behind the menu, blurred, as the original's
-- `#menu .scrim { backdrop-filter: blur(6px) saturate(1.05) }` (template.html; a Gaussian of 6 CSS px).
--
-- The blur is made in viewport 0's render path, after the whole post chain (the graded, tone-mapped picture, which is
-- what the browser blurs), by quad commands with the engine's own shaders (tag MenuBlur), and only while the menu
-- shows:
--   viewport -> MenuBlurHalf (1/2, GammaCorrection: a 2x2 box, to sRGB) -> MenuBlurA (1/div, CopyTexture)
--            -> MenuBlurB (engine Blur, BLUR9, across) -> MenuBlurA (down)
-- div is 2, or 4 where 6 CSS px are many render pixels (high-DPR phones). The picture behind the menu stays live, as
-- in the original (the camera settles, the snow keeps falling, a view picked in 设置 shows at once behind it).
-- Render-path outputs must be textures the cache knows by name: three tiny PNGs (assets/Textures/UI/MenuBlur*.png,
-- with protect_data_textures sidecars) are re-made as render targets of the right size (the fx/PostFx.lua pattern).
--
-- Use:
--   Backdrop.frame(on)                 once a frame, before the scene is drawn (ui/App.lua): the commands on or off
--   Backdrop.Widget { over = fn }      the layer at the bottom of the menu: draws the blurred picture over the whole
--                                      frame, then fn(nvg, layout) (the shade copied over it); inherits the menu's
--                                      fade, so the blur comes in and out with the menu's opacity, as the CSS backdrop
-- Not done: saturate(1.05) (no engine quad shader for it; 5 % more chroma, about 1-2 sRGB units on this picture).

local UI = require("urhox-libs/UI")

local Backdrop = {}

--- The original's blur radius: a Gaussian of this many CSS px (one UI base px here: UI.Scale.DPR).
Backdrop.SIGMA_CSS = 6.0
Backdrop.TAG = "MenuBlur"
--- the shape of the 9-tap kernel: its sigma in taps (taps out to +-2.5 sigma)
local SIGMA_TAPS = 1.6
local NAMES = { "Textures/UI/MenuBlurHalf.png", "Textures/UI/MenuBlurA.png", "Textures/UI/MenuBlurB.png" }

local max, min, sqrt, ceil = math.max, math.min, math.sqrt, math.ceil

local tex_ = nil            -- { half, a, b } Texture2D
local rp_ = nil             -- the RenderPath the commands are in
local key_ = { -1, -1, -1, -1.0 }   -- what the commands were made for: render w, h, div, step
local on_ = false           -- the commands are enabled
local gen_ = 0              -- bumped whenever the target is re-made (the NanoVG image is made again)
local img_, imgCtx_, imgGen_ = nil, nil, -1
local failed_ = false

-- the size the scene is drawn at (core/Quality may draw it smaller than the window)
local function renderSize()
    local ok, Gl = pcall(require, "render.Globals")
    if ok and type(Gl) == "table" and Gl.renderSize then return Gl.renderSize() end
    return graphics:GetWidth(), graphics:GetHeight()
end

local function loadTextures()
    if tex_ then return true end
    local t = {}
    for i, n in ipairs(NAMES) do
        t[i] = cache:GetResource("Texture2D", n)
        if not t[i] then
            print("[ui.Backdrop] ERROR: target missing: " .. n .. " (the menu shows without its blur)")
            failed_ = true
            return false
        end
    end
    tex_ = t
    return true
end

local function sizeTexture(t, w, h)
    if t:GetWidth() == w and t:GetHeight() == h then return end
    t:SetNumLevels(1)
    t:SetSize(w, h, Graphics:GetRGBAFormat(), TEXTURE_RENDERTARGET)
    t:SetFilterMode(FILTER_BILINEAR)
    t:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    t:SetAddressMode(COORD_V, ADDRESS_CLAMP)
    gen_ = gen_ + 1
end

local function quad(shader, defines, src, dst, params)
    local cmd = RenderPathCommand()
    cmd.tag = Backdrop.TAG
    cmd.type = CMD_QUAD
    cmd.vertexShaderName = shader
    cmd.pixelShaderName = shader
    if defines then cmd.pixelShaderDefines = defines end
    cmd:SetTextureName(TU_DIFFUSE, src)
    cmd:SetNumOutputs(1)
    cmd:SetOutput(0, dst, FACE_POSITIVE_X)
    for k, v in pairs(params or {}) do cmd:SetShaderParameter(k, v) end
    return cmd
end

-- (re)make the targets and the commands for the current sizes; false if it cannot be done
local function prepare()
    if failed_ then return false end
    local vp = renderer:GetViewport(0)
    local rp = vp and vp:GetRenderPath()
    if not rp then return false end
    if not loadTextures() then return false end
    local vw, vh = renderSize()
    local gw = max(1, graphics:GetWidth())
    -- 6 CSS px in the pixels the scene is drawn in
    local sigma = Backdrop.SIGMA_CSS * UI.GetScale() * vw / gw
    local div = sigma > 9 and 4 or 2
    local hw, hh = max(2, ceil(vw / 2)), max(2, ceil(vh / 2))
    local aw, ah = max(2, ceil(vw / div)), max(2, ceil(vh / div))
    -- what the box downsample, the bilinear taps and the stretch back up already spread (render px^2) is taken off
    local blur = sqrt(max(sigma * sigma - 0.4 * div * div, 0.25)) / div
    local step = blur / SIGMA_TAPS
    -- (compared as numbers: this runs every frame the menu shows, and must not make garbage)
    local k = key_
    if k[1] == vw and k[2] == vh and k[3] == div and math.abs(k[4] - step) < 1e-4 and rp == rp_ and rp:IsAdded(Backdrop.TAG) then
        return true
    end
    k[1], k[2], k[3], k[4] = vw, vh, div, step
    sizeTexture(tex_[1], hw, hh)
    sizeTexture(tex_[2], aw, ah)
    sizeTexture(tex_[3], aw, ah)
    rp:RemoveCommands(Backdrop.TAG)
    local inv = Vector2(1.0 / aw, 1.0 / ah)
    -- (with these commands after it, the post chain's last pass is no longer the one that writes the screen, so it
    -- leaves linear colour in the path's own buffer and the engine adds the gamma on the final blit: the first copy
    -- adds it here, so the blur works on the sRGB picture, as the browser's does, and NanoVG draws it as it is)
    rp:AddCommand(quad("GammaCorrection", nil, "viewport", NAMES[1]))
    rp:AddCommand(quad("ScreenSpace/CopyTexture", nil, NAMES[1], NAMES[2]))
    rp:AddCommand(quad("Blur", "BLUR9", NAMES[2], NAMES[3],
        { BlurDir = Vector2(1, 0), BlurHInvSize = inv, BlurRadius = step, BlurSigma = SIGMA_TAPS }))
    rp:AddCommand(quad("Blur", "BLUR9", NAMES[3], NAMES[2],
        { BlurDir = Vector2(0, 1), BlurHInvSize = inv, BlurRadius = step, BlurSigma = SIGMA_TAPS }))
    rp:SetEnabled(Backdrop.TAG, on_)
    rp_ = rp
    print(string.format("[ui.Backdrop] blur %.2f render px (%.1f CSS px): %dx%d -> 1/%d %dx%d, step %.2f texels",
        sigma, Backdrop.SIGMA_CSS, vw, vh, div, aw, ah, step))
    return true
end

local function setOn(on)
    if on == on_ then return end
    on_ = on
    if rp_ then rp_:SetEnabled(Backdrop.TAG, on) end
end

-- (a watch of its own, every frame: whoever stops calling Backdrop.frame - the photo mode puts its own interface up
-- and skips ui/App.frame, a test freezes the loop - the blur stops as soon as nothing draws it for a few frames)
local watch_ = nil
local drawnFrame_, enabledFrame_ = -1, -1
local function startWatch()
    if watch_ then return end
    watch_ = Node()
    local receiver = watch_:CreateScriptObject("LuaScriptObject")
    receiver:SubscribeToEvent("Update", function()
        if on_ and time.frameNumber - max(drawnFrame_, enabledFrame_) > 3 then setOn(false) end
    end)
end

--- Once a frame, before the scene is drawn: the blur runs from this frame on while `on` (the menu shows, or is
--- fading). (Called in Update, so a blur turned on is made by this very frame's render, before the UI draws it.)
---@param on boolean
function Backdrop.frame(on)
    on = on and true or false
    if on and not prepare() then on = false end
    if on and not on_ then enabledFrame_ = time.frameNumber; startWatch() end
    setOn(on)
end

--- Whether the blurred picture is being made (and so may be drawn).
---@return boolean
function Backdrop.live() return on_ and tex_ ~= nil end

-- the NanoVG image of the blurred target (made again after the target was re-made)
local function image(nvg)
    if not tex_ then return nil end
    if img_ and (imgGen_ ~= gen_ or imgCtx_ ~= nvg) then
        if img_ ~= 0 and imgCtx_ then nvgDeleteVideo(imgCtx_, img_) end
        img_ = nil
    end
    if not img_ then
        img_ = nvgCreateVideo(nvg, tex_[2])
        imgCtx_, imgGen_ = nvg, gen_
    end
    if img_ == 0 then return nil end
    return img_
end

-- ---------------------------------------------------------------- the widget
---@class CsBackdrop : Widget
local BD = UI.Widget:Extend("CsBackdrop")

function BD:Init(props)
    props = props or {}
    props.pointerEvents = props.pointerEvents or "none"
    UI.Widget.Init(self, props)
end

function BD:Render(nvg)
    drawnFrame_ = time.frameNumber
    local l = self:GetAbsoluteLayout()
    nvgSave(nvg)
    nvgIntersectScissor(nvg, l.x, l.y, l.w, l.h)
    local img = Backdrop.live() and image(nvg) or nil
    if img then
        nvgBeginPath(nvg)
        nvgRect(nvg, l.x, l.y, l.w, l.h)
        nvgFillPaint(nvg, nvgImagePattern(nvg, l.x, l.y, l.w, l.h, 0, img, 1))
        nvgFill(nvg)
    end
    if img and self.props.over then self.props.over(nvg, l) end
    nvgRestore(nvg)
end

--- The blurred picture as a layer (absolute fill expected); props.over(nvg, layout) draws over it.
---@param props table
---@return CsBackdrop
function Backdrop.Widget(props) return BD(props) end

return Backdrop
