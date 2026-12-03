-- The interface of Cold Smoke: the state machine of the original's src/19_ui.js (load -> title -> starting -> run
-- -> leaving -> title), the menu that is the pause (Game.mode 'hold'), the keys, the cut to black, the veil of a
-- change of mountain and the small toast. The drawing lives in ui/Title.lua, ui/Hud.lua and ui/Menu.lua; every
-- widget is rebuilt from the state kept here whenever the frame's size or the language changes.
--
-- Use (scripts/main.lua):
--   local UIApp = require("ui.App")
--   UIApp.init({ app = App, hooks = { newMountain = function(seed) ... end, ... } })   -- in Start(), instead of UI.Init
--   UIApp.loading(f, "醒来")        -- optional, while things are built (0..1, stage name of the original)
--   UIApp.ready()                   -- the first frame is drawn: the title comes up out of the dark
--   UIApp.frame(dt)                 -- every Update, FIRST (before Input.update), dt = the clamped real frame time
-- What it drives on the game: G.start / G.reset / G.mode ('title' | 'run' | 'hold'), G.setRide, G.setView /
-- G.nextView, Input.btn (touch buttons), Input.muteKey / Input.clear / Input.zeroPending, opts.app.resumeK (the
-- 0.3 -> 1 ease back after the menu), Clock (the corner), Weather.shown (the corner), Course.mountains / seed.
-- Optional modules are read if they exist: audio.Audio (setMuted, setPaused, setVolume, kick), core.Quality (set(pick)).
--
-- The menu in a run holds the run, not the world (19_ui.js holdOn: Game.mode 'hold'; App.paused stays false): the
-- page loop goes on, the cameras settle, the snow falls, the sky clock waits. main.lua already does exactly that.
--
-- Hooks (opts.hooks, all optional):
--   newMountain(seed)     lay out another mountain (Course.setSeed + terrain, trees ...), called under the closed veil
--   challenge()           the 挑战 button / menu line (ring challenge port); without it the button is not shown
--   photo()               the menu's 拍照 (photo mode port); without it the line still shows and only closes the menu
--   quality(pick)         'auto' | 0 | 1 | 2 picked in 设置 (until core/Quality.lua exists)
--   daily()               dev only: today's mountain
--   onGo() / onTop()      after a run starts / after the run is left for the title
--
-- The menu's 6 px backdrop blur (06 §5 D9): ui/Backdrop.lua (render-path blur of the final picture, drawn by the menu).
-- TODO(port): today's mountain (dev only in the original) is only a hook here (opts.dev + hooks.daily); its seed
-- (Beijing day hash) and its records belong with the boot / Course port.

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local A = require("ui.Anim")
local I18N = require("ui.I18N")
local Store = require("ui.Store")
local W = require("ui.Widgets")
local Title = require("ui.Title")
local Hud = require("ui.Hud")
local Menu = require("ui.Menu")
local Backdrop = require("ui.Backdrop")

local App = {}

