-- The menu, which in a run is the pause (template.html #menu, 19_ui.js layoutB / show / paint, menu scheme B): a
-- column of words in the title's face on the left (返回 · PAUSED · 继续滑 · 挑战 · 拍照 · 回到山顶, then the 设置 tile),
-- over the picture blurred (ui/Backdrop.lua) under a shade darkest on the left; the page chosen opens on the right:
-- 设置 (the views, sound, language, quality,
-- skis or board, and the way to 操作说明 and 滑过的山), 操作说明, 滑过的山.
--
-- Menu.build(C) makes the frame; Menu.refresh(C) rebuilds the page from the state (after any change);
-- Menu.show(C, sec) opens a page; Menu.frame(C, dt) once a frame while it is up.

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local W = require("ui.Widgets")
local A = require("ui.Anim")
local Icons = require("ui.Icons")
local I18N = require("ui.I18N")
local Store = require("ui.Store")
local Backdrop = require("ui.Backdrop")

local Menu = {}
local F = S.F
local floor, max, min = math.floor, math.max, math.min

local CLEAR = { 0, 0, 0, 0 }

-- ---------------------------------------------------------------- pieces
local function m(C) return C.M end

-- h4: "VIEW · 视角" + the key it answers to (desk only)
local function h4(C, zh, keys)
    local px = S.cv(10, 1.5, 12)
    local kids = { W.Text { text = C.T(zh), face = F.lat5, px = px, ls = 0.4, color = S.DIM, shadow = false } }
    if C.L.desk and keys then
        for _, k in ipairs(keys) do
            kids[#kids + 1] = UI.Panel { marginLeft = 0.7 * px, paddingHorizontal = 0.4 * px, borderWidth = 1, borderColor = S.HAIR,
                borderRadius = 4, borderAlign = "inside", children = { W.Text { text = k, face = F.lat4, px = px * 0.95, ls = 0.05, color = S.FAINT, shadow = false } } }
        end
    end
    return UI.Panel { flexDirection = "row", alignItems = "center", marginBottom = -2, children = kids }
end

local function note(C, zh)
    return W.Text { text = C.T(zh), face = F.ui4, px = S.cv(11, 1.6, 13), ls = C.en() and 0.03 or 0.12, lh = 1.7, color = S.DIM,
        shadow = false, wrap = true, maxWidth = 760 }
end

local function gap() return UI.Panel { height = S.cv(4, 1.5, 12), flexShrink = 0 } end

-- a chip: a pill of words; the one in force ringed in gold (Variants gold b)
local function chip(C, text, on, onClick)
    local px = S.cv(13, 1.8, 15)
    local lab = W.Text { text = text, face = F.ui4, px = px, ls = C.en() and 0.03 or 0.16, color = on and S.SUN or S.DIM, shadow = false, trail = true }
    local b
    b = UI.Panel {
        height = S.cv(34, 5.4, 40), paddingHorizontal = 16, borderRadius = 999, justifyContent = "center", alignItems = "center",
        backgroundColor = on and S.sun(0.08) or S.ink(0.25), borderWidth = 1, borderColor = on and S.SUN or S.HAIR, borderAlign = "inside",
        pointerEvents = "auto", children = { lab },
        onClick = function() onClick() end,
        onPointerEnter = function() if not on then lab:SetStyle({ fontColor = S.SNOW }); b:SetStyle({ borderColor = S.snow(0.5) }) end end,
        onPointerLeave = function() if not on then lab:SetStyle({ fontColor = S.DIM }); b:SetStyle({ borderColor = S.HAIR }) end end,
    }
    return b
end

local function chips(kids) return UI.Panel { flexDirection = "row", flexWrap = "wrap", gap = 8, children = kids } end

-- a view tile: a small drawing of where the lens stands, over its name; the one in force ringed amber (2 px)
local function tile(C, v, on)
    local desk = C.L.desk
    local w = desk and S.cv(96, 15, 150) or 84
    local h = desk and S.cv(56, 11, 96) or 56
    local ic = W.Icon { icon = Icons.views[v.id] or Icons.views.chase, width = 30, height = 22, color = on and S.SNOW or S.DIM }
    local lab = W.Text { text = C.T(v.name or v.id), face = F.ui4, px = S.cv(11, 1.6, 13), ls = C.en() and 0.03 or 0.14,
        color = on and S.SNOW or S.DIM, shadow = false, trail = true }
    local b
    b = UI.Panel {
        width = w, height = h, borderRadius = 10, backgroundColor = S.ink(0.25), gap = 6,
        borderWidth = on and 2 or 1, borderColor = on and S.SUN or S.HAIR, borderAlign = on and "outside" or "inside",
        justifyContent = "center", alignItems = "center", pointerEvents = "auto", children = { ic, lab },
        onClick = function() C.setView(v.id) end,
        onPointerEnter = function() if not on then ic:SetColor(S.SNOW); lab:SetStyle({ fontColor = S.SNOW }) end end,
        onPointerLeave = function() if not on then ic:SetColor(S.DIM); lab:SetStyle({ fontColor = S.DIM }) end end,
    }
    return b
end

-- 返回 at the top of a sub-page: back to 设置
local function subBack(C)
    local lab = W.Text { text = C.T("设置"), face = F.ui4, px = 13, ls = 0.2, color = S.DIM, shadow = false }
    local ic = W.Icon { icon = Icons.back, size = 18, color = S.DIM, stroke = 1.8 }
    local b
    b = UI.Panel { flexDirection = "row", alignItems = "center", gap = 4, alignSelf = "flex-start", minHeight = 36,
        marginTop = -6, marginBottom = 6, marginLeft = -8, paddingLeft = 4, paddingRight = 10, pointerEvents = "auto",
        children = { ic, lab },
        onClick = function() Menu.show(C, "opt") end,
        onPointerEnter = function() ic:SetColor(S.SNOW); lab:SetStyle({ fontColor = S.SNOW }) end,
        onPointerLeave = function() ic:SetColor(S.DIM); lab:SetStyle({ fontColor = S.DIM }) end,
    }
    return b
end

-- ---------------------------------------------------------------- the pages
local function pageOpt(C)
    local G = C.G
    local kids = {}
    -- 视角 (the first part of 设置 in scheme B)
    if G and G.views and #G.views > 0 then
        kids[#kids + 1] = h4(C, "VIEW · 视角", { "V" })
        local tiles = {}
        for _, v in ipairs(G.views) do tiles[#tiles + 1] = tile(C, v, v.id == G.view) end
        local desk = C.L.desk
        local cols = desk and 3 or 5
        local tw = desk and S.cv(96, 15, 150) or 84
        local g = desk and S.cv(7, 1.2, 10) or 7
        kids[#kids + 1] = UI.Panel { flexDirection = "row", flexWrap = "wrap", gap = g, width = cols * tw + (cols - 1) * g + 4, children = tiles }
        kids[#kids + 1] = note(C, desk and "滑的时候按 V 依次切换，Shift+V 往回；右键拖动或 I J K L 环顾四周。"
            or "滑的时候点「跳」上方的机位按钮依次切换；两指拖动环顾四周。")
        kids[#kids + 1] = gap()
    end
    kids[#kids + 1] = h4(C, "SETTINGS · 设置", C.fsAvail() and { "M", "F" } or { "M" })
    local row = {
        chip(C, C.T(C.soundOn and "声音 开" or "声音 关"), C.soundOn, function() C.setSound(not C.soundOn) end),
    }
    if C.fsAvail() then
        local full = C.isFullscreen()
        row[#row + 1] = chip(C, C.T(full and "退出全屏" or "全屏"), full, function() C.toggleFullscreen() end)
    end
    row[#row + 1] = chip(C, C.en() and "中文" or "English", false, function() C.setLang(C.en() and "zh" or "en") end)
    row[#row + 1] = chip(C, C.T(C.qualityLabel()), C.quality ~= "auto", function() C.cycleQuality() end)
    kids[#kids + 1] = chips(row)
    kids[#kids + 1] = note(C, "画面和声音全部由代码实时生成，戴上耳机更好。")
    kids[#kids + 1] = gap()
    kids[#kids + 1] = h4(C, "GEAR · 滑具")
    kids[#kids + 1] = chips({
        chip(C, C.T("双板"), C.ride == "a", function() C.setRide("a") end),
        chip(C, C.T("单板"), C.ride == "b", function() C.setRide("b") end),
    })
    kids[#kids + 1] = gap()
    kids[#kids + 1] = chips({
        chip(C, C.T("操作说明"), false, function() Menu.show(C, "keys") end),
        chip(C, C.T("滑过的山"), false, function() Menu.show(C, "mt") end),
    })
    return kids
end

-- the keys table: a key cap and what it does, in two columns
local function keyTable(C, rows, width)
    local px = S.cv(12, 1.75, 14)
    local en = C.en()
    local capW = 0
    for _, r in ipairs(rows) do capW = max(capW, r[3] or 0) end
    local out = {}
    for _, r in ipairs(rows) do
        local cap = UI.Panel { paddingHorizontal = 8, paddingVertical = 2, borderWidth = 1, borderColor = S.HAIR, borderRadius = 5,
            borderAlign = "inside", alignSelf = "flex-start",
            children = { W.Text { text = C.T(r[1]), face = F.lat5, px = px * 0.95, ls = 0.06, shadow = false } } }
        out[#out + 1] = UI.Panel { flexDirection = "row", alignItems = "center", gap = 18, children = {
            UI.Panel { width = r.capW or 130, children = { cap } },
            -- (a definite width: a wrapping label in an auto-sized row measures to nothing)
            W.Text { text = C.T(r[2]), face = F.ui4, px = px, ls = en and 0.03 or 0.1, color = S.DIM, shadow = false,
                wrap = true, width = width, flexShrink = 0 },
        } }
    end
    return UI.Panel { gap = S.cv(6, 1.2, 10), children = out }
end

local function pageKeys(C)
    local kids = { subBack(C), h4(C, "CONTROLS · 操作说明") }
    if C.L.desk then
        local cw1 = 150
        local a = {
            { "← →　A D", "转弯（按久了会切雪）" },
            { "空格", "跳，按住蓄力" },
            { "↓　S", "压刃：转弯时按住，人蹲得更低、板子立得更陡，弯拐得更急也咬得更稳；直滑时按住，重心坐到板尾" },
            { "↑　W", "压板头：板头吃雪、板尾甩出去搓雪，用来减速" },
            { "Shift", "压低加速，慢的时候撑杖" },
            { "右键拖　I J K L", "环顾四周" },
        }
        for _, r in ipairs(a) do r.capW = cw1 end
        local b = { { "V", "换视角" }, { "M　F", "静音 · 全屏" }, { "Esc　H", "菜单 · 这一页" } }
        for _, r in ipairs(b) do r.capW = 70 end
        kids[#kids + 1] = UI.Panel { flexDirection = "row", flexWrap = "wrap", alignItems = "flex-start", columnGap = S.cw(30, 0.06, 70), rowGap = 10,
            children = { keyTable(C, a, 330), keyTable(C, b, 160) } }
        kids[#kids + 1] = note(C, "Shift + 字母 往回切换。")
    else
        local a = {
            { "左手 左右推", "转弯。屏幕上任意处按住都行，推得越远转得越急" },
            { "左手 往上推", "前压：转弯时板尾甩出去搓雪，用来减速" },
            { "左手 往下推", "后压：转弯时压刃，弯拐得更急、咬得更稳" },
            { "斜着推", "转弯和前压 / 后压一起" },
            { "倾斜手机", "像方向盘一样左右倾也能转弯，可以和左手一起用" },
            { "跳", "按住蓄力，松开起跳" },
            { "加速", "按住压低，慢的时候自动撑杖" },
            { "机位", "换视角" },
            { "两指拖动", "环顾四周" },
        }
        for _, r in ipairs(a) do r.capW = 110 end
        kids[#kids + 1] = keyTable(C, a, 420)
    end
    kids[#kids + 1] = note(C, "暂停菜单里点「拍照」：时间全部停住，界面收起，自由移动镜头取景，再按快门存图。")
    return kids
end

-- 滑过的山: the official mountains, each with this device's bests there
local function figs(C, b)
    if type(b) ~= "table" then return "" end
    local dist, v, air = tonumber(b.dist) or 0, tonumber(b.v) or 0, tonumber(b.air) or 0
    local f = {}
    if dist > 1 then f[#f + 1] = C.T("最远") .. " " .. (dist < 1000 and (floor(dist + 0.5) .. " m") or string.format("%.1f km", dist / 1000)) end
    if v > 1 then f[#f + 1] = C.T("极速") .. " " .. floor(v * 3.6 + 0.5) .. " km/h" end
    if air > 0 then f[#f + 1] = C.T("飞行") .. " " .. floor(air + 0.5) .. " m" end
    return table.concat(f, " · ")
end
Menu.figs = figs

local function pageMt(C)
    local kids = { subBack(C), h4(C, "SKIED · 滑过的山") }
    local Co = C.Course
    local all = Store.get("skied", {})
    local list = {}
    for _, mt in ipairs((Co and Co.mountains) or {}) do
        if mt.released or (type(all) == "table" and all[mt.id]) then list[#list + 1] = mt end
    end
    local rows = {}
    for _, mt in ipairs(list) do
        local on = Co.seed == mt.seed
        local f = figs(C, type(all) == "table" and all[mt.id] or nil)
        rows[#rows + 1] = UI.Panel { gap = 6, alignItems = "flex-start", children = {
            chip(C, C.en() and mt.en or mt.zh, on, function() C.pickMountain(mt.id) end),
            W.Text { text = f ~= "" and f or C.T("还没滑过"), face = F.ui4, px = 13, ls = 0.04, color = S.SUN, shadow = false },
        } }
    end
    kids[#kids + 1] = UI.Panel { gap = 14, children = rows }
    kids[#kids + 1] = note(C, "点一座山就换过去。每座山记着你在那儿的最好成绩，存在这台设备上。")
    return kids
end

-- ---------------------------------------------------------------- the column on the left
local function navWord(C, zh, o)
    local mf = C.M.mf
    local en = C.en()
    local px = mf * (o.k or 1)
    if en then px = mf * (o.k == 0.78 and 0.86 or 1.08) end
    local face = o.face or S.song(o.w or 300)
    local col = o.color or S.DIM
    local lab = W.Text { text = C.T(zh), face = face, px = px, ls = en and 0.04 or 0.32, lh = 1.35, color = col, shadow = false }
    local b
    b = UI.Panel { alignSelf = "flex-start", paddingVertical = C.L.desk and 2 or 6, pointerEvents = "auto", children = { lab },
        onClick = function() o.onClick() end,
        onPointerEnter = function() lab:SetStyle({ fontColor = o.hover or S.SNOW }) end,
        onPointerLeave = function() lab:SetStyle({ fontColor = col }) end,
    }
    return b
end

local function buildNav(C)
    local R, L, M = C.R, C.L, C.M
    local run = C.state == "run"
    local en = C.en()
    local kids = {}
    -- 返回
    local bl = W.Text { text = C.T("返回"), face = F.ui5, px = 14, ls = en and 0.06 or 0.2, shadow = false }
    local bi = W.Icon { icon = Icons.back, size = 20, color = S.SNOW, stroke = 1.8 }
    kids[#kids + 1] = UI.Panel { flexDirection = "row", alignItems = "center", gap = 4, alignSelf = "flex-start", minHeight = 44,
        marginLeft = -12, paddingLeft = 6, paddingRight = 14, pointerEvents = "auto", children = { bi, bl },
        onClick = function() C.menu(false) end }
    kids[#kids + 1] = W.Text { text = C.T(run and "PAUSED · 暂停" or "MENU · 菜单"), face = F.lat5, px = S.cv(10, 1.5, 12), ls = 0.42,
        color = S.DIM, shadow = false, marginBottom = M.mg * 0.6 }
    kids[#kids + 1] = navWord(C, run and "继续滑" or "自由滑", { w = 500, k = 1.08, color = S.SUN, hover = { 255, 226, 181, 255 },
        onClick = function() if C.state == "title" then C.go() else C.menu(false) end end })
    -- (挑战 in the menu only in a run, as the original's #m-chal (92_rings.js: UI.state === 'run'); on the title page
    -- it is the big button beside 自由滑)
    if C.hooks.challenge and run then
        kids[#kids + 1] = navWord(C, "挑战", { onClick = function() C.menu(false); C.hooks.challenge() end })
    end
    kids[#kids + 1] = navWord(C, "拍照", { color = S.SNOW, onClick = function()
        if C.hooks.photo then
            -- (the photo mode draws its own interface and skips ui/App.frame: the menu's blur stops meanwhile)
            if C.hooks.photo() then Backdrop.frame(false) end
        else C.menu(false) end end })
    if run then kids[#kids + 1] = navWord(C, "回到山顶", { k = 0.78, onClick = function() C.toTop() end }) end
    kids[#kids + 1] = UI.Panel { width = "62%", height = 1, backgroundColor = S.HAIR, marginVertical = M.mg * 0.4, flexShrink = 0 }
    -- the small tile row: 设置 (on while 设置 or one of its pages is open)
    local on = true          -- (scheme B: the pane always shows 设置 or one of its pages)
    local tl = W.Text { text = C.T("设置"), face = F.ui4, px = 13, ls = en and 0.06 or 0.2, trail = true, color = on and S.SUN or S.DIM, shadow = false }
    kids[#kids + 1] = UI.Panel { flexDirection = "row", flexWrap = "wrap", gap = 8, marginTop = M.mg * 0.6, children = {
        UI.Panel { height = 40, paddingHorizontal = L.desk and 16 or 14, borderRadius = 10, borderWidth = 1, borderAlign = "inside",
            borderColor = on and S.SUN or S.HAIR, justifyContent = "center", alignItems = "center", pointerEvents = "auto",
            children = { tl }, onClick = function() Menu.show(C, "opt") end },
    } }
    -- (from the top: the CSS centres the column with `nav > :first-child { margin-top: auto }`, but menu scheme B
    -- leaves the hidden 视角 button first (19_ui.js layoutB), so that margin never applies and the column starts at
    -- the top padding, --gt)
    R.nav = UI.Panel { position = "absolute", left = 0, top = 0, bottom = 0, width = M.navW,
        paddingTop = L.gt, paddingBottom = L.gb, paddingLeft = L.col, justifyContent = "flex-start", gap = M.mg,
        pointerEvents = "box-none", children = kids }
    return R.nav
end

-- ---------------------------------------------------------------- build / refresh
--- Make the menu's frame (C.R.menu), its column and its current page.
---@param C table
function Menu.build(C)
    local R, L = C.R, C.L
    local desk = L.desk
    C.M = {
        mf = desk and S.cv(16, 2.75, 23) or 16,
        mg = desk and S.cv(5, 1.3, 12) or 4,
        -- (the CSS width of `#menu nav` is its content box: the left padding (--col) comes on top of it, and the
        -- pane starts after both; Yoga's width includes the padding)
        navW = (desk and S.cw(168, 0.22, 270) or 168) + L.col,
    }
    local M = C.M
    -- the picture behind, blurred (the scrim's backdrop-filter: blur(6px)); the page's shade, which the original's
    -- backdrop blurs along with the picture, is laid over it again (a smooth gradient: blurred, it is itself)
    R.backdrop = Backdrop.Widget { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "none",
        over = function(nvg)
            local Rn = C.R
            local ma = (Rn.menu and Rn.menu.props.opacity) or 1
            for _, w in ipairs({ Rn.shade, Rn.shadeLeft }) do
                local o = w and w.props.visibility ~= "hidden" and (w.props.opacity or 1) * ma or 0
                if o > 0.001 then
                    nvgSave(nvg)
                    nvgGlobalAlpha(nvg, o)
                    w:Render(nvg)
                    nvgRestore(nvg)
                end
            end
        end }
    -- (a tap on the shaded picture closes the menu, as the original's scrim)
    R.scrim = W.Grad { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, dir = "h", pointerEvents = "auto",
        stops = { { 0, S.ink(0.78) }, { 0.34, S.ink(0.52) }, { 0.70, S.ink(0.30) }, { 1, S.ink(0.22) } },
        onClick = function() C.menu(false) end }
    local padL = desk and S.cw(24, 0.06, 110) or 40
    R.paneBody = UI.Panel { minHeight = L.h - L.gt - L.gb, justifyContent = "center", gap = S.cv(10, 2, 16), maxWidth = 760,
        pointerEvents = "box-none", children = {} }
    R.pane = UI.ScrollView { position = "absolute", left = M.navW, top = 0, right = 0, bottom = 0,
        paddingTop = L.gt, paddingBottom = L.gb, paddingLeft = padL, paddingRight = L.gr, showScrollbar = false,
        pointerEvents = "box-none", children = { R.paneBody } }
    R.menu = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "none", opacity = 0,
        children = { R.backdrop, R.scrim, buildNav(C), R.pane } }
    Menu.refresh(C)
end

--- Rebuild the page shown (and the column's words) from the state.
---@param C table
function Menu.refresh(C)
    local R = C.R
    if not R.paneBody then return end
    -- the column (its first lines change with the state: 继续滑 / 自由滑, 回到山顶)
    local oldNav = R.nav
    local nav = buildNav(C)
    R.menu:RemoveChild(oldNav); oldNav:Destroy()
    R.menu:InsertChild(nav, 3)          -- (backdrop, scrim, nav, pane)
    R.paneBody:ClearChildren()
    local kids
    if C.sec == "keys" then kids = pageKeys(C)
    elseif C.sec == "mt" then kids = pageMt(C)
    else kids = pageOpt(C) end
    for _, k in ipairs(kids) do R.paneBody:AddChild(k) end
    if R.pane.SetScroll then pcall(R.pane.SetScroll, R.pane, 0, 0) end
end

--- Open a page of the menu ('opt' | 'keys' | 'mt').
---@param C table
---@param sec string
function Menu.show(C, sec)
    if sec ~= "keys" and sec ~= "mt" then sec = "opt" end
    C.sec = sec
    if C.R.paneBody then Menu.refresh(C) end
end

--- Once a frame while the menu is up.
function Menu.frame(C, dt) end

return Menu
