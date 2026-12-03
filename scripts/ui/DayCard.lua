-- The day card, at sunset and at sunrise (template.html #day, 19_ui.js dayShow / dayFrame and the clock watch in
-- spTick): the run so far set like a film title. "DAY 1 · SUNSET" drawing its spacing in, 日落 / 日出 in the light Song,
-- an amber rule, then 落差 / 距离 / 极速 / 飞行 running up from 0 one after another; five seconds, then it goes. While
-- it is up the speed and the clock step back to 30 % and the drop leaves (the card's own 落差 stands for it).
-- It comes only when the day reaches the mark by itself (the clock running at its own pace for a second before it)
-- and the run has lasted 20 s; never over the name of a run (it waits up to 8 s for that card to go).
--
-- DayCard.build(C, kids) adds its widgets to the HUD; DayCard.tick(C, gdt) watches the clock (game time);
-- DayCard.frame(C, dt) runs it (real time); DayCard.up(C) says whether it is on screen.

local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local W = require("ui.Widgets")
local A = require("ui.Anim")
local I18N = require("ui.I18N")

local D = {}
local F = S.F
local floor, max, min = math.floor, math.max, math.min

local function sat(x) return x < 0 and 0 or (x > 1 and 1 or x) end

local function fmt(v, dp)
    if dp and dp > 0 then return string.format("%." .. dp .. "f", v) end
    local s = tostring(floor(v + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

--- Make the card's widgets (hidden) into the HUD's children list.
---@param C table
---@param kids table
function D.build(C, kids)
    local R, L = C.R, C.L
    local en = C.en()
    R.dayKpx = S.cv(9, 1.5, 12)
    R.dayTpx = S.cv(30, 8, 66)
    R.dayK = W.Text { text = "", face = F.lat5, px = R.dayKpx, ls = 0.9, color = S.DIM, shadow = S.shade(18, 0.62) }
    R.dayT = W.Text { text = "", face = en and F.corm5 or F.song3, px = R.dayTpx, ls = en and 0.12 or 0.62, lh = 1.04,
        marginTop = S.cv(6, 1.5, 13), shadow = S.shade(18, 0.62) }
    R.dayRule = W.Bar { width = S.cv(26, 4, 44), height = 1, k = 0, color = S.SUN,
        marginTop = S.cv(11, 2.6, 22), marginBottom = S.cv(11, 2.4, 20) }
    R.dayFs = UI.Panel { flexDirection = "row", gap = S.cv(18, 3.8, 42), pointerEvents = "none", children = {} }
    -- (the corner it stands in is shaded while it is there: left -gl, right -55 %, top -42 %, bottom -34 % of the card,
    -- the card's size estimated from its type sizes: four figures and their gaps, four lines)
    local bpx = S.cv(20, 4.5, 38)
    local cw = 4 * bpx * 2.4 + 3 * S.cv(18, 3.8, 42)
    local chh = R.dayKpx * 1.25 + S.cv(6, 1.5, 13) + R.dayTpx * 1.04 + S.cv(11, 2.6, 22) + S.cv(11, 2.4, 20) + 1 + bpx + S.cv(5, 1.1, 9) + S.cv(9, 1.45, 12) * 1.25
    R.dayShade = W.Radial { position = "absolute", left = -L.gl, top = -0.42 * chh, width = L.gl + cw * 1.55, height = chh * 1.76,
        cx = 0.24, cy = 0.56, stops = { { 0, S.ink(0.36) }, { 0.45, S.ink(0.15) }, { 0.72, S.ink(0) } }, opacity = 0 }
    R.day = UI.Panel { position = "absolute", left = L.gl, pointerEvents = "none", opacity = 0,
        children = { R.dayShade, R.dayK, R.dayT, R.dayRule, R.dayFs } }
    if L.desk then R.day:SetStyle({ bottom = L.gb + L.spd * 0.9 + 40 + S.cv(22, 5, 54) })
    else R.day:SetStyle({ top = L.gt + L.spd * 0.9 + 54 }) end
    -- TODO(port): held in the hands the original mirrors the card to the right while the sun is in the left half of the
    -- picture (Render.G sunScr): needs the sun's screen position from the sky port
    kids[#kids + 1] = R.day
end

--- Whether the card is on screen (the run cards wait for it).
---@param C table
---@return boolean
function D.up(C)
    local d = C.run and C.run.day
    return d ~= nil and d.t < 5
end

--- On the game's clock: has the day reached sunset or sunrise by itself? (19_ui.js spTick, the first block)
---@param C table
---@param gdt number
function D.tick(C, gdt)
    local r, G = C.run, C.G
    if not r or not (gdt > 0) or not G or G.mode == "hold" then return end
    local Clock = C.mod("core.Clock")
    if not Clock or not Clock.times then return end
    local ck, cyc = Clock.clock, Clock.cycle or 1440
    local rate = Clock.rate
    local own = G.mode == "run" and (rate == nil or (rate > 0 and rate <= 1))
    if not own or r.clock == nil or ck < r.clock or ck - r.clock > 2 then
        r.nat = ck
    else
        for _, rise in ipairs({ false, true }) do
            local m0 = rise and Clock.times.sunrise or Clock.times.sunset
            local m = m0 + cyc * floor((ck - m0) / cyc)
            if m > r.clock and m >= (r.nat or ck) + 1 then
                if rise then r.days = (r.days or 1) + 1 end
                if r.tot and r.tot.t >= 20 then r.dayQ = { rise = rise, day = r.days or 1, w = 0 } end
            end
        end
    end
    r.clock = ck
end

local function show(C, q)
    local R, r = C.R, C.run
    local T = r.tot
    local en = C.en()
    local figs = { { max(0, T.drop), 0, "落差 M" } }
    if T.dist < 1000 then figs[#figs + 1] = { max(0, T.dist), 0, "距离 M" } else figs[#figs + 1] = { T.dist / 1000, 1, "距离 KM" } end
    figs[#figs + 1] = { T.v * 3.6, 0, "极速 KM/H" }
    if T.air > 0 then figs[#figs + 1] = { T.air, 0, "飞行 M" } end
    R.dayK:SetText("DAY " .. q.day .. (en and "" or (" · " .. (q.rise and "SUNRISE" or "SUNSET"))))
    R.dayT:SetText(I18N.t(q.rise and "日出" or "日落"))
    R.dayFs:ClearChildren()
    local d = { t = 0, f = {}, out = false }
    local bpx, spx = S.cv(20, 4.5, 38), S.cv(9, 1.45, 12)
    for i, f in ipairs(figs) do
        -- (each figure keeps the width of its whole value while it runs up, so nothing beside it moves)
        local b = W.Text { text = fmt(f[1], f[2]), face = F.lat3, px = bpx, ls = 0.01, lh = 1.0, shadow = S.shade(18, 0.62) }
        local col = UI.Panel { alignItems = "flex-start", pointerEvents = "none", opacity = 0, translateY = 6, children = {
            b, W.Text { text = I18N.t(f[3]), face = F.lat5, px = spx, ls = 0.3, color = S.DIM, marginTop = S.cv(5, 1.1, 9), shadow = S.shade(18, 0.62) },
        } }
        R.dayFs:AddChild(col)
        d.f[i] = { el = b, col = col, v = f[1], dp = f[2], k = -1 }
        A.to(col, { opacity = 1 }, 0.8, A.EASE, 0.85 + 0.12 * (i - 1))
        A.to(col, { translateY = 0 }, 1.0, A.OUT, 0.85 + 0.12 * (i - 1))
    end
    r.day = d
    -- (in order: the small line, the title (rising 10 px), the rule, the figures; the spacing draws in meanwhile)
    A.set(R.day, { opacity = 1 })
    A.set(R.dayK, { opacity = 0 }); A.to(R.dayK, { opacity = 1 }, 0.9, A.EASE)
    A.set(R.dayT, { opacity = 0, translateY = 10 }); A.to(R.dayT, { opacity = 1 }, 0.9, A.EASE, 0.2); A.to(R.dayT, { translateY = 0 }, 1.1, A.OUT, 0.2)
    A.set(R.dayRule, { k = 0, opacity = 1 }); A.to(R.dayRule, { k = 1 }, 1.1, A.OUT, 0.55)
    A.to(R.dayShade, { opacity = 1 }, 1.1, A.EASE)
    -- the live numbers step back: the speed and the clock to 30 %, the drop leaves
    A.to(R.spdBox, { opacity = 0.3 }, 1.2, A.EASE)
    if R.dropBox then A.to(R.dropBox, { opacity = 0 }, 1.2, A.EASE) end
    A.to(R.clock, { opacity = 0.3 }, 1.2, A.EASE)
end

local function hide(C)
    local R = C.R
    A.to(R.dayK, { opacity = 0 }, 0.9, A.EASE)
    A.to(R.dayT, { opacity = 0 }, 0.9, A.EASE)
    A.to(R.dayRule, { opacity = 0 }, 0.9, A.EASE)
    A.to(R.dayShade, { opacity = 0 }, 1.4, A.EASE)
    for _, f in ipairs(C.run.day.f) do A.to(f.col, { opacity = 0 }, 0.8, A.EASE) end
    A.to(R.spdBox, { opacity = 1 }, 1.2, A.EASE)
    if R.dropBox then A.to(R.dropBox, { opacity = 1 }, 1.2, A.EASE) end
    A.to(R.clock, { opacity = 1 }, 1.2, A.EASE)
end

local EASE_LS = A.OUT

--- Real time: start the card when its hour has come (once the run's name is out of the way), run it.
---@param C table
---@param dt number
function D.frame(C, dt)
    local R, r = C.R, C.run
    if not r then return end
    if r.dayQ and not r.day then
        r.dayQ.w = r.dayQ.w + dt
        if (r.segT or -1) <= -1 or r.dayQ.w > 8 then show(C, r.dayQ); r.dayQ = nil end
    end
    local d = r.day
    if not d then return end
    d.t = d.t + dt
    -- the spacing drawn in: .9 -> .5 em (1.8 s), the title .62 -> .42 em from 0.2 s (Chinese only)
    local k1 = EASE_LS(sat(d.t / 1.8))
    R.dayK:SetStyle({ letterSpacing = S.ls(0.9 - 0.4 * k1, R.dayKpx) })
    if not C.en() then
        local k2 = EASE_LS(sat((d.t - 0.2) / 1.8))
        R.dayT:SetStyle({ letterSpacing = S.ls(0.62 - 0.2 * k2, R.dayTpx) })
    end
    for i, f in ipairs(d.f) do
        local k = sat((d.t - 0.95 - 0.12 * (i - 1)) / 0.85)
        if k ~= f.k then f.k = k; f.el:SetText(fmt(f.v * (1 - (1 - k) ^ 3), f.dp)) end
    end
    if d.t >= 5 and not d.out then d.out = true; hide(C) end
    if d.t >= 6.4 then r.day = nil; A.set(R.day, { opacity = 0 }) end
end

--- The menu held the run: the card steps aside (and comes back for the rest of its time).
---@param C table
---@param held boolean
function D.held(C, held)
    local R = C.R
    if R.day and C.run and C.run.day then A.to(R.day, { opacity = held and 0 or 1 }, 0.3, A.EASE) end
end

return D
