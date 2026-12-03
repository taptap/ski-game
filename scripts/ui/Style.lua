-- The look of the interface: the original's six colours, its three type faces in the weights it uses, and the
-- responsive sizes (template.html :root, the clamp(px, vmin, px) values, the wide / short / desk classes).
--
-- Units: every size here is a CSS pixel of the original = one base pixel of urhox-libs/UI with UI.Scale.DPR.
-- Font sizes go through S.fs(cssPx): the UI library takes points (1 pt = 4/3 px, Core/Theme.lua PT_TO_PX).
-- Letter spacing in the original is in em: S.ls(em, cssPx) gives the pixels.
--
-- Faces (assets/Fonts, converted from the original's WOFF2 subsets by tools/ui/convert_fonts.py). The UI library
-- knows only a regular and a bold face per family, so every weight is a family of its own:
--   S.F.lat3 / lat4 / lat5      Jost 300 / 400 / 500        numbers (300), small English labels (500)
--   S.F.song3 / song5 / song7   Noto Serif SC 300 / 500 / 700   the Song lines: tagline, menu, run names, 雪迹
--   S.F.corm3 / corm5 / corm7   Cormorant Garamond 300 / 500 / 700   the Song lines in English
--   S.F.ui4 / ui5               Jost 400 / 500 with MiSans behind it for Chinese (the original's --f-ui: Jost + system 黑体)
-- S.song(w) picks song or corm by the language (the original's #app.en swaps --f-song).

local I18N = require("ui.I18N")

local S = {}

-- ---------------------------------------------------------------- colours (template.html:8)
S.INK = { 5, 8, 13, 255 }
S.SNOW = { 244, 247, 251, 255 }
S.DIM = { 244, 247, 251, 168 }        -- .66
S.FAINT = { 244, 247, 251, 102 }      -- .40
S.HAIR = { 244, 247, 251, 56 }        -- .22
S.SUN = { 255, 208, 138, 255 }        -- the one accent: hairlines, bars, the chosen one
S.GOLD_TEXT = { 255, 217, 160, 255 }  -- #ffd9a0, the words of the gold-lined buttons (Variants gold b)
S.DARK_TEXT = { 27, 20, 8, 255 }      -- #1b1408, words on amber

--- ink (the dark base of every glass and shade) at alpha a (0..1)
---@param a number
---@return integer[]
function S.ink(a) return { 5, 8, 13, math.floor(a * 255 + 0.5) } end
--- snow white at alpha a (0..1)
---@param a number
---@return integer[]
function S.snow(a) return { 244, 247, 251, math.floor(a * 255 + 0.5) } end
--- amber at alpha a (0..1)
---@param a number
---@return integer[]
function S.sun(a) return { 255, 208, 138, math.floor(a * 255 + 0.5) } end

-- the soft dark shade under all type (text-shadow: 0 1px 16px rgba(5,8,13,.55)); the UI has one shadow layer only
---@param blur number|nil
---@param a number|nil
---@return table
function S.shade(blur, a) return { offsetX = 0, offsetY = 1, blur = blur or 16, color = S.ink(a or 0.55) } end

-- ---------------------------------------------------------------- faces
S.F = {
    lat3 = "cs-lat3", lat4 = "cs-lat4", lat5 = "cs-lat5",
    song3 = "cs-song3", song5 = "cs-song5", song7 = "cs-song7",
    corm3 = "cs-corm3", corm5 = "cs-corm5", corm7 = "cs-corm7",
    ui4 = "cs-ui4", ui5 = "cs-ui5", sans = "sans",
}
local F = S.F

-- for UI.Init({ fonts = S.FONTS })
S.FONTS = {
    { family = "sans", weights = { normal = "Fonts/MiSans-Regular.ttf", bold = "Fonts/MiSans-Bold.ttf" } },
    { family = F.lat3, weights = { normal = "Fonts/Jost-Light.ttf" } },
    { family = F.lat4, weights = { normal = "Fonts/Jost-Regular.ttf" } },
    { family = F.lat5, weights = { normal = "Fonts/Jost-Medium.ttf" } },
    { family = F.song3, weights = { normal = "Fonts/NotoSerifSC-Light.ttf" } },
    { family = F.song5, weights = { normal = "Fonts/NotoSerifSC-Medium.ttf" } },
    { family = F.song7, weights = { normal = "Fonts/NotoSerifSC-Bold.ttf" } },
    { family = F.corm3, weights = { normal = "Fonts/CormorantGaramond-Light.ttf" } },
    { family = F.corm5, weights = { normal = "Fonts/CormorantGaramond-Medium.ttf" } },
    { family = F.corm7, weights = { normal = "Fonts/CormorantGaramond-Bold.ttf" } },
    { family = F.ui4, weights = { normal = "Fonts/Jost-Regular.ttf" } },
    { family = F.ui5, weights = { normal = "Fonts/Jost-Medium.ttf" } },
}

-- which face stands in for a character a face lacks (the CSS font stacks): Latin faces fall to Song (the clock's
-- "小雪 · 上午" is set in --f-lat, --f-song), the ui faces to MiSans (the system 黑体), Song to MiSans as a last resort
local FALLBACKS = {
    { F.lat3, F.song3 }, { F.lat4, F.song5 }, { F.lat5, F.song5 },
    { F.ui4, "sans" }, { F.ui5, "sans-bold" },
    { F.corm3, F.song3 }, { F.corm5, F.song5 }, { F.corm7, F.song7 },
    { F.song3, "sans" }, { F.song5, "sans" }, { F.song7, "sans-bold" },
}

--- Chain the fallbacks once the UI has created its fonts (call right after UI.Init).
---@param nvg any the UI's NanoVG context (UI.GetNVGContext())
function S.setupFallbacks(nvg)
    if not nvg or not nvgAddFallbackFont then return end
    for _, p in ipairs(FALLBACKS) do
        nvgAddFallbackFont(nvg, p[1], p[2])
        nvgAddFallbackFont(nvg, p[1] .. "-bold", p[2])
    end
end

--- The Song face of the given weight (300 / 500 / 700), Cormorant Garamond in English.
---@param w integer
---@return string
function S.song(w)
    local en = I18N.en()
    if w <= 300 then return en and F.corm3 or F.song3 end
    if w >= 700 then return en and F.corm7 or F.song7 end
    return en and F.corm5 or F.song5
end

-- ---------------------------------------------------------------- sizes
local UIlib = nil
local function ui()
    if not UIlib then UIlib = require("urhox-libs/UI") end
    return UIlib
end

--- CSS pixels to the UI's font size (points).
---@param px number
---@return number
function S.fs(px) return px * 0.75 end

--- letter-spacing in em at a font size in CSS px -> pixels
---@param em number
---@param px number
---@return number
function S.ls(em, px) return em * px end

S.force = {}          -- tests: { desk = bool, w = n, h = n } override what is measured

--- The frame in base pixels (the original's --cw / --ch).
---@return number, number
function S.size()
    local w, h = S.force.w, S.force.h
    if not w then w, h = ui().GetWidth(), ui().GetHeight() end
    if not w or w <= 0 then w, h = 1280, 720 end
    return w, h
end

--- 1 vmin in base pixels.
---@return number
function S.vmin()
    local w, h = S.size()
    return math.min(w, h) / 100
end

--- The original's clamp(a px, k vmin, b px).
---@param a number
---@param k number
---@param b number
---@return number
function S.cv(a, k, b)
    local v = k * S.vmin()
    if v < a then return a end
    if v > b then return b end
    return v
end

--- clamp(a px, k * width, b px) (the original's calc(var(--cw) * k))
---@param a number
---@param k number
---@param b number
---@return number
function S.cw(a, k, b)
    local w = S.size()
    local v = k * w
    if v < a then return a end
    if v > b then return b end
    return v
end

--- clamp(a px, k * height, b px)
---@param a number
---@param k number
---@param b number
---@return number
function S.ch(a, k, b)
    local _, h = S.size()
    local v = k * h
    if v < a then return a end
    if v > b then return b end
    return v
end

-- a thing on a desk (keys and a pointer) or held in the hands (the original's handheld(): a coarse pointer)
local function deskPlatform()
    local p = GetPlatform and GetPlatform() or ""
    if p == "Android" or p == "iOS" or p == "HarmonyOS" then return false end
    if p == "Web" and input and input.GetNumTouches and input.touchEmulation then return false end
    return true
end

--- The layout classes of the frame now: desk, wide (w >= 1.12 h), short (h < 520), and the safe margins
--- --gl / --gr / --gt / --gb (left and right at least 20 px, top + 16, bottom + 18) and --col (the column of type).
---@return table
function S.measure()
    local w, h = S.size()
    local L = { w = w, h = h }
    if S.force.desk ~= nil then L.desk = S.force.desk else L.desk = deskPlatform() end
    L.wide = w >= h * 1.12
    L.short = h < 520
    local ins = { left = 0, top = 0, right = 0, bottom = 0 }
    pcall(function()
        local i = ui().GetSafeAreaInsets()
        if i then ins = i end
    end)
    L.gl = math.max(20, ins.left or 0)
    L.gr = math.max(20, ins.right or 0)
    L.gt = (ins.top or 0) + 16
    L.gb = (ins.bottom or 0) + 18
    L.col = L.gl + S.cw(4, 0.04, 76)
    L.spd = L.wide and S.cv(40, 11.5, 88) or S.cv(44, 13, 64)
    return L
end

return S
