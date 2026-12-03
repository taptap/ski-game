-- What is on screen during a run (template.html #hud and its CSS; 19_ui.js U.frame, clockFrame, segCard, splitLine,
-- showHint, holdBtn, crossFrame, the steering line, the charge ring): the speed and its amber hairline, the drop, the
-- hour and the weather in the corner, the name of each run as it comes, how the last one went, the hints on how
-- to ski, the jump's charge ring at the foot of the picture (a keyboard) or round the jump button (a touch screen),
-- the touch buttons, the left thumb's cross and the steering finger's line. Also the small toast (#say).
--
-- Hud.build(C) makes the widgets; Hud.frame(C, dt) reads the game every frame (numbers ten times a second).

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local W = require("ui.Widgets")
local A = require("ui.Anim")
local Icons = require("ui.Icons")
local I18N = require("ui.I18N")
local DayCard = require("ui.DayCard")

local Hud = {}
local F = S.F
local Input_ = nil          -- core.Input (set in build)
local hintClock = 0.0      -- drives the hint's little pictures
local sqrt, floor, max, min, abs = math.sqrt, math.floor, math.max, math.min, math.abs

local SEG_EN = { bowl = "OPEN BOWL", steeps = "THE STEEPS", glade = "GLADE", rollers = "ROLLERS", gully = "GULLY",
    kickers = "KICKERS", powder = "DEEP POWDER", ridge = "RIDGE", moguls = "MOGULS", corridor = "FOREST LANE" }
local WX_NAME = { clear = "晴", light = "小雪", heavy = "大雪", aurora = "极光" }

local function sat(x) return x < 0 and 0 or (x > 1 and 1 or x) end

-- which part of the day (19_ui.js periodOf)
local function periodOf(m)
    m = ((m % 1440) + 1440) % 1440
    if m < 270 then return "夜晚" end
    if m < 420 then return "黎明" end
    if m < 690 then return "上午" end
    if m < 810 then return "中午" end
    if m < 960 then return "下午" end
    if m < 1020 then return "傍晚" end
    if m < 1230 then return "黄昏" end
    return "夜晚"
end
Hud.periodOf = periodOf

-- thousands with a comma (toLocaleString('en-US'))
local function thousands(n)
    local s = tostring(floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end
Hud.thousands = thousands

-- ---------------------------------------------------------------- custom drawings of the HUD

-- the hint's little pictures: a phone rocking like a wheel (tilt), a dot sliding along a line (drag)
---@class CsHintIcon : Widget
local HintIcon = UI.Widget:Extend("CsHintIcon")
function HintIcon:Init(props) props.pointerEvents = "none"; props.width = 44; props.height = 34; UI.Widget.Init(self, props) end
function HintIcon:Render(nvg)
    local l = self:GetAbsoluteLayout()
    local cx, cy = l.x + l.w / 2, l.y + l.h / 2
    local ph = (hintClock % 2.4) / 2.4
    local x = ph < 0.5 and ph * 2 or (1 - ph) * 2           -- 0 -> 1 -> 0
    local e = x * x * (3 - 2 * x)
    if self.props.kind == "tilt" then
        local wide = self.props.wide
        local w, h = wide and 28 or 17, wide and 17 or 28
        nvgSave(nvg)
        nvgTranslate(nvg, cx, cy)
        nvgRotate(nvg, (-19 + 38 * e) * math.pi / 180)
        nvgBeginPath(nvg); nvgRoundedRect(nvg, -w / 2 + 0.75, -h / 2 + 0.75, w - 1.5, h - 1.5, 4)
        nvgStrokeWidth(nvg, 1.5); nvgStrokeColor(nvg, nvgRGBA(244, 247, 251, 255)); nvgStroke(nvg)
        nvgRestore(nvg)
    elseif self.props.kind == "drag" then
        nvgBeginPath(nvg); nvgRect(nvg, l.x + 2, cy, l.w - 4, 1); nvgFillColor(nvg, nvgRGBA(244, 247, 251, 102)); nvgFill(nvg)
        nvgBeginPath(nvg); nvgCircle(nvg, cx - 15 + 30 * e, cy, 6.5); nvgFillColor(nvg, nvgRGBA(244, 247, 251, 255)); nvgFill(nvg)
    end
end

-- the left thumb's cross (#cross, 104 px; fore/aft on): a hairline plus and 前压 / 后压; carried to where the thumb came
-- down, the dot follows the thumb (the lock distance of core/Input), the arm and the word light amber
---@class CsCross : Widget
local Cross = UI.Widget:Extend("CsCross")
function Cross:Init(props) props.pointerEvents = "none"; UI.Widget.Init(self, props) end
function Cross:Render(nvg)
    local p = self.props
    local l = self:GetAbsoluteLayout()
    local ox, oy = l.x, l.y
    if p.held then ox, oy = p.hx - 52, p.hy - 52 end
    local cx, cy = ox + 52.5, oy + 52.5
    local function rect(x, y, w, h, r, g, b, a) nvgBeginPath(nvg); nvgRect(nvg, x, y, w, h); nvgFillColor(nvg, nvgRGBA(r, g, b, a)); nvgFill(nvg) end
    rect(ox + 14, oy + 52, 76, 1, 244, 247, 251, 89)
    rect(ox + 52, oy + 20, 1, 64, 244, 247, 251, 89)
    local px, py = p.px or 0, p.py or 0
    local len = sqrt(px * px + py * py)
    if p.held and len > 0.5 then
        nvgSave(nvg); nvgTranslate(nvg, cx, cy); nvgRotate(nvg, math.atan(py, px))
        rect(0, -0.5, len, 1, 255, 208, 138, 255)
        nvgRestore(nvg)
    end
    nvgBeginPath(nvg); nvgCircle(nvg, cx + px, cy + py, p.held and 5.25 or 3.5)
    if p.held then nvgFillColor(nvg, nvgRGBA(255, 208, 138, 255)) else nvgFillColor(nvg, nvgRGBA(244, 247, 251, 178)) end
    nvgFill(nvg)
    nvgFontFace(nvg, F.ui4); nvgFontSize(nvg, 11); nvgTextLetterSpacing(nvg, 1.1)
    nvgTextAlign(nvg, NVG_ALIGN_CENTER + NVG_ALIGN_TOP)
    local function word(txt, y, on)
        if on then nvgFillColor(nvg, nvgRGBA(255, 208, 138, 255)) else nvgFillColor(nvg, nvgRGBA(244, 247, 251, 178)) end
        nvgText(nvg, cx, y, txt)
    end
    word(p.up or "", oy, p.upOn)
    word(p.dn or "", oy + 104 - 14, p.dnOn)
end

-- the steering finger / mouse drag (#steer): a hairline from where it came down to the pointer, a tick each side where the
-- carve ends (0.72 of full lock), amber past it; with fore/aft the vertical line too
---@class CsSteer : Widget
local Steer = UI.Widget:Extend("CsSteer")
function Steer:Init(props) props.pointerEvents = "none"; props.k = 0; UI.Widget.Init(self, props) end
function Steer:Render(nvg)
    local p = self.props
    local a = p.opacity_ or 0
    if a <= 0.01 or not p.x0 then return end
    local x0, y0, dx, dy, c = p.x0, p.y0, p.dx or 0, p.dy or 0, p.c or 80
    local over = abs(dx) > c
    local function col(on) if on then return 255, 208, 138, floor(255 * a) end return 244, 247, 251, floor(158 * a) end
    local function rect(x, y, w, h, on) local r, g, b, aa = col(on); nvgBeginPath(nvg); nvgRect(nvg, x, y, w, h); nvgFillColor(nvg, nvgRGBA(r, g, b, aa)); nvgFill(nvg) end
    rect(min(x0, x0 + dx), y0 - 0.5, abs(dx), 1, over)
    if p.fa then rect(x0 - 0.5, min(y0, y0 + dy), 1, abs(dy), false) end
    rect(x0 - c, y0 - 7, 1, 14, over and dx < 0)
    rect(x0 + c, y0 - 7, 1, 14, over and dx >= 0)
    local r, g, b, aa = col(false)
    nvgBeginPath(nvg); nvgCircle(nvg, x0, y0, 2.5); nvgFillColor(nvg, nvgRGBA(r, g, b, aa)); nvgFill(nvg)
end

-- ---------------------------------------------------------------- build
local function abs0(props) props.position = "absolute"; return props end

-- a touch button under the right thumb (#pad button: a hairline ring smaller than the button; down = amber)
local function padButton(C, key, size, label, px, ls, icon)
    local R = C.R
    local inner = size - 18
    local disc = UI.Panel { position = "absolute", left = 9, top = 9, width = inner, height = inner, borderRadius = inner / 2,
        backgroundColor = S.ink(0.10), borderWidth = icon and 0 or 1, borderColor = S.snow(0.5), borderAlign = "inside", pointerEvents = "none",
        boxShadow = (not icon) and { { x = 0, y = 0, blur = 3, spread = 0, color = S.ink(0.35) } } or nil }
    if icon then disc.props.backgroundColor = { 0, 0, 0, 0 } end
    local content
    if icon then content = W.Icon { icon = icon, size = 20, color = S.snow(0.75) }
    else content = W.Text { text = C.T(label), face = F.ui4, px = px, ls = ls, color = S.snow(0.88), shadow = { offsetX = 0, offsetY = 0, blur = 3, color = S.ink(0.7) }, marginLeft = S.ls(ls, px) } end
    local ring
    if key == "jump" then
        ring = W.Ring { position = "absolute", left = 3, top = 3, width = size - 6, height = size - 6, inset = 0.25, ringWidth = 2, color = S.SUN, k = 0, opacity = 0 }
        R.jumpRing = ring
    end
    local b
    local h = { id = nil, seen = true, drop = false }
    local function set(on)
        if Input_ and key ~= "view" then Input_.btn[key] = on end
        disc:SetStyle({ backgroundColor = on and S.sun(0.92) or (icon and { 0, 0, 0, 0 } or S.ink(0.10)), borderWidth = (on or icon) and 0 or 1 })
        if not icon then content:SetStyle({ fontColor = on and S.DARK_TEXT or S.snow(0.88) }) end
        A.set(b, { scale = on and 0.95 or 1 })
    end
    h.set = set
    b = UI.Panel {
        position = "absolute", width = size, height = size, borderRadius = size / 2,
        justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = ring and { disc, ring, content } or { disc, content },
        onPointerDown = function(ev)
            if key == "view" then return end
            if h.id ~= nil then return end
            h.id = ev and ev.pointerId or 0; h.seen = false; h.drop = false
            set(true)
        end,
        onPointerUp = function(ev)
            if key == "view" then return end
            h.id = nil
            if h.seen then set(false) else h.drop = true end
        end,
        onPointerCancel = function() if key ~= "view" then h.id = nil; set(false) end end,
        onClick = function() if key == "view" then C.nextView(1) end end,
    }
    R.held[#R.held + 1] = h
    return b
end

--- Make the HUD's widgets (C.R.hud and C.R.say) from the state.
---@param C table
function Hud.build(C)
    local R, L = C.R, C.L
    local en = C.en()
    local desk, wide = L.desk, L.wide
    Input_ = C.Input
    R.held = {}
    R.shown = { spd = -1, drop = -1, bar = -1 }
    local kids = {}

    -- the speed (left bottom on a desk, left top in the hands) and its unit line and hairline
    local spdPx = L.spd
    local unitPx = wide and S.cv(9, 1.7, 13) or 10
    R.spd = W.Text { text = "0", face = F.lat3, px = spdPx, ls = -0.01, lh = 0.9, minWidth = 1.7 * spdPx * 0.55 }
    R.unit = W.Text { text = "KM/H", face = F.lat5, px = unitPx, ls = 0.34, color = S.DIM, marginTop = 8, shadow = S.shade(16, 0.55) }
    R.tach = W.Bar { width = S.cv(64, 19, 92), height = 1, marginTop = 9, track = S.HAIR, color = S.SUN, k = 0 }
    local spdBox = UI.Panel { position = "absolute", left = L.gl, alignItems = "flex-start", pointerEvents = "none",
        children = { R.spd, R.unit, R.tach } }
    if desk then spdBox.props.bottom = L.gb; spdBox:SetStyle({ bottom = L.gb }) else spdBox:SetStyle({ top = L.gt }) end
    R.spdBox = spdBox
    kids[#kids + 1] = spdBox

    -- the drop (right bottom on a desk; in the hands it rides on the speed's unit line)
    if desk then
        R.drop = W.Text { text = "0", face = F.lat3, px = wide and S.cv(22, 5.6, 44) or S.cv(24, 7, 34), lh = 1.0 }
        local dunit = W.Text { text = C.T("落差 M"), face = F.lat5, px = unitPx, ls = 0.3, trail = true, color = S.DIM, marginTop = 8 }
        R.dropBox = UI.Panel { position = "absolute", right = L.gr, bottom = L.gb, alignItems = "flex-end", pointerEvents = "none", children = { R.drop, dunit } }
        kids[#kids + 1] = R.dropBox
    end

    -- the hour: the weather's drawing and HH:MM, then the weather and the part of the day; an amber rule on the outer edge
    local clkPx = S.cv(20, 5.2, 36)
    R.clkIcon = W.Icon { icon = Icons.clk.light, size = 16, color = S.SNOW }
    R.clkT = W.Text { text = "10:20", face = F.lat3, px = clkPx, ls = 0.02, lh = 1.0 }
    R.clkS = W.Text { text = "", face = F.lat5, px = S.cv(10, 1.7, 12), ls = en and 0.06 or 0.16, color = S.DIM, marginTop = 6 }
    R.clock = UI.Panel { position = "absolute", right = max(L.gr - 6, 0), top = max(L.gt - 8, 0) + 50, paddingRight = 14,
        alignItems = "flex-end", pointerEvents = "none", children = {
            UI.Panel { flexDirection = "row", alignItems = "center", justifyContent = "flex-end", gap = 8, children = { R.clkIcon, R.clkT } },
            R.clkS,
            UI.Panel { position = "absolute", right = 0, top = 2, bottom = 2, width = 1, backgroundColor = S.SUN },
        } }
    R.clkSig = ""
    kids[#kids + 1] = R.clock

    -- the name of the run (#seg) and how the last one went (#split)
    local segTop, segLeft = L.gt + 2, L.gl
    if not desk then
        if L.short then segTop, segLeft = L.gt + 4, L.gl + spdPx * 1.8 + 22
        else segTop = L.gt + spdPx * 0.9 + 54 end
    end
    local smallPx = wide and S.cv(9, 1.7, 13) or 10
    local bigPx
    if en then bigPx = wide and S.cv(28, 7, 52) or S.cv(30, 8.6, 42) else bigPx = wide and S.cv(24, 6.2, 46) or S.cv(26, 7.6, 36) end
    R.segSmall = W.Text { text = "", face = F.lat5, px = smallPx, ls = 0.34, color = S.DIM, shadow = S.shade(16, 0.6) }
    R.segBig = W.Text { text = "", face = en and F.corm5 or F.song3, px = bigPx, ls = en and 0.04 or 0.3, lh = 1.1, marginTop = 7, shadow = S.shade(16, 0.6) }
    R.spf = desk and S.cv(12, 1.75, 15) or 12
    R.splitRow = UI.Panel { flexDirection = "row", alignItems = "center", paddingTop = S.cv(8, 1.5, 12), pointerEvents = "none", children = {} }
    R.segRule = W.Bar { position = "absolute", left = 0, top = 2, bottom = 2, width = 1, vertical = true, color = S.SUN, k = 0 }
    R.seg = UI.Panel { position = "absolute", left = segLeft, top = segTop, paddingLeft = 14, pointerEvents = "none", opacity = 0, translateX = -10,
        children = { R.segRule, R.segSmall, R.segBig, R.splitRow } }
    kids[#kids + 1] = R.seg

    -- the hint pill
    local ht = L.gt + S.cv(24, 6.2, 46) * 1.1 + S.cv(9, 1.7, 13) * 1.45 + 27
    if not desk then ht = L.gt + spdPx * 0.9 + S.cv(24, 6.2, 46) * 1.1 + S.cv(9, 1.7, 13) * 1.45 + 74 end
    R.ht = ht
    local sh = wide and L.short
    R.hintIcon = HintIcon { kind = "none", wide = wide }
    R.hintT = W.Text { text = "", face = F.ui4, px = sh and 12 or 13, ls = en and 0.06 or 0.22, trail = true, shadow = false }
    R.hint = UI.Panel { position = "absolute", flexDirection = "row", alignItems = "center", gap = sh and 9 or 12,
        height = sh and 38 or 46, paddingLeft = sh and 12 or 16, paddingRight = sh and 18 or 22, borderRadius = 999,
        backgroundColor = wide and S.ink(0.36) or S.ink(0.46), pointerEvents = "none", opacity = 0,
        children = { R.hintIcon, R.hintT } }
    if wide then R.hint:SetStyle({ left = L.gl, top = ht }); A.set(R.hint, { translateX = -10 })
    else R.hint:SetStyle({ left = L.w / 2 - 150, bottom = L.gb + S.ch(92, 0.17, 150) }); A.set(R.hint, { translateY = 8 }) end
    kids[#kids + 1] = R.hint

    -- the jump's charge ring at the foot of the picture (a keyboard: Variants kring b)
    if desk then
        R.chg = W.Ring { position = "absolute", left = L.w / 2 - 32, bottom = L.gb + L.h * 0.11, width = 64, height = 64,
            disc = S.ink(0.42), discShadow = 90, inset = 5, ringWidth = 5.5, track = S.snow(0.3), color = S.SUN, k = 0, opacity = 0 }
        kids[#kids + 1] = R.chg
        R.steer = Steer { position = "absolute", left = 0, top = 0, right = 0, bottom = 0 }
        kids[#kids + 1] = R.steer
    else
        -- the left thumb's cross and the buttons under the right thumb
        R.cross = Cross { position = "absolute", left = L.gl + 4, bottom = L.gb, width = 104, height = 104,
            up = C.T("前压"), dn = C.T("后压") }
        kids[#kids + 1] = R.cross
        local vw = padButton(C, "view", 44, nil, nil, nil, Icons.view)
        vw:SetStyle({ right = L.gr + 22, bottom = L.gb + 124 })
        local tuck = padButton(C, "tuck", 60, "加速", en and 10 or 11, en and 0.04 or 0.1)
        tuck:SetStyle({ right = L.gr + 94, bottom = L.gb + 2 })
        local jump = padButton(C, "jump", 72, "跳", en and 12 or 15, en and 0.02 or 0)
        jump:SetStyle({ right = L.gr + 8, bottom = L.gb + 38 })
        R.pad = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none", children = { vw, tuck, jump } }
        kids[#kids + 1] = R.pad
    end

    DayCard.build(C, kids)
    R.hud = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none", children = kids }

    -- the small toast (#say): in the column of type on the left (title) or under the hints (run)
    R.sayK = W.Text { text = "", face = F.ui4, px = 11, ls = 0.34, trail = true, color = S.DIM, shadow = false }
    R.sayV = W.Text { text = "", face = F.ui4, px = 13, ls = en and 0.06 or 0.2, trail = true, shadow = false }
    R.say = UI.Panel { position = "absolute", flexDirection = "row", alignItems = "center", gap = 12,
        height = (wide and L.short) and 32 or 34, paddingHorizontal = 18, borderRadius = 999, backgroundColor = S.ink(0.40),
        pointerEvents = "none", opacity = 0, children = { R.sayK, R.sayV } }
    Hud.placeSay(C)
    Hud.restore(C)
end

--- Where the toast stands: the title's column, or under the hints in a run.
function Hud.placeSay(C)
    local R, L = C.R, C.L
    if not R.say then return end
    if C.state == "run" then R.say:SetStyle({ left = L.gl, top = R.ht + ((L.wide and L.short) and 48 or 56) })
    else R.say:SetStyle({ left = L.col, top = L.gt + 2 }) end
end

-- ---------------------------------------------------------------- run state (kept across rebuilds in C.run)
--- 出发: a new run (the bests of each kind stay).
function Hud.newRun(C)
    C.run = { segIdx = -1, segT = -1, hintKind = nil, hintT = 0, acc = 0, best = C.run and C.run.best or {}, cur = nil, res = nil, lastGT = nil,
        tot = { t = 0, dist = 0, drop = 0, v = 0, air = 0 },          -- (the run so far: the day card, 滑过的山)
        days = 1, day = nil, dayQ = nil, clock = nil, nat = 0 }
    if C.R.day then A.set(C.R.day, { opacity = 0 }) end
    Hud.placeSay(C)
end

--- The skier was put somewhere else: what was being measured goes.
function Hud.settle(C)
    if not C.run then return end
    C.run.segIdx = -1; C.run.cur = nil; C.run.res = nil
end

--- Put the HUD back as it stood (after a rebuild): numbers, the card, the hint.
function Hud.restore(C)
    local r, R = C.run, C.R
    if not r then return end
    R.shown.spd, R.shown.drop = -1, -1
    if r.segT and r.segT > 0 and r.segCard then
        R.segSmall:SetText(r.segCard[1]); R.segBig:SetText(I18N.t(r.segCard[2]))
        A.set(R.seg, { opacity = 1, translateX = 0 }); A.set(R.segRule, { k = 1 })
    end
    if r.hintKind and r.hintOn then Hud.showHint(C, r.hintKind, true) end
end

--- Let go of every touch button (the menu, focus lost).
function Hud.letGo(C)
    for _, h in ipairs(C.R.held or {}) do h.id = nil; h.drop = false; h.seen = true; if h.set then h.set(false) end end
end

--- The menu opened or closed: the thumbs' buttons and the cross step aside under it.
function Hud.menuOpen(C, on)
    local R = C.R
    if R.pad then A.to(R.pad, { opacity = on and 0 or 1 }, 0.3, A.EASE); R.pad.props.pointerEvents = on and "none" or "box-none" end
    if R.cross then A.to(R.cross, { opacity = on and 0 or 1 }, 0.3, A.EASE) end
end

-- ---------------------------------------------------------------- the hints (19_ui.js showHint and its sequence)
local HINT_TEXT = {
    tilt = "像握方向盘一样倾斜手机", drag = "按住屏幕，左右拖动", pace = "连着转弯，把雪扬起来",
    fa2 = "左手往上推「前压」：转弯时搓雪减速 · 往下推「后压」：压刃拐急",
    keys = "← →  或  A D  转弯",
}

--- Show the hint of this kind ('tilt' | 'drag' | 'keys' | 'pace' | 'moves' | 'fa2').
function Hud.showHint(C, kind, instant)
    local R, L = C.R, C.L
    local r = C.run
    r.hintKind = kind; r.hintOn = true
    local txt = HINT_TEXT[kind]
    if kind == "moves" then txt = L.desk and "转弯时按住 ↓ 压刃拐急 · ↑ 搓雪减速 · 空格 跳" or "按住「跳」蓄力，松开起跳" end
    R.hintT:SetText(I18N.t(txt or ""))
    local icon = kind == "tilt" or kind == "drag"
    R.hintIcon:SetVisible(icon)
    R.hintIcon.props.kind = kind
    local sh = L.wide and L.short
    R.hint:SetStyle({ paddingLeft = icon and (sh and 12 or 16) or (sh and 18 or 22) })
    if not L.wide then
        -- (centred: the pill's width is known after layout; place it by its measured width next frame)
        R.hintCenter = true
    end
    if instant then A.set(R.hint, { opacity = 1, translateX = 0, translateY = 0 })
    else A.to(R.hint, { opacity = 1, translateX = 0, translateY = 0 }, 0.8, A.OUT) end
end

local function hideHint(C)
    local R = C.R
    C.run.hintOn = false
    if C.L.wide then A.to(R.hint, { opacity = 0, translateX = -10 }, 0.8, A.OUT)
    else A.to(R.hint, { opacity = 0, translateY = 8 }, 0.8, A.OUT) end
end

local function hintFrame(C, dt, since)
    local r, I = C.run, C.Input
    local hh = not C.L.desk
    local used = I and I.used
    local tiltLive = I and I.tiltLive and I.tiltLive()
    local k = r.hintKind
    if not k then
        if since > 0.7 then Hud.showHint(C, tiltLive and "tilt" or (hh and "drag" or "keys")) end
    elseif k == "gap" or k == "gap2" or k == "gap4" then
        r.hintT = r.hintT + dt
        if r.hintT > 1.0 then
            Hud.showHint(C, k == "gap" and (hh and "fa2" or "pace") or (k == "gap4" and "pace" or "moves"))
            r.hintT = 0
        end
    elseif k == "pace" or k == "moves" or k == "fa2" then
        r.hintT = r.hintT + dt
        if r.hintT > (k == "fa2" and 6.5 or 5.5) then
            hideHint(C)
            r.hintKind = k == "pace" and "gap2" or (k == "fa2" and "gap4" or "done")
            r.hintT = 0
        end
    elseif k ~= "done" then
        if k ~= "tilt" and tiltLive and not used then Hud.showHint(C, "tilt") end
        if used then r.hintT = r.hintT + dt end
        if used and r.hintT > 1.2 and since > 3.5 then hideHint(C); r.hintKind = "gap"; r.hintT = 0
        elseif since > 22 then hideHint(C); r.hintKind = "done" end
    end
end

-- ---------------------------------------------------------------- the run card and the splits (19_ui.js 361-478)
local function segName(C, type_)
    local Co = C.Course
    return (Co and Co.SEG_NAMES and Co.SEG_NAMES[type_]) or ""
end

local function segCard(C, sg)
    local R, r = C.R, C.run
    local n = string.format("%02d", sg.idx + 1)
    local small = C.en() and n or (n .. " · " .. (SEG_EN[sg.type] or ""))
    r.segCard = { small, segName(C, sg.type) }
    R.segSmall:SetText(small)
    R.segBig:SetText(I18N.t(r.segCard[2]))
end

local function segHold(C, t)
    local R, r = C.R, C.run
    if r.segT <= 0 then
        R.splitRow:ClearChildren()
        A.set(R.segRule, { k = 0 })
        A.to(R.seg, { opacity = 1, translateX = 0 }, 0.9, A.OUT)
        A.to(R.segRule, { k = 1 }, 0.7, A.OUT, 0.1)
    end
    r.segT = max(r.segT, t)
end

-- 陡坡 · 28.4 s · 132 km/h ▲ · 飞行 38 m
local function splitLine(C, res)
    local R = C.R
    local px = R.spf
    local en = C.en()
    local row = R.splitRow
    row:ClearChildren()
    local sh = { offsetX = 0, offsetY = 1, blur = 2, color = S.ink(0.42) }
    local function txt(s, face, color, ls, size) row:AddChild(W.Text { text = s, face = face or F.ui4, px = size or px, ls = ls or (en and 0.06 or 0.1), color = color or S.SNOW, shadow = sh }) end
    local function dot() txt("·", F.ui4, S.FAINT, 0); row:GetChildAt(row:GetNumChildren()).props.marginLeft = 0.5 * px; row:GetChildAt(row:GetNumChildren()).props.marginRight = 0.62 * px end
    local function unit(u) local w = W.Text { text = u, face = F.lat4, px = px * 0.8, ls = 0.06, color = S.DIM, shadow = sh, marginLeft = 0.28 * px }; row:AddChild(w) end
    local function up() row:AddChild(W.Icon { icon = W.UP, width = 0.62 * px, height = 0.54 * px, color = S.SUN, fill = true, marginLeft = 0.55 * px, marginBottom = 0.08 * px }) end
    txt(I18N.t(segName(C, res.type)), F.ui4, S.snow(0.78), en and 0.06 or 0.26)
    dot()
    if res.t < 60 then txt(string.format("%.1f", res.t)); unit("s")
    else txt(string.format("%d:%04.1f", floor(res.t / 60), res.t % 60)) end
    dot(); txt(tostring(res.kv)); unit("km/h"); if res.upV then up() end
    if res.ka > 0 then dot(); txt(I18N.t("飞行 ")); txt(tostring(res.ka)); unit("m"); if res.upA then up() end end
    A.set(row, { opacity = 0, translateX = -8 })
    A.to(row, { opacity = 1 }, 0.7, A.EASE, 0.18)
    A.to(row, { translateX = 0 }, 0.8, A.OUT, 0.18)
end

-- on the game's clock: a stretch counts from its top, a result when it is left (19_ui.js spTick / spBegin / spFinish)
local JUMP_T = 0.75
local function spTick(C, gdt)
    local G, Co, r = C.G, C.Course, C.run
    if not (gdt > 0) or not G or G.mode ~= "run" or not Co or not Co.segAt then if G and G.mode ~= "hold" then r.cur = nil end return end
    local S_ = G.s
    local p = S_.p
    if not r.cur or r.seed ~= Co.seed or not r.p or sqrt((p[1] - r.p[1]) ^ 2 + (p[2] - r.p[2]) ^ 2 + (p[3] - r.p[3]) ^ 2) > 6 then
        local s = -p[3]
        local sg = Co.segAt(s)
        -- (another mountain: the run so far is that mountain's, and starts again)
        if r.seed and r.seed ~= Co.seed then r.tot = { t = 0, dist = 0, drop = 0, v = 0, air = 0 } end
        r.cur = { idx = sg.idx, type = sg.type, whole = s - sg.s0 < 80, t = 0, v = 0, air = 0 }
        r.p = { p[1], p[2], p[3] }; r.seed = Co.seed; r.air = S_.air and true or false; r.to = nil
        return
    end
    local c = r.cur
    local v = sqrt(S_.v[1] ^ 2 + S_.v[2] ^ 2 + S_.v[3] ^ 2)
    local T = r.tot
    T.t = T.t + gdt; T.dist = T.dist + (r.p[3] - p[3]); T.drop = T.drop + (r.p[2] - p[2])
    if v > T.v then T.v = v end
    if S_.air and not r.air then r.to = { p[1], p[2], p[3] }
    elseif not S_.air and r.air and r.to then
        local d = sqrt((p[1] - r.to[1]) ^ 2 + (p[2] - r.to[2]) ^ 2 + (p[3] - r.to[3]) ^ 2)
        if (S_.airT or 0) >= JUMP_T then
            if d > c.air then c.air = d end
            if d > T.air then T.air = d end
        end
        r.to = nil
    end
    r.air = S_.air and true or false
    r.p[1], r.p[2], r.p[3] = p[1], p[2], p[3]
    local sg = Co.segAt(-p[3])
    if sg.idx > c.idx then
        if sg.idx == c.idx + 1 and c.whole and c.t > 3 then
            local b = r.best[c.type] or { v = 0, air = 0 }
            r.best[c.type] = b
            local kv, ka = floor(c.v * 3.6 + 0.5), floor(c.air + 0.5)
            r.res = { type = c.type, t = c.t, kv = kv, ka = ka, upV = b.v > 0 and kv > floor(b.v * 3.6 + 0.5), upA = ka > 0 and b.air > 0 and ka > floor(b.air + 0.5) }
            if c.v > b.v then b.v = c.v end
            if c.air > b.air then b.air = c.air end
        end
        r.cur = { idx = sg.idx, type = sg.type, whole = sg.idx == c.idx + 1, t = 0, v = 0, air = 0 }
    end
    local k = r.cur
    k.t = k.t + gdt
    if v > k.v then k.v = v end
end

-- 滑过的山: this device's bests on each official mountain (the farthest in one go from 出发, the top speed, the
-- longest flight), kept through ui/Store (written at most every 10 s, as the original's coldsmoke.skied)
function Hud.mtnTick(C)
    local G, Co, r = C.G, C.Course, C.run
    if not (G and G.mode == "run" and Co and Co.mountainBySeed and r and r.tot) then return end
    local m = Co.mountainBySeed()
    if not m then return end
    local Store = require("ui.Store")
    local all = Store.get("skied", nil)
    if type(all) ~= "table" then all = {} end
    local b = all[m.id]
    if type(b) ~= "table" then b = { dist = 0, v = 0, air = 0 }; all[m.id] = b end
    local T, up = r.tot, not b.skied
    b.skied = 1
    if T.dist > (tonumber(b.dist) or 0) then b.dist = T.dist; up = true end
    if T.v > (tonumber(b.v) or 0) then b.v = T.v; up = true end
    if T.air > (tonumber(b.air) or 0) then b.air = T.air; up = true end
    if up then Store.set("skied", all) end
end

-- ---------------------------------------------------------------- per frame
-- (what the clock line shows, compared field by field: no string and no closure made a frame)
local clkWx = nil
local function shownWx() return clkWx.shown and clkWx.shown() or clkWx.level end
local function clockFrame(C)
    local R = C.R
    local Clock = C.mod("core.Clock")
    if not Clock then return end
    local cyc = Clock.cycle or 1440
    local m = floor(((Clock.clock % cyc) + cyc) % cyc)
    local Wx = C.mod("sky.Weather")
    local wid = "light"
    if Wx then clkWx = Wx; local ok, v = pcall(shownWx); if ok and v then wid = v end end
    local per = periodOf(m)
    local en = C.en() and true or false
    if R.clkSig == "set" and R.clkM == m and R.clkW == wid and R.clkP == per and R.clkE == en then return end
    R.clkSig, R.clkM, R.clkW, R.clkP, R.clkE = "set", m, wid, per, en
    R.clkT:SetText(string.format("%02d:%02d", floor(m / 60), m % 60))
    R.clkS:SetText(I18N.t(WX_NAME[wid] or "小雪") .. " · " .. I18N.t(per))
    R.clkIcon:SetIcon(Icons.clk[wid] or Icons.clk.light)
end

local function toUI(C, lx, ly)
    -- core/Input's logical pixels (physical / DPR) -> the UI's base pixels (physical / UI scale)
    local dpr = (graphics and graphics:GetDPR()) or 1
    if dpr <= 0 then dpr = 1 end
    local k = dpr / UI.GetScale()
    return lx * k, ly * k
end

local function pointerFrame(C, dt)
    local R, I, G = C.R, C.Input, C.G
    if not I then return end
    local d = (C.state == "run" and not C.open) and I.drag or nil
    -- the lock distance of core/Input (logical px), in UI px
    local function lock()
        local dpr = (graphics and graphics:GetDPR()) or 1
        local w, h = graphics:GetWidth() / dpr, graphics:GetHeight() / dpr
        return min(w, h * 1.4, 900) * 0.2
    end
    if R.cross then
        local p = R.cross.props
        if d and d.y0 then
            local Lk = lock()
            local Rr = 34 / Lk
            local px = max(-Lk, min(Lk, d.x - d.x0)) * Rr
            local py = max(-Lk, min(Lk, d.y - d.y0)) * Rr
            local hx, hy = toUI(C, d.x0, d.y0)
            p.held, p.hx, p.hy, p.px, p.py = true, hx, hy, px, py
            p.upOn, p.dnOn = py < -0.08 * 34, py > 0.08 * 34
        else
            p.held, p.px, p.py, p.upOn, p.dnOn = false, 0, 0, false, false
        end
    end
    if R.steer then
        local p = R.steer.props
        if d and d.y0 and not I.touches[d.id] then
            local Lk = lock()
            local x0, y0 = toUI(C, d.x0, d.y0)
            local dx = max(-Lk, min(Lk, d.x - d.x0))
            local k = select(1, toUI(C, 1, 0))
            p.x0, p.y0, p.dx, p.dy, p.c, p.fa = x0, y0, dx * k, max(-Lk, min(Lk, d.y - d.y0)) * k, Lk * 0.72 * k, true
            p.opacity_ = min(1, (p.opacity_ or 0) + dt / 0.12)
        else
            p.opacity_ = max(0, (p.opacity_ or 0) - dt / 0.3)
        end
    end
    -- the charge rings: round the jump button while it is held; at the foot of the picture for the jump key
    local charge = (G and G.s and G.s.charge) or 0
    if R.jumpRing then
        local on = I.btn.jump and true or false
        R.jumpRing.props.k = on and sat(charge) or 0
        if on ~= R.jumpOn then R.jumpOn = on; A.to(R.jumpRing, { opacity = on and 1 or 0 }, 0.2, A.EASE) end
    end
    if R.chg then
        local on = (I.jump and not I.btn.jump and charge > 0) and true or false
        if on then R.chg.props.k = sat(charge) end
        if on ~= R.chgOn then R.chgOn = on; A.to(R.chg, { opacity = on and 1 or 0 }, 0.12, A.EASE) end
    end
    -- a tap shorter than a frame is held until one step of the game has seen it
    for _, h in ipairs(R.held) do
        if h.drop then h.drop = false; h.set(false) else h.seen = true end
    end
end

--- Once a frame (dt real seconds).
function Hud.frame(C, dt)
    local R = C.R
    hintClock = hintClock + dt
    clockFrame(C)
    if C.state ~= "run" or not C.run then return end
    local G, r = C.G, C.run
    pointerFrame(C, dt)
    if not G or not G.s then return end
    -- the game's own clock for the splits (slowed in the air, none while the run is held)
    local gt = G.t or 0
    local gdt = r.lastGT and (gt - r.lastGT) or 0
    r.lastGT = gt
    spTick(C, gdt)
    DayCard.tick(C, gdt)
    Hud.mtnTick(C)
    if C.open then return end
    local since = C.rt - C.t0
    hintFrame(C, dt, since)
    if R.hintCenter and R.hint then
        local l = R.hint:GetLayout()
        if l and l.w > 0 then R.hint:SetStyle({ left = (C.L.w - l.w) / 2 }); R.hintCenter = false end
    end
    -- the name of each run, two and a half seconds before the skier is in it
    local Co = C.Course
    local S_ = G.s
    if Co and Co.segAt then
        local sg = Co.segAt(-S_.p[3] + 2.5 * max(0, -S_.v[3]))
        if sg.idx < r.segIdx - 1 then r.segIdx = -1 end
        if sg.idx > r.segIdx and since > 1.6 and not DayCard.up(C) then
            r.segIdx = sg.idx
            segCard(C, sg)
            segHold(C, (C.L.short and not C.L.desk) and 2.5 or 3.6)
        end
        -- the result of the run just left, under the name of the one being entered
        if r.res and not DayCard.up(C) then
            local res = r.res
            r.res = nil
            local sg2 = Co.segAt(-S_.p[3])
            if sg2.idx > r.segIdx then r.segIdx = sg2.idx; segCard(C, sg2) end
            segHold(C, 3.2)
            splitLine(C, res)
        end
    end
    if r.segT > -1 then
        local was = r.segT
        r.segT = r.segT - dt
        if was > 0 and r.segT <= 0 then A.to(R.seg, { opacity = 0, translateX = -10 }, 0.9, A.OUT) end
    end
    DayCard.frame(C, dt)
    -- numbers, ten times a second
    r.acc = r.acc + dt
    if r.acc < 0.1 then return end
    r.acc = 0
    local v = S_.v
    local kmh = floor(sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3]) * 3.6 + 0.5)
    local drop = max(0, floor((G.drop or 0) + 0.5))
    local bar = min(1, kmh / 130)
    if kmh ~= R.shown.spd then R.shown.spd = kmh; R.spd:SetText(tostring(kmh)) end
    if bar ~= R.shown.bar then R.shown.bar = bar; R.tach.props.k = bar end
    if drop ~= R.shown.drop then
        R.shown.drop = drop
        if R.drop then R.drop:SetText(thousands(drop))
        else R.unit:SetText("KM/H     · " .. I18N.t("落差") .. " " .. thousands(drop) .. " M") end
    end
end

return Hud
