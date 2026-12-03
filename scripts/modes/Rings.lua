-- The ring challenge (光圈挑战): port of Cold Smoke src/92_rings.js. Two lines per mountain (速降线 down the run,
-- 越野线 through the trees beside it) from the gate to station 12, rings laid by modes/RingPlan.lua, passed or
-- missed as the original judges them, the clock with 1.5 s off per ring passed, splits per station, the finish
-- (banner, the hockey stop, the result card), records on this device. On for every player, as in the original.
--
-- Files: modes/RingPlan.lua (where the rings go), modes/RingFx.lua (how they look: grains, flames, columns, light
-- on the snow), modes/RingsUI.lua (the clock at the top, the count-down, the banner, the result card, the 挑战
-- panel and the title's "my best" card). modes/Replay.lua and modes/RouteCard.lua hang on Rings.hooks.
--
-- main.lua (see docs/port/verify-modes.md for the exact lines):
--   Rings.init(scene)                 in Start(), after the UI (UIApp.init) and the game parts are required
--   Rings.frame(rt)                   once a frame after the game update / events, before Globals.push (rt: real s)
--   hooks.challenge = Rings.openPicker  in UIApp.init's hooks: the 挑战 button and the menu's 挑战 line
--
-- Time: the rings run on the real clock (the original's performance.now()), held still while the game is held.
-- Coordinates: the original's (x right, y up, downhill = -z, s = -z).

local G = require("core.Game")
local Course = require("core.Course")
local Input = require("core.Input")
local RingPlan = require("modes.RingPlan")

local floor, abs, min, max, sqrt = math.floor, math.abs, math.min, math.max, math.sqrt
local sin, cos, atan = math.sin, math.cos, math.atan

local function opt(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == "table" then return m end
    return nil
end

local function cl(v, a, b) return max(a, min(b, v)) end
local function ease(x) x = cl(x, 0, 1); return 1 - (1 - x) ^ 3 end
local function hypot(a, b, c) c = c or 0; return sqrt(a * a + b * b + c * c) end

local RG = {
    on = false, rings = {}, passed = 0, missed = 0, streak = 0, n = 0,
    hooks = { go = {}, finish = {} }, cardButtons = {},
    drawList = {}, chal = false, pkSel = nil, pkOpen = false,
}
local Rings = RG

local AHEAD = 4
local COLK = { 1, 0.4, 0.13 }
RG.COLK = COLK
local YAWMAX = 55 * math.pi / 180

-- ---------------------------------------------------------------- the lines (L503-L527)
local LINES = { a = { n = 12, name = "速降线" }, x = { n = 12, name = "越野线" } }
local BON = { a = 1.5, b = 1.5, c = 1.5 }
local DNAME = { a = "轻松", b = "标准", c = "难" }
local DNEXT = { a = "b", b = "c" }
local HC = { a = { a = 15, b = 10, c = 0 }, x = { a = 0, b = 0, c = 0 } }
local function hcOf(id, df)
    local h = HC[id] or {}
    local function v(k) return max(0, h[k] or 0) end
    if df == "c" then return 0 end
    if df == "b" then return v("b") end
    return max(v("a"), v("b"))
end
RG.LINES, RG.BON, RG.DNAME, RG.DNEXT, RG.HC, RG.hcOf = LINES, BON, DNAME, DNEXT, HC, hcOf
RG.PICK = { { "a", "速降线", "沿主路，从山顶到山脚" }, { "x", "越野线", "钻树林、走侧道，从山顶到山脚" } }

-- L: the line being skied (L524)
local L = { id = nil, diff = nil, st = "idle", seed = 1, fin = false, sEnd = 0, segs = nil, cut = {}, names = {}, split = {},
    ci = 0, pen = 0, missSeen = 0, cT = 0, lastF = 0, rec = nil, n = 12 }
RG.line = L

-- the player's pick of difficulty (the original's Variants 'ringdiff', default b), kept on this device
local Store = opt("ui.Store")
local diff_ = "b"
local function diffKey() return diff_ end
RG.diffKey = diffKey
function RG.setDiff(d)
    if d ~= "a" and d ~= "b" and d ~= "c" then return end
    diff_ = d
    if Store then Store.set("ringdiff", d) end
end

-- words in the language of the moment (00a_i18n.js T / tx)
local I18N = opt("ui.I18N")
local function T(s) return I18N and I18N.t(s) or s end
local function isEN() return I18N ~= nil and I18N.en() end
local function tx(zh, en) return isEN() and en or zh end
local function TN(s) local a, b = string.match(s or "", "^(%d+ )(.+)$"); if a then return a .. T(b) end return T(s) end
RG.T, RG.tx, RG.TN, RG.isEN = T, tx, TN, isEN

--- m:ss.xx (L526)
local function fmt(t)
    t = max(0, t)
    local m = floor(t / 60)
    local r = t - m * 60
    return m .. ":" .. (r < 10 and "0" or "") .. string.format("%.2f", r)
end
--- signed difference: −0.42 / +0.42 / 持平 (L527)
local function sgn(d)
    if abs(d) < 0.005 then return tx("持平", "even") end
    return (d < 0 and "−" or "+") .. string.format("%.2f", abs(d))
end
RG.fmt, RG.sgn = fmt, sgn
-- (JS +x.toFixed(1): one decimal, no trailing zero)
local function fix1(x)
    local s = string.format("%.1f", x)
    s = s:gsub("%.0$", "")
    return s
end
RG.fix1 = fix1

-- ---------------------------------------------------------------- the planner, ids, reset
local serial = 0
function RG.nextId() local i = serial; serial = serial + 1; return i end
local plan = RingPlan.new(RG, L)
RG.plan = plan
local lastS, lastT = nil, 0.0

local function reset()
    RG.rings = {}
    RG.passed, RG.missed, RG.streak = 0, 0, 0
    plan.rnd = L.id and L.seed or (1 + floor((os.time() * 1000) % 100000))
    lastS = nil
    RG.drawList = {}
    plan.reset()
    L.fin = false
end
RG.reset = reset

-- ---------------------------------------------------------------- sound
local function audio() return opt("audio.Audio") end
local function ringNote(k, fin, side)
    local A = audio()
    if A and A.ring then pcall(A.ring, k, fin, side) end
end
local function beep(f, d, g)
    local A = audio()
    if A and A.beep then pcall(A.beep, f, d, g) end
end
RG.beep = beep

-- ---------------------------------------------------------------- the UI side (modes/RingsUI.lua installs RG.view)
local NOP = function() end
RG.view = setmetatable({}, { __index = function() return NOP end })

-- ---------------------------------------------------------------- each ring faces the line through it (L331-351)
local function aim(S, s)
    local prev = nil
    local rings = RG.rings
    for i = 1, #rings do
        local r = rings[i]
        if not r.skip then
            local rx = r.x0 or r.x
            if r.pvS == nil then
                if prev then r.pvX = prev.x0 or prev.x; r.pvS = prev.s
                else r.pvX = S.p[1]; r.pvS = min(s, r.s - 20) end
            end
            if not r.yawFix then
                if r.fin then r.yaw = 0; r.yawFix = true
                else
                    local nx = nil
                    for k = i + 1, #rings do if not rings[k].skip then nx = rings[k]; break end end
                    local ix, is = rx - r.pvX, max(1, r.s - r.pvS)
                    local li = hypot(ix, is)
                    ix = ix / li; is = is / li
                    local ax, as = ix, is
                    if nx then
                        local ox, os2 = (nx.x0 or nx.x) - rx, max(1, nx.s - r.s)
                        local lo = hypot(ox, os2)
                        ax = ax + ox / lo; as = as + os2 / lo
                        r.yawFix = true
                    end
                    r.yaw = RG.noYaw and 0 or cl(atan(ax, as), -YAWMAX, YAWMAX)
                    if r.yawFix then
                        local y = plan.floatY(rx, r.s, r.r, r.y0 or r.y, r.yaw)
                        if r.y0 ~= nil then r.y = r.y + y - r.y0; r.y0 = y else r.y = y end
                    end
                end
            end
            prev = r
        end
    end
end

local function isAhead(r) return r.pass ~= nil and r.pass < 0 end

-- ---------------------------------------------------------------- each frame, before the game draws (L278-325)
local lineFinish
local function update(T)
    local S = G.s
    local s = -S.p[3]
    if lastS ~= nil and (s < lastS - 30 or s > lastS + 200) then reset() end
    lastS = s
    do
        local keep = {}
        for _, r in ipairs(RG.rings) do if not (r.pass and r.pass >= 0 and T - r.pass > 2.4) then keep[#keep + 1] = r end end
        RG.rings = keep
    end
    for _, r in ipairs(RG.rings) do
        if not r.skip then
            if r.x0 == nil then r.x0 = r.x; r.y0 = r.y; r.ph = (r.id * 2.39996) % 6.283 end
            local w, p = T * 6.283, r.ph
            r.x = r.x0 + 0.09 * sin(w * 0.31 + p) + 0.04 * sin(w * 0.73 + p * 2.1)
            r.y = r.y0 + 0.07 * sin(w * 0.43 + p * 1.7) + 0.03 * sin(w * 0.91 + p * 0.6)
        end
    end
    local live = 0
    for _, r in ipairs(RG.rings) do if isAhead(r) then live = live + 1 end end
    local tries = 0
    while live < AHEAD and tries < 20 do
        -- (false: the cross-country plan is still being worked out)
        if plan.spawn(lastT) == false then break end
        local r = RG.rings[#RG.rings]
        if r.skip then RG.rings[#RG.rings] = nil else live = live + 1 end
        tries = tries + 1
    end
    aim(S, s)
    local ahead = {}
    for _, r in ipairs(RG.rings) do if isAhead(r) then ahead[#ahead + 1] = r end end
    local cur = ahead[1]
    if not cur then return end
    local v = max(6, S.speed or 0)
    local dCur = cur.s - s
    local OPEN = max(45, v * 3)
    if cur.grow < 0 and L.st ~= "count" and (dCur < OPEN or RG.passed + RG.missed == 0) then cur.grow = T end
    if cur.flowT == nil and not cur.fin and dCur < max(18, v * 1.0) then cur.flowT = T end
    local yw = cur.yaw or 0
    local ex, es = S.p[1] - cur.x, s - cur.s
    local dN = ex * sin(yw) + es * cos(yw)
    local dA = ex * cos(yw) - es * sin(yw)
    local easyK = RingPlan.easyL(RingPlan.lay(diffKey())) and 1.15 or 0.85
    if dN > -1.6 and cur.splash < 0 then
        local dy = (S.p[2] + 0.9) - cur.y
        cur.splash = T
        if cur.air then cur.hit = hypot(dA, dy) < cur.r else cur.hit = abs(dA) < cur.r * easyK end
    end
    if dN >= 0 or dCur < -6 then
        local dy = (S.p[2] + 0.9) - cur.y
        if cur.air then cur.hit = hypot(dA, dy) < cur.r else cur.hit = abs(dA) < cur.r * easyK end
        if cur.splash < 0 then cur.splash = T end
        if cur.fin then cur.hit = true; cur.pass = T; ringNote(0, true, 0); lineFinish(); return end
        cur.pass = T
        if cur.hit then RG.passed = RG.passed + 1 else RG.missed = RG.missed + 1 end
        RG.streak = cur.hit and (RG.streak or 0) + 1 or 0
        if cur.hit then ringNote(RG.streak - 1, false, dA / max(1, cur.r)) end
        if ahead[2] and ahead[2].grow < 0 and ahead[2].s - s < OPEN then ahead[2].grow = T end
    end
end

-- ---------------------------------------------------------------- what each ring is this frame (L353-389)
local CO = opt("camera.CameraOut")
local SkyLight = opt("sky.SkyLight")
local function prep(T)
    local S = G.s
    local s = -S.p[3]
    local cam = CO and CO.R.cam.pos or G.cam.pos
    local nightV = SkyLight and SkyLight.state and SkyLight.state.night or 0
    local night = cl(((nightV or 0) - 0.2) / 0.6, 0, 1)
    local ahead = {}
    for _, r in ipairs(RG.rings) do if isAhead(r) then ahead[#ahead + 1] = r end end
    local idxAhead = {}
    for i, r in ipairs(ahead) do idxAhead[r] = i - 1 end
    local cols = {}
    for _, q in ipairs(ahead) do
        if q.grow < 0 and not q.fin and not q.skip then cols[#cols + 1] = q; if #cols >= 3 then break end end
    end
    local colRank = {}
    for i, q in ipairs(cols) do colRank[q] = i end
    local dtP = min(0.1, max(0, T - (RG.prepT or T)))
    RG.prepT = T
    local list = {}
    for _, r in ipairs(RG.rings) do
        if not r.skip then
            local dist = hypot(r.x - cam[1], r.y - cam[2], -r.s - cam[3])
            local ord = (r.pass >= 0) and 0 or (idxAhead[r] or -1)
            local sz = sqrt(r.r / 4.5)
            local near = cl(1 - (dist - 25) / 280, 0.16, 1) ^ 1.2
            if r.fin and r.grow < 0 then r.grow = r.born - 1 end
            local grown = r.grow >= 0 and cl((T - r.grow) / 0.9, 0, 1) or 0
            local dis = r.splash >= 0 and cl((T - r.splash) / 2.2, 0, 1) or 0
            local ordK = ord <= 1 and 1 or (ord == 2 and 0.62 or 0.4)
            local flameA = r.fin and 0 or ((grown < 1 and (1 - cl((grown - 0.35) / 0.35, 0, 1)) or 0) * near * ordK * cl((T - r.born) / 0.6, 0, 1))
            local open = grown > 0.3 and ease((grown - 0.3) / 0.6) or 0
            local A = cl((grown - 0.3) / 0.3, 0, 1) * max(0.5, near)
            -- the column over each of the next three flames (Variants rflow g, 细高光柱)
            local nx, ap, bk = nil, 0, 0
            local abT = r.grow >= 0 and cl((T - r.grow) / 1.6, 0, 1) or 0
            local rk = colRank[r]
            local tgt = rk and COLK[rk] or (r.grow >= 0 and (r.colK or 0) or 0)
            if rk then r.colOn = true end
            r.colK = (r.colK == nil) and tgt or (r.colK + (tgt - r.colK) * min(1, dtP * 2.5))
            if not r.fin and abT < 1 and r.colOn and r.colK > 0.01 then bk = 1; nx = { r.x, r.y, -r.s, r.r }; ap = r.colK end
            list[#list + 1] = {
                r = r, nx = nx, ap = ap, bk = bk, ab = r.grow >= 0 and cl((T - r.grow) / 1.6, 0, 1) or 0, fmode = 7,
                fl = r.flowT and (T - r.flowT) or -1, dist = dist, c = { r.x, r.y, -r.s }, sz = sz, near = near, grown = grown,
                dis = dis, open = open, A = A, flameA = flameA, night = night, ord = ord,
                flameSc = (1 + 1.6 * ease(grown / 0.35)) * (ord <= 1 and 1 or (ord == 2 and 0.85 or 0.72)),
                tint = ord <= 1 and 0 or (ord == 2 and 1 or 2), hitK = (r.hit or r.splash < 0) and 1 or 0.5,
            }
        end
    end
    table.sort(list, function(a, b) return a.dist > b.dist end)
    RG.drawList = list
end
RG.prep = prep

-- ---------------------------------------------------------------- records (L711-L715): Store key per line, level, mountain
local function mapNow()
    if Course.mountainBySeed then
        local ok, m = pcall(Course.mountainBySeed)
        if ok then return m end
    end
    return nil
end
local function mapSuf()
    local m = mapNow()
    if m and m.id == "hanyan" then return "" end
    return ".s" .. tostring(Course.seed or 0)
end
local function recKeyOf(id, df) return "coldsmoke.line2." .. id .. "." .. df .. mapSuf() end
local function recLoad()
    if not Store then return nil end
    local r = Store.get(recKeyOf(L.id, diffKey()), nil)
    return type(r) == "table" and r or nil
end
local function recSave(r)
    if not Store then return end
    Store.set(recKeyOf(L.id, diffKey()), r)
    Store.flush(true)
end
function RG.bestOf(id, df)
    if not Store then return nil end
    local r = Store.get(recKeyOf(id, df), nil)
    return (type(r) == "table" and r.best) and r.best.score or nil
end
RG.mapNow = mapNow
function RG.mapLabel()
    local m = mapNow()
    if m then return isEN() and (m.en or m.zh) or m.zh end
    return tx("这座山", "this mountain")
end
function RG.mapLines() return { "a", "x" } end

-- ---------------------------------------------------------------- hooks for the replay / route card (L790-L794)
local function emit(k, o)
    for _, f in ipairs(RG.hooks[k] or {}) do
        local ok, e = pcall(f, o)
        if not ok then print("[Rings] hook " .. k .. ": " .. tostring(e)) end
    end
end
function RG.cardShow(on) if L.st == "done" then RG.view.cardShow(on and true or false) end end

-- ---------------------------------------------------------------- the line's life
local GS0 = nil           -- the game's own push-off (G.start before it was wrapped)

local function lineSetup()
    L.diff = diffKey(); L.st = "idle"; L.sEnd = 0; L.segs = nil; L.fin = false
    L.seed = 1 + ((string.byte(L.id or "x") * 7919 + string.byte(L.diff) * 104729) % 2147480000)
    RG.view.hideAll()
    RG.view.show(L.id ~= nil)
    RG.view.setTm("", false); RG.view.setSub("")
    reset()
end
local function lineArm()
    lineSetup()
    RG.view.show(true); RG.view.hideAll()
    L.st = "count"; L.cT = 0; L.lastK = 4; G.mode = "hold"
    RG.view.setTm(fmt(0), false)
    RG.view.setSub(T(LINES[L.id].name) .. " · " .. T(DNAME[L.diff]))
end
local function lineGo()
    L.st = "go"; L.pen = 0; L.split = {}; L.ci = 0; L.missSeen = 0; L.rec = recLoad()
    G.mode = "title"
    if GS0 then GS0() end
    plan.lineEnd()
    emit("go", { line = L.id, name = LINES[L.id].name, diff = L.diff, sEnd = L.sEnd })
end

-- the clock at the top while a line is skied, written by the run and by its replay (L798-807)
local function hudRun(t, passed, missed, p, finAhead)
    RG.view.setTm(fmt(max(0, t - passed * p)), false)
    local bo = fix1(passed * p)
    RG.view.setSub(tx("穿过 ", "Rings ") .. passed .. (passed > 0 and tx(" · 奖励 −" .. bo .. " 秒", " · bonus −" .. bo .. " s") or "")
        .. (missed > 0 and (tx(" · 漏 ", " · missed ") .. missed) or "") .. (finAhead and tx(" · 前方终点", " · finish ahead") or ""))
end
local function hudFin(score, passed, tot, bonus, miss)
    RG.view.setTm(fmt(score), true)
    RG.view.setSub(tx("光圈 ", "Rings ") .. passed .. " / " .. tot .. tx(" · 奖励 −" .. bonus .. " 秒", " · bonus −" .. bonus .. " s")
        .. ((miss and miss > 0) and "" or tx(" · 全部穿过", " · all rings")))
end
local function finBanner(score, txt)
    RG.view.banner(fmt(score), txt or "")
    beep(880, 0.25, 0.18)
    RG.pendingBeep = { t = 0.14, f = 1320, d = 0.6, g = 0.16 }
end
local function splitFlash(name, d, b)
    RG.view.split(TN(name or ""), fmt(d), b ~= nil and sgn(d - b) or nil, b ~= nil and d <= b)
end
local function missFlash(p) RG.view.miss("+" .. fix1(p)); beep(220, 0.22, 0.14) end

-- the replay (modes/Replay.lua), each frame: st = { t, passed, missed, finAhead, play, fin } (L818-L840)
local RS = { t = -1, ci = 0, miss = 0, done = false }
function RG.replayHud(st)
    if not st then
        RG.view.clearFlashes()
        if L.st == "done" and L.finHud then local f = L.finHud; hudFin(f.score, f.passed, f.tot, f.bonus, f.miss) end
        RG.view.show(L.st ~= "idle" and L.st ~= "free")
        RS.t = -1
        return
    end
    RG.view.show(true)
    local f = st.fin or {}
    local sp, nm, sb = f.splits or {}, f.names or {}, f.segBest or {}
    local p = f.bonus or BON[f.diff] or 1.5
    local fend = f.t ~= nil and f.t or math.huge
    local t = st.t
    local jump = RS.t < 0 or t < RS.t - 1e-4 or t - RS.t > 0.75
    if jump then
        RS.ci = 0
        while RS.ci < #sp - 1 and t >= sp[RS.ci + 1] do RS.ci = RS.ci + 1 end
        RS.miss = st.missed; RS.done = t >= fend - 1e-6
        RG.view.clearFlashes()
    end
    RS.t = t
    if st.missed > RS.miss then RS.miss = st.missed; if st.play then missFlash(p) end end
    while RS.ci < #sp - 1 and t >= sp[RS.ci + 1] do
        local i = RS.ci
        local d = sp[i + 1] - (i > 0 and sp[i] or 0)
        if st.play then splitFlash(nm[i + 1], d, sb[i + 1]) end
        RS.ci = RS.ci + 1
    end
    if t < fend - 1e-6 then RS.done = false; hudRun(t, st.passed, st.missed, p, st.finAhead); return end
    hudFin(f.score or 0, f.passed or 0, (f.passed or 0) + (f.missed or 0), fix1((f.passed or 0) * p), f.missed)
    if not RS.done then RS.done = true; if st.play then finBanner(f.score or 0, f.ban) end end
end

-- the skier stops by himself past the finish (L882-L895)
local function park(on)
    if on then
        local S = G.s
        S.v[1], S.v[2], S.v[3] = 0, 0, 0
        S.speed = 0; S.tuck = 0; S.lean = 0
        if S.leanV ~= nil then S.leanV = 0 end
        if S.beta ~= nil then S.beta = 0 end
        if S.charge ~= nil then S.charge = 0 end
        Input.script = 0; Input.faScript = 0
        G.mode = "park"; L.parked = true
        if L.st == "done" then L.cardT = 0.8 end
    elseif L.parked then
        L.parked = false
        if G.mode == "park" then G.mode = "run" end
    end
end
local function brake(on)
    if not on then
        if L.braking and L.braking ~= 0 then Input.script = nil; Input.faScript = nil; L.braking = 0 end
        park(false)
        return
    end
    local S = G.s
    L.braking = ((S.v[1] or 0) >= 0) and 1 or -1
    L.brakeT = 0; L.brakeV0 = nil
end

lineFinish = function()
    if L.st ~= "go" then return end
    L.st = "done"; L.tEnd = G.runT
    L.split[#L.split + 1] = L.tEnd
    brake(true)
    local p = BON[L.diff] or 2
    local miss = RG.missed
    local bonus = tonumber(fix1(RG.passed * p)) or 0
    local score = max(0, L.tEnd - bonus)
    local tot = RG.passed + RG.missed
    local seg = {}
    for i, t in ipairs(L.split) do seg[i] = t - (i > 1 and L.split[i - 1] or 0) end
    local old = L.rec
    local best = old and old.best or nil
    local segBest = (old and old.seg) or {}
    local isNew = (best == nil) or score < best.score - 1e-6
    local newSeg = {}
    for i, d in ipairs(seg) do newSeg[i] = (segBest[i] ~= nil) and min(segBest[i], d) or d end
    local rec = { best = isNew and { score = score, t = L.tEnd, miss = miss, tot = tot, date = os.time() * 1000 } or best,
        seg = newSeg, runs = ((old and old.runs) or 0) + 1 }
    recSave(rec)
    local banTxt
    if isNew then
        banTxt = best and tx("新纪录！快了 " .. string.format("%.2f", best.score - score) .. " 秒", "New record! " .. string.format("%.2f", best.score - score) .. " s faster")
            or tx("第一次完成", "First finish")
    else
        banTxt = tx("比最好慢 " .. string.format("%.2f", score - best.score) .. " 秒", string.format("%.2f", score - best.score) .. " s off your best")
    end
    hudFin(score, RG.passed, tot, fix1(bonus), miss)
    finBanner(score, banTxt)
    L.finHud = { score = score, passed = RG.passed, tot = tot, bonus = fix1(bonus), miss = miss }
    -- the card: what this run was, against the best before it
    local worst, wd = -1, 0
    local rows = {}
    for i, d in ipairs(seg) do
        local b = segBest[i]
        local df = b ~= nil and d - b or nil
        if df ~= nil and df >= 0.3 and df > wd then wd = df; worst = i end
        rows[i] = { n = L.names[i] or tostring(i), d = d, b = b, df = df }
    end
    local tips = {}
    if miss > 0 then tips[#tips + 1] = tx("漏了 " .. miss .. " 个圈，少减 " .. fix1(miss * p) .. " 秒", miss .. " rings missed: " .. fix1(miss * p) .. " s of bonus lost") end
    if worst >= 0 then tips[#tips + 1] = tx("最慢的一站：" .. rows[worst].n .. "，比最好慢 " .. string.format("%.2f", wd) .. " 秒", "Slowest stage: " .. TN(rows[worst].n) .. ", " .. string.format("%.2f", wd) .. " s off its best") end
    RG.view.card({
        line = T(LINES[L.id].name), diff = T(DNAME[L.diff]), score = fmt(score), isNew = isNew,
        dl = isNew and (best and tx("新纪录，快了 " .. string.format("%.2f", best.score - score) .. " 秒", "New record, " .. string.format("%.2f", best.score - score) .. " s faster")
            or tx("第一次完成，这就是你的纪录", "First finish: this is your record"))
            or tx("比最好慢 " .. string.format("%.2f", score - best.score) .. " 秒", string.format("%.2f", score - best.score) .. " s off your best"),
        figs = { { fmt(L.tEnd), tx("用时", "Time") }, { RG.passed .. " / " .. tot, tx("光圈", "Rings") }, { (bonus > 0 and "−" or "") .. fix1(bonus), tx("光圈奖励（秒）", "Ring bonus (s)"), true } },
        rows = rows, worst = worst, tip = table.concat(tips, tx("；", "; ")),
        best = fmt(rec.best.score), harder = DNEXT[L.diff] ~= nil,
    })
    emit("finish", { line = L.id, name = LINES[L.id].name, diff = L.diff, score = score, t = L.tEnd, bonus = p, missed = miss, passed = RG.passed,
        splits = { table.unpack(L.split) }, names = { table.unpack(L.names) }, isNew = isNew, segBest = { table.unpack(segBest) }, ban = banTxt })
    -- the card waits for the stop: 0.8 s after the skier stands parked, or 6 s whatever happens
    L.cardT = 6.0
end
RG.finishNow = function() lineFinish() end

local function cardIn() if L.st == "done" then RG.view.cardShow(true) end end

--- 再来一局: back to the gate (the dip to black), then the same line again.
function RG.lineRestart()
    brake(false); RG.view.hideAll(); L.st = "idle"
    local App = opt("ui.App")
    local C = App and App.C
    if C and C.state == "run" then
        C.toTop()
        RG.restartWait = 0
    end
end
--- 增加难度: one level harder, then again.
function RG.lineHarder()
    local n = DNEXT[L.diff]
    if not n then return end
    RG.setDiff(n)
    RG.lineRestart()
end
--- 继续滑: the card goes, the skis are given back, free skiing on.
function RG.lineFree()
    brake(false); RG.view.cardShow(false); L.st = "free"
    RG.view.setTm("", false); RG.view.setSub("")
end
function RG.cardOn() return L.st == "done" and RG.view.cardIsOn() end

-- each frame of a line (L902-L954)
local function lineFrame(T)
    if G.mode == "replay" then L.lastF = T; return end
    local dt = cl(T - (L.lastF ~= 0 and L.lastF or T), 0, 0.1)
    L.lastF = T
    if RG.pendingBeep then
        RG.pendingBeep.t = RG.pendingBeep.t - dt
        if RG.pendingBeep.t <= 0 then local b = RG.pendingBeep; RG.pendingBeep = nil; beep(b.f, b.d, b.g) end
    end
    if L.cardT then
        local App = opt("ui.App")
        local open = App and App.C and App.C.open
        if not open then L.cardT = L.cardT - dt end
        if L.cardT <= 0 then L.cardT = nil; cardIn() end
    end
    if L.braking and L.braking ~= 0 then
        if L.st == "done" and G.mode == "run" then
            L.brakeT = (L.brakeT or 0) + dt
            local S = G.s
            local v = hypot(S.v[1], S.v[2], S.v[3])
            if L.brakeV0 == nil then L.brakeV0 = max(v, 0.5); L.brakeDur = cl(L.brakeV0 / 11, 2, 3) end
            local u = cl(L.brakeT / L.brakeDur, 0, 1)
            local eas = u * u * (3 - 2 * u)
            Input.script = L.braking * min(1, L.brakeT / 0.35)
            Input.faScript = min(1, L.brakeT / 0.5)
            local vt = L.brakeV0 * (1 - eas)
            if not S.air and v > vt and v > 1e-3 then
                local k = vt / v
                S.v[1] = S.v[1] * k; S.v[2] = S.v[2] * k; S.v[3] = S.v[3] * k
            end
            if u >= 1 or (u > 0.5 and G.s.speed < 0.3) then park(true) end
        elseif L.st ~= "done" then
            brake(false)
        end
    end
    local title = G.mode == "title"
    if title and L.st ~= "idle" and L.st ~= "count" then L.st = "idle"; RG.view.hideAll() end
    RG.view.show(L.st ~= "idle" and L.st ~= "free")
    if L.st == "count" then
        if G.mode == "run" then G.mode = "hold" end
        local App = opt("ui.App")
        local held = App and App.C and App.C.open
        -- (the cross-country line waits at the gate until its way through the trees is worked out)
        if L.id == "x" and not plan.xReady(L.diff) then held = true end
        if not held then L.cT = L.cT + dt end
        local k = 3 - floor(L.cT / 0.8)
        if k ~= L.lastK then
            L.lastK = k
            if k >= 1 then RG.view.count(tostring(k), false); beep(660, 0.14, 0.16)
            else RG.view.count(tx("出发", "GO"), true); beep(1320, 0.35, 0.18); lineGo() end
        end
        return
    end
    if L.st == "go" then
        local s = -G.s.p[3]
        local p = BON[L.diff] or 2
        if RG.missed > L.missSeen then L.missSeen = RG.missed; missFlash(p) end
        L.pen = -RG.passed * p
        while L.ci < #L.cut - 1 and s >= L.cut[L.ci + 1] do
            local t = G.runT
            local d = t - (L.ci > 0 and L.split[L.ci] or 0)
            local b = L.rec and L.rec.seg and L.rec.seg[L.ci + 1]
            L.split[#L.split + 1] = t
            splitFlash(L.names[L.ci + 1], d, b)
            L.ci = L.ci + 1
        end
        local cur = nil
        for _, r in ipairs(RG.rings) do if isAhead(r) and not r.skip then cur = r; break end end
        hudRun(G.runT, RG.passed, RG.missed, p, cur ~= nil and cur.fin == true)
    end
end

-- ---------------------------------------------------------------- picking a line (L1151-L1168)
local function syncLine(lid)
    if lid ~= L.id or (lid and diffKey() ~= L.diff) then L.id = lid; lineSetup() end
end
RG.syncLine = syncLine
--- Start the line picked in the 挑战 panel: back on the title, the count-down follows 出发.
function RG.chalGo(id)
    id = id or RG.pkSel or "a"
    if not LINES[id] then id = "a" end
    RG.lineWant = id
    syncLine(id)
    RG.view.pick(false)
    RG.chal = true
    local App = opt("ui.App")
    if App and App.C then App.C.go() end
end
--- The 挑战 hook of the UI (title button, menu line): the panel on the title; from a run, back to the top first.
function RG.openPicker()
    local App = opt("ui.App")
    local C = App and App.C
    if not C then return end
    if C.state == "title" and not C.open then RG.view.pick(true); return end
    if C.state == "run" then
        if C.open then C.menu(false) end
        -- (菜单方案 B: during a line this is 重来这条线)
        if L.id and L.st ~= "idle" and L.st ~= "free" then RG.lineRestart(); return end
        C.toTop()
        RG.pickWait = 0
    end
end

-- ---------------------------------------------------------------- once a frame (L1205-L1224)
---@param rt number|nil real time (s); defaults to the engine's elapsed time
function RG.frame(rt)
    local Tn = rt or (time and time:GetElapsedTime()) or os.clock()
    -- (a line given up for the title: the next one waits for the title page, then 出发 with the line)
    local App = opt("ui.App")
    local C = App and App.C
    if RG.restartWait and C then
        RG.restartWait = RG.restartWait + (Tn - (RG.lastFrameT or Tn))
        if C.state == "title" and not C.open and RG.restartWait > 0.8 then
            RG.restartWait = nil
            if RG.lineWant then RG.chalGo(RG.lineWant) end
        elseif RG.restartWait > 20 then RG.restartWait = nil end
    end
    if RG.pickWait and C then
        RG.pickWait = RG.pickWait + (Tn - (RG.lastFrameT or Tn))
        if C.state == "title" and not C.open and RG.pickWait > 0.1 then RG.pickWait = nil; RG.view.pick(true)
        elseif RG.pickWait > 20 then RG.pickWait = nil end
    end
    RG.lastFrameT = Tn
    -- (the replay: the frame it recorded in this frame's update gets this clock; R on the card)
    if RG.onFrame then
        local ok, e = pcall(RG.onFrame, Tn)
        if not ok and not RG.ferr then RG.ferr = true; print("[Rings] onFrame: " .. tostring(e)) end
    end
    -- the cross-country plan, a slice a frame: from when the panel is up (any line picked) until it is ready
    if (RG.pkOpen or L.id == "x") and not plan.xReady(L.id == "x" and L.diff or diffKey()) then
        local busy = G.mode == "run"
        plan.xPump(L.id == "x" and L.diff or diffKey(), busy and 0.004 or 0.012)
    end
    local want = L.id ~= nil or G.mode == "replay"
    if want ~= RG.on then RG.on = want; reset() end
    if L.id then
        local ok, e = pcall(lineFrame, Tn)
        if not ok and not RG.lerr then RG.lerr = true; print("[Rings] line: " .. tostring(e)) end
    end
    RG.view.frame(Tn)
    local counting = L.st == "count"
    if RG.on and G.mode == "hold" and not counting then return end
    if RG.on and G.mode == "replay" then
        if RG.replay then
            local ok, tr = pcall(RG.replay, Tn)
            local t = (ok and type(tr) == "number") and tr or Tn
            if ok then prep(t); lastT = t else RG.drawList = {} end
        else
            RG.drawList = {}
        end
        return
    end
    if not RG.on or (G.mode ~= "run" and G.mode ~= "park" and not counting) then RG.drawList = {}; return end
    lastT = Tn
    RG.n = RG.n + 1
    local ok, e = pcall(function() update(Tn); prep(Tn) end)
    if not ok then
        RG.drawList = {}
        if not RG.err then RG.err = true; print("[Rings] " .. tostring(e)) end
    end
end
--- The clock the rings are drawn with this frame (tests).
function RG.clock() return lastT end
--- Whether the rings are drawn this frame (Game.mode run / hold / park / replay with a draw list).
function RG.active()
    return RG.on and (G.mode == "run" or G.mode == "hold" or G.mode == "park" or G.mode == "replay") and #RG.drawList > 0
end

-- ---------------------------------------------------------------- start-up
---@param scene Scene|nil
function RG.init(scene)
    if Store then
        local d = Store.get("ringdiff", "b")
        if d == "a" or d == "b" or d == "c" then diff_ = d end
    end
    -- the game's push-off arms the count-down instead while a line is picked (L1196-L1197)
    if not GS0 and G.start then
        GS0 = G.start
        G.start = function(o)
            if L.id and G.s then
                if L.st ~= "count" then lineArm() end
                return
            end
            return GS0(o)
        end
    end
    local UIr = opt("modes.RingsUI")
    if UIr and UIr.install then UIr.install(RG) end
    local Fx = opt("modes.RingFx")
    if Fx and Fx.init and scene then
        local ok, e = pcall(Fx.init, scene, RG)
        if not ok then print("[Rings] RingFx.init: " .. tostring(e)) end
        RG.fx = ok and Fx or nil
    end
end

--- Draw this frame's rings (call after Rings.frame, before Globals.push).
function RG.draw()
    if RG.fx and RG.fx.update then
        local ok, e = pcall(RG.fx.update, RG)
        if not ok and not RG.gerr then RG.gerr = true; print("[Rings] draw: " .. tostring(e)) end
    end
end

return Rings
