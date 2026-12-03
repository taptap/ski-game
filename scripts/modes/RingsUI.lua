-- What the ring challenge puts on the screen, in the game's own look (urhox-libs/UI through ui/Style.lua): port of
-- the DOM parts of Cold Smoke src/92_rings.js — #rline (L718-L770: the clock at the top with the bonus taken off,
-- the rings line under it, the red "+1.5" of a missed ring, a station's split, the 3·2·1·出发 count-down, the finish
-- banner, the result card sliding in from the right), #rpick (L1007-L1081: the 挑战 panel over the title: the two
-- lines with this device's best, the level, the rules, 开始挑战), #tease (L1110-L1147: "my best" on the title) and
-- the keys (Backspace restarts, Enter / Esc on the card, Enter / Esc in the panel).
--
-- Installed by modes/Rings.lua (Rings.init): it sets Rings.view and hangs on ui/App.lua's context without editing
-- it: C.rebuild (our layers are put back into every rebuilt tree, right above the HUD; the route card's overlay on
-- top), C.go (出发 is free skiing unless the run being started is a challenge), C.menu (Esc closes the panel /
-- the card first) and ui/Menu.lua's Menu.refresh (the pause menu's extra lines: 上一场回放, 路线卡, and 挑战 read
-- as 重来这条线 during a line).
--
-- Sizes are the original's CSS pixels (one base pixel of the UI with UI.Scale.DPR); colours from template.html.

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local A = require("ui.Anim")
local W = require("ui.Widgets")
local Icons = require("ui.Icons")
local I18N = require("ui.I18N")

local F = S.F
local max, min, floor = math.max, math.min, math.floor

local V = {}
local RG = nil
local C = nil             -- ui/App.lua's context

local CORAL = { 255, 157, 140, 255 }        -- #ff9d8c
local WORST = { 255, 196, 184, 255 }        -- #ffc4b8
local GLASS = S.ink(0.52)

-- what is showing, kept so a rebuild (size or language) puts it back
local st = {
    show = false, tm = "", fin = false, sub = "", card = nil, cardOn = false, pick = false,
    flash = {},           -- k -> seconds left (pop, spl, cd, ban)
    pop = "", spl = nil, cd = nil, ban = nil, replay = false, bare = false,
}
local R = {}              -- the widgets of the current tree
local builders = {}       -- others' extra layers: fn(layerRoot) after each build (route card dock)
local lastT = nil

local function T(s) return I18N.t(s) end
local function en() return I18N.en() end
local function tx(zh, e) return en() and e or zh end

-- ---------------------------------------------------------------- small pieces
local function txt(o) return W.Text(o) end
-- (no face here has the ⏎ glyph (U+23CE): it is drawn)
local ENTER_ICON = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M15.5 4.5v6H5", "M8.5 7L5 10.5L8.5 14" } }
local function kbd(k)
    if k == "⏎" then return W.Icon { icon = ENTER_ICON, size = 12, color = S.snow(0.6), marginLeft = 6 } end
    return txt { text = k, face = F.lat4, px = 12 * 0.85, ls = 0.04, color = S.snow(0.6), shadow = false, marginLeft = 6 }
end

-- a glass button of the card / panel: { label, key, primary, onClick, h, px, ls, face, grow }
local function button(o)
    local prim = o.primary
    local px = o.px or 12
    local ls = o.ls or 0.14
    local face = o.face or (prim and S.song(500) or F.ui4)
    local col = prim and S.SUN or S.DIM
    local lab = txt { text = o.label, face = face, px = px, ls = ls, color = col, shadow = false, trail = prim }
    local kids = { lab }
    if o.key then kids[#kids + 1] = kbd(o.key) end
    local bg = prim and S.sun(0.08) or S.ink(0.25)
    local bc = prim and S.SUN or S.HAIR
    local b
    b = UI.Panel {
        flexDirection = "row", height = o.h or 38, borderRadius = o.r or 12, paddingHorizontal = o.padH or 10,
        backgroundColor = bg, borderWidth = 1, borderColor = bc, borderAlign = "inside",
        justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        flexGrow = o.grow or 1, flexShrink = 0, flexBasis = o.basis or "auto", width = o.width,
        children = kids,
        onClick = function() if o.onClick then o.onClick() end end,
        onPointerEnter = function()
            lab:SetStyle({ fontColor = prim and { 255, 226, 181, 255 } or S.SNOW })
            b:SetStyle({ borderColor = prim and { 255, 226, 181, 255 } or S.snow(0.5) })
        end,
        onPointerLeave = function() lab:SetStyle({ fontColor = col }); b:SetStyle({ borderColor = bc }) end,
    }
    return b
end

local function glass(o)
    o.backgroundColor = o.backgroundColor or GLASS
    o.borderRadius = o.borderRadius or 12
    o.borderWidth = 1; o.borderColor = o.borderColor or S.HAIR; o.borderAlign = "inside"
    return UI.Panel(o)
end

-- ---------------------------------------------------------------- the result card (L855-L866)
local function figures(items, L)
    local cols = {}
    for _, it in ipairs(items) do
        cols[#cols + 1] = UI.Panel { pointerEvents = "none", children = {
            txt { text = it[1], face = F.lat3, px = L.short and 16 or S.cv(16, 3.2, 20), lh = 1.0, color = it[3] and S.SUN or S.SNOW, shadow = false },
            txt { text = it[2], face = F.lat5, px = 10, ls = 0.3, color = S.DIM, shadow = false, marginTop = 6 },
        } }
    end
    return UI.Panel { flexDirection = "row", gap = S.cv(14, 3, 24), marginTop = L.short and 8 or 14, pointerEvents = "none", children = cols }
