-- The loading page, the title page, the shade under all type and the corner capsule (template.html #load, #title,
-- #shade, #bar and their CSS; 19_ui.js U.stage / U.ready / howText). Layout for the default variants of the
-- original: menu scheme B (mb), gold hairline buttons (gold b), the column of buttons (tbtn b).
--
-- Title.build(C) makes the widgets (in C.R) from the state in C; App puts them in the root in z-order.
-- Title.frame(C, dt) runs the breathing ring of 出发 and the loading bar.

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local W = require("ui.Widgets")
local A = require("ui.Anim")
local Icons = require("ui.Icons")

local Title = {}
local F = S.F

-- a full-frame layer (the original's .layer)
local function layer(props)
    props.position = "absolute"; props.left = 0; props.top = 0; props.right = 0; props.bottom = 0
    props.pointerEvents = props.pointerEvents or "box-none"
    return UI.Panel(props)
end
Title.layer = layer

-- ---------------------------------------------------------------- the shade (top and bottom; the wide title's left column)
local SHADE = {
    title = { { 0, S.ink(0.42) }, { 0.22, S.ink(0) }, { 0.68, S.ink(0) }, { 1, S.ink(0.50) } },
    run = { { 0, S.ink(0.24) }, { 0.14, S.ink(0) }, { 0.82, S.ink(0) }, { 1, S.ink(0.34) } },
    wtitle = { { 0, S.ink(0.30) }, { 0.20, S.ink(0) }, { 0.72, S.ink(0) }, { 1, S.ink(0.50) } },
    wrun = { { 0, S.ink(0.22) }, { 0.16, S.ink(0) }, { 0.80, S.ink(0) }, { 1, S.ink(0.32) } },
}
local LEFT = { { 0, S.ink(0.80) }, { 0.17, S.ink(0.64) }, { 0.33, S.ink(0.34) }, { 0.46, S.ink(0.10) }, { 0.57, S.ink(0) } }

--- The shade's stops for the state (title or run; wide or not).
---@param L table
---@param run boolean
function Title.shadeStops(L, run)
    if L.wide then return run and SHADE.wrun or SHADE.wtitle end
    return run and SHADE.run or SHADE.title
end

-- ---------------------------------------------------------------- the wordmark (.mark: 雪迹, the amber rule, COLD SMOKE)
local function mark(C, loading)
    local L = C.L
    local wide = L.wide and not loading
    local hand = not L.desk
    local cnPx
    if loading then cnPx = S.cv(38, 12, 64)
    elseif wide then cnPx = hand and S.cv(40, 11.5, 96) or S.cv(44, 13.5, 132)
    else cnPx = S.cv(46, 15, 84) end
    local enPx = wide and S.cv(10, 2.3, 19) or S.cv(10, 2.9, 13)
    local ruleW = wide and S.cv(26, 4, 44) or 26
    local mt, mb
    if wide and hand then mt, mb = S.cv(8, 2.4, 20), S.cv(8, 2.2, 18)
    elseif wide then mt, mb = S.cv(12, 3.6, 34), S.cv(11, 3.2, 30)
    else mt, mb = S.cv(14, 4, 22), S.cv(12, 3.4, 18) end
    local align = wide and "flex-start" or "center"
    local cn = W.Text { text = "雪迹", face = F.song7, px = cnPx, ls = 0.42, lh = 1.0, trail = not wide,
        shadow = (not loading) and { offsetX = 0, offsetY = 2, blur = 30, color = S.ink(0.35) } or false }
    local rule = UI.Panel { width = ruleW, height = 1, backgroundColor = S.SUN, marginTop = mt, marginBottom = mb, pointerEvents = "none" }
    local en = W.Text { text = "COLD SMOKE", face = F.lat4, px = enPx, ls = 0.62, trail = not wide,
        color = loading and S.DIM or S.snow(0.88), shadow = (not loading) and S.shade(12, 0.55) or false }
    local kids = { cn, rule, en }
    if not loading then
        local en_ = C.en()
        local tagPx
        if en_ then tagPx = wide and S.cv(16, 3.2, 28) or S.cv(16, 4.4, 20)
        else tagPx = wide and S.cv(13, 2.7, 23) or S.cv(13, 3.7, 16) end
        local tagMt = wide and (hand and S.cv(8, 2.6, 22) or S.cv(13, 3.6, 34)) or S.cv(16, 4.4, 24)
        -- TODO(port): the English tagline is italic in the original (no Cormorant italic in the xhs subset)
        kids[4] = W.Text { text = C.T("一个人，一座山，一直往下"), face = S.song(300), px = tagPx, ls = en_ and 0.14 or 0.34,
            trail = not wide, marginTop = tagMt, shadow = S.shade(14, 0.5) }
    end
    return UI.Panel { alignItems = align, pointerEvents = "none", children = kids }, kids
end

-- ---------------------------------------------------------------- loading page
local function buildLoad(C)
    local R = C.R
    local m = mark(C, true)
    R.loadFill = UI.Panel { width = 0, height = 1, backgroundColor = S.SUN }
    local barW = math.min(C.L.w * 0.46, 190)
    R.loadBarW = barW
    R.loadStage = W.Text { text = C.T(C.loadStage or "醒来"), face = F.ui4, px = 11, ls = 0.5, trail = true, color = S.FAINT, shadow = false }
    R.load = layer {
        backgroundColor = S.INK, justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = {
            m,
            UI.Panel { width = barW, height = 1, backgroundColor = S.HAIR, marginTop = S.cv(34, 9, 52), overflow = "hidden", children = { R.loadFill } },
            UI.Panel { height = 16, marginTop = 14, alignItems = "center", justifyContent = "center", children = { R.loadStage } },
        },
    }
    return R.load
end

-- ---------------------------------------------------------------- buttons of the title
-- 出发 / 挑战: dark glass, a gold hairline, gold words (Variants gold b), the breathing ring round 出发 (inset -5px, r 16)
local function bigButton(C, zh, onClick, breathe)
    local L = C.L
    local hand = not L.desk
    local h = hand and 46 or S.cv(46, 10.5, 62)
    local px = S.cv(16, 3, 21)
    local ls = C.en() and 0.2 or 0.6
    local label = W.Text { text = C.T(zh), face = S.song(500), px = px, ls = ls, color = S.GOLD_TEXT, shadow = false,
        marginLeft = S.ls(ls, px) }
    local btn
    btn = UI.Panel {
        height = h, flexGrow = breathe and 0 or 1, flexBasis = breathe and "auto" or 0, flexShrink = breathe and 0 or 1, borderRadius = 12,
        backgroundColor = { 8, 12, 20, 87 }, borderWidth = 1, borderColor = { 255, 208, 138, 230 }, borderAlign = "inside",
        boxShadow = { { x = 0, y = 6, blur = 22, spread = 0, color = S.ink(0.25) } },
        justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = { label },
        onClick = function() onClick() end,
        onPointerEnter = function() btn:SetStyle({ backgroundColor = { 8, 12, 20, 128 } }) end,
        onPointerLeave = function() btn:SetStyle({ backgroundColor = { 8, 12, 20, 87 } }) end,
        onPointerDown = function() A.set(btn, { scale = 0.98 }) end,
        onPointerUp = function() A.set(btn, { scale = 1 }) end,
    }
    if not breathe then return btn end
    local ring = UI.Panel { position = "absolute", left = -5, top = -5, right = -5, bottom = -5, borderRadius = 16,
        borderWidth = 1, borderColor = { 255, 214, 150, 204 }, borderAlign = "inside", opacity = 0, pointerEvents = "none" }
    C.R.goRing = ring
    -- (the ring is drawn under the button, as ::after of the button itself)
    return UI.Panel { flexGrow = 1, flexBasis = 0, flexShrink = 1, pointerEvents = "box-none", children = { ring, btn } }
end

-- the small glass buttons under them (排行榜 · 雪山 · 设置): an icon and a word
local function smallButton(C, icon, zh, onClick)
    local L = C.L
    local hand = not L.desk
    local h = hand and 44 or S.cv(40, 8, 50)
    local px = hand and 13 or S.cv(13, 2, 16)
    local ls = C.en() and 0.06 or (hand and 0.04 or 0.14)
    local ic = W.Icon { icon = icon, size = 16, color = S.SNOW }
    local lab = W.Text { text = C.T(zh), face = F.ui4, px = px, ls = ls, shadow = false, flexShrink = 1, maxLines = 1 }
    local b
    b = UI.Panel {
        flexDirection = "row", flexGrow = 1, flexBasis = 0, flexShrink = 1, height = h, borderRadius = 12,
        paddingHorizontal = hand and 4 or 8, gap = hand and 4 or 6,
        backgroundColor = S.ink(0.38), borderWidth = 1, borderColor = S.HAIR, borderAlign = "inside",
        justifyContent = "center", alignItems = "center", overflow = "hidden", pointerEvents = "auto",
        children = { ic, lab },
        onClick = function() onClick() end,
        onPointerEnter = function() b:SetStyle({ borderColor = { 255, 208, 138, 178 } }) end,
        onPointerLeave = function() b:SetStyle({ borderColor = S.HAIR }); ic:SetColor(S.SNOW); lab:SetStyle({ fontColor = S.SNOW }) end,
        onPointerDown = function() ic:SetColor(S.SUN); lab:SetStyle({ fontColor = S.SUN }) end,
        onPointerUp = function() ic:SetColor(S.SNOW); lab:SetStyle({ fontColor = S.SNOW }) end,
    }
    return b
end

-- the line on how to ski, by device (19_ui.js howText; fore/aft on: Variants fa b, as core/Input.lua)
local function howText(C)
    if C.L.desk then return C.T("← → 转弯 · 转弯时按 ↓ 压刃拐急 · ↑ 搓雪减速 · 空格 跳 · Shift 加速") end
    local tilt = C.tiltAvailable()
    local steering = tilt and "左手左右推或倾斜手机转弯，转弯时往上推前压搓雪减速，往下推后压压刃拐急"
        or "左手左右推转弯，转弯时往上推前压搓雪减速，往下推后压压刃拐急"
    return C.T(steering) .. " · " .. C.T("右下角 跳 / 加速")
end

-- ---------------------------------------------------------------- title page
local function buildTitle(C)
    local R, L = C.R, C.L
    local wide, hand = L.wide, not L.desk
    local en = C.en()
    local m, markKids = mark(C, false)

    -- the two big buttons side by side (自由滑 · 挑战), the row of small ones under them
    local big = { bigButton(C, "自由滑", function() C.go() end, true) }
    if C.hooks.challenge then big[2] = bigButton(C, "挑战", function() C.hooks.challenge() end, false) end
    local small = {}
    small[#small + 1] = smallButton(C, Icons.mountain, "雪山", function() C.menu("mt") end)
    if C.dev then small[#small + 1] = smallButton(C, Icons.scene, "场景", function() C.menu("opt") end) end
    small[#small + 1] = smallButton(C, Icons.settings, "设置", function() C.menu("opt") end)
    if C.dev and C.hooks.daily then small[#small + 1] = smallButton(C, Icons.daily, "今日之山", function() C.hooks.daily() end) end
    local actW = S.cv(300, 50, 420)
    if hand and L.short then actW = S.cv(300, 44, 340) end
    local gap = hand and 8 or S.cv(8, 1.4, 12)
    local act = UI.Panel { width = actW, gap = gap, pointerEvents = "box-none", children = {
        UI.Panel { flexDirection = "row", gap = gap, pointerEvents = "box-none", children = big },
        UI.Panel { flexDirection = "row", gap = hand and 8 or S.cv(6, 1.2, 10), pointerEvents = "box-none", children = small },
    } }
    local howPx = wide and S.cv(12, 2.2, 16) or 13
    R.how = W.Text { text = howText(C), face = F.ui4, px = howPx, ls = en and 0.06 or 0.16,
        marginTop = (wide and hand) and 10 or (wide and S.cv(12, 3, 24) or 18), shadow = S.shade(10, 0.6) }
    local ctaKids = { act, R.how }
    local cta = UI.Panel { alignItems = wide and "flex-start" or "center", pointerEvents = "box-none", children = ctaKids }

    local kids = { m, cta }
    -- the fine print (wide: at the foot of the column) and the desk's keys (bottom right)
    local fine, keys
    local finePx = wide and S.cv(10, 1.75, 13) or 11
    if not (hand and wide) then
        fine = W.Text { text = C.T("画面和声音全部由代码实时生成，没有一张贴图、一段录音。戴上耳机更好。"), face = F.ui4, px = finePx,
            ls = en and 0.06 or 0.1, color = S.DIM, shadow = S.shade(10, 0.6),
            position = wide and "absolute" or "relative", left = wide and L.col or nil, bottom = wide and L.gb or nil,
            wrap = not wide, maxWidth = (not wide) and 30 * 11 or nil, textAlign = wide and "left" or "center", marginTop = (not wide) and 10 or nil }
    end
    if wide and L.desk then
        local kp = S.cv(10, 1.75, 13)
        local function key(k, first) return W.Text { text = k, face = F.ui5, px = kp, ls = 0.2, color = S.SNOW, marginLeft = first and 0 or S.ls(1.6, kp), marginRight = S.ls(0.5, kp), shadow = S.shade(10, 0.6) } end
        local function word(w) return W.Text { text = C.T(w), face = F.ui4, px = kp, ls = en and 0.06 or 0.2, color = S.DIM, shadow = S.shade(10, 0.6) } end
        local row = { key(C.T("回车"), true), word("自由滑"), key("H"), word("操作"), key("M"), word("静音") }
        if C.fsAvail() then row[#row + 1] = key("F"); row[#row + 1] = word("全屏") end
        keys = UI.Panel { position = "absolute", right = L.gr, bottom = L.gb, flexDirection = "row", alignItems = "baseline", pointerEvents = "none", children = row }
    end

    local padTop, padBottom, gapT, justify
    if wide and hand then
        justify = "flex-start"
        gapT = S.ch(10, 0.035, 20)
        padTop = L.short and (L.gt + math.max(16, math.min(50, L.h - 330))) or (L.gt + 50)
        padBottom = L.gb + 10
    elseif wide then
        justify = "center"
        gapT = L.short and S.ch(10, 0.04, 22) or S.ch(18, 0.07, 58)
        padTop = L.gt
        padBottom = L.gb + L.h * (L.short and 0.07 or 0.07)
    else
        justify = "space-between"
        gapT = 0
        padTop = L.gt + S.ch(18, 0.07, 64)
        padBottom = L.gb + S.ch(10, 0.03, 28)
    end
    -- TODO(port): 19_ui.js fitTitle (shrink the wordmark and the how-to line by one factor, min 0.62, when the column
    -- is taller than a very low frame) is not ported; at 844x390 and above the column fits without it
    local col = UI.Panel {
        position = "absolute", left = 0, top = 0, right = 0, bottom = 0,
        alignItems = wide and "flex-start" or "center", justifyContent = justify, gap = gapT,
        paddingTop = padTop, paddingBottom = padBottom, paddingLeft = wide and L.col or L.gl, paddingRight = L.gr,
        pointerEvents = "box-none", children = kids,
    }
    local layerKids = { col }
    if fine then
        if wide then layerKids[#layerKids + 1] = fine else cta:AddChild(fine) end
    end
    if keys then layerKids[#layerKids + 1] = keys end
    R.title = layer { children = layerKids }
    -- the lines that come in one after another (#title.on .mark > :nth-child(n), .cta > :nth-child(n))
    R.titleIn = {
        { markKids[1], 0.5 }, { markKids[2], 0.8 }, { markKids[3], 0.95 }, { markKids[4], 1.25 },
        { act, 1.7 }, { R.how, 1.9 },
    }
    if fine then R.titleIn[#R.titleIn + 1] = { fine, 2.05 } end
    if keys then R.titleIn[#R.titleIn + 1] = { keys, 0 } end
    return R.title
end

--- Bring the title's lines in (first time: one after another, rising 8 px over 1.1 s) or set them shown at once.
---@param C table
---@param animate boolean
function Title.titleIn(C, animate)
    for _, e in ipairs(C.R.titleIn or {}) do
        local w, d = e[1], e[2]
        if animate then
            A.set(w, { opacity = 0, translateY = 8 })
            A.to(w, { opacity = 1 }, 1.1, A.EASE, d)
            A.to(w, { translateY = 0 }, 1.1, A.OUT, d)
        else
            A.set(w, { opacity = 1, translateY = 0 })
        end
    end
end

--- Hide the title's lines (they come in again with titleIn).
function Title.titleOut(C)
    for _, e in ipairs(C.R.titleIn or {}) do A.set(e[1], { opacity = 0, translateY = 8 }) end
end

-- ---------------------------------------------------------------- the corner capsule (#bar)
local function barButton(C, icon, onClick)
    local ic = W.Icon { icon = icon, size = 19, color = S.snow(0.86) }
    local b
    b = UI.Panel {
        width = 40, height = 40, borderRadius = 20, justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = { ic },
        onClick = function() onClick() end,
        onPointerEnter = function() b:SetStyle({ backgroundColor = S.snow(0.10) }); ic:SetColor(S.SNOW) end,
        onPointerLeave = function() b:SetStyle({ backgroundColor = { 0, 0, 0, 0 } }); ic:SetColor(C.soundOn ~= false and S.snow(0.86) or S.DIM) end,
        onPointerDown = function() ic:SetColor(S.SUN) end,
    }
    return b, ic
end

local function buildBar(C)
    local R, L = C.R, C.L
    local kids = {}
    if C.state == "run" then
        local b = barButton(C, Icons.menu, function() C.menu(true) end)
        kids[#kids + 1] = b
    end
    local snd, sndIc = barButton(C, C.soundOn and Icons.soundOn or Icons.soundOff, function() C.setSound(not C.soundOn) end)
    if not C.soundOn then sndIc:SetColor(S.DIM) end
    R.sndIcon = sndIc
    kids[#kids + 1] = snd
    if L.desk and C.fsAvail() then
        local fs = barButton(C, C.isFullscreen() and Icons.fsIn or Icons.fsOut, function() C.toggleFullscreen() end)
        kids[#kids + 1] = fs
    end
    R.bar = UI.Panel {
        position = "absolute", right = math.max(L.gr - 6, 0), top = math.max(L.gt - 8, 0),
        flexDirection = "row", gap = 2, padding = 3, borderRadius = 999,
        backgroundColor = S.ink(0.26), borderWidth = 1, borderColor = S.snow(0.10), borderAlign = "inside",
        pointerEvents = "box-none", children = kids,
    }
    return R.bar
end

--- Make the corner capsule again (its glyphs depend on the state: the menu glyph only in a run).
---@param C table
function Title.buildBarOnly(C) return buildBar(C) end

--- Make every widget of the loading page, the title, the shade and the capsule from the state in C.
---@param C table
function Title.build(C)
    local R, L = C.R, C.L
    R.shade = W.Grad { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, dir = "v",
        stops = Title.shadeStops(L, C.state == "run" or C.state == "leaving") }
    R.shadeLeft = W.Grad { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, dir = "h", stops = LEFT }
    buildLoad(C)
    buildTitle(C)
    buildBar(C)
end

--- Per frame: the breathing ring round 出发 (3.2 s, ease-in-out: opacity 0 -> .9 -> 0, scale .96 -> 1 -> .96).
---@param C table
---@param dt number
function Title.frame(C, dt)
    local R = C.R
    -- the loading bar eases toward the progress (transform .5s cubic-bezier(.2,.6,.2,1), approximated)
    if C.state == "load" and R.loadFill then
        local want = math.max(0, math.min(1, C.loadF or 0))
        R.loadCur = (R.loadCur or 0) + (want - (R.loadCur or 0)) * (1 - math.exp(-dt / 0.12))
        local px = math.floor(R.loadBarW * R.loadCur + 0.5)
        if px ~= R.loadPx then R.loadPx = px; R.loadFill:SetStyle({ width = px }) end
    end
    R.breathT = (R.breathT or 0) + dt
    if R.goRing then
        local ph = (R.breathT % 3.2) / 3.2
        local x = ph < 0.5 and ph * 2 or (1 - ph) * 2
        local e = A.INOUT(x)
        -- (times the title layer's own fade: the renderer does not multiply nested opacities)
        local lo = R.title and (R.title.props.opacity or 1) or 1
        if R.title and R.title.props.visibility == "hidden" then lo = 0 end
        R.goRing.props.opacity = 0.9 * e * lo
        R.goRing.props.visibility = (0.9 * e * lo > 0.001) and nil or "hidden"
        R.goRing.props.scale = 0.96 + 0.04 * e
    end
end

return Title
