-- The replay of a challenge run: port of Cold Smoke src/93_replay.js. Nothing is simulated again: from 出发 to
-- TAIL s past the finish every frame keeps every number of G.s, G.pose and G.root (laid out at 出发, packed with
-- string.pack), the frame's events, the slow motion, the hour and the rings as they stood; played back, the game is
-- in mode 'replay' (no physics step), the frame is put back before the game's update and the pose / root again after
-- it (G.afterPose), and everything that draws or sounds from them runs as it did. Ten cameras: the game's views
-- (左/右 as one 侧面) and two of the replay's own: 转播 (tv: long lenses at the edge of the run along the line that was
-- skied, hard cuts) and 环绕 (orbit, dragged with the pointer). Speeds ¼ ½ 1 2, the time line with the stations
-- and the rings, the bar fading when left alone. The last finished run is kept in the save folder
-- (coldsmoke_replay.json, ~10 frames a second, 16-bit numbers, as the original's localStorage copy).
--
-- main.lua: Replay.init(Rings) once after Rings.init (it wraps G.update / G.viewCam / G.afterPose and hangs on the
-- rings' go / finish hooks, the result card's 回放 R and the pause menu's 上一场回放). Nothing per frame: the
-- recording and the playback run inside G.update; the bar inside Rings.frame (Rings.onFrame).
-- Coordinates: the original's (x right, y up, downhill = -z).

local G = require("core.Game")
local Course = require("core.Course")
local MU = require("core.MathUtil")
local Input = require("core.Input")
local UI = require("urhox-libs/UI")
local S = require("ui.Style")
local A = require("ui.Anim")
local W = require("ui.Widgets")
local Icons = require("ui.Icons")
local I18N = require("ui.I18N")

local floor, min, max, abs, sqrt = math.floor, math.min, math.max, math.abs, math.sqrt
local sin, cos, atan = math.sin, math.cos, math.atan
local F = S.F

local function opt(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == "table" then return m end
    return nil
end
local function clamp(x, a, b) return x < a and a or (x > b and b or x) end
local function damp(a, b, k, dt) return b + (a - b) * math.exp(-k * dt) end
local function T(s) return I18N.t(s) end

local R = { on = false, rec = nil, recording = false, cam = nil }
local Replay = R
local RG = nil            -- modes/Rings.lua

local CAMS = { { "chase", "追尾" }, { "fp", "第一人称" }, { "tips", "雪板尖" }, { "low", "贴雪" }, { "high", "俯瞰" }, { "side", "侧面" },
    { "front", "正面" }, { "far", "远摄" }, { "tv", "转播" }, { "orbit", "环绕" } }
local SPEEDS = { 0.25, 0.5, 1, 2 }
local TAIL = 2.5
local FILE = "coldsmoke_replay.json"

-- ---------------------------------------------------------------- one frame, packed (L28-L55)
local function OBJ() return { s = G.s, pose = G.pose, pos = G.root.pos, fwd = G.root.fwd, nrm = G.root.nrm } end
local ONAMES = { "s", "pose", "pos", "fwd", "nrm" }

local function isNumArray(v)
    if type(v) ~= "table" then return false end
    local n = #v
    if n == 0 or n > 8 then return false end
    local cnt = 0
    for _, x in pairs(v) do if type(x) ~= "number" then return false end; cnt = cnt + 1 end
    return cnt == n
end
-- every number / boolean / short number array of the objects, sorted by name (Lua tables keep no order)
local function layout()
    local O = OBJ()
    local L = {}
    for _, name in ipairs(ONAMES) do
        local o = O[name]
        local keys = {}
        for k in pairs(o) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b)
            local ta, tb = type(a), type(b)
            if ta ~= tb then return ta < tb end
            return a < b
        end)
        for _, k in ipairs(keys) do
            local v = o[k]
            if math.type(v) ~= nil then L[#L + 1] = { o = name, k = k, t = "n", n = 1 }
            elseif type(v) == "boolean" then L[#L + 1] = { o = name, k = k, t = "b", n = 1 }
            elseif isNumArray(v) then L[#L + 1] = { o = name, k = k, t = "a", n = #v } end
        end
    end
    local off = 0
    for _, f in ipairs(L) do f.off = off; off = off + f.n end
    return { L = L, N = off, fmt = string.rep("d", off) }
end
local function laySig(lay)
    local p = {}
    for _, f in ipairs(lay.L) do p[#p + 1] = f.o .. "." .. tostring(f.k) .. ":" .. f.t .. f.n end
    return table.concat(p, ",")
end
local buf = {}
local function pack(lay)
    local O = OBJ()
    local j = 0
    for _, f in ipairs(lay.L) do
        local v = O[f.o][f.k]
        if f.t == "n" then j = j + 1; buf[j] = (type(v) == "number") and v or 0
        elseif f.t == "b" then j = j + 1; buf[j] = v and 1 or 0
        else
            for i = 1, f.n do j = j + 1; buf[j] = (type(v) == "table" and v[i]) or 0 end
        end
    end
    return string.pack(lay.fmt, table.unpack(buf, 1, lay.N))
end
local function frameVals(r, k)
    local c = r.cache
    if c[k] then return c[k] end
    local t = { string.unpack(r.lay.fmt, r.frames[k]) }
    c[k] = t
    c.n = (c.n or 0) + 1
    if c.n > 8 then local keep = c[k]; r.cache = { [k] = keep, n = 1 } end
    return t
end
-- put frame a (and b, u of the way to it) back; switches are a's (L46-L55)
local function unpack(lay, Av, Bv, u)
    local O = OBJ()
    for _, f in ipairs(lay.L) do
        local o = O[f.o]
        if o then
            local off = f.off + 1
            if f.t == "b" then o[f.k] = Av[off] > 0.5
            elseif f.t == "n" then o[f.k] = (Bv and u > 0) and (Av[off] + (Bv[off] - Av[off]) * u) or Av[off]
            else
                local a = o[f.k]
                if type(a) == "table" then
                    for i = 0, f.n - 1 do a[i + 1] = (Bv and u > 0) and (Av[off + i] + (Bv[off + i] - Av[off + i]) * u) or Av[off + i] end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- recording (L57-L90)
local function now() return RG and RG.lastFrameT or 0 end
local tvPlan
local function begin(info)
    if R.on then R.stopNow(true) end
    if R.rec and R.rec.sealed then R.last = R.rec end
    local lay = layout()
    R.rec = { seed = Course.seed, info = info, lay = lay, frames = {}, rdt = {}, gdt = {}, ts = {}, rt = {}, runT = {}, T = {}, clock = {},
        ev = {}, rings = {}, ringOrder = {}, fin = nil, endAt = math.huge, view = G.view, cache = {} }
    R.recording = true
end
local function finish(o)
    local r = R.rec
    if not r or not R.recording then return end
    r.fin = o
    r.endAt = (#r.runT > 0 and r.runT[#r.runT] or 0) + TAIL
end
local save
local function seal()
    local r = R.rec
    if not r or r.sealed then return end
    r.sealed = true
    R.last = r
    local keep = { "id", "s", "u", "x0", "y0", "ph", "x", "y", "r", "yaw", "tag", "air", "fin", "born", "grow", "pass", "hit", "splash" }
    local list = {}
    for _, id in ipairs(r.ringOrder) do
        local q = r.rings[id]
        local o = {}
        for _, k in ipairs(keep) do o[k] = q[k] end
        if o.x0 == nil then o.x0 = o.x; o.y0 = o.y; o.ph = (o.id * 2.39996) % 6.283 end
        list[#list + 1] = o
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    r.ringList = list
    r.rings = nil
    r.dur = r.rt[#r.rt] or 0
    tvPlan(r)
    local ok, e = pcall(save, r)
    if not ok then print("[Replay] save: " .. tostring(e)) end
end
local function record(dt)
    local r = R.rec
    if not r or not R.recording then return end
    if G.mode == "hold" then return end
    if G.mode ~= "run" and G.mode ~= "park" then
        if not r.fin then R.rec = nil; R.recording = false else R.recording = false end
        return
    end
    local n = #r.frames + 1
    r.frames[n] = pack(r.lay)
    local rdt = dt / max(G.timeScale or 1, 1e-6)
    r.rdt[n] = rdt; r.gdt[n] = dt; r.ts[n] = G.timeScale or 1
    r.rt[n] = (n > 1 and r.rt[n - 1] or 0) + rdt
    r.runT[n] = G.runT
    r.T[n] = now()           -- (the rings' clock: put right by Rings.onFrame below, once this frame's is known)
    local Clock = opt("core.Clock")
    r.clock[n] = Clock and Clock.clock or 0
    if #G.events > 0 then
        local ev = {}
        for i, e in ipairs(G.events) do local c = {}; for k, v in pairs(e) do c[k] = v end; ev[i] = c end
        r.ev[n] = ev
    end
    if RG and RG.rings then
        for _, q in ipairs(RG.rings) do
            if not q.skip and not r.rings[q.id] then r.rings[q.id] = q; r.ringOrder[#r.ringOrder + 1] = q.id end
        end
    end
    if (r.fin and G.runT >= r.endAt) or n > 60 * 60 * 12 then R.recording = false; seal() end
end

-- ---------------------------------------------------------------- kept on this device (L91-L135): ~10 fps, 16 bits
local META = { "rdt", "gdt", "ts", "rt", "runT", "T", "clock" }
-- A NaN in a kept frame is treated as the original's typed arrays treat it (L106-L114): left out of the column's
-- range, 0 in a 16-bit column, kept in a wide one. Exact tests: on this VM `NaN < lo` and `NaN > hi` are TRUE (the
-- range would be wrecked for the whole column), and cjson writes a NaN as -9223372036854775808 (docs/port/verify-nan.md).
-- JSON has no NaN, so a wide column's NaN is kept as the string "NaN".
local isnan, isfinite = MU.isnan, MU.isfinite
local NAN_S = "NaN"
--- vals: the kept frames' numbers (vals[u][1..N]); returns lo, hi (non-finite -> 0), wide, q16, f64.
local function quantize(vals, N)
    local lo, hi = {}, {}
    for j = 1, N do lo[j] = math.huge; hi[j] = -math.huge end
    local nanAt = {}
    for u, F2 in ipairs(vals) do
        local sum = 0.0
        for j = 1, N do sum = sum + F2[j] end
        if isnan(sum) then nanAt[u] = true end      -- (NaN only from a NaN or +inf + -inf: the plain frames pay one test)
        if nanAt[u] then
            for j = 1, N do
                local v = F2[j]
                if not isnan(v) then if v < lo[j] then lo[j] = v end; if v > hi[j] then hi[j] = v end end
            end
        else
            for j = 1, N do local v = F2[j]; if v < lo[j] then lo[j] = v end; if v > hi[j] then hi[j] = v end end
        end
    end
    local wide, isW = {}, {}
    for j = 1, N do if not (hi[j] - lo[j] <= 60) then wide[#wide + 1] = j; isW[j] = true end end
    local q16, f64 = {}, {}
    for u, F2 in ipairs(vals) do
        local bad = nanAt[u]
        for j = 1, N do
            local v = F2[j]
            if isW[j] then f64[#f64 + 1] = (bad and isnan(v)) and NAN_S or v
            elseif bad and isnan(v) then q16[#q16 + 1] = 0
            else q16[#q16 + 1] = hi[j] > lo[j] and floor((v - lo[j]) / (hi[j] - lo[j]) * 65535 + 0.5) or 0 end
        end
    end
    for j = 1, N do if not isfinite(lo[j]) then lo[j] = 0 end; if not isfinite(hi[j]) then hi[j] = 0 end end
    return lo, hi, wide, q16, f64
end
R.quantize = quantize
-- TODO(port): the quantisation runs in the frame the recording is sealed (TAIL s past the finish); spread it if it shows.
save = function(r)
    local n0 = #r.frames
    if n0 < 31 then return end
    local step = max(1, floor(n0 / max(1, r.dur * 10) + 0.5))
    local idx = {}
    for i = 1, n0, step do idx[#idx + 1] = i end
    if idx[#idx] ~= n0 then idx[#idx + 1] = n0 end
    local N = r.lay.N
    local vals = {}
    for u, i in ipairs(idx) do vals[u] = { string.unpack(r.lay.fmt, r.frames[i]) } end
    local lo, hi, wide, q16, f64 = quantize(vals, N)
    local T0 = r.T[1] - 1000
    local meta = {}
    for _, k in ipairs(META) do
        local m = {}
        for u, i in ipairs(idx) do m[u] = (k == "T") and (r.T[i] - T0) or r[k][i] end
        meta[k] = m
    end
    local ev, ei = {}, 1
    for u, i in ipairs(idx) do
        local e = {}
        while ei <= i do
            if r.ev[ei] then for _, x in ipairs(r.ev[ei]) do e[#e + 1] = x end end
            ei = ei + 1
        end
        if #e > 0 then ev[#ev + 1] = { u, e } end
    end
    local function sh(x) return (x and x >= 0) and (x - T0) or x end
    local rings = {}
    for _, q in ipairs(r.ringList or {}) do
        local o = {}
        for k, v in pairs(q) do o[k] = v end
        o.born = q.born - T0; o.grow = sh(q.grow); o.pass = sh(q.pass); o.splash = sh(q.splash)
        rings[#rings + 1] = o
    end
    local o = { v = 1, sig = laySig(r.lay), seed = r.seed, info = r.info, fin = r.fin, view = r.view, endAt = r.endAt, n = #idx,
        lo = lo, hi = hi, wide = wide, q16 = q16, f64 = f64, meta = meta, ev = ev, rings = rings }
    local txt = cjson.encode(o)
    R.savedBytes = #txt
    local f = File(FILE, FILE_WRITE)
    if f and f:IsOpen() then f:WriteString(txt); f:Close() end
end
local function load()
    if not (fileSystem and fileSystem:FileExists(FILE)) then return nil end
    local f = File(FILE, FILE_READ)
    if not (f and f:IsOpen()) then return nil end
    local okd, o = pcall(cjson.decode, f:ReadString())
    f:Close()
    if not okd or type(o) ~= "table" or o.v ~= 1 then return nil end
    local lay = layout()
    if laySig(lay) ~= o.sig then return nil end
    local N, n = lay.N, o.n
    local isW = {}
    for _, j in ipairs(o.wide) do isW[j] = true end
    local frames, a, c = {}, 1, 1
    for u = 1, n do
        local F2 = {}
        for j = 1, N do
            if isW[j] then local v = o.f64[c]; F2[j] = (v == NAN_S) and 0 / 0 or v; c = c + 1
            else F2[j] = o.lo[j] + o.q16[a] / 65535 * (o.hi[j] - o.lo[j]); a = a + 1 end
        end
        frames[u] = string.pack(lay.fmt, table.unpack(F2, 1, N))
    end
    local r = { seed = o.seed, info = o.info, lay = lay, frames = frames, fin = o.fin, view = o.view, endAt = o.endAt, ev = {},
        ringList = o.rings, sealed = true, loaded = true, cache = {} }
    for _, k in ipairs(META) do r[k] = o.meta[k] end
    for _, e in ipairs(o.ev) do r.ev[e[1]] = e[2] end
    r.dur = r.rt[n] or 0
    tvPlan(r)
    return r
end
R.save, R.load = save, load

function R.ready() return R.rec ~= nil and #R.rec.frames > 30 and (R.rec.sealed or R.rec.fin ~= nil) end
local function hasLast() return R.last ~= nil and R.last.sealed and #R.last.frames > 30 and R.last.seed == Course.seed end
function R.hasLast()
    if not R.last and not R.triedLoad and (G.mode == "run" or G.mode == "park") then
        R.triedLoad = true
        local ok, r = pcall(load)
        if ok then R.last = r end
    end
    return hasLast()
end

-- ---------------------------------------------------------------- the rings as they stood at recorded moment Tr (L144-L158)
local function ringsAt(Tr, Tn)
    local r = R.rec
    if not r or not RG or not r.ringList then return end
    local sh = Tn - Tr
    local out = {}
    local Tc = max(Tr, R.Tc or Tr)
    local pass, miss = 0, 0
    for _, q in ipairs(r.ringList) do
        local passedLong = q.pass and q.pass >= 0 and q.pass <= Tc and Tr - q.pass > 2.4
        if q.born > Tr + 1e-3 or passedLong then
            if q.pass and q.pass >= 0 and q.pass <= Tc and not q.fin then if q.hit then pass = pass + 1 else miss = miss + 1 end end
        else
            local function at(t) return (t and t >= 0 and t <= Tr) and (t + sh) or -1 end
            local w, p = Tr * 6.283, q.ph
            local passed = q.pass and q.pass >= 0 and q.pass <= Tc
            local spl = at(q.splash)
            if passed and not q.fin then if q.hit then pass = pass + 1 else miss = miss + 1 end end
            out[#out + 1] = { id = q.id, s = q.s, u = q.u, r = q.r, yaw = q.yaw or 0, yawFix = true, tag = q.tag, air = q.air, fin = q.fin,
                x0 = q.x0, y0 = q.y0, ph = q.ph,
                x = q.x0 + 0.09 * sin(w * 0.31 + p) + 0.04 * sin(w * 0.73 + p * 2.1),
                y = q.y0 + 0.07 * sin(w * 0.43 + p * 1.7) + 0.03 * sin(w * 0.91 + p * 0.6),
                born = q.born + sh, grow = at(q.grow), pass = passed and (q.pass + sh) or -1, splash = spl, hit = spl >= 0 and q.hit or false }
        end
    end
    RG.rings = out; RG.passed = pass; RG.missed = miss
    R.ringCount = { pass = pass, miss = miss }
end

-- ---------------------------------------------------------------- 转播 and 环绕 (L160-L205)
tvPlan = function(r)
    local fp = nil
    for _, f in ipairs(r.lay.L) do if f.o == "s" and f.k == "p" then fp = f end end
    if not fp then return end
    local pts = {}
    for i = 1, #r.frames do
        local v = { string.unpack(string.rep("d", fp.off + 3), r.frames[i]) }
        pts[i] = { v[fp.off + 1], v[fp.off + 2], v[fp.off + 3] }
    end
    r.path = pts
    local st, pc = {}, {}
    local s0, s1 = -pts[1][3], -pts[#pts][3]
    local side = 1
    local s = s0 + 35
    local k = 1
    while s < s1 + 40 do
        while k < #pts and -pts[k][3] < s do k = k + 1 end
        local sx = pts[k][1]
        local c = Course.at(s, pc)
        local hw = (c.hw ~= 0 and c.hw) or 14
        side = (sx > c.cx + 2) and -1 or ((sx < c.cx - 2) and 1 or -side)
        local x, z = c.cx + side * hw * 0.85, -s
        local y = Course.snowTop(x, z) + 2.4 + min(3, hw * 0.08)
        st[#st + 1] = { s = s, p = { x, y, z } }
        s = s + 55
    end
    r.tv = st
end
local tv = { i = -1, look = nil, fov = nil }
local function setCamera(p, tgt, fov)
    local CO = opt("camera.CameraOut")
    if CO then CO.setCamera(p, tgt, { 0, 1, 0 }, fov, 0) end
end
local function tvCam(dt)
    local r = R.rec
    local st = r and r.tv
    if not st or #st == 0 then return false end
    local sk = G.root.pos
    local s = -sk[3]
    local i = nil
    for j, c in ipairs(st) do if c.s > s - 12 then i = j; break end end
    i = i or #st
    local cut = i ~= tv.i
    tv.i = i
    local c = st[i]
    local tgt = { sk[1], sk[2] + 0.9, sk[3] }
    if cut or not tv.look then tv.look = { tgt[1], tgt[2], tgt[3] }
    else for k = 1, 3 do tv.look[k] = damp(tv.look[k], tgt[k], 9, dt) end end
    local d = sqrt((tgt[1] - c.p[1]) ^ 2 + (tgt[2] - c.p[2]) ^ 2 + (tgt[3] - c.p[3]) ^ 2)
    local fov = clamp(2 * atan(3.4 / max(d, 1)), 0.09, 1.0)
    if cut or tv.fov == nil then tv.fov = fov else tv.fov = damp(tv.fov, fov, 4, dt) end
    setCamera(c.p, tv.look, tv.fov)
    return true
end
local orb = { az = 2.4, el = 0.18, r = 5.5, drag = false }
local function orbitCam(dt)
    local sk, f = G.root.pos, G.root.fwd
    local base = atan(f[1], -f[3])
    if not orb.drag then orb.az = orb.az + dt * 0.32 end
    local a = base + orb.az
    local ce = cos(orb.el)
    local tgt = { sk[1], sk[2] + 0.85, sk[3] }
    local p = { tgt[1] + sin(a) * orb.r * ce, tgt[2] + sin(orb.el) * orb.r, tgt[3] - cos(a) * orb.r * ce }
    local h = Course.snowTop(p[1], p[3]) + 0.45
    if p[2] < h then p[2] = h end
    local fx, fy, fz = tgt[1] - p[1], tgt[2] - p[2], tgt[3] - p[3]
    local fl = sqrt(fx * fx + fy * fy + fz * fz)
    local CO = opt("camera.CameraOut")
    if CO and Course.nearLift and fl > 1e-6 then
        local cam = CO.R and CO.R.cam
        p[2] = p[2] + Course.nearLift(p[1], p[2], p[3], fx / fl, fy / fl, fz / fl, 0.85, CO.R.W / CO.R.H, (cam and cam.near) or 0.1, 0.05, 0)
    end
    setCamera(p, tgt, 0.85)
    return true
end

-- ---------------------------------------------------------------- playing it back (L221-L317)
local P = { t = 0, k = 1, u = 0, speed = 1, play = true, saved = nil, last = -1, hideUI = false, idle = 0, menu = false, cur = nil, hushed = false }
R.P = P
local function frameAt(t)
    local rt = R.rec.rt
    local lo, hi = 1, #rt
    if t <= rt[1] then return 1, 0 end
    if t >= rt[hi] then return hi, 0 end
    while hi - lo > 1 do
        local m = (lo + hi) // 2
        if rt[m] <= t then lo = m else hi = m end
    end
    return lo, (t - rt[lo]) / max(1e-6, rt[hi] - rt[lo])
end
local sideV = "right"
local bar = {}            -- the bar's widgets (built in buildBar)
local paint, wake, bare
local function setCam(id)
    if not R.on then return end
    if id == "side" and R.cam == "side" then sideV = (sideV == "right") and "left" or "right" end
    R.cam = id; tv.i = -1; tv.look = nil; tv.fov = nil
    if id == "orbit" then orb.az = 2.4; orb.el = 0.18 end
    if G.setView then G.setView((id == "tv" or id == "orbit") and "chase" or (id == "side" and sideV or id), true) end
    if paint then paint() end
end
R.setCam = setCam
local function snapCam()
    if G.cam then G.cam.init = false end
    if G.setView then G.setView(G.view, true) end
    tv.i = -1; tv.look = nil
end
local function applyFrame(events)
    local r = R.rec
    local k, u = frameAt(P.t)
    local S = G.s
    local p0x, p0z = S.p[1], S.p[3]
    local Av = frameVals(r, k)
    local Bv = r.frames[k + 1] and frameVals(r, k + 1) or nil
    unpack(r.lay, Av, Bv, u)
    if sqrt((S.p[1] - p0x) ^ 2 + (S.p[3] - p0z) ^ 2) > 15 then snapCam() end
    G.runT = r.runT[k] + ((r.runT[k + 1] or r.runT[k]) - r.runT[k]) * u
    local Clock = opt("core.Clock")
    if Clock and Clock.setClock then Clock.setClock(r.clock[k]) end
    if events and P.last >= 1 and k > P.last and k - P.last < 600 then
        for i = P.last + 1, k do
            if r.ev[i] then for _, e in ipairs(r.ev[i]) do local c = {}; for kk, v in pairs(e) do c[kk] = v end; G.events[#G.events + 1] = c end end
        end
    end
    P.last = k; P.k = k; P.u = u
    R.Tr = r.T[k] + ((r.T[k + 1] or r.T[k]) - r.T[k]) * u
    R.Tc = (r.T[k + 1] ~= nil and r.T[k + 1] or (r.T[k] + 0.05)) - 1e-6
end

local function audio() return opt("audio.Audio") end
local function quiet(force)
    local q = R.on and not P.play
    if q == P.hushed and not force then return end
    P.hushed = q
    local Au = audio()
    if Au and Au.fade then pcall(Au.fade, q and 0 or 1, q and 0.05 or 0.12) end
end

local buildBar
function R.start(o)
    if R.on then return false end
    P.menu = o and o.last or false
    P.cur = nil
    if P.menu then
        if not R.hasLast() then return false end
        if R.rec ~= R.last then P.cur = { rec = R.rec, recording = R.recording }; R.rec = R.last; R.recording = false end
    elseif not R.ready() then return false end
    if not R.rec.sealed then R.recording = false; seal() end
    local r = R.rec
    r.cache = {}
    local L = RG and RG.line
    P.saved = { line = L and { parked = L.parked, braking = L.braking } or nil, inp = { script = Input.script, fa = Input.faScript },
        buf = pack(r.lay), mode = G.mode, clock = (opt("core.Clock") or {}).clock or 0, view = G.view,
        rings = RG and RG.rings or nil, passed = RG and RG.passed or 0, missed = RG and RG.missed or 0, ts = G.timeScale, runT = G.runT }
    R.on = true; G.mode = "replay"
    P.t = 0; P.last = -1; P.play = true; P.speed = 1; P.hideUI = false; P.idle = 0
    if RG and RG.cardShow then RG.cardShow(false) end
    if RG and RG.view.replayMode then RG.view.replayMode(true, false) end
    local V = opt("camera.Views")
    if V then V.inputOn = false end
    buildBar(); A.to(bar.root, { opacity = 1 }, 0.3, A.EASE); bar.root.props.pointerEvents = "box-none"
    R.cam = nil; setCam("chase")
    applyFrame(false)
    return true
end
function R.stopNow(quietly)
    if not R.on then return end
    R.on = false
    local s, r = P.saved, R.rec
    if s and r then
        local Av = { string.unpack(r.lay.fmt, s.buf) }
        unpack(r.lay, Av, nil, 0)
        G.mode = (s.mode == "replay") and "park" or s.mode
        G.runT = s.runT; G.timeScale = 1
        local Clock = opt("core.Clock")
        if Clock and Clock.setClock then Clock.setClock(s.clock) end
        if G.setView then G.setView(s.view, true) end
        if RG then RG.rings = s.rings or {}; RG.passed = s.passed; RG.missed = s.missed end
    end
    if s and s.line and RG and RG.line then RG.line.parked = s.line.parked; RG.line.braking = s.line.braking end
    if s and s.inp then Input.script = s.inp.script; Input.faScript = s.inp.fa end
    if G.clearEvents then G.clearEvents() end
    if P.hushed then P.hushed = false; local Au = audio(); if Au and Au.fade then pcall(Au.fade, 1, 0.12) end end
    if bar.root then A.to(bar.root, { opacity = 0 }, 0.2, A.EASE); bar.root.props.pointerEvents = "none" end
    local V = opt("camera.Views")
    if V then V.inputOn = true end
    snapCam()
    if P.cur then R.rec = P.cur.rec; R.recording = P.cur.recording; P.cur = nil end
    if RG and RG.view.replayMode then RG.view.replayMode(false, false) end
    if RG and RG.replayHud then pcall(RG.replayHud, nil) end
    if not quietly and not P.menu and RG and RG.cardShow then RG.cardShow(true) end
    P.menu = false
end
function R.stop() R.stopNow(false) end
function R.seek(t) P.t = clamp(t, 0, R.rec and R.rec.dur or 0); P.last = -1 end
function R.setSpeed(s) P.speed = s; if paint then paint() end end
function R.pause(on) P.play = not on; if paint then paint() end end
function R.state() return { on = R.on, recording = R.recording, frames = R.rec and #R.rec.frames or 0, dur = R.rec and R.rec.dur, t = P.t, cam = R.cam, play = P.play, speed = P.speed, sealed = R.rec and R.rec.sealed or false } end
local function toggle()
    if P.t >= R.rec.dur - 1e-3 then P.t = 0; P.last = -1 end
    P.play = not P.play
    paint(); wake()
end

-- ---------------------------------------------------------------- the bar (L345-L459)
local C = nil
local function fmt(t)
    t = max(0, t)
    local m = floor(t / 60)
    local x = t - m * 60
    return m .. ":" .. (x < 10 and "0" or "") .. string.format("%.1f", x)
end
local function txt(o) return W.Text(o) end
local PLAY = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M6.5 4.5l9 5.5-9 5.5z" } }
local PAUSE = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M7 4.5v11", "M13 4.5v11" } }
local AGAIN = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M4.5 10a5.5 5.5 0 1 0 1.8-4.1", "M4.2 3.6v3h3" } }
local CLOSE = { vb = { 0, 0, 20, 20 }, sw = 1.6, parts = { "M5 5l10 10", "M15 5L5 15" } }

local function btn(o)
    local on = o.on
    local kids = {}
    if o.icon then kids[#kids + 1] = W.Icon { icon = o.icon, size = 16, color = o.iconColor or S.SNOW } end
    if o.label then kids[#kids + 1] = txt { text = o.label, face = o.face or F.ui4, px = 12, ls = o.ls or 0.12, color = on and S.SUN or S.DIM, shadow = false } end
    if o.key then kids[#kids + 1] = txt { text = o.key, face = F.lat4, px = 12 * 0.85, ls = 0.04, color = S.snow(0.55), shadow = false, marginLeft = 6 } end
    local b
    b = UI.Panel { flexDirection = "row", height = 32, width = o.w, paddingHorizontal = o.w and 0 or (o.padH or 12), borderRadius = 10,
        backgroundColor = on and S.sun(0.08) or S.ink(0.25), borderWidth = 1, borderColor = on and S.SUN or S.HAIR, borderAlign = "inside",
        justifyContent = "center", alignItems = "center", pointerEvents = "auto", flexShrink = 0, children = kids,
        onClick = function() wake(); o.onClick() end }
    return b
end

local function marks(L, tlw)
    local r = R.rec
    local kids = {}
    if not r then return kids end
    local function at(rt) return clamp(rt / max(1e-6, r.dur), 0, 1) * tlw end
    local function rtOfRun(t) for i, x in ipairs(r.runT) do if x >= t then return r.rt[i] end end return r.dur end
    local function rtOfT(Tq) for i, x in ipairs(r.T) do if x >= Tq then return r.rt[i] end end return r.dur end
    local sp = (r.fin and r.fin.splits) or {}
    for i = 1, #sp - 1 do
        kids[#kids + 1] = UI.Panel { position = "absolute", left = at(rtOfRun(sp[i])), top = 5, width = 1, height = 12, backgroundColor = S.snow(0.35), pointerEvents = "none" }
    end
    for _, q in ipairs(r.ringList or {}) do
        if q.pass and q.pass >= 0 and not q.fin then
            kids[#kids + 1] = UI.Panel { position = "absolute", left = at(rtOfT(q.pass)) - 2, top = 17, width = 4, height = 4, borderRadius = 2,
                backgroundColor = q.hit and S.snow(0.55) or { 255, 157, 140, 255 }, pointerEvents = "none" }
        end
    end
    return kids
end

buildBar = function()
    if not C or not C.L then return end
    local L = C.L
    local root = UI.GetRoot()
    if not root then return end
    if bar.root and bar.root.parent then bar.root.parent:RemoveChild(bar.root); bar.root:Destroy() end
    bar = {}
    local tlw = L.w - L.gl - L.gr - 32 - 4
    -- top: REPLAY and the way out
    local tag = UI.Panel { position = "absolute", top = L.gt, left = L.gl, flexDirection = "row", alignItems = "center", height = 36, gap = 10, pointerEvents = "none",
        children = {
            UI.Panel { width = 7, height = 7, borderRadius = 3.5, backgroundColor = { 255, 122, 102, 255 }, boxShadow = { { x = 0, y = 0, blur = 10, spread = 0, color = { 255, 122, 102, 255 } } } },
            txt { text = T("回放"), face = S.song(500), px = 13, ls = 0.3 },
            txt { text = "REPLAY", face = F.lat5, px = 11, ls = 0.4, color = S.DIM },
        } }
    local x = UI.Panel { position = "absolute", top = L.gt, right = L.gr, width = 36, height = 36, borderRadius = 18, backgroundColor = S.ink(0.36),
        borderWidth = 1, borderColor = S.snow(0.16), borderAlign = "inside", justifyContent = "center", alignItems = "center", pointerEvents = "auto",
        children = { W.Icon { icon = CLOSE, size = 16, color = S.SNOW } }, onClick = function() R.stop() end }
    -- the time line
    bar.done = UI.Panel { position = "absolute", left = 0, top = 10, height = 2, width = 0, borderRadius = 1, backgroundColor = S.SNOW, pointerEvents = "none" }
    bar.kn = UI.Panel { position = "absolute", left = -7, top = 4, width = 14, height = 14, borderRadius = 7, backgroundColor = S.SNOW,
        borderWidth = 4, borderColor = S.snow(0.12), borderAlign = "outside", pointerEvents = "none" }
    local tlKids = { UI.Panel { position = "absolute", left = 0, right = 0, top = 10, height = 2, borderRadius = 1, backgroundColor = S.snow(0.18), pointerEvents = "none" } }
    for _, k in ipairs(marks(L, tlw)) do tlKids[#tlKids + 1] = k end
    tlKids[#tlKids + 1] = bar.done; tlKids[#tlKids + 1] = bar.kn
    local function seekAt(ex)
        local l = bar.tl:GetAbsoluteLayout()
        local u = clamp((ex - l.x) / max(1, l.w), 0, 1)
        P.t = u * R.rec.dur; P.last = -1
        paint()
    end
    bar.tl = UI.Panel { height = 22, marginHorizontal = 2, marginBottom = 10, pointerEvents = "auto", children = tlKids,
        onPointerDown = function(ev) bar.scrub = { play = P.play }; P.play = false; seekAt(ev.x); wake() end,
        onPanMove = function(ev) if bar.scrub then seekAt(ev.x) end end,
        onPointerUp = function() if bar.scrub then P.play = bar.scrub.play and P.t < R.rec.dur; bar.scrub = nil; paint() end end,
    }
    bar.ppIcon = W.Icon { icon = PAUSE, size = 16, color = S.SNOW }
    local pp = UI.Panel { width = 40, height = 32, borderRadius = 10, backgroundColor = S.ink(0.25), borderWidth = 1, borderColor = S.HAIR, borderAlign = "inside",
        justifyContent = "center", alignItems = "center", pointerEvents = "auto", children = { bar.ppIcon }, onClick = function() toggle() end }
    local again = btn { icon = AGAIN, padH = 10, onClick = function() P.t = 0; P.last = -1; P.play = true; paint() end }
    bar.t = txt { text = "", face = F.lat3, px = 13, ls = 0.06, color = S.DIM, shadow = false, minWidth = 92 }
    local row = { pp, again, bar.t }
    bar.sp = {}
    local spRow = {}
    for _, s in ipairs(SPEEDS) do
        local lab = (s == 0.25 and "¼" or (s == 0.5 and "½" or tostring(s))) .. "×"
        local b = btn { label = lab, face = F.lat4, padH = 9, on = P.speed == s, onClick = function() P.speed = s; paint() end }
        bar.sp[#bar.sp + 1] = { s = s, w = b }
        spRow[#spRow + 1] = b
    end
    row[#row + 1] = UI.Panel { flexDirection = "row", gap = 4, children = spRow }
    if not L.short then
        row[#row + 1] = UI.Panel { width = 1, height = 20, backgroundColor = S.HAIR, marginHorizontal = 4 }
        bar.cams = {}
        local camRow = {}
        for i, c in ipairs(CAMS) do
            local b = btn { label = T(c[2]), face = S.song(500), ls = 0.2, key = tostring(i % 10), on = R.cam == c[1], onClick = function() setCam(c[1]) end }
            bar.cams[#bar.cams + 1] = { id = c[1], w = b }
            camRow[#camRow + 1] = b
        end
        row[#row + 1] = UI.ScrollView { flexShrink = 1, flexGrow = 0, minWidth = 0, horizontal = true, showScrollbar = false, children = {
            UI.Panel { flexDirection = "row", gap = 6, children = camRow } } }
    end
    row[#row + 1] = UI.Panel { flexGrow = 1 }
    row[#row + 1] = btn { label = T("隐藏"), key = "H", onClick = function() bare(true) end }
    local bt0 = UI.Panel { position = "absolute", left = L.gl, right = L.gr, bottom = L.gb, borderRadius = 12, backgroundColor = S.ink(0.52),
        borderWidth = 1, borderColor = S.HAIR, borderAlign = "inside", paddingTop = 12, paddingBottom = 12, paddingLeft = 16, paddingRight = 16,
        pointerEvents = "auto", children = { bar.tl, UI.Panel { flexDirection = "row", alignItems = "center", gap = 8, children = row } } }
    bar.bt0 = bt0
    -- (a phone on its side: the cameras stand down the right edge)
    -- TODO(port): the original shows five there and the rest behind 更多; all ten scroll here
    local camc = nil
    if L.short then
        local kids = {}
        bar.cams = {}
        for _, c in ipairs(CAMS) do
            local b = btn { label = T(c[2]), face = S.song(500), ls = 0.2, on = R.cam == c[1], onClick = function() setCam(c[1]) end }
            bar.cams[#bar.cams + 1] = { id = c[1], w = b }
            kids[#kids + 1] = b
        end
        camc = UI.ScrollView { position = "absolute", right = L.gr, top = L.gt + 52, bottom = L.gb + 128, showScrollbar = false, pointerEvents = "auto",
            children = { UI.Panel { gap = 5, alignItems = "flex-end", children = kids } } }
    end
    -- the picture: a tap brings the words back (or hides them); a drag turns 环绕
    local surf = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "auto",
        onPanMove = function(ev)
            if R.cam == "orbit" then orb.drag = true; orb.az = orb.az - (ev.deltaX or 0) * 0.008; orb.el = clamp(orb.el + (ev.deltaY or 0) * 0.006, -0.05, 1.2) end
        end,
        onPanEnd = function() orb.drag = false end,
        onTap = function() if P.hideUI then bare(false) else wake() end end,
    }
    bar.ui = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = "box-none", children = { tag, x, bt0, camc } }
    bar.root = UI.Panel { position = "absolute", left = 0, top = 0, right = 0, bottom = 0, pointerEvents = R.on and "box-none" or "none", opacity = R.on and 1 or 0,
        children = { surf, bar.ui } }
    root:AddChild(bar.root)
    paint()
end

paint = function()
    if not bar.root or not R.rec then return end
    bar.ppIcon:SetIcon(P.play and PAUSE or PLAY)
    for _, b in ipairs(bar.sp or {}) do
        local on = b.s == P.speed
        b.w:SetStyle({ borderColor = on and S.SUN or S.HAIR, backgroundColor = on and S.sun(0.08) or S.ink(0.25) })
        local lab = b.w:GetChildren()[1]
        if lab then lab:SetStyle({ fontColor = on and S.SUN or S.DIM }) end
    end
    for _, b in ipairs(bar.cams or {}) do
        local on = b.id == R.cam
        b.w:SetStyle({ borderColor = on and S.SUN or S.HAIR, backgroundColor = on and S.sun(0.08) or S.ink(0.25) })
        local lab = b.w:GetChildren()[1]
        if lab then lab:SetStyle({ fontColor = on and S.SUN or S.DIM }) end
    end
end
bare = function(on)
    P.hideUI = on
    if bar.ui then A.to(bar.ui, { opacity = on and 0 or 1 }, 0.45, A.EASE); bar.ui.props.pointerEvents = on and "none" or "box-none" end
    if RG and RG.view.replayMode then RG.view.replayMode(true, on) end
    if not on then wake() end
end
R.bare = bare
wake = function()
    P.idle = 0
    if bar.bt0 and bar.idleOn then bar.idleOn = false; A.to(bar.bt0, { opacity = 1 }, 0.45, A.EASE); bar.bt0.props.pointerEvents = "auto" end
end
local function hudFrame(rdt)
    if not bar.root then return end
    local r = R.rec
    local c = R.ringCount or { pass = 0, miss = 0 }
    if RG and RG.replayHud then
        local cur = nil
        for _, q in ipairs(RG.rings or {}) do if q.pass and q.pass < 0 and not q.skip then cur = q; break end end
        pcall(RG.replayHud, { t = G.runT, passed = c.pass, missed = c.miss, finAhead = cur ~= nil and cur.fin == true, play = P.play, fin = r.fin or {} })
    end
    local tt = fmt(P.t) .. " / " .. fmt(r.dur)
    if bar.tText ~= tt then bar.tText = tt; bar.t:SetText(tt) end
    local l = bar.tl:GetAbsoluteLayout()
    local u = clamp(P.t / max(1e-6, r.dur), 0, 1) * (l.w > 0 and l.w or 1)
    bar.done.props.width = u; bar.done:SetStyle({ width = u })
    bar.kn:SetStyle({ left = u - 7 })
    P.idle = P.idle + rdt
    local idle = P.play and P.idle > 3.5
    if idle and not bar.idleOn then bar.idleOn = true; A.to(bar.bt0, { opacity = 0 }, 0.45, A.EASE); bar.bt0.props.pointerEvents = "none" end
end

-- ---------------------------------------------------------------- keys while it plays (L462-L479)
local function key(k) return input and input:GetKeyPress(k) end
local function keys()
    if not input then return end
    if input:GetQualifierDown(QUAL_CTRL) or input:GetQualifierDown(QUAL_ALT) then return end
    if key(KEY_SPACE) or key(KEY_RETURN) or key(KEY_P) then toggle()
    elseif key(KEY_LEFT) or key(KEY_RIGHT) then P.t = clamp(P.t + (key(KEY_LEFT) and -5 or 5), 0, R.rec.dur); P.last = -1; wake()
    elseif key(KEY_MINUS) or key(KEY_KP_MINUS) or key(KEY_EQUALS) or key(KEY_KP_PLUS) then
        local i = 1
        for j, s in ipairs(SPEEDS) do if s == P.speed then i = j end end
        i = i + ((key(KEY_MINUS) or key(KEY_KP_MINUS)) and -1 or 1)
        P.speed = SPEEDS[clamp(i, 1, #SPEEDS)]; paint(); wake()
    elseif key(KEY_V) or key(KEY_C) then
        local i = 1
        for j, c in ipairs(CAMS) do if c[1] == R.cam then i = j end end
        local shift = input:GetQualifierDown(QUAL_SHIFT)
        setCam(CAMS[((i - 1 + (shift and #CAMS - 1 or 1)) % #CAMS) + 1][1]); wake()
    else
        local DIG = { KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0 }
        for i, k in ipairs(DIG) do if key(k) then setCam(CAMS[i][1]); wake(); break end end
    end
end

-- ---------------------------------------------------------------- install
---@param rings table modes/Rings.lua
function R.init(rings)
    RG = rings
    local okA, App = pcall(require, "ui.App")
    C = okA and App and App.C or nil
    table.insert(RG.hooks.go, function(info) begin(info) end)
    table.insert(RG.hooks.finish, function(o) finish(o) end)
    table.insert(RG.cardButtons, { label = "回放", key = "R", on = function() R.start() end })
    -- the rings on the run's own clock at this moment of the replay (L336-L340)
    RG.replay = function() if not (R.on and R.rec) then return nil end; ringsAt(R.Tr, R.Tr); return R.Tr end
    -- Esc ends it, H hides everything (RingsUI's C.menu wrapper asks these first)
    local esc0, keys0 = RG.escHook, RG.keysHook
    RG.escHook = function() if R.on then R.stop(); return true end return esc0 and esc0() or false end
    RG.keysHook = function() if R.on then bare(not P.hideUI); return true end return keys0 and keys0() or false end
    -- the rings' clock of this frame, once known: the frame recorded in this frame's update gets it
    local of0 = RG.onFrame
    RG.onFrame = function(Tn)
        if of0 then of0(Tn) end
        if R.recording and R.rec and #R.rec.T > 0 then R.rec.T[#R.rec.T] = Tn end
        -- R on the result card starts it
        if not R.on and RG.line.st == "done" and RG.view.cardIsOn() and key(KEY_R) and C and not C.open and R.ready() then R.start() end
    end
    -- the pause menu's 上一场回放
    if RG.view.menuLine then
        RG.view.menuLine("上一场回放", function() return not R.on and C ~= nil and C.state == "run" and R.hasLast() end,
            function() R.start({ last = true }) end)
    end
    -- the bar comes back with every rebuilt tree
    if C then
        local rebuild0 = C.rebuild
        C.rebuild = function(...)
            local r = rebuild0(...)
            if R.on then pcall(buildBar) else bar = {} end
            return r
        end
    end
    -- the game's update, the lens and the pose (L284-L317)
    local U0 = G.update
    G.update = function(dt)
        if not R.on then
            U0(dt)
            if R.recording and R.rec then R.rec.lastDt = dt; record(dt) end
            return
        end
        if C and C.state ~= "run" then R.stopNow(true); U0(dt); return end
        local rdt = dt / max(G.timeScale or 1, 1e-6)
        keys()
        if P.play then
            P.t = P.t + rdt * P.speed
            if P.t >= R.rec.dur then P.t = R.rec.dur; P.play = false; paint() end
        end
        applyFrame(P.play)
        R.pendingPose = true
        U0(dt)
        R.pendingPose = false
        local ts = R.rec.ts[P.k] or 1
        G.timeScale = P.play and max(1e-4, ts * P.speed) or 1e-4
        -- the snow thrown by the skis: the run's own emission, once a frame from the state put back (93_replay.js L302;
        -- no physics sub-steps run in a replay, so G.onStep does not reach fx/Spray.lua)
        local Spray = package.loaded["fx.Spray"]
        if P.play and dt > 1e-5 and Spray and Spray.onStep and Spray.rings then
            local ns = min(4, math.ceil(dt / (1 / 120)))
            for _ = 1, ns do Spray.onStep(G.s, dt / ns, Spray.clock()) end
        end
        quiet()
        hudFrame(rdt)
    end
    local AP0 = G.afterPose
    G.afterPose = function(dt)
        if AP0 then AP0(dt) end
        if not R.on or not R.pendingPose then return end
        local r = R.rec
        local k, u = frameAt(P.t)
        unpack(r.lay, frameVals(r, k), r.frames[k + 1] and frameVals(r, k + 1) or nil, u)
    end
    local VC0 = G.viewCam
    G.viewCam = function(dt, cam, pos, f)
        if R.on and (R.cam == "tv" or R.cam == "orbit") then
            local rdt = dt / max(G.timeScale or 1, 1e-6)
            rdt = min(rdt, 0.1)
            if R.cam == "tv" then return tvCam(rdt) end
            return orbitCam(rdt)
        end
        return VC0 and VC0(dt, cam, pos, f) or false
    end
end

return Replay