end

local function buildCard(L)
    local d = st.card
    local cardW = min(330, L.w * 0.44)
    local kids = {}
    if d then
        kids[#kids + 1] = UI.Panel { flexDirection = "row", alignItems = "baseline", pointerEvents = "none", children = {
            txt { text = d.line, face = S.song(500), px = 12, ls = 0.24, color = S.SNOW, shadow = false, marginRight = 12 * 0.6 },
            txt { text = d.diff, face = F.lat5, px = 10, ls = 0.4, color = S.DIM, shadow = false },
        } }
        kids[#kids + 1] = txt { text = d.score, face = F.lat3, px = L.short and S.cv(28, 6, 36) or S.cv(34, 7, 46), lh = 1.0, shadow = false, marginTop = L.short and 6 or 10 }
        kids[#kids + 1] = UI.Panel { width = 26, height = 1, backgroundColor = S.SUN, marginTop = L.short and 8 or 12, marginBottom = L.short and 6 or 10 }
        kids[#kids + 1] = txt { text = d.dl, face = F.ui4, px = 12, ls = 0.12, color = d.isNew and S.SUN or CORAL, shadow = false, wrap = true }
        kids[#kids + 1] = figures(d.figs, L)
        -- the stations: this run against the best before it
        local rowPad = L.short and 2 or 4
        local fpx = L.short and 11 or 12
        local function cell(t, o)
            o = o or {}
            return txt { text = t, face = o.face or F.lat4, px = o.px or fpx, ls = o.ls or 0, color = o.color or S.SNOW, shadow = false,
                textAlign = o.left and "left" or "right", flexGrow = o.grow or 0, flexShrink = 0, width = o.w }
        end
        local trs = {}
        local wN, wT, wB, wD = nil, 58, 66, 50
        trs[#trs + 1] = UI.Panel { flexDirection = "row", paddingVertical = rowPad, children = {
            cell(tx("分站", "Stage"), { face = F.lat5, px = 10, ls = 0.24, color = S.FAINT, left = true, grow = 1 }),
            cell(tx("本局", "This run"), { face = F.lat5, px = 10, ls = 0.24, color = S.FAINT, w = wT }),
            cell(tx("之前最好", "Best before"), { face = F.lat5, px = 10, ls = 0.24, color = S.FAINT, w = wB }),
            cell("", { w = wD }),
        } }
        for i, r in ipairs(d.rows) do
            local worst = i == d.worst
            local base = worst and WORST or S.SNOW
            local dfCol = (r.df == nil or math.abs(r.df) < 0.005) and base or (r.df < 0 and S.SUN or CORAL)
            trs[#trs + 1] = UI.Panel { flexDirection = "row", paddingVertical = rowPad, borderTopWidth = 1, borderColor = S.snow(0.08), children = {
                cell(RG.TN(r.n), { face = S.song(300), ls = 0.1, color = base, left = true, grow = 1, w = wN }),
                cell(RG.fmt(r.d), { color = base, w = wT }),
                cell(r.b ~= nil and RG.fmt(r.b) or "—", { color = base, w = wB }),
                cell(r.df ~= nil and RG.sgn(r.df) or "", { color = dfCol, w = wD }),
            } }
        end
        kids[#kids + 1] = UI.Panel { marginTop = L.short and 8 or 14, pointerEvents = "none", children = trs }
        if d.tip ~= "" then
            kids[#kids + 1] = txt { text = d.tip, face = F.ui4, px = 11, ls = 0.1, lh = 1.7, color = S.DIM, shadow = false, wrap = true, marginTop = 10 }
        end
        kids[#kids + 1] = figures({ { d.best, tx("个人最好", "Your best") } }, L)
    end
    -- the buttons, pinned to the card's foot: 再来一局 on a row of its own, the rest on the next
    local btns = {}
    local bh = L.short and 32 or 38
    btns[#btns + 1] = button { label = tx("再来一局", "Again"), key = "⏎", primary = true, h = bh, basis = "100%", width = "100%",
        onClick = function() RG.lineRestart() end }
    if d and d.harder then btns[#btns + 1] = button { label = tx("增加难度", "Harder"), h = bh, onClick = function() RG.lineHarder() end } end
    for _, cb in ipairs(RG.cardButtons) do
        btns[#btns + 1] = button { label = T(cb.label), key = cb.key, h = bh, onClick = function() if cb.on then cb.on() end end }
    end
    btns[#btns + 1] = button { label = tx("继续滑", "Ski on"), key = "Esc", h = bh, onClick = function() RG.lineFree() end }
    local scroll = UI.ScrollView { flexShrink = 1, flexGrow = 0, minHeight = 0, showScrollbar = false, pointerEvents = "auto",
        children = { UI.Panel { pointerEvents = "box-none", children = kids } } }
    local bt = UI.Panel { flexDirection = "row", flexWrap = "wrap", gap = L.short and 6 or 8, marginTop = 16, flexShrink = 0, children = btns }
    local pad = 18
    local card = glass { width = cardW + 40, maxHeight = L.h - L.gt - L.gb, paddingTop = pad, paddingBottom = pad,
        paddingLeft = 20, paddingRight = 20, pointerEvents = "auto", children = { scroll, bt } }
    -- (top: 50% with translateY(-50%): a column centred between the margins)
    local wrap = UI.Panel { position = "absolute", right = L.gr, top = L.gt, bottom = L.gb, justifyContent = "center",
        pointerEvents = "box-none", children = { card } }
    return wrap
end

-- ---------------------------------------------------------------- the 挑战 panel (L1007-L1081)
local function buildPick(L)
    local df = RG.diffKey()
    local sel = RG.pkSel or "a"
    local actW = S.cv(300, 50, 420)
    local pkl = L.col + max(S.cw(200, 0.24, 300), actW + 24)
    local pw = min(320, L.w - pkl - L.gr - 56)
    if pw < 240 then pkl = max(L.gl, (L.w - 320) / 2); pw = min(320, L.w - 2 * L.gl) end
    local kids = {}
    -- 返回
    kids[#kids + 1] = UI.Panel { flexDirection = "row", alignItems = "center", gap = 4, alignSelf = "flex-start", minHeight = 32,
        marginTop = -6, marginLeft = -10, marginBottom = 4, paddingLeft = 4, paddingRight = 10, pointerEvents = "auto",
        children = { W.Icon { icon = Icons.back, size = 16, color = S.DIM, stroke = 1.6 },
            txt { text = tx("返回", "Back"), face = F.ui4, px = 12, ls = 0.14, color = S.DIM, shadow = false } },
        onClick = function() V.pick(false) end }
    kids[#kids + 1] = txt { text = (en() and "Challenge · " or "挑战 · ") .. RG.mapLabel(), face = F.lat5, px = 10, ls = 0.4, color = S.DIM,
        shadow = false, marginBottom = L.short and 8 or 12 }
    local list = {}
    for _, p in ipairs(RG.PICK) do
        local id, n, t = p[1], p[2], p[3]
        local on = sel == id
        local best = RG.bestOf(id, df)
        local top = UI.Panel { flexDirection = "row", justifyContent = "space-between", alignItems = "baseline", pointerEvents = "none", children = {
            txt { text = T(n), face = S.song(500), px = 15, ls = 0.2, lh = 1.4, color = on and S.SUN or S.SNOW, shadow = false },
            best and txt { text = tx("最好 ", "Best ") .. RG.fmt(best), face = F.lat3, px = 13, ls = 0.02, color = S.DIM, shadow = false } or UI.Panel {},
        } }
        list[#list + 1] = UI.Panel {
            borderRadius = 10, paddingVertical = L.short and 6 or 9, paddingHorizontal = L.short and 10 or 12,
            backgroundColor = on and S.sun(0.08) or S.ink(0.25), borderWidth = 1, borderColor = on and S.SUN or S.HAIR, borderAlign = "inside",
            pointerEvents = "auto", children = { top, txt { text = T(t), face = F.ui4, px = 11, ls = 0.1, color = S.FAINT, shadow = false, marginTop = 2 } },
            onClick = function() RG.pkSel = id; V.rebuildPick() end,
        }
    end
    kids[#kids + 1] = UI.Panel { gap = L.short and 5 or 6, children = list }
    local drow = {}
    for _, k in ipairs({ "a", "b", "c" }) do
        local on = df == k
        drow[#drow + 1] = UI.Panel { flexGrow = 1, flexBasis = 0, height = L.short and 30 or 32, borderRadius = 10,
            backgroundColor = on and S.sun(0.08) or S.ink(0.25), borderWidth = 1, borderColor = on and S.SUN or S.HAIR, borderAlign = "inside",
            justifyContent = "center", alignItems = "center", pointerEvents = "auto",
            children = { txt { text = T(RG.DNAME[k]), face = F.ui4, px = 12, ls = 0.2, trail = true, color = on and S.SUN or S.DIM, shadow = false } },
            onClick = function() RG.setDiff(k); V.rebuildPick() end }
    end
    kids[#kids + 1] = UI.Panel { flexDirection = "row", gap = 6, marginTop = L.short and 8 or 10, children = drow }
    local hint = en() and ("Each ring passed takes " .. RG.BON[df] .. " s off · counts down 3, 2, 1 · Backspace to restart")
        or ("每穿过一个圈减 " .. RG.BON[df] .. " 秒 · 开始后倒数 3、2、1 · 途中 Backspace 重来")
    kids[#kids + 1] = txt { text = hint, face = F.ui4, px = 11, ls = 0.1, lh = L.short and 1.55 or 1.7, color = S.DIM, shadow = false, wrap = true,
        marginTop = L.short and 8 or 12 }
    local go = UI.Panel { height = L.short and 36 or 40, borderRadius = 12, marginTop = L.short and 10 or 14,
        backgroundColor = S.sun(0.08), borderWidth = 1, borderColor = S.SUN, borderAlign = "inside", flexShrink = 0,
        justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = { txt { text = tx("开始挑战", "Start"), face = S.song(500), px = 15, ls = en() and 0.2 or 0.5, trail = true, color = S.SUN, shadow = false } },
        onClick = function() RG.chalGo(RG.pkSel) end }
    local panel = glass { width = pw, maxHeight = L.h - L.gt - L.gb, paddingTop = L.short and 12 or 18, paddingBottom = L.short and 12 or 16,
        paddingLeft = L.short and 14 or 18, paddingRight = L.short and 14 or 18, pointerEvents = "auto",
        children = { UI.ScrollView { flexShrink = 1, minHeight = 0, showScrollbar = false, children = { UI.Panel { children = kids } } }, go } }
    local scrim = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, backgroundColor = S.ink(0.5), pointerEvents = "auto",
        onClick = function() V.pick(false) end }
    local col = UI.Panel { position = "absolute", left = pkl, top = L.gt, bottom = L.gb, justifyContent = "center", pointerEvents = "box-none",
        children = { panel } }
    return UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none", children = { scrim, col } }
end

-- ---------------------------------------------------------------- the title's card of this device's bests (L1124-L1147)
local function buildTease(L)
    local df = RG.diffKey()
    local items = {}
    for _, p in ipairs(RG.PICK) do
        local b = RG.bestOf(p[1], df)
        if b then items[#items + 1] = { T(p[2]), RG.fmt(b) } end
    end
    if #items == 0 then return nil end
    local rows = {}
    for _, it in ipairs(items) do
        rows[#rows + 1] = UI.Panel { flexDirection = "row", alignItems = "baseline", gap = 8, paddingVertical = L.short and 2 or 3, paddingHorizontal = 6,
            pointerEvents = "none", children = {
                UI.Panel { width = 13 * 1.6 },
                txt { text = it[1], face = S.song(500), px = 13, ls = 0.05, color = S.SNOW, shadow = false, flexGrow = 1 },
                txt { text = it[2], face = F.lat4, px = 13, ls = 0.02, color = S.SNOW, shadow = false },
            } }
    end
    local w = S.cw(200, 0.24, 270)
    local card = UI.Panel { position = "absolute", right = L.gr + 4, top = L.gt + (L.short and 46 or 52), width = w,
        paddingTop = L.short and 9 or 12, paddingBottom = L.short and 8 or 10, paddingLeft = L.short and 12 or 14, paddingRight = L.short and 12 or 14,
        borderRadius = 14, backgroundColor = { 7, 11, 18, 153 }, borderWidth = 1, borderColor = S.HAIR, borderAlign = "inside",
        pointerEvents = "auto", opacity = 0, translateY = 6,
        children = {
            txt { text = tx("我的最好 · ", "My best · ") .. RG.mapLabel() .. " · " .. T(RG.DNAME[df]), face = F.ui5, px = 11, ls = 0.22, color = S.DIM, shadow = false, marginBottom = 6, maxLines = 1 },
            UI.Panel { pointerEvents = "none", children = rows },
            txt { text = tx("去挑战 ›", "Challenge ›"), face = F.ui4, px = 12, ls = 0.14, color = S.SUN, shadow = false, textAlign = "right", marginTop = 6, alignSelf = "flex-end" },
        },
        onClick = function() V.pick(true) end,
    }
    return card
end

-- ---------------------------------------------------------------- building our layers into the UI's tree
local function centred(top, child)
    return UI.Panel { position = "absolute", left = 0, right = 0, top = top, alignItems = "center", pointerEvents = "none", children = { child } }
end

local function build()
    if not C or not C.R or not C.R.hud then return end
    local L = C.L
    local root = UI.GetRoot()
    if not root then return end
    R = {}
    local gt = L.gt
    -- #rline
    R.tm = txt { text = st.tm, face = F.lat3, px = S.cv(26, 6.4, 42), ls = 0.02, lh = 1.0, color = st.fin and S.SUN or S.SNOW }
    R.tmBox = centred(gt, R.tm)
    R.sub = txt { text = st.sub, face = F.ui5, px = 11, ls = 0.3, trail = true, color = S.DIM, maxLines = 1 }
    R.subBox = centred(gt + S.cv(34, 7.6, 50), R.sub)
    R.pop = txt { text = st.pop, face = F.lat4, px = S.cv(16, 3.4, 22), color = CORAL, position = "absolute",
        left = L.w / 2 + S.cv(62, 12, 90), top = gt, opacity = 0 }
    R.splK = txt { text = "", face = S.song(300), px = 12, ls = 0.2, color = S.snow(0.82) }
    R.splT = txt { text = "", face = F.lat4, px = 12, ls = 0.1, marginLeft = 12 }
    R.splD = txt { text = "", face = F.lat4, px = 12, ls = 0.1, marginLeft = 12 }
    R.spl = UI.Panel { position = "absolute", left = 0, right = 0, top = gt + S.cv(56, 11, 74), flexDirection = "row", justifyContent = "center",
        alignItems = "baseline", pointerEvents = "none", opacity = 0, children = { R.splK, R.splT, R.splD } }
    local cdPx = S.cv(72, 20, 132)
    R.cd = txt { text = "", face = F.lat3, px = cdPx, lh = 1.0 }
    R.cdBox = UI.Panel { position = "absolute", left = 0, right = 0, top = L.h * 0.38 - cdPx * 0.5, alignItems = "center", pointerEvents = "none",
        opacity = 0, children = { R.cd } }
    local banPx = S.cv(46, 12, 84)
    R.banB = txt { text = "", face = F.lat3, px = banPx, lh = 1.0 }
    R.banI = txt { text = "", face = S.song(300), px = S.cv(13, 3.4, 16), ls = en() and 0.1 or 0.34, trail = true }
    R.ban = UI.Panel { position = "absolute", left = 0, right = 0, top = L.h * 0.34 - banPx * 0.9, alignItems = "center", pointerEvents = "none",
        opacity = 0, children = { R.banB, UI.Panel { width = 26, height = 1, backgroundColor = S.SUN, marginTop = 14, marginBottom = 12 }, R.banI } }
    R.card = buildCard(L)
    R.rl = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none",
        children = { R.tmBox, R.subBox, R.pop, R.spl, R.cdBox, R.ban, R.card } }
    -- the panel, the tease
    R.pick = buildPick(L)
    R.tease = buildTease(L)
    R.modes = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none",
        children = { R.rl } }
    if R.tease then R.modes:AddChild(R.tease) end
    R.modes:AddChild(R.pick)
    -- right above the HUD (under the bar, the menu and the toast)
    local idx = nil
    for i, ch in ipairs(root:GetChildren()) do if ch == C.R.hud then idx = i end end
    root:InsertChild(R.modes, (idx or #root:GetChildren()) + 1)
    -- the state as it stands
    A.set(R.rl, { opacity = st.show and 1 or 0 })
    A.set(R.card, { translateX = st.cardOn and 0 or (min(330, L.w * 0.44) + 40 + L.gr + 20) })
    R.card.props.pointerEvents = st.cardOn and "box-none" or "none"
    A.set(R.pick, { opacity = st.pick and 1 or 0 })
    R.pick.props.pointerEvents = st.pick and "box-none" or "none"
    if st.fin then A.set(R.tmBox, { scale = 1.12 }) end
    if R.tease then A.set(R.tease, { opacity = 0, translateY = 6 }); R.teaseOn = false end
    V.applyReplay()
    for _, fn in ipairs(builders) do pcall(fn, R.modes, C.L) end
end

--- Others' layers to rebuild with ours: fn(parent, L) (the route card's dock beside the result card).
function V.onBuild(fn) builders[#builders + 1] = fn end
--- Our layer (parent of the route card's dock).
function V.layer() return R.modes end

-- ---------------------------------------------------------------- the view interface Rings.lua writes through
function V.show(on)
    on = on and true or false
    if st.show == on then return end
    st.show = on
    if R.rl then A.to(R.rl, { opacity = on and 1 or 0 }, 0.2, A.EASE) end
end
function V.setTm(t, fin)
    if st.tm ~= t and R.tm then R.tm:SetText(t) end
    st.tm = t
    if (fin and true or false) ~= st.fin then
        st.fin = fin and true or false
        if R.tm then R.tm:SetStyle({ fontColor = st.fin and S.SUN or S.SNOW }) end
        if R.tmBox then A.to(R.tmBox, { scale = st.fin and 1.12 or 1 }, 0.5, A.OUT) end
    end
end
function V.setSub(t)
    if st.sub ~= t and R.sub then R.sub:SetText(t) end
    st.sub = t
end
local function flashOn(w, k, dur, fade)
    st.flash[k] = dur
    if w then A.to(w, { opacity = 1 }, fade or 0.25, A.EASE) end
end
function V.miss(t)
    st.pop = t
    if R.pop then R.pop:SetText(t); A.set(R.pop, { translateY = 0 }); A.to(R.pop, { translateY = -6 }, 0.9, A.OUT) end
    flashOn(R.pop, "pop", 0.9, 0.25)
end
function V.split(name, t, d, good)
    if R.splK then
        R.splK:SetText(name); R.splT:SetText(t)
        R.splD:SetText(d or ""); R.splD:SetStyle({ fontColor = good and S.SUN or CORAL })
    end
    flashOn(R.spl, "spl", 2.2, 0.45)
end
function V.count(t, word)
    if R.cd then
        R.cd:SetText(t)
        if word then W.restyle(R.cd, { face = S.song(500), px = S.cv(40, 11, 72), ls = en() and 0.2 or 0.6, color = S.SUN })
        else W.restyle(R.cd, { face = F.lat3, px = S.cv(72, 20, 132), ls = 0, color = S.SNOW }) end
        A.to(R.cdBox, { opacity = 1 }, 0.15, A.EASE)
    end
    st.flash.cd = word and 0.7 or 1e9
end
function V.banner(b, i)
    if R.banB then R.banB:SetText(b); R.banI:SetText(i) end
    flashOn(R.ban, "ban", 1.4, 0.5)
end
function V.clearFlashes()
    for k in pairs(st.flash) do st.flash[k] = 0 end
end
function V.hideAll()
    V.clearFlashes()
    V.cardShow(false)
    V.setTm(st.tm, false)
end
function V.card(d)
    st.card = d
    if C and C.R and R.card and R.rl then
        local old = R.card
        R.card = buildCard(C.L)
        R.rl:RemoveChild(old); old:Destroy()
        R.rl:AddChild(R.card)
        A.set(R.card, { translateX = min(330, C.L.w * 0.44) + 40 + C.L.gr + 20 })
        R.card.props.pointerEvents = "none"
        for _, fn in ipairs(builders) do pcall(fn, R.modes, C.L) end
    end
    st.cardOn = false
end
function V.cardShow(on)
    on = on and true or false
    if on and not st.card then on = false end
    if st.cardOn == on then return end
    st.cardOn = on
    if R.card and C and C.L then
        A.to(R.card, { translateX = on and 0 or (min(330, C.L.w * 0.44) + 40 + C.L.gr + 20) }, 0.6, A.OUT)
        R.card.props.pointerEvents = on and "box-none" or "none"
    end
    -- (on a phone the card sat over the speed, the run's name and the clock: they step out while it is there)
    if C and C.R and C.R.hud then A.to(C.R.hud, { opacity = (on or st.replay) and 0 or 1 }, 0.3, A.EASE) end
    if R.tmBox then A.to(R.tmBox, { opacity = on and 0 or 1 }, 0.3, A.EASE); A.to(R.subBox, { opacity = on and 0 or 1 }, 0.3, A.EASE) end
    if V.onCard then pcall(V.onCard, on) end
end
function V.cardIsOn() return st.cardOn end

--- The replay (modes/Replay.lua): the card and the count-down hidden; bare: our whole layer hidden.
function V.replayMode(on, bare)
    st.replay = on and true or false
    st.bare = bare and true or false
    V.applyReplay()
end
function V.applyReplay()
    if not R.rl then return end
    R.card.props.visibility = st.replay and "hidden" or nil
    R.cdBox.props.visibility = st.replay and "hidden" or nil
    R.modes.props.visibility = st.bare and "hidden" or nil
    if st.replay and C and C.R and C.R.hud then A.set(C.R.hud, { opacity = 0 }) end
    -- (#app.replay #bar: the capsule steps out while the replay has the screen)
    if C and C.R and C.R.bar then
        C.R.bar.props.visibility = st.replay and "hidden" or nil
        C.R.bar.props.pointerEvents = st.replay and "none" or "box-none"
    end
end

-- the 挑战 panel
-- TODO(port): the 小红书 board column, the tease card's day board and the result card's 全部最好 / 排名 need Rank
-- (19b_rank.js, not ported: 06 §5 D7); without boards the original shows none of them either
function V.pick(on)
    on = on and true or false
    if on and not (C and C.state == "title" and not C.open) then return end
    if RG.pkOpen == on then return end
    RG.pkOpen = on
    st.pick = on
    if on then
        if not RG.pkSel then RG.pkSel = RG.lineWant or "a" end
        V.rebuildPick()
    end
    if R.pick then
        A.to(R.pick, { opacity = on and 1 or 0 }, on and 0.35 or 0.25, A.EASE)
        R.pick.props.pointerEvents = on and "box-none" or "none"
    end
    -- (the title's foot lines run under the panel: they step aside while it is up)
    if C and C.R and C.R.how then A.set(C.R.how, { opacity = on and 0 or 1 }) end
    if R.tease then A.to(R.tease, { opacity = (not on and R.teaseOn) and 1 or 0 }, 0.3, A.EASE) end
end
function V.rebuildPick()
    if not (R.modes and R.pick and C) then return end
    local old = R.pick
    R.pick = buildPick(C.L)
    R.modes:RemoveChild(old); old:Destroy()
    R.modes:AddChild(R.pick)
    A.set(R.pick, { opacity = st.pick and 1 or 0 })
    R.pick.props.pointerEvents = st.pick and "box-none" or "none"
    -- (the level picked changes the bests shown on the title too)
    if R.tease then R.modes:RemoveChild(R.tease); R.tease:Destroy() end
    R.tease = buildTease(C.L)
    if R.tease then
        R.modes:InsertChild(R.tease, 2)
        A.set(R.tease, { opacity = (R.teaseOn and not st.pick) and 1 or 0, translateY = R.teaseOn and 0 or 6 })
    end
end

-- ---------------------------------------------------------------- once a frame (Rings.frame)
local function key(k) return input and input:GetKeyPress(k) end
function V.frame(Tn)
    local dt = lastT and math.max(0, math.min(0.1, Tn - lastT)) or 0
    lastT = Tn
    if not C then return end
    -- the flashes going out
    for k, left in pairs(st.flash) do
        if left < 1e8 then
            local n = left - dt
            st.flash[k] = n
            if n <= 0 and left > 0 then
                local w = (k == "pop" and R.pop) or (k == "spl" and R.spl) or (k == "cd" and R.cdBox) or (k == "ban" and R.ban)
                if w then A.to(w, { opacity = 0 }, k == "ban" and 0.5 or (k == "spl" and 0.45 or (k == "cd" and 0.15 or 0.25)), A.EASE) end
            end
        end
    end
    -- the title's card of bests: on the title page only, 2.2 s after it comes up
    local title = C.state == "title" and not C.open
    if R.tease then
        local want = title and not st.pick
        if want and not R.teaseOn then R.teaseOn = true; A.to(R.tease, { opacity = 1, translateY = 0 }, 1.0, A.OUT, 2.2)
        elseif not want and R.teaseOn then R.teaseOn = false; A.set(R.tease, { opacity = 0, translateY = 6 }) end
    end
    if st.pick and not title then V.pick(false) end
    -- keys (L1178-L1204): the panel's Enter / Esc are taken in the C.go / C.menu wrappers; here the line's own
    if C.state == "run" and not C.open and RG.line.id and not (RG.G and RG.G.mode == "replay") then
        if st.cardOn and (key(KEY_RETURN) or key(KEY_KP_ENTER)) then RG.lineRestart()
        elseif key(KEY_BACKSPACE) then RG.lineRestart() end
    end
end

-- ---------------------------------------------------------------- the pause menu's extra lines (L992-L1006, 93 L319-L328, 94 L645-L656)
local menuLines = {}      -- { zh, show(), on() }
--- Add a line to the pause menu under 拍照: zh word, show() -> bool, on().
function V.menuLine(zh, show, on) menuLines[#menuLines + 1] = { zh = zh, show = show, on = on } end

local function menuWord(zh, onClick)
    local mf = C.M and C.M.mf or 16
    local px = en() and mf * 1.08 or mf
    local lab = txt { text = T(zh), face = S.song(300), px = px, ls = en() and 0.04 or 0.32, lh = 1.35, color = S.DIM, shadow = false }
    return UI.Panel { alignSelf = "flex-start", paddingVertical = C.L.desk and 2 or 6, pointerEvents = "auto", children = { lab },
        onClick = function() onClick() end,
        onPointerEnter = function() lab:SetStyle({ fontColor = S.SNOW }) end,
        onPointerLeave = function() lab:SetStyle({ fontColor = S.DIM }) end }
end

local function patchMenu()
    local nav = C.R and C.R.nav
    if not nav then return end
    local kids = nav:GetChildren()
    -- find 拍照 (the line after 挑战); our lines go right under it
    local at = nil
    for i, ch in ipairs(kids) do
        local c1 = ch.GetChildren and ch:GetChildren()[1]
        if c1 and c1.props and c1.props.text == T("拍照") then at = i end
        if c1 and c1.props and c1.props.text == T("挑战") and C.state == "run" and RG.line.id and RG.line.st ~= "idle" and RG.line.st ~= "free" then
            c1:SetText(tx("重来这条线", "Restart this line"))
        end
    end
    if not at then return end
    for _, m in ipairs(menuLines) do
        local ok, sh = pcall(m.show)
        if ok and sh then
            at = at + 1
            nav:InsertChild(menuWord(m.zh, function() C.menu(false); m.on() end), at)
        end
    end
end

-- ---------------------------------------------------------------- install
---@param rings table modes/Rings.lua
function V.install(rings)
    RG = rings
    RG.G = require("core.Game")
    RG.view = V
    local ok, App = pcall(require, "ui.App")
    if not ok or not App or not App.C then return end
    C = App.C
    if C.__modes then return end
    C.__modes = true
    -- every rebuilt tree gets our layers back
    local rebuild0 = C.rebuild
    C.rebuild = function(...)
        local r = rebuild0(...)
        local ok2, e = pcall(build)
        if not ok2 then print("[RingsUI] build: " .. tostring(e)) end
        return r
    end
    -- 出发 is free skiing: the line is put away first, unless this run is the challenge's (L1170-L1177).
    -- Enter in the panel starts the challenge instead (L1178-L1182)
    local go0 = C.go
    C.go = function(...)
        if RG.pkOpen and C.state == "title" and (key(KEY_RETURN) or key(KEY_KP_ENTER)) then RG.chalGo(RG.pkSel); return end
        if not RG.chal then RG.syncLine(nil) end
        RG.chal = false
        V.pick(false)
        return go0(...)
    end
    -- Esc: the panel closes, the card gives the skis back (继续滑), the replay ends, before the menu opens
    local menu0 = C.menu
    C.menu = function(on, ...)
        local esc = key(KEY_ESCAPE)
        if esc and (on == true or on == nil) and not C.open then
            if RG.pkOpen then V.pick(false); return end
            if RG.escHook and RG.escHook() then return end
            if st.cardOn and C.state == "run" then RG.lineFree(); return end
        end
        if on == "keys" and RG.keysHook and RG.keysHook() then return end
        return menu0(on, ...)
    end
    -- the pause menu's lines
    local Menu = require("ui.Menu")
    local refresh0 = Menu.refresh
    Menu.refresh = function(c, ...)
        local r = refresh0(c, ...)
        pcall(patchMenu)
        return r
    end
    if C.R and C.R.hud then pcall(build) end
end

return V
