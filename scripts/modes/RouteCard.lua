-- The route card in the game: port of Cold Smoke src/94_routecard.js L467-L669. While a challenge runs, every 0.1 s
-- of the run's clock keeps where the skier was, how fast, in the air or not; every ring met is kept. At the finish
-- the mountain round the line is sampled into small grids (height every 10 m, forest every 8 m), a slice per frame,
-- then the tall 1200 x 1600 card in the game's colours is drawn (modes/RouteCardDraw.lua) with NanoVG into a
-- render-target texture and kept as a PNG in the game's own save folder (RouteCards/, the last 12; there is no
-- system album / share API in the engine, see docs/port/verify-modes.md). The result card gets its thumbnail on the
-- left and a 路线卡 C button: the card large over the dimmed game with 保存图片 / 关闭 (Esc) and ‹ › through the
-- kept cards; the pause menu has 路线卡 whenever there is one.
--
-- main.lua: RouteCard.init(Rings) once after Rings.init; RouteCard.frame(realDt) once a frame (after Rings.frame).
-- Coordinates: the original's (x right, y up, downhill = -z, s = -z).

local G = require("core.Game")
local Course = require("core.Course")
local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local A = require("ui.Anim")
local W = require("ui.Widgets")
local I18N = require("ui.I18N")
local RCD = require("modes.RouteCardDraw")

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
local F = S.F

local RC = { hist = {}, view = 0, rec = nil, data = nil }
local RouteCard = RC
local RG = nil
local C = nil
local HMAX = 12
local DIR = "RouteCards"
local CW, CH = 1200, 1600

local function cl(v, a, b) return v < a and a or (v > b and b or v) end
local function T(s) return I18N.t(s) end
local function tx(zh, en) return I18N.en() and en or zh end
local words = setmetatable({ en = function() return I18N.en() end }, { __call = function(_, s) return I18N.t(s) end })

-- ---------------------------------------------------------------- recording (L480-L487)
local function begin(info)
    RC.rec = { info = info, track = {}, rings = {}, order = {}, nextT = 0, date = os.time() * 1000 }
    RC.data = nil
