-- The photo mode's overlay: template.html #photo (L542-583 CSS, L680-692 markup) in urhox-libs/UI widgets.
-- Top bar (返回 · PHOTO · 拍照 · 复位 · 隐藏文字), the right column (▲ shutter ▼; the arrows only in the hands), the
-- foot (hint · 35 mm focal length), the virtual stick, the white flash and the small toast. Sizes are the original's
-- CSS pixels (UI.Scale.DPR: one base pixel = one CSS pixel), colours from ui/Style.lua.
--
-- Used by modes/Photo.lua only:
--   PU.build(cb)            the overlay's root (cb: back, reset, hide, shoot, hold(v, down)); call again on a resize
--   PU.words(on)            the words and buttons shown, or put away (the original's #photo.bare)
--   PU.setHint(s) / PU.setMM(s)
--   PU.stick(on, x, y)      the stick's ring centred at (x, y) base px; PU.knob(dx, dy) its knob
--   PU.shutter(down)        the shutter's core amber and smaller while pressed
--   PU.holdShown(v, on)     ▲ (v = 1) / ▼ (v = -1) amber while held
--   PU.flash()              the white flash (0.85 -> 0 over 0.45 s)
--   PU.toast(k, v)          "key  value" for 2.6 s (keys translated; v as given)
--   PU.frame(dt)            the toast's timer

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local W = require("ui.Widgets")
local Icons = require("ui.Icons")
local I18N = require("ui.I18N")
local A = require("ui.Anim")

local F = S.F
local T = I18N.t

local PU = {}

-- the back arrow of #ph-back (its own path, a hair thinner than the menu's)
local BACK = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M12 4.5L6.5 10l5.5 5.5" } }

local R = {}          -- the widgets of the current overlay
local toastT = 0.0
local desk = true

local function txt(o) return W.Text(o) end

-- a pill of the top bar (#photo .ph-top button: 36 px high, 0 14 px, dark glass, a 1 px inset hairline, 13 px .12em)
local function pill(label, onClick, icon)
    local kids = {}
    if icon then kids[#kids + 1] = W.Icon { icon = icon, size = 18, color = S.SNOW, stroke = 1.6 } end
    kids[#kids + 1] = txt { text = T(label), face = F.ui4, px = 13, ls = I18N.en() and 0.06 or 0.12, shadow = false }
    return UI.Panel { flexDirection = "row", alignItems = "center", gap = 6, height = 36, paddingLeft = icon and 9 or 14,
        paddingRight = 14, borderRadius = 18, backgroundColor = S.ink(0.36), borderWidth = 1, borderColor = S.snow(0.16),
        borderAlign = "inside", flexShrink = 0, pointerEvents = "auto", children = kids,
        onClick = function() onClick() end }
end

-- ▲ / ▼ (#ph-up / #ph-dn: 44 px discs, held by their own finger)
local function holdBtn(v, cb)
    local icon = W.Icon { icon = v > 0 and Icons.up or Icons.down, size = 18, color = S.SNOW, stroke = 1.6 }
    local b = UI.Panel { width = 44, height = 44, borderRadius = 22, backgroundColor = S.ink(0.46), borderWidth = 1,
        borderColor = S.snow(0.42), borderAlign = "inside", justifyContent = "center", alignItems = "center",
        flexShrink = 0, pointerEvents = "auto", children = { icon },
        onPointerDown = function() cb.hold(v, true) end,
        onPointerUp = function() cb.hold(v, false) end,
        onPointerCancel = function() cb.hold(v, false) end }
    return b, icon
end

--- Build the overlay for the frame as it is now.
---@param cb table { back = fn, reset = fn, hide = fn, shoot = fn, hold = fn(v, down) }
---@return Widget
function PU.build(cb)
    A.set(R.flash, { opacity = 0 })
    R = {}
    local L = S.measure()
    desk = L.desk
    R.L = L
    -- #ph-stick: a 120 px ring (inset hairline .40, ink .14) and its 44 px knob, put where the thumb came down
    R.knob = UI.Panel { position = "absolute", left = 38, top = 38, width = 44, height = 44, borderRadius = 22,
        backgroundColor = S.snow(0.55), pointerEvents = "none" }
    R.stick = UI.Panel { position = "absolute", left = -60, top = -60, width = 120, height = 120, borderRadius = 60,
        backgroundColor = S.ink(0.14), borderWidth = 1, borderColor = S.snow(0.40), borderAlign = "inside",
        pointerEvents = "none", opacity = 0, visibility = "hidden", children = { R.knob } }
    -- .ph-top: 返回 · PHOTO · 拍照 ........ 复位 · 隐藏文字
    local en = I18N.en()
    R.top = UI.Panel { position = "absolute", left = L.gl, right = L.gr, top = L.gt - 6, flexDirection = "row",
        alignItems = "center", gap = 14, pointerEvents = "box-none", children = {
            pill("返回", cb.back, BACK),
            txt { text = T("PHOTO · 拍照"), face = F.ui4, px = 11, ls = en and 0.3 or 0.4, color = S.DIM, shadow = S.shade(8, 0.6),
                flexShrink = 1, maxLines = 1 },
            UI.Panel { marginLeft = "auto", flexDirection = "row", gap = 8, flexShrink = 0, pointerEvents = "box-none", children = {
                pill("复位", cb.reset),
                pill("隐藏文字", cb.hide),
            } },
        } }
    -- .ph-side: the shutter (a 68 px white ring round a 52 px white core), ▲ ▼ round it in the hands
    R.core = UI.Panel { width = 52, height = 52, borderRadius = 26, backgroundColor = S.snow(0.92), pointerEvents = "none" }
    R.shut = UI.Panel { width = 68, height = 68, borderRadius = 34, backgroundColor = S.ink(0.22), borderWidth = 3,
        borderColor = S.snow(0.92), borderAlign = "inside", justifyContent = "center", alignItems = "center", flexShrink = 0,
        pointerEvents = "auto", children = { R.core },
        onPointerDown = function() PU.shutter(true) end,
        onPointerUp = function() PU.shutter(false) end,
        onPointerCancel = function() PU.shutter(false) end,
        onClick = function() cb.shoot() end }
    local side = {}
    R.hold = {}
    if not desk then
        local up, upI = holdBtn(1, cb)
        R.hold[1] = { b = up, i = upI }
        side[#side + 1] = up
    end
    side[#side + 1] = R.shut
    if not desk then
        local dn, dnI = holdBtn(-1, cb)
        R.hold[-1] = { b = dn, i = dnI }
        side[#side + 1] = dn
    end
    R.side = UI.Panel { position = "absolute", right = L.gr, top = 0, bottom = 0, justifyContent = "center",
        pointerEvents = "box-none", children = {
            UI.Panel { flexDirection = "column", alignItems = "center", gap = 14, pointerEvents = "box-none", children = side } } }
    -- .ph-foot: the hint and the lens as a 35 mm focal length (12 px .14em, white .9, two soft shadows -> the wider one)
    -- (one line: a wrapping label in a row without a definite width collapses to nothing)
    R.hint = txt { text = "", face = F.ui4, px = 12, ls = en and 0.06 or 0.14, color = S.snow(0.9), shadow = S.shade(10, 0.8),
        align = "center" }
    R.mm = txt { text = "", face = F.ui4, px = 12, ls = 0.14, color = S.FAINT, shadow = S.shade(10, 0.8) }
    R.foot = UI.Panel { position = "absolute", left = L.gl, right = L.gr, bottom = L.gb, flexDirection = "row",
        alignItems = "baseline", justifyContent = "center", gap = 18, pointerEvents = "none", children = { R.hint, R.mm } }
    -- #ph-flash and #ph-toast
    R.flash = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, backgroundColor = { 255, 255, 255, 255 },
        pointerEvents = "none", opacity = 0, visibility = "hidden" }
    R.tk = txt { text = "", face = F.ui4, px = 13, ls = en and 0.08 or 0.2, shadow = false }
    R.tv = txt { text = "", face = F.ui4, px = 11, ls = 0.06, color = S.DIM, shadow = false }
    R.toastPill = UI.Panel { flexDirection = "row", alignItems = "center", gap = 12, height = 34, paddingHorizontal = 18,
        borderRadius = 17, backgroundColor = S.ink(0.52), pointerEvents = "none", children = { R.tk, R.tv } }
    R.toast = UI.Panel { position = "absolute", left = 0, right = 0, top = L.gt + 46, alignItems = "center", pointerEvents = "none",
        opacity = 0, visibility = "hidden", translateY = -6, children = { R.toastPill } }
    toastT = 0
    R.root = UI.Panel { width = "100%", height = "100%", pointerEvents = "box-none",
        children = { R.stick, R.top, R.side, R.foot, R.flash, R.toast } }
    return R.root
end

--- The words and buttons shown (true) or put away for an empty frame to look through (false).
---@param on boolean
function PU.words(on)
    for _, w in ipairs({ R.top, R.side, R.foot }) do
        if w then
            A.set(w, { opacity = on and 1 or 0 })
            w.props.pointerEvents = (on and w ~= R.foot) and "box-none" or "none"
        end
    end
end

function PU.setHint(s) if R.hint then R.hint:SetText(s) end end
function PU.setMM(s) if R.mm then R.mm:SetText(s) end end

--- The stick's ring on (centred at x, y in base px) or off (fades in / out over 0.15 s).
function PU.stick(on, x, y)
    if not R.stick then return end
    if on then
        R.stick:SetStyle({ left = x - 60, top = y - 60 })
        A.set(R.knob, { translateX = 0, translateY = 0 })
    end
    A.to(R.stick, { opacity = on and 1 or 0 }, 0.15, A.EASE)
    if not on then A.set(R.knob, { translateX = 0, translateY = 0 }) end
end

--- The knob's offset from the ring's centre (base px).
function PU.knob(dx, dy) if R.knob then A.set(R.knob, { translateX = dx, translateY = dy }) end end

--- The shutter's core while pressed: 0.88 and amber (#ph-shut:active i), back over 0.12 s.
function PU.shutter(down)
    if not R.core then return end
    A.to(R.core, { scale = down and 0.88 or 1 }, 0.12, A.EASE)
    R.core:SetStyle({ backgroundColor = down and S.SUN or S.snow(0.92) })
end

--- ▲ / ▼ amber with a dark arrow while held (#ph-up.down).
function PU.holdShown(v, on)
    local h = R.hold and R.hold[v]
    if not h then return end
    h.b:SetStyle({ backgroundColor = on and S.sun(0.92) or S.ink(0.46) })
    h.i:SetColor(on and S.DARK_TEXT or S.SNOW)
end

--- The white flash of a picture taken.
function PU.flash()
    if not R.flash then return end
    A.set(R.flash, { opacity = 0.85 })
    A.to(R.flash, { opacity = 0 }, 0.45, A.bezier(0, 0, 0.58, 1))
end

--- The small toast: key (translated) and value (as given; empty hides it), 2.6 s.
---@param k string
---@param v string|nil
function PU.toast(k, v)
    if not R.toast then return end
    R.tk:SetText(T(k))
    R.tv:SetText(v or "")
    R.tv:SetVisible((v or "") ~= "")
    A.to(R.toast, { opacity = 1, translateY = 0 }, 0.3, A.EASE)
    toastT = 2.6
end

--- Once a frame (real dt): the toast's timer.
function PU.frame(dt)
    if toastT > 0 then
        toastT = toastT - dt
        if toastT <= 0 and R.toast then A.to(R.toast, { opacity = 0, translateY = -6 }, 0.3, A.EASE) end
    end
end

--- Whether the overlay was built for a desk (keys and a pointer) or for the hands.
function PU.desk() return desk end

--- The overlay's widgets (tests).
function PU.widgets() return R end

return PU