local function opt(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == "table" then return m end
    return nil
end

local G = opt("core.Game")
local Input = opt("core.Input")
local Course = opt("core.Course")

-- (UrhoX's require keeps its own cache: package.loaded stays empty, so optional modules are looked up through
-- require, once, and again every 10 s while missing: a module another agent adds later is picked up)
local modCache, modMiss = {}, {}
local function mod(name)
    local m = modCache[name]
    if m then return m end
    local t = os.clock()
    if modMiss[name] and t - modMiss[name] < 10 then return nil end
    m = opt(name)
    if m then modCache[name] = m else modMiss[name] = t end
    return m
end
local function audio() return mod("audio.Audio") end
local function quality() return mod("core.Quality") end

-- ---------------------------------------------------------------- the shared context
local C = {
    state = "load",       -- 'load' | 'title' | 'starting' | 'run' | 'leaving'
    open = false,         -- the menu is up
    sec = "opt",          -- the menu's page: 'opt' | 'keys' | 'mt'
    soundOn = true,
    quality = "auto",     -- 'auto' | 0 | 1 | 2
    ride = "a",
    dev = false,
    hooks = {},
    R = {},               -- the widgets of the current tree
    t0 = 0.0,             -- real time the run started (for the hints)
    rt = 0.0,             -- real time
    loadF = 0.0, loadStage = "醒来",
    titleShown = false,
}
App.C = C
C.G, C.Input, C.Course = G, Input, Course
C.mod = function(name) return mod(name) end
C.T = I18N.t
C.en = I18N.en

local hold = nil          -- the run is held by the menu: { moved = bool }
local back = nil          -- easing the world back in after the menu { t }
local cut = nil           -- a dip to black { t, stage, n, fn }
local veil = nil          -- a change of mountain { t, stage, n, seed, run }
local sayT = 0.0
local root = nil
local lastW, lastH = 0, 0
local appRef = nil

-- ---------------------------------------------------------------- small helpers used by the screens
function C.fsAvail()
    return C.L ~= nil and C.L.desk and graphics ~= nil and graphics.ToggleFullscreen ~= nil and GetPlatform and GetPlatform() ~= "Web"
end
function C.isFullscreen()
    local ok, v = pcall(function() return graphics:GetFullscreen() end)
    return ok and v or false
end
function C.toggleFullscreen()
    -- TODO(port): verify on desktop builds that Graphics:ToggleFullscreen is allowed from Lua (SetMode is not)
    pcall(function() graphics:ToggleFullscreen() end)
    C.rebuild()
end
function C.tiltAvailable()
    return Input ~= nil and (Input.tiltOK or (Input.tiltLive and Input.tiltLive())) and true or false
end

-- ---------------------------------------------------------------- layers: fade in .9 s / out .7 s (the original's .layer)
local function layerOn(w, on, instant)
    if not w then return end
    w.props.pointerEvents = on and "box-none" or "none"
    if instant then A.set(w, { opacity = on and 1 or 0 }) else A.to(w, { opacity = on and 1 or 0 }, on and 0.9 or 0.7, A.EASE) end
end
C.layerOn = layerOn

-- ---------------------------------------------------------------- the toast (#say: "key · value", 2.4 s)
--- Say what a key just changed, once (not while the menu shows it itself).
---@param k string Chinese key ('视角', '山' ...)
---@param v string|nil Chinese value (translated here)
function C.say(k, v)
    if C.open or not C.R.say then return end
    C.R.sayK:SetText(I18N.say(k))
    C.R.sayV:SetText(I18N.t(v or ""))
    C.R.sayV:SetVisible((v or "") ~= "")
    Hud.placeSay(C)
    A.to(C.R.say, { opacity = 1, translateX = 0 }, 0.5, A.OUT)
    sayT = 2.4
end

-- ---------------------------------------------------------------- building the tree
local function mountainOf(seed)
    if Course and Course.mountainBySeed then return Course.mountainBySeed(seed) end
    return nil
end
C.mountainOf = mountainOf

function C.sayMountain()
    local m = mountainOf()
    if m then C.say("山", I18N.en() and m.en or m.zh)
    elseif Course then C.say("山", "#" .. tostring(Course.seed)) end
end

--- Rebuild every widget from the state (size or language changed, or first build).
function C.rebuild()
    A.clear()
    C.L = S.measure()
    C.R = { breathT = C.R and C.R.breathT or 0 }
    local R = C.R
    Title.build(C)
    Hud.build(C)
    Menu.build(C)
    R.veil = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, backgroundColor = S.INK, pointerEvents = "none" }
    R.cut = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, backgroundColor = S.INK, pointerEvents = "none", opacity = 0 }
    local kids = { R.veil, R.cut, R.shade, R.shadeLeft, R.load, R.title, R.hud, R.bar, R.menu, R.say }
    -- (the dev entry scripts put a picture under everything)
    if App.backdrop then table.insert(kids, 1, App.backdrop) end
    local newRoot = UI.Panel {
        width = "100%", height = "100%", pointerEvents = "box-none", children = kids,
        onClick = function() if C.state == "title" and not C.open then C.go() end end,
    }
    -- the state as it stands, without the entrances
    local st, run = C.state, C.state == "run" or C.state == "leaving" or C.state == "starting"
    A.set(R.veil, { opacity = (st == "load") and 1 or ((veil and veil.stage < 3) and 1 or 0) })
    layerOn(R.load, st == "load", true)
    layerOn(R.title, st == "title" and not C.open, true)
    if st == "title" then Title.titleIn(C, false) end
    A.set(R.shade, { opacity = st == "load" and 0 or 1 })
    A.set(R.shadeLeft, { opacity = (st == "title" and C.L.wide) and 1 or 0 })
    layerOn(R.hud, run and not C.open, true)
    Hud.menuOpen(C, C.open)
    A.set(R.bar, { opacity = (st ~= "load" and not C.open) and 1 or 0 })
    R.bar.props.pointerEvents = (st ~= "load" and not C.open) and "box-none" or "none"
    layerOn(R.menu, C.open, true)
    A.set(R.say, { opacity = 0, translateX = -10 })
    sayT = 0
    -- the whole picture is the button on the title (the root takes the click only there)
    newRoot.props.pointerEvents = (st == "title" and not C.open) and "auto" or "box-none"
    root = newRoot
    UI.SetRoot(newRoot, true)
    lastW, lastH = S.size()
end

-- the root takes a click anywhere only on the title page (the original: #app click -> U.go)
local function rootClickable()
    if root then root.props.pointerEvents = (C.state == "title" and not C.open) and "auto" or "box-none" end
end

-- ---------------------------------------------------------------- the run: start, hold, let go, leave
local function launch()
    if G and G.start then G.start({ stand = true }) end
    local Au = audio()
    if Au and Au.kick then pcall(Au.kick) end
end

--- 出发: from the title into a run.
function C.go()
    if C.state ~= "title" then return end
    C.state = "starting"
    if C.open then C.menu(false) end
    layerOn(C.R.title, false)
    A.to(C.R.shadeLeft, { opacity = 0 }, 1.4, A.EASE)
    if Input then Input.zeroPending = true end
    launch()
    C.state = "run"
    C.t0 = C.rt
    Hud.newRun(C)
    C.R.shade:SetStops(Title.shadeStops(C.L, true))
    layerOn(C.R.hud, true)
    rootClickable()
    -- (the capsule gains its menu glyph in a run)
    C.rebuildBar()
    if C.hooks.onGo then pcall(C.hooks.onGo) end
end

function C.rebuildBar()
    local old = C.R.bar
    if not old or not root then return end
    local idx
    for i, ch in ipairs(root:GetChildren()) do if ch == old then idx = i end end
    Title.buildBarOnly(C)
    local nb = C.R.bar
    A.set(nb, { opacity = (C.state ~= "load" and not C.open) and 1 or 0 })
    nb.props.pointerEvents = (C.state ~= "load" and not C.open) and "box-none" or "none"
    if idx then
        root:RemoveChild(old)
        old:Destroy()
        root:InsertChild(nb, idx)
    end
end

local function holdOn()
    if hold or C.state ~= "run" then return end
    hold = { moved = false }
    back = nil
    if appRef then appRef.resumeK = 1.0 end
    if G and G.mode == "run" then G.mode = "hold" end
    Hud.letGo(C)
    if Input then if Input.clear then Input.clear() end end
    -- (the original's hush(0, 0.05) and U.paused: audio/Audio.lua fades out over a 0.05 s time constant by itself)
    local Au = audio()
    if Au and Au.setPaused then pcall(Au.setPaused, true) end
    require("ui.DayCard").held(C, true)
    Store.flush(true)
end

local function holdOff()
    if not hold then return end
    local moved = hold.moved
    hold = nil
    C.t0 = C.t0 + (C.rt - (C.pausedAt or C.rt))
    if veil then veil.run = true
    elseif moved or (G and G.mode == "title") then launch()
    elseif G and G.mode == "hold" then G.mode = "run" end
    if appRef then appRef.resumeK = 0.3 end
    back = { t = 0 }
    if Input then Input.zeroPending = true; if Input.clear then Input.clear() end end
    -- (the original's Sound.refresh(): back to the level over a 0.12 s time constant, audio/Audio.lua's own)
    local Au = audio()
    if Au and Au.setPaused then pcall(Au.setPaused, false) end
    require("ui.DayCard").held(C, false)
end

--- Open or close the menu; menu('opt' | 'keys' | 'mt') opens at that page (or closes it if already there).
---@param on boolean|string|nil
function C.menu(on)
    if C.state == "load" or C.state == "starting" or C.state == "leaving" then return end
    if type(on) == "string" then
        if C.open and C.sec == on then on = false
        else C.sec = on; Menu.show(C, on); on = true end
    end
    if on == nil then on = not C.open end
    if on == C.open then return end
    if on and C.state == "run" then C.pausedAt = C.rt; holdOn() end
    C.open = on
    if on then
        Menu.refresh(C)
        A.set(C.R.say, { opacity = 0 }); sayT = 0
    end
    A.to(C.R.menu, { opacity = on and 1 or 0 }, on and 0.35 or 0.3, A.EASE)
    C.R.menu.props.pointerEvents = on and "box-none" or "none"
    A.to(C.R.bar, { opacity = on and 0 or 1 }, on and 0.25 or 0.8, A.EASE)
    C.R.bar.props.pointerEvents = on and "none" or "box-none"
    -- (scheme B: the title's words, the HUD and the toast are clipped away under the menu at once (template.html
    -- `#app.mb.menuopen ... clip-path`); the shade and the title's left column stay, under the blurred backdrop)
    if C.state == "title" then
        A.set(C.R.title, { opacity = on and 0 or 1 })
        C.R.title.props.pointerEvents = on and "none" or "box-none"
    elseif C.state == "run" then
        A.set(C.R.hud, { opacity = on and 0 or 1 })
    end
    Hud.menuOpen(C, on)
    rootClickable()
    -- the view keys stay the skier's only while the menu is shut
    local V = mod("camera.Views")
    if type(V) == "table" then V.inputOn = not on end
    if not on and hold then holdOff() end
end

--- Back to the gate and the title page (the picture dips to black first).
function C.toTop()
    if C.state ~= "run" then return end
    C.state = "leaving"
    hold = nil
    C.open = false
    A.to(C.R.menu, { opacity = 0 }, 0.3, A.EASE); C.R.menu.props.pointerEvents = "none"
    Hud.menuOpen(C, false)
    A.to(C.R.cut, { opacity = 1 }, 0.26, A.EASE)
    cut = { t = 0, stage = 9, n = 0, fn = nil }
end

local function finishTop()
    if G then
        if G.reset then pcall(G.reset) end
        G.mode = "title"
    end
    -- back at the top: the game's own traces (tracks, spray) are cleared by the host
    if C.hooks and C.hooks.onReset then
        local ok, err = pcall(C.hooks.onReset)
        if not ok then print("[ui.App] onReset failed: " .. tostring(err)) end
    end
    if Input and Input.clear then Input.clear() end
    C.state = "title"
    back = nil
    if appRef then appRef.resumeK = 1.0 end
    local V = mod("camera.Views")
    if type(V) == "table" then V.inputOn = true end
    C.rebuild()
    Title.titleIn(C, true)
    A.set(C.R.cut, { opacity = 1 })
    cut = { t = 0, stage = 1, n = 0, fn = nil }
    -- (the original's hush(level, 0.4) under the title; the mute is setMuted's alone, so the volume goes back to 1)
    local Au = audio()
    if Au and Au.setPaused then pcall(Au.setPaused, false) end
    if Au and Au.setVolume then pcall(Au.setVolume, 1) end
    Store.flush(true)
    if C.hooks.onTop then pcall(C.hooks.onTop) end
end

--- A change of place shown as a cut: dip to black (0.16 s), fn, two frames unseen, back (0.45 s).
---@param fn function
function C.cutTo(fn)
    if cut then return false end
    A.to(C.R.cut, { opacity = 1 }, 0.16, A.LINEAR)
    cut = { t = 0, stage = 0, n = 0, fn = fn }
    return true
end

-- ---------------------------------------------------------------- another mountain (the original's App.swap veil)
--- Go to the mountain with this seed: the veil closes over the picture (0.2 s), the hook lays it out, the veil lifts
--- (0.65 s) on the skier at the gate, pushing off again by itself if a run was on.
---@param seed integer
function C.newMountain(seed)
    if veil or cut or not C.hooks.newMountain then return false end
    if C.state ~= "title" and C.state ~= "run" then return false end
    veil = { t = 0, stage = 0, n = 0, seed = seed, run = C.state == "run" and not hold }
    if hold then hold.moved = true end
    A.to(C.R.veil, { opacity = 1 }, 0.2, A.LINEAR)
    return true
end

--- A mountain from 滑过的山 (the same one again just says its name).
---@param id string
function C.pickMountain(id)
    if not Course or not Course.mountains then return end
    for _, m in ipairs(Course.mountains) do
        if m.id == id then
            if Course.seed == m.seed then C.sayMountain(); return end
            C.newMountain(m.seed)
            return
        end
    end
end

-- ---------------------------------------------------------------- settings
function C.setSound(on)
    C.soundOn = on and true or false
    local Au = audio()
    if Au then
        if Au.setMuted then pcall(Au.setMuted, not C.soundOn) end
    end
    if C.R.sndIcon then
        C.R.sndIcon:SetIcon(C.soundOn and require("ui.Icons").soundOn or require("ui.Icons").soundOff)
        C.R.sndIcon:SetColor(C.soundOn and S.snow(0.86) or S.DIM)
    end
    if C.open then Menu.refresh(C) end
end

local QORDER = { "auto", 0, 1, 2 }
local QNAME = { [0] = "高", [1] = "均衡", [2] = "流畅" }
function C.qualityLabel()
    if C.quality == "auto" then return "画质 自动" end
    return "画质 " .. QNAME[C.quality]
end
function C.cycleQuality()
    local i = 1
    for k, v in ipairs(QORDER) do if v == C.quality then i = k end end
    C.quality = QORDER[i % #QORDER + 1]
    Store.set("quality", C.quality); Store.flush(true)
    local Q = quality()
    if Q and Q.select then pcall(Q.select, C.quality)
    elseif C.hooks.quality then pcall(C.hooks.quality, C.quality) end
    Menu.refresh(C)
end

function C.setRide(r)
    if r ~= "a" and r ~= "b" then return end
    C.ride = r
    Store.set("ride", r); Store.flush(true)
    if G and G.setRide then pcall(G.setRide, r) elseif G then G.ride = r end
    Menu.refresh(C)
end

function C.setLang(lang)
    I18N.set(lang)
end

-- the views: picked by name in 设置, or stepped through (V is camera/Views.lua's own; the touch glyph over the jump)
function C.setView(id)
    if G and G.setView then pcall(G.setView, id) end
    Menu.refresh(C)
end
function C.nextView(dir)
    if not (G and G.nextView) then return end
    pcall(G.nextView, dir or 1)
    local name = ""
    for _, v in ipairs(G.views or {}) do if v.id == G.view then name = v.name end end
    C.say("视角", name)
end

-- ---------------------------------------------------------------- keys (19_ui.js keydown)
local function keys()
    if not input then return end
    if input:GetQualifierDown(QUAL_CTRL) or input:GetQualifierDown(QUAL_ALT) then return end
    local function mute(code) if Input and Input.muteKey then Input.muteKey(code) end end
    local enter = input:GetKeyPress(KEY_RETURN) or input:GetKeyPress(KEY_KP_ENTER)
    local space = input:GetKeyPress(KEY_SPACE)
    if input:GetKeyPress(KEY_ESCAPE) then
        if C.open then C.menu(false)
        elseif C.state == "run" or C.state == "title" then C.menu(true) end
        return
    end
    if C.open and (enter or space) then
        mute(enter and KEY_RETURN or KEY_SPACE)
        if C.state == "title" then C.go() else C.menu(false) end
        return
    end
    if (enter or space) and C.state == "title" then
        mute(enter and KEY_RETURN or KEY_SPACE)
        C.go()
        return
    end
    if input:GetKeyPress(KEY_M) then C.setSound(not C.soundOn); return end
    if input:GetKeyPress(KEY_F) and C.fsAvail() then C.toggleFullscreen(); return end
    if (C.state == "title" or C.state == "run") and input:GetKeyPress(KEY_H) then C.menu("keys") end
end

-- ---------------------------------------------------------------- per frame
local function timers(dt)
    -- the cut (0: dipping, 1: two frames unseen, 2: coming back, 9: leaving for the title)
    if cut then
        cut.t = cut.t + dt
        if cut.stage == 0 then
            if cut.t >= 0.16 then
                cut.stage = 1
                if cut.fn then pcall(cut.fn) end
            end
        elseif cut.stage == 9 then
            if cut.t >= 0.3 then finishTop() end
        elseif cut.stage == 1 then
            cut.n = cut.n + 1
            if cut.n >= 2 then cut.stage = 2; cut.t = 0; A.to(C.R.cut, { opacity = 0 }, 0.45, A.INOUT) end
        else
            if cut.t >= 0.45 then cut = nil end
        end
    end
    -- the veil of a change of mountain
    if veil then
        veil.t = veil.t + dt
        if veil.stage == 0 and veil.t >= 0.2 then
            veil.stage = 1
            local ok, err = pcall(C.hooks.newMountain, veil.seed)
            if not ok then print("[ui.App] newMountain failed: " .. tostring(err)) end
            if G and G.reset then pcall(G.reset) end
            if G and not veil.run and G.mode ~= "hold" then G.mode = G.mode == "run" and "run" or G.mode end
            Hud.settle(C)
        elseif veil.stage == 1 then
            veil.n = veil.n + 1
            if veil.n >= 2 then
                veil.stage = 2; veil.t = 0
                if veil.run and not hold then launch() end
                A.to(C.R.veil, { opacity = 0 }, 0.65, A.SMOOTH)
                C.sayMountain()
                if C.open then Menu.refresh(C) end
            end
        elseif veil.stage == 2 and veil.t >= 0.65 then
            veil = nil
        end
    end
    -- the world eased back in after the menu: 0.3 -> 1 of its speed over 0.8 s
    if back then
        back.t = back.t + dt
        local k = math.min(1, back.t / 0.8)
        local s = k * k * (3 - 2 * k)
        if appRef then appRef.resumeK = 0.3 + 0.7 * s end
        if k >= 1 then back = nil end
    end
    if sayT > 0 then
        sayT = sayT - dt
        if sayT <= 0 then A.to(C.R.say, { opacity = 0, translateX = -10 }, 0.5, A.OUT) end
    end
end

--- Once a frame, first thing in Update (before Input.update). dt: the real frame time (s).
---@param dt number
function App.frame(dt)
    C.rt = C.rt + dt
    local w, h = S.size()
    if math.abs(w - lastW) > 0.5 or math.abs(h - lastH) > 0.5 then C.rebuild() end
    if C.state ~= "load" then
        keys()
        -- (the player taken away: another window, another app. The run waits)
        if C.state == "run" and not C.open and not C.noFocusPause and input and input.HasFocus and not input:HasFocus() then C.menu(true) end
    end
    timers(dt)
    Title.frame(C, dt)
    if C.state ~= "load" then Hud.frame(C, dt) end
    if C.open then Menu.frame(C, dt) end
    A.update(dt)
    -- the menu's blurred backdrop is made while the menu shows at all (opening, open, fading out)
    local mw = C.R.menu
    Backdrop.frame(C.open or (mw ~= nil and (mw.props.opacity or 0) > 0.001 and mw.props.visibility ~= "hidden"))
    Store.flush(false)
end

-- ---------------------------------------------------------------- start-up
--- Set up the interface (UI.Init with the original's faces) and show the loading page.
---@param opts table|nil { app = main's App table (resumeK is written), hooks = {...}, dev = bool, backdrop = widget,
--- noFocusPause = bool (tests only) }
function App.init(opts)
    opts = opts or {}
    appRef = opts.app
    C.hooks = opts.hooks or {}
    C.dev = opts.dev and true or false
    C.noFocusPause = opts.noFocusPause and true or false          -- (tests: screenshots taken while other windows have the focus)
    App.backdrop = opts.backdrop
    -- (UI.Scale.DPR: one base pixel = one CSS pixel of the original on every screen. DEFAULT would shrink the whole
    -- interface by up to 0.625 on phones, where the original keeps its CSS sizes and its 44 px touch targets)
    UI.Init({ fonts = S.FONTS, scale = UI.Scale.DPR })
    S.setupFallbacks(UI.GetNVGContext())
    -- the settings kept on this device
    local q = Store.get("quality", "auto")
    if q == "auto" or q == 0 or q == 1 or q == 2 then C.quality = q end
    local r = Store.get("ride", G and G.ride or "a")
    if r == "a" or r == "b" then C.ride = r end
    if G then
        if G.setRide then pcall(G.setRide, C.ride) else G.ride = C.ride end
    end
    if C.quality ~= "auto" then
        local Q = quality()
        if Q and Q.select then pcall(Q.select, C.quality) elseif C.hooks.quality then pcall(C.hooks.quality, C.quality) end
    end
    I18N.on(function() C.rebuild() end)
    C.rebuild()
end

--- The loading page's progress (0..1) and the name of the stage (the original's Chinese stage names: 醒来, 磨雪,
--- 远山与城市, 立起天空, 林子里有鹿, 种树, 点亮星云, 调音, 调光, 铺雪, 第一缕光).
--- TODO(port): main.lua builds everything inside Start(), before the first frame, so the page is never seen; the
--- boot has to be split over frames (one stage per Update) and report here.
---@param f number
---@param stage string|nil
function App.loading(f, stage)
    C.loadF = f
    if stage then C.loadStage = stage end
    local R = C.R
    if stage and R.loadStage then R.loadStage:SetText(I18N.t(stage)) end
    -- (the bar itself eases toward f in Title.frame, as the original's 0.5 s transform transition)
end

--- The first frame is on the screen: it comes up out of the dark (1.6 s) and the title is set over it.
function App.ready()
    if C.state ~= "load" then return end
    C.state = "title"
    if G and G.mode ~= "title" then G.mode = "title" end
    local R = C.R
    layerOn(R.load, false)
    A.to(R.veil, { opacity = 0 }, 1.6, A.SMOOTH)
    A.to(R.shade, { opacity = 1 }, 1.2, A.EASE)
    if C.L.wide then A.to(R.shadeLeft, { opacity = 1 }, 1.4, A.EASE) end
    layerOn(R.title, true)
    Title.titleIn(C, true)
    A.to(R.bar, { opacity = 1 }, 0.8, A.EASE)
    R.bar.props.pointerEvents = "box-none"
    rootClickable()
    C.sayMountain()
end

--- The run state for others: 'load' | 'title' | 'starting' | 'run' | 'leaving'; and whether the menu is up.
---@return string, boolean
function App.state() return C.state, C.open end

--- Whether a change of mountain (the veil) or a cut to black is under way (the photo mode waits: 19d_photo.js P.can).
---@return boolean
function App.busy() return veil ~= nil or cut ~= nil end

--- Open the menu (pause) from outside (e.g. the app sent to the background).
function App.pause() if C.state == "run" and not C.open then C.menu(true) end end

--- Start a run as 出发 does (tests, the dev pilot).
function App.go() C.go() end

--- Say something in the small toast (key and value in Chinese; translated).
---@param k string
---@param v string|nil
function App.say(k, v) C.say(k, v) end

--- Whether a touch / click at (px, py) physical pixels lands on a widget (for Input.isOverUI).
---@param px number
---@param py number
---@return boolean
function App.isOverUI(px, py)
    local k = UI.GetScale()
    if C.state == "title" and not C.open then return true end          -- (the title page takes every press: 出发)
    local wdg = UI.FindWidgetAt(px / k, py / k)
    return wdg ~= nil and wdg ~= root
end

return App