end
local function sample()
    local r = RC.rec
    if not r or r.done or G.mode ~= "run" then return end
    local S2 = G.s
    if G.runT + 1e-6 >= r.nextT then
        r.nextT = G.runT + 0.1
        r.track[#r.track + 1] = { S2.p[1], -S2.p[3], S2.p[2], S2.speed or 0, S2.air and 1 or 0 }
    end
    if RG and RG.rings then
        for _, q in ipairs(RG.rings) do
            if not q.skip and not r.rings[q.id] then r.rings[q.id] = q; r.order[#r.order + 1] = q.id end
        end
    end
end

-- ---------------------------------------------------------------- the kept cards (the original's IndexedDB, here files)
local function index()
    if not (fileSystem and fileSystem:FileExists(DIR .. "/index.json")) then return {} end
    local f = File(DIR .. "/index.json", FILE_READ)
    if not (f and f:IsOpen()) then return {} end
    local ok, t = pcall(cjson.decode, f:ReadString())
    f:Close()
    return (ok and type(t) == "table") and t or {}
end
local function writeIndex()
    local list = {}
    for _, e in ipairs(RC.hist) do
        if e.file then list[#list + 1] = { id = e.id, line = e.line, diff = e.diff, score = e.score, date = e.date, file = e.file } end
    end
    pcall(function()
        fileSystem:CreateDir(DIR)
        local f = File(DIR .. "/index.json", FILE_WRITE)
        if f and f:IsOpen() then f:WriteString(cjson.encode(list)); f:Close() end
    end)
end
local function prune()
    while #RC.hist > HMAX do
        local e = table.remove(RC.hist)
        if e.file and fileSystem then pcall(function() fileSystem:Delete(e.file) end) end
    end
end
-- a kept card's picture, loaded from its PNG
local function texOf(e)
    if e.tex then return e.tex end
    if not e.file or e.loadFailed then return nil end
    local ok = pcall(function()
        local f = File(e.file, FILE_READ)
        if not (f and f:IsOpen()) then error("open") end
        local img = Image()
        local loaded = img:Load(f)
        f:Close()
        if not loaded then error("load") end
        local t2 = Texture2D:new()
        t2:SetNumLevels(1)
        t2:SetFilterMode(FILTER_BILINEAR)
        t2:SetData(img, true)
        e.tex = t2
    end)
    if not ok then e.loadFailed = true end
    return e.tex
end

-- ---------------------------------------------------------------- drawing the card (NanoVG into a render target)
local ctx_, receiver_ = nil, nil
local drawQ = nil          -- { e, job }
local images_ = {}
local function context()
    if ctx_ then return ctx_ end
    ctx_ = nvgCreate(1)
    if not ctx_ then return nil end
    local faces = { ["rc-lat3"] = "Fonts/Jost-Light.ttf", ["rc-lat4"] = "Fonts/Jost-Regular.ttf", ["rc-lat5"] = "Fonts/Jost-Medium.ttf",
        ["rc-song3"] = "Fonts/NotoSerifSC-Light.ttf", ["rc-song5"] = "Fonts/NotoSerifSC-Medium.ttf", ["rc-sans"] = "Fonts/MiSans-Regular.ttf" }
    for name, file in pairs(faces) do nvgCreateFont(ctx_, name, file) end
    for _, p in ipairs({ { "rc-lat3", "rc-song3" }, { "rc-lat4", "rc-song5" }, { "rc-lat5", "rc-song5" }, { "rc-song3", "rc-sans" }, { "rc-song5", "rc-sans" } }) do
        nvgAddFallbackFont(ctx_, p[1], p[2])
    end
    receiver_ = Node():CreateScriptObject("LuaScriptObject")
    RC._receiverNode = receiver_ and receiver_:GetNode() or nil
    return ctx_
end
local paint, dockPaint
local function startDraw(e, job)
    local ctx = context()
    if not ctx then e.failed = true; return end
    local depth = Texture2D:new()
    depth:SetNumLevels(1)
    depth:SetSize(CW, CH, Graphics:GetDepthStencilFormat(), TEXTURE_DEPTHSTENCIL)
    local tex = Texture2D:new()
    tex:SetNumLevels(1)
    tex:SetFilterMode(FILTER_BILINEAR)
    if not tex:SetSize(CW, CH, Graphics:GetRGBAFormat(), TEXTURE_RENDERTARGET) then e.failed = true; return end
    tex:GetRenderSurface():SetLinkedDepthStencil(depth:GetRenderSurface())
    e.depth = depth
    nvgSetRenderTarget(ctx, tex)
    drawQ = { e = e, job = job, tex = tex }
    -- (a context drawing into a render target sends NanoVGRender after all views have rendered)
    receiver_:SubscribeToEvent(ctx, "NanoVGRender", function()
        local q = drawQ
        if not q then return end
        drawQ = nil
        nvgBeginFrame(ctx, CW, CH, 1)
        nvgGlobalCompositeOperation(ctx, NVG_COPY)
        nvgBeginPath(ctx); nvgRect(ctx, 0, 0, CW, CH); nvgFillColor(ctx, nvgRGBA(0, 0, 0, 0)); nvgFill(ctx)
        nvgGlobalCompositeOperation(ctx, NVG_SOURCE_OVER)
        local ok, err = pcall(RCD.render, ctx, q.job, images_, words)
        nvgEndFrame(ctx)
        receiver_:UnsubscribeFromEvent(ctx, "NanoVGRender")
        if not ok then print("[RouteCard] draw: " .. tostring(err)); q.e.failed = true; return end
        q.e.tex = q.tex
        q.e.drawnFrame = time:GetFrameNumber()
        q.e.ok = true
        print(string.format("[RouteCard] drawn at frame %d (%.0f ms prepare)", q.e.drawnFrame, (os.clock() - (q.e.t0 or os.clock())) * 1000))
    end)
end
-- the drawn card into the save folder, a frame after it is drawn
local function keep(e)
    if e.saving or e.file or not e.tex then return end
    e.saving = true
    e.tex:GetImageAsync(function(img)
        if not img then return end
        pcall(function()
            fileSystem:CreateDir(DIR)
            local name = DIR .. "/" .. e.id .. ".png"
            if img:SavePNG(name) then e.file = name; writeIndex(); print("[RouteCard] kept " .. name) end
        end)
    end)
end

-- ---------------------------------------------------------------- at the finish: the numbers, then the mountain round it (L490-L527)
local function finish(o)
    local r = RC.rec
    if not r or #r.track < 20 then RC.rec = nil; return end
    r.done = true
    local Tk = r.track
    local rings = {}
    for _, id in ipairs(r.order) do
        local q = r.rings[id]
        if not q.fin then rings[#rings + 1] = { s = q.s, x = q.x, y = q.y, pass = q.hit and true or false } end
    end
    table.sort(rings, function(a, b) return a.s < b.s end)
    local segs = {}
    for _, g in ipairs(Course.segs) do if g.s0 <= Tk[#Tk][2] + 10 then segs[#segs + 1] = { s0 = g.s0, len = g.len, type = g.type } end end
    local xa, xb = 1e9, -1e9
    for _, p in ipairs(Tk) do xa = min(xa, p[1]); xb = max(xb, p[1]) end
    local sA, sB = Tk[1][2] - 60, Tk[#Tk][2] + 60
    local HG = { x0 = floor((xa - 420) / 10) * 10, s0 = floor(sA / 10) * 10, rows = {} }
    local NX = ceil((xb + 420 - HG.x0) / 10) + 1
    local TG = { x0 = floor((xa - 360) / 8) * 8, s0 = floor(sA / 8) * 8, rows = {} }
    local TX = ceil((xb + 360 - TG.x0) / 8) + 1
    local cx = {}
    local pc = {}
    local s = max(0, sA)
    while s <= sB do local c = Course.at(s, pc); cx[#cx + 1] = { s, c.cx, c.hw }; s = s + 10 end
    local mt = Course.mountainBySeed and Course.mountainBySeed() or nil
    local names = {}
    for i, n in ipairs(o.names or {}) do names[i] = RG.TN(n) end
    local d = { track = Tk, rings = rings, segs = segs, names = names, cx = cx, line = T(o.name or ""),
        diff = T(({ a = "轻松", b = "标准", c = "难" })[o.diff] or ""), mountain = mt and (I18N.en() and (mt.en or mt.zh) or mt.zh) or "",
        score = o.score, t = o.t, split = o.splits or {}, date = r.date, seed = math.random(0, 999999999), player = T("雪友"), ready = false }
    RC.data = d
    RC.rec = nil
    local e = { id = tostring(r.date) .. "_" .. d.seed, line = d.line, diff = d.diff, score = d.score, date = r.date, data = d }
    table.insert(RC.hist, 1, e)
    RC.view = 0
    prune()
    -- the grids, a slice a frame (after the finish's own burst and the card sliding in)
    local js, jt = HG.s0, TG.s0
    e.wait = 0.4
    e.grid = function(budget)
        local t0 = os.clock()
        while os.clock() - t0 < budget and (js <= sB or jt <= sB) do
            if js <= sB then
                local row = {}
                for i = 0, NX - 1 do row[i] = Course.height(HG.x0 + i * 10, -js, 4) end
                HG.rows[#HG.rows + 1] = row
                js = js + 10
            end
            if jt <= sB then
                local row = {}
                for i = 0, TX - 1 do row[i] = floor(cl(Course.treeDensity(TG.x0 + i * 8, -jt), 0, 1) * 100 + 0.5) end
                TG.rows[#TG.rows + 1] = row
                jt = jt + 8
            end
        end
        if js <= sB or jt <= sB then return false end
        local nR = #HG.rows
        d.H = function(x, s2)
            local fi, fj = (x - HG.x0) / 10, (s2 - HG.s0) / 10
            if fi < 0 or fj < 0 or fi >= NX - 1 or fj >= nR - 1 then return nil end
            local i, j = floor(fi), floor(fj)
            local u, v = fi - i, fj - j
            local Ar, Br = HG.rows[j + 1], HG.rows[j + 2]
            return (Ar[i] * (1 - u) + Ar[i + 1] * u) * (1 - v) + (Br[i] * (1 - u) + Br[i + 1] * u) * v
        end
        local function tv(i, j) local row = TG.rows[j + 1]; return (row and i >= 0 and i < TX) and row[i] / 100 or 0 end
        d.T = function(x, s2)
            local fi, fj = (x - TG.x0) / 8, (s2 - TG.s0) / 8
            local i, j = floor(fi), floor(fj)
            local u, v = fi - i, fj - j
            return (tv(i, j) * (1 - u) + tv(i + 1, j) * u) * (1 - v) + (tv(i, j + 1) * (1 - u) + tv(i + 1, j + 1) * u) * v
        end
        d.ready = true
        return true
    end
    if dockPaint then dockPaint() end

end

-- ---------------------------------------------------------------- the card on screen: a widget that draws a texture
local CardImage = UI.Widget:Extend("RcCardImage")
function CardImage:Init(props)
    props = props or {}
    props.pointerEvents = props.pointerEvents or "none"
    UI.Widget.Init(self, props)
end
function CardImage:Render(nvg)
    local p = self.props
    local l = self:GetAbsoluteLayout()
    local r = p.radius or 12
    local e = p.entry
    local tex = e and (e.ok and e.tex or texOf(e)) or nil
    if self.img and (self.imgTex ~= tex or self.imgNvg ~= nvg) then
        pcall(nvgDeleteVideo, self.imgNvg, self.img); self.img = nil
    end
    if tex and not self.img then
        local h = nvgCreateVideo(nvg, tex)
        if h and h ~= 0 then self.img = h; self.imgTex = tex; self.imgNvg = nvg end
    end
    nvgBeginPath(nvg); nvgRoundedRect(nvg, l.x, l.y, l.w, l.h, r)
    if self.img then nvgFillPaint(nvg, nvgImagePattern(nvg, l.x, l.y, l.w, l.h, 0, self.img, 1))
    else nvgFillColor(nvg, nvgRGBA(20, 28, 43, 255)) end
    nvgFill(nvg)
    if not self.img then
        nvgFontFace(nvg, S.song(300)); nvgFontSize(nvg, l.w / 37 * 1.5)
        nvgTextAlign(nvg, NVG_ALIGN_CENTER + NVG_ALIGN_MIDDLE)
        nvgFillColor(nvg, nvgRGBA(244, 247, 251, 158))
        local msg = not e and tx("还没有路线卡", "No route card yet") or ((e.failed or e.loadFailed) and T("这张卡没画出来") or T("正在画这条线…"))
        nvgText(nvg, l.x + l.w / 2, l.y + l.h / 2, msg)
    end
    nvgBeginPath(nvg); nvgRoundedRect(nvg, l.x + 0.5, l.y + 0.5, l.w - 1, l.h - 1, r)
    nvgStrokeColor(nvg, nvgRGBA(244, 247, 251, 56)); nvgStrokeWidth(nvg, 1); nvgStroke(nvg)
end

local L = {}               -- widgets
local function txt(o) return W.Text(o) end
local function button(o)
    local prim = o.primary
    local col = prim and S.SUN or S.DIM
    local kids = { txt { text = o.label, face = o.face or (prim and S.song(500) or F.ui4), px = o.px or 12, ls = o.ls or (prim and 0.3 or 0.14), trail = prim, color = col, shadow = false } }
    if o.key then kids[#kids + 1] = txt { text = o.key, face = F.lat4, px = 12 * 0.85, color = S.snow(0.6), shadow = false, marginLeft = 6 } end
    return UI.Panel { flexDirection = "row", height = 38, paddingHorizontal = o.padH or 16, borderRadius = 12, flexGrow = o.grow or 0, flexBasis = o.grow and 0 or "auto",
        backgroundColor = prim and S.sun(0.08) or S.ink(0.25), borderWidth = 1, borderColor = prim and S.SUN or S.HAIR, borderAlign = "inside",
        justifyContent = "center", alignItems = "center", pointerEvents = "auto", opacity = o.disabled and 0.3 or 1, children = kids,
        onClick = function() if not o.disabled then o.onClick() end end }
end

local function when(t)
    local s = floor(t / 1000)
    return os.date("%m", s) + 0 .. "/" .. (os.date("%d", s) + 0) .. " " .. os.date("%H:%M", s)
end

local function isOpen() return L.overlay ~= nil and RC.open_ end
local function close()
    if not RC.open_ then return end
    RC.open_ = false
    if L.overlay then A.to(L.overlay, { opacity = 0 }, 0.2, A.EASE); L.overlay.props.pointerEvents = "none" end
    if RC.fromCard and RG then RG.cardShow(true) end
    RC.fromCard = false
end
RC.close = close
local function build()
    if not C or not C.L then return end
    local root = UI.GetRoot()
    if not root then return end
    if L.overlay and L.overlay.parent then L.overlay.parent:RemoveChild(L.overlay); L.overlay:Destroy() end
    local Lw = C.L
    local e = RC.hist[RC.view + 1]
    local ch = min(Lw.h - 32, (Lw.w - 200) * 4 / 3)
    local cw = ch * 3 / 4
    local side = {}
    side[#side + 1] = button { label = T("保存图片"), primary = true, onClick = function() RC.save() end }
    side[#side + 1] = button { label = T("关闭"), key = "Esc", onClick = function() close() end }
    if #RC.hist > 1 then
        side[#side + 1] = UI.Panel { flexDirection = "row", gap = 8, children = {
            button { label = "‹", face = F.lat4, px = 16, ls = 0, grow = 1, padH = 0, disabled = RC.view <= 0, onClick = function() RC.step(-1) end },
            button { label = "›", face = F.lat4, px = 16, ls = 0, grow = 1, padH = 0, disabled = RC.view >= #RC.hist - 1, onClick = function() RC.step(1) end },
        } }
    end
    if e then
        side[#side + 1] = txt { text = (#RC.hist > 1 and ((RC.view + 1) .. " / " .. #RC.hist .. " · ") or "") .. when(e.date), face = F.lat4, px = 11, ls = 0.1,
            color = S.FAINT, shadow = false, textAlign = "center", alignSelf = "center" }
    end
    L.msg = txt { text = RC.msg or "", face = S.song(300), px = 12, ls = 0.14, lh = 1.7, color = S.DIM, shadow = false, wrap = true, width = 150 }
    side[#side + 1] = L.msg
    L.img = CardImage { width = cw, height = ch, entry = e, radius = 12,
        boxShadow = { { x = 0, y = 18, blur = 60, spread = 0, color = { 0, 0, 0, 128 } } } }
    L.overlay = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, backgroundColor = S.ink(0.62), flexDirection = "row",
        justifyContent = "center", alignItems = "center", gap = S.cv(12, 3, 24), pointerEvents = RC.open_ and "auto" or "none", opacity = RC.open_ and 1 or 0,
        children = { L.img, UI.Panel { gap = 8, minWidth = 120, children = side } },
        onClick = function() close() end }
    root:AddChild(L.overlay)
end
paint = function() if RC.open_ then build() end end
function RC.step(k)
    local n = RC.view + k
    if n < 0 or n >= #RC.hist then return end
    RC.view = n
    RC.msg = nil
    paint()
end
--- Open the large card (the newest unless RC.view says otherwise).
function RC.open()
    if #RC.hist == 0 then return end
    RC.view = cl(RC.view, 0, #RC.hist - 1)
    RC.open_ = true
    RC.fromCard = RG ~= nil and RG.line.st == "done" and RG.view.cardIsOn()
    if RC.fromCard then RG.cardShow(false) end
    RC.msg = nil
    build()
    local e = RC.hist[RC.view + 1]
    if e and (e.ok or e.file) then RC.msg = T("截图或保存，发给朋友"); paint() end
end
--- 保存图片: the card as a PNG in the game's save folder (no system album / share sheet in the engine).
function RC.save()
    local e = RC.hist[RC.view + 1]
    if not e then return end
    local tex = e.ok and e.tex or texOf(e)
    if not tex then RC.msg = T("这里存不了图，截图就好"); paint(); return end
    local day = os.date("%Y-%m-%d", floor(e.date / 1000))
    local name = DIR .. "/雪迹_" .. (e.line ~= "" and e.line or "路线") .. "_" .. day .. ".png"
    RC.msg = tx("正在存…", "Saving…"); paint()
    tex:GetImageAsync(function(img)
        local ok = img ~= nil and pcall(function() fileSystem:CreateDir(DIR) end) and img:SavePNG(name)
        RC.msg = ok and tx("已存进游戏的存档文件夹：" .. name, "Saved in the game's save folder: " .. name) or T("这里存不了图，截图就好")
        RC.savedName = ok and name or nil
        paint()
    end)
end

-- the card small, beside the result card (L584-L594)
local function dockBuild(parent, Lw)
    if not parent then return end
    local cardW = min(330, Lw.w * 0.44)
    local h = min(Lw.h - Lw.gt - Lw.gb - 72, 560)
    local w = h * 3 / 4
    local maxW = Lw.w - Lw.gr - cardW - 64 - 40
    if w > maxW then w = max(0, maxW); h = w * 4 / 3 end
    L.dock = CardImage { position = "absolute", right = Lw.gr + cardW + 40 + 52, top = Lw.h / 2 + 36 - h / 2, width = w, height = h, radius = 10,
        entry = RC.hist[1], pointerEvents = "auto", opacity = 0, translateX = 12,
        boxShadow = { { x = 0, y = 12, blur = 40, spread = 0, color = { 0, 0, 0, 115 } } },
        onClick = function() RC.view = 0; RC.open() end }
    parent:AddChild(L.dock)
    L.dockOn = false
end
dockPaint = function()
    if L.dock then L.dock.props.entry = RC.hist[1] end
end
local function dockShow(on)
    if not L.dock then return end
    if L.dockOn == on then return end
    L.dockOn = on
    A.to(L.dock, { opacity = on and 1 or 0, translateX = on and 0 or 12 }, on and 0.6 or 0.3, A.OUT, on and 0.2 or 0)
    L.dock.props.pointerEvents = on and "auto" or "none"
end

-- ---------------------------------------------------------------- once a frame
local function key(k) return input and input:GetKeyPress(k) end
---@param realDt number
function RC.frame(realDt)
    -- the grids, then the picture, then the file
    local e = RC.hist[1]
    if e and e.data and not e.ok and not e.failed then
        e.t0 = e.t0 or os.clock()
        if e.wait and e.wait > 0 then e.wait = e.wait - realDt
        elseif not e.data.ready then e.grid(0.006)
        elseif not e.job then e.job = RCD.prepare(e.data, CW, CH)
        elseif not e.job.done then e.job.step(0.006)
        elseif e.job.err then e.failed = true
        elseif not drawQ and not e.drawing then e.drawing = true; startDraw(e, e.job) end
    end
    if e and e.ok and not e.file and not e.saving and time:GetFrameNumber() > (e.drawnFrame or 0) then keep(e) end
    -- the dock follows the result card
    if RG then dockShow(RG.line.st == "done" and RG.view.cardIsOn() and #RC.hist > 0 and G.mode ~= "replay") end
    -- keys: C opens it from the result card; while it is up: Esc / C close, the arrows step
    if C and not C.open then
        if RC.open_ then
            if key(KEY_C) then close()
            elseif key(KEY_LEFT) then RC.step(-1)
            elseif key(KEY_RIGHT) then RC.step(1) end
        elseif key(KEY_C) and RG and RG.line.st == "done" and #RC.hist > 0 and G.mode ~= "replay" then
            RC.view = 0; RC.open()
        end
    end
end

---@param rings table modes/Rings.lua
function RC.init(rings)
    RG = rings
    local okA, App = pcall(require, "ui.App")
    C = okA and App and App.C or nil
    table.insert(RG.hooks.go, function(info) begin(info); close() end)
    table.insert(RG.hooks.finish, function(o) local ok, err = pcall(finish, o); if not ok then print("[RouteCard] finish: " .. tostring(err)) end end)
    table.insert(RG.cardButtons, { label = "路线卡", key = "C", on = function() RC.view = 0; RC.open() end })
    -- Esc closes it first (RingsUI's C.menu wrapper)
    local esc0 = RG.escHook
    RG.escHook = function() if RC.open_ then close(); return true end return esc0 and esc0() or false end
    -- the pause menu's 路线卡
    if RG.view.menuLine then
        RG.view.menuLine("路线卡", function() return #RC.hist > 0 and G.mode ~= "replay" end, function() RC.view = 0; RC.open() end)
    end
    if RG.view.onBuild then RG.view.onBuild(function(parent, Lw) dockBuild(parent, Lw) end) end
    if C then
        local rebuild0 = C.rebuild
        C.rebuild = function(...)
            local r = rebuild0(...)
            L.overlay = nil
            if RC.open_ then pcall(build) end
            return r
        end
    end
    -- the kept cards of earlier runs
    for _, o in ipairs(index()) do
        if o.file and fileSystem:FileExists(o.file) then
            RC.hist[#RC.hist + 1] = { id = o.id, line = o.line, diff = o.diff, score = o.score, date = o.date, file = o.file }
        end
    end
    table.sort(RC.hist, function(a, b) return a.date > b.date end)
    prune()
    -- the track, every 0.1 s of the run
    local U0 = G.update
    G.update = function(dt)
        U0(dt)
        local ok = pcall(sample)
        if not ok then RC.rec = nil end
    end
end

return RouteCard
