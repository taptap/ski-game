-- Where the rings of the ring challenge go: port of Cold Smoke src/92_rings.js L36-L275 (the downhill line laid
-- ring by ring as the skier comes, station by station of the designed run) and L537-L704 (the cross-country line,
-- found once by a shortest-path search through the trees beside the run). Pure Lua over the Course queries, the
-- same seeds and the same order of random draws as the original, so the same line at the same level puts its rings
-- in the same places for everyone.
--
-- Used by modes/Rings.lua only: P = RingPlan.new(RG, L) shares the rings' state table RG (RG.rings, RG.reachStat,
-- RG.sightStat ...) and the line state L (L.id, L.diff, L.fin, L.seed ...). Coordinates are the original's
-- (x right, y up, downhill = -z, s = -z).

local Course = require("core.Course")
local G = require("core.Game")

local floor, abs, min, max, sqrt = math.floor, math.abs, math.min, math.max, math.sqrt
local sin, cos, atan, exp = math.sin, math.cos, math.atan, math.exp
local PI = math.pi

local P = {}

local function cl(v, a, b) return max(a, min(b, v)) end
local function sign(x) if x > 0 then return 1 elseif x < 0 then return -1 end return 0 end
local function round(x) return floor(x + 0.5) end
local function hypot(a, b, c) c = c or 0; return sqrt(a * a + b * b + c * c) end
local EMPTY = {}

-- ring sizes: radius and the label shown (diameters in metres)
P.SIZES = { { 2.5, "5 米" }, { 1.5, "3 米" }, { 1.0, "2 米" } }
-- how each kind of station is laid (L58-72)
P.PLAN = {
    bowl = { lv = 0, gap = { 45, 60 }, how = "weave", side = 7 },
    corridor = { lv = 1, gap = { 55, 75 }, how = "apex" },
    steeps = { lv = 1, gap = { 25, 32 }, how = "weave", side = 4.5 },
    glade = { lv = 1, gap = { 38, 52 }, how = "weave", side = 6 },
    kickers = { lv = 0, gap = { 60, 80 }, how = "none" },
    gully = { lv = 1, gap = { 52, 62 }, how = "wall" },
    ridge = { lv = 0, gap = { 60, 80 }, how = "centre" },
    moguls = { lv = 1, gap = { 11, 11 }, how = "zip" },
    powder = { lv = 0, gap = { 50, 70 }, how = "weave", side = 9 },
    rollers = { lv = 1, gap = { 45, 60 }, how = "crest" },
}
P.DIFF = { z = { off = -2, side = 0.3, gap = 1.35 }, a = { off = -1, side = 0.6, gap = 1.15 }, b = { off = 0, side = 1, gap = 1 }, c = { off = 1, side = 1.35, gap = 0.85 } }
-- the layout each picked difficulty is laid out with: the whole scale one step down (L78)
function P.lay(d) return ({ a = "z", b = "a", c = "b" })[d] or "a" end
P.WALLK = { z = 0.24, a = 0.3, b = 0.38, c = 0.48 }
P.ZIPROWS = { z = 5, a = 4, b = 3, c = 2 }
P.RGAP = { z = 125, a = 100, b = 85, c = 70 }
P.EASY_R = 4.0
function P.easyL(dk) return dk == "z" end
P.RT_T, P.RT_U = 1.0, 8
P.GAP = 0.9            -- every ring floats this far over the snow under its lower half
P.XSZ = { z = { { 2.5, 2.5 }, 1.4 }, a = { { 2.5, 1.5 }, 1.2 }, b = { { 1.5, 1.0 }, 1.0 }, c = { { 1.0, 1.0 }, 0.85 } }

local function shallow(t, o)
    local r = {}
    for k, v in pairs(t) do r[k] = v end
    if o then for k, v in pairs(o) do r[k] = v end end
    return r
end

--- A planner bound to the rings' state RG and the line L.
---@param RG table
---@param L table
---@return table
function P.new(RG, L)
    local Pl = {}
    local pc, tn, rk, tnS = {}, {}, {}, {}
    local kUsed = {}
    local kWant = "M"
    local zipSide, zipSeg = 0, -1
    local wallSide, cursor, lastHow = 1, nil, ""
    Pl.rnd = 1
    local function rand()
        Pl.rnd = (Pl.rnd * 16807) % 2147483647
        return (Pl.rnd - 1) / 2147483646
    end
    Pl.rand = rand

    local function feats(b) return Course.feats[b] or EMPTY end
    local function H(x, s) return Course.height(x, -s, 0.5) end

    -- the lip of a kicker: where the snow's profile bends down hardest along the kicker's line
    function Pl.lipOf(f)
        local function xk(s) return Course.at(s, pc).cx + f.u end
        local function hgt(s) return H(xk(s), s) end
        local sc, best = f.s + f.len, 1e9
        local s = f.s + 2
        while s <= f.s + f.len + 6 do
            local c = hgt(s + 0.5) + hgt(s - 0.5) - 2 * hgt(s)
            if c < best then best = c; sc = s end
            s = s + 0.5
        end
        return { s = sc, y = hgt(sc), x = xk(sc) }
    end
    local function kOK(f)
        if f.zone then return f.sz == kWant and (f.sz ~= "S" or f.last) end
        return f.mark and not f.sz
    end
    local function kickerAhead(s0, s1)
        for b = floor((s0 - 40) / 32), floor(s1 / 32) do
            for _, f in ipairs(feats(b)) do
                if kOK(f) and not kUsed[f] and f.s + f.len + 14 > s0 + 6 and f.s < s1 then return f end
            end
        end
        return nil
    end
    function Pl.kickerIn(s0, s1)
        for b = floor((s0 - 40) / 32), floor(s1 / 32) do
            for _, f in ipairs(feats(b)) do if f.mark and f.s + f.len > s0 and f.s < s1 then return f end end
        end
        return nil
    end
    local CLEAR_D = { 0, -2.5, 2.5, -5, 5, -7.5, 7.5 }
    local function clear(s, u, hw, lim)
        lim = lim or hw - 4
        for _, d in ipairs(CLEAR_D) do
            local uu = cl(u + d, -lim, lim)
            local x = Course.at(s, pc).cx + uu
            local ok = true
            for _, dz in ipairs({ -6, 0, 6 }) do
                Course.nearTree(x, -s + dz, tn)
                if tn.ok and not tn.soft and tn.d < 5.5 then ok = false end
            end
            if Course.rockHit and Course.rockHit(x, -s, rk) then ok = false end
            if ok then return uu end
        end
        return nil
    end

    -- which station of the designed run s is in, and how its rings are laid (L79-88)
    local function station(s)
        Course.at(s, pc)
        local segs = Course.segs or EMPTY
        local sg = nil
        for _, g in ipairs(segs) do if g.s0 <= s then sg = g else break end end
        local R = Course.ROUTE
        local st = (sg and R and Course.route ~= false and sg.idx < #R) and R[sg.idx + 1] or nil
        local pl = P.PLAN[sg and sg.type or "bowl"] or P.PLAN.bowl
        if st and st.aim then
            pl = shallow(pl, (s - sg.s0 < 110) and { how = "centre", lv = 0 } or { how = "weave", side = 7, lv = 0 })
        end
        if sg and sg.type == "steeps" and st and st.enc then pl = shallow(pl, { how = "apex", lv = 2 }) end
        if sg and sg.type == "corridor" and sg.idx > 2 then pl = shallow(pl, { lv = 2 }) end
        return { pl = pl, sg = sg, st = st }
    end
    Pl.station = station
    local function bend(s)
        local a, b, c = Course.at(s - 15, pc).cx, Course.at(s + 15, pc).cx, Course.at(s, pc).cx
        return a + b - 2 * c
    end
    local function hump(s)
        local function h(t) return H(Course.at(t, pc).cx, t) end
        return h(s - 8) + h(s + 8) - 2 * h(s)
    end
    -- a share k of the way up the gully's wall on one side (L97-104)
    local function wallU(s, side, k)
        local c = Course.at(s, pc)
        if not (c.gul > 0.6) then return nil end
        local a = 0
        while a <= 34 do
            local ug = side * a
            local bell = exp(-(ug * ug) / (c.gw * c.gw))
            local p = (c.gU > 0.001 and Course.uWall) and bell + (Course.uWall(ug, c) - bell) * c.gU or bell
            if p <= 1 - k then return c.goff + ug end
            a = a + 0.25
        end
        return nil
    end
    -- the trough between two bumps on the crest row nearest s (L108-117)
    local function zipU(s, side)
        local c = Course.at(s, pc)
        if not (c.mog > 0.5) or not Course.mogShape or not Course.mogChan then return nil end
        local M = Course.mogShape()
        local r0 = round(s / M.L - M.Q)
        local sr = (r0 + M.Q) * M.L
        local cr = Course.at(sr, pc)
        local hw = (cr.hw ~= 0 and cr.hw) or 14
        local ch = Course.mogChan(sr, hw)
        local lo = { -hw * 0.8 + 1, ch - 6.5 - 1 }
        local hi = { ch + 6.5 + 1, hw * 0.8 - 1 }
        local sgi = station(sr).sg
        local id = sgi and sgi.idx or -1
        if id ~= zipSeg then zipSeg = id; zipSide = ((lo[2] - lo[1]) > (hi[2] - hi[1])) and -1 or 1 end
        local z = zipSide < 0 and lo or hi
        local w = z[2] - z[1]
        if w < 4 then return nil end
        local mid = (z[1] + z[2]) / 2
        local t = mid + side * min(M.W * 0.5, w / 2 - 1.5)
        local cr2 = Course.at(sr, pc)
        local cx = cr2.cx
        local best, bh = t, 1e9
        local u = t - M.W * 0.5
        while u <= t + M.W * 0.5 do
            if not (u < z[1] or u > z[2]) then
                local h = Course.height(cx + u, -sr, 0.5)
                if h < bh then bh = h; best = u end
            end
            u = u + 0.25
        end
        return { s = sr, u = best }
    end

    -- how fast a skier comes down here (L137)
    local function vEst(s)
        local a = max(0, s - 250)
        local w = max(30, s - a)
        local c0x = Course.at(a, pc).cx
        local c1x = Course.at(s, pc).cx
        local g = (Course.height(c0x, -a, 0.5) - Course.height(c1x, -s, 0.5)) / w
        return cl(50 + 140 * g, 60, 150) / 3.6
    end
    local function reachOK(s0, u0, s, u)
        local t = (s - s0) / vEst(s)
        return t >= P.RT_T and abs(u - u0) <= P.RT_U * t * t
    end
    local function gapAt(dk, s) return (P.RGAP[dk] or P.RGAP.a) * cl(vEst(s) * 3.6 / 90, 0.85, 1.25) end
    Pl.vEst, Pl.reachOK = vEst, reachOK
    RG.reachStat = { moved = 0, dropped = 0 }
    RG.sightStat = { tried = 0, moved = 0, failed = 0 }

    -- ---- the chase camera coming up on a ring must see the next one (L233-266)
    local function losClear(e, q)
        local dx, dy, ds = q[1] - e[1], q[2] - e[2], q[3] - e[3]
        local Lq = hypot(dx, dy, ds)
        local n = math.ceil(Lq / 1.5)
        for i = 1, n - 1 do
            local f = i / n
            local x, y, s, dl = e[1] + dx * f, e[2] + dy * f, e[3] + ds * f, Lq * f
            if y < H(x, s) + 0.05 then return false end
            if dl > 6 and Lq - dl > 2 then
                Course.nearTree(x, -s, tnS)
                if tnS.ok and not tnS.soft then
                    local g = Course.height(tnS.x, tnS.z, 0.5)
                    local hy = (y - g) / max(1, tnS.h)
                    if hy > 0.08 and hy < 1 and tnS.d < 0.24 * tnS.h * (1 - hy) + 0.25 then return false end
                end
            end
        end
        return true
    end
    local floatY
    local function sightOK(p, c, q)
        local ix, is = c.x - p.x, max(1, c.s - p.s)
        local l = hypot(ix, is)
        ix = ix / l; is = is / l
        local head = atan(ix, is)
        local cy = Course.yawAt(c.s)
        local camY = cy + cl((head - cy) * 0.55, -0.7, 0.7)
        local yq = floatY(q.x, q.s, q.r, -1e9)
        for _, d in ipairs({ 8, 15, 25 }) do
            local sx, ss = c.x - ix * d, c.s - is * d
            local ex, es = sx - sin(camY) * 4.3, ss - cos(camY) * 4.3
            local ey = H(ex, es) + 1.8
            local da = atan(q.x - ex, q.s - es) - camY
            da = atan(sin(da), cos(da))
            if abs(da) > 0.66 then RG.sightWhy = "frame@" .. d; return false end
            local T = { { q.x, yq, q.s }, { q.x, yq + q.r, q.s } }
            if hypot(q.x - sx, q.s - ss) > 45 then
                for _, h in ipairs({ 3, 8, 14, 20, 28 }) do T[#T + 1] = { q.x, yq + q.r * 0.5 + h, q.s } end
            end
            local any = false
            for _, t in ipairs(T) do if losClear({ ex, ey, es }, t) then any = true; break end end
            if not any then RG.sightWhy = "hid@" .. d; return false end
        end
        return true
    end
    local SF_DS = { 0, -3, 4, -6, -9, 8, -12, -16 }
    local SF_DU = { 0, 1.5, -1.5, 3, -3, 4.5, -4.5, 6, -6, 8, -8, 10, -10, 12, -12 }
    local function sightFix(p, c, q, ok, duMax)
        local tries = {}
        for _, ds in ipairs(SF_DS) do
            for _, du in ipairs(SF_DU) do
                if abs(du) <= duMax and q.s + ds - c.s >= 8 then tries[#tries + 1] = { abs(du) + 0.5 * abs(ds), ds, du, #tries } end
            end
        end
        -- (Array.prototype.sort is stable: ties keep their order)
        table.sort(tries, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[4] < b[4] end)
        for _, t in ipairs(tries) do
            local ds, du = t[2], t[3]
            local s, u = q.s + ds, q.u + du
            if ok(s, u) then
                if sightOK(p, c, { x = Course.at(s, pc).cx + u, s = s, r = q.r }) then
                    return { s = s, u = u, moved = ds ~= 0 or du ~= 0 }
                end
            end
        end
        return nil
    end
    Pl.sightOK = sightOK

    -- every ring floats: the snow under any part of its lower half stays at least GAP below it (L270-274)
    floatY = function(x, s, r, y, yaw)
        yaw = yaw or 0
        local cy, sy = cos(yaw), sin(yaw)
        local top = -1e9
        for i = -6, 6 do
            local a = i / 6 * 1.2
            local dx, dy = sin(a) * r, -cos(a) * r
            top = max(top, Course.height(x + dx * cy, -(s - dx * sy), 0.5) - dy)
        end
        return max(y, top + P.GAP)
    end
    Pl.floatY = floatY

    function Pl.reset()
        cursor = nil; lastHow = ""; kUsed = {}
        zipSide, zipSeg = 0, -1
    end

    -- ---- the line's end (L528-536): station n's start; names of the stations
    function Pl.lineEnd()
        local segs = Course.segs
        if L.sEnd and L.sEnd ~= 0 and L.segs == segs and L.seg0 == segs[1] then return L.sEnd end
        local n = L.n or 12
        local k = 0
        while #segs <= n and k < 40 do
            local g = segs[#segs]
            Course.segAt(g and (g.s0 + g.len + 10) or 10)
            k = k + 1
        end
        L.segs = segs; L.seg0 = segs[1]; L.sEnd = segs[n + 1].s0
        L.cut = {}
        for i = 2, n + 1 do L.cut[#L.cut + 1] = segs[i].s0 end
        L.names = {}
        local NM = Course.SEG_NAMES or EMPTY
        for i = 1, n do L.names[i] = i .. " " .. (NM[segs[i].type] or segs[i].type) end
        return L.sEnd
    end
    local lineEnd = Pl.lineEnd

    -- ---- the next ring (L140-223): pushed onto RG.rings (a 'skip' entry where a stretch gets none)
    local function push(r) RG.rings[#RG.rings + 1] = r end
    function Pl.spawn(lastT)
        local first = L.id ~= nil and cursor == nil
        local S = G.s
        if not cursor then cursor = { s = -S.p[3] + 25, u = S.p[1] - Course.at(-S.p[3], pc).cx } end
        local s0, u0 = cursor.s, cursor.u
        local dk = P.lay(L.diff or "b")
        local D = P.DIFF[dk] or P.DIFF.a
        local pl = station(s0 + 40).pl
        if pl.how ~= "zip" and station(s0 + 12).pl.how == "zip" then pl = station(s0 + 12).pl end
        if P.easyL(dk) and (pl.how == "zip" or pl.how == "wall" or pl.how == "apex") then
            pl = shallow(pl, { how = "weave", side = 3, gap = pl.how == "zip" and { 55, 70 } or pl.gap })
        end
        local gm = gapAt(dk, s0 + 60) * (0.94 + 0.12 * rand())
        local ML = Course.mogShape().L
        local s = (pl.how == "zip") and (s0 + max(P.ZIPROWS[dk] or 2, round(gm / ML)) * ML) or (s0 + gm)
        if L.id then
            local sE = lineEnd()
            if L.fin then push({ id = RG.nextId(), s = 1e9, skip = true }); return end
            if L.id == "x" then
                if not Pl.xReady() then return false end
                local q = nil
                for _, r in ipairs(Pl.xPlan().rings) do if r.s > s0 + 0.5 then q = r; break end end
                if q and q.s <= sE - 70 then
                    local c = Course.at(q.s, pc)
                    local x = c.cx + q.u
                    local pick = { q.r, "" }
                    for _, z in ipairs(P.SIZES) do if z[1] == q.r then pick = z; break end end
                    cursor = { s = q.s, u = q.u }
                    push({ id = RG.nextId(), s = q.s, u = q.u, x = x, y = floatY(x, q.s, q.r, -1e9), r = q.r, tag = pick[2], air = false, off = q.off, born = lastT, grow = -1, pass = -1, hit = false, splash = -1 })
                    return
                end
                s = sE
            end
            if s > sE - 70 then
                local c = Course.at(sE, pc)
                local r = 7.0
                L.fin = true
                push({ id = RG.nextId(), s = sE, u = 0, x = c.cx, y = floatY(c.cx, sE, r, -1e9), r = r, tag = "终点", fin = true, air = false, born = lastT, grow = -1, pass = -1, hit = false, splash = -1 })
                cursor = { s = sE, u = 0 }
                return
            end
        end
        -- every flagged kicker gets its air ring, 14 m past the lip (9 m past the small humps)
        kWant = P.easyL(dk) and "S" or (dk == "a" and "M" or "L")
        local f = kickerAhead(s0, s + 60)
        local lvAir = cl(D.off, 0, 2)
        if f then
            kUsed[f] = true
            local lip = Pl.lipOf(f)
            local sr = lip.s + (f.sz == "S" and 9 or 14)
            local c = Course.at(sr, pc)
            local ez = P.easyL(dk)
            local ra = ez and 2.5 or ({ 1.9, 1.6, 1.35 })[lvAir + 1]
            push({ id = RG.nextId(), s = sr, u = f.u, x = c.cx + f.u, y = floatY(c.cx + f.u, sr, ra, lip.y - (ez and 1.3 or 1.0)), r = ra, tag = string.format("%.1f 米", ra * 2), air = true, born = lastT, grow = -1, pass = -1, hit = false, splash = -1 })
            cursor = { s = sr, u = f.u }
            return
        end
        if pl.how == "none" then cursor = { s = s, u = u0 }; push({ id = RG.nextId(), s = s, skip = true }); return end
        local c0 = Course.at(s, pc)
        local hw = (c0.hw ~= 0 and c0.hw) or 14
        local u, tech = nil, false
        if pl.how == "apex" then
            local best, bk = s, 0
            local t = s - 15
            while t <= s + 25 do
                local k = bend(t)
                if abs(k) > abs(bk) then bk = k; best = t end
                t = t + 5
            end
            if abs(bk) > 0.15 then s = best; u = sign(bk) * hw * (D.off > 0 and 0.45 or 0.3)
            else u = u0 + (rand() < 0.5 and -1 or 1) * 4 * D.side end
        elseif pl.how == "crest" then
            local best, bk = s, 0
            local t = s - 15
            while t <= s + 20 do
                local k = hump(t)
                if k < bk then bk = k; best = t end
                t = t + 2.5
            end
            s = best + 5
            local dir
            if abs(u0) > 2 then dir = -sign(u0) else dir = (rand() < 0.5 and -1 or 1) end
            u = u0 + dir * (4 + 5 * rand()) * D.side
        elseif pl.how == "wall" then
            wallSide = -wallSide
            u = wallU(s, wallSide, P.WALLK[dk] or 0.6)
            tech = u ~= nil
            if not tech then u = u0 + (abs(u0) > 2 and -sign(u0) or 1) * 6 * D.side end
        elseif pl.how == "zip" then
            wallSide = -wallSide
            local z = zipU(s, wallSide)
            tech = z ~= nil
            if z then s = z.s; u = z.u else u = u0 + (abs(u0) > 2 and -sign(u0) or 1) * 5 * D.side end
        elseif pl.how == "centre" then
            u = (rand() - 0.5) * 3
        else
            local dir
            if abs(u0) > 2 then dir = -sign(u0) else dir = (rand() < 0.5 and -1 or 1) end
            u = u0 + dir * (0.6 + 0.6 * rand()) * pl.side * 1.6 * D.side
        end
        local c = Course.at(s, pc)
        local hw2 = (c.hw ~= 0 and c.hw) or 14
        if not tech then u = cl(u, -hw2 * 0.6, hw2 * 0.6) end
        if first and not tech then u = u0 end
        if pl.how == "zip" and not first then
            local L2 = Course.mogShape().L
            local k = 0
            while k < 6 and not reachOK(s0, u0, s, u) do
                s = s + L2
                local z = zipU(s, wallSide)
                if z then s = z.s; u = z.u end
                k = k + 1
            end
        end
        if not first and not reachOK(s0, u0, s, u) then
            RG.reachStat.moved = RG.reachStat.moved + 1
            local v = vEst(s)
            if s - s0 < P.RT_T * v then s = s0 + P.RT_T * v end
            if tech and pl.how == "wall" then
                local k = 0
                while k < 12 and not reachOK(s0, u0, s, u) do
                    s = s + 4
                    local w2 = wallU(s, wallSide, P.WALLK[dk] or 0.6)
                    if w2 ~= nil then u = w2 end
                    k = k + 1
                end
            end
            if not reachOK(s0, u0, s, u) then
                local t = (s - s0) / vEst(s)
                local dm = P.RT_U * t * t
                u = u0 + cl(u - u0, -dm, dm)
                tech = false
            end
        end
        local uu
        if tech then uu = clear(s, u, hw2, 40) else uu = clear(s, u, hw2) end
        if uu == nil then cursor = { s = s, u = u0 }; push({ id = RG.nextId(), s = s, skip = true }); return end
        local lv = cl(round(pl.lv + D.off + (pl.how == "zip" and 0.4 or (rand() - 0.5) * 1.3)), 0, 2)
        local pick = P.easyL(dk) and { P.EASY_R, (P.EASY_R * 2) .. " 米" } or P.SIZES[lv + 1]
        local r = pick[1]
        local x = c.cx + uu
        do
            local live = {}
            for _, q in ipairs(RG.rings) do if not q.skip then live[#live + 1] = q end end
            local cr, pr = live[#live], live[#live - 1]
            if cr and not cr.air and not cr.fin then
                local Pp = pr and { x = pr.x0 or pr.x, s = pr.s } or { x = cr.x, s = cr.s - 30 }
                local Cq = { x = cr.x0 or cr.x, s = cr.s }
                local st = RG.sightStat
                st.tried = st.tried + 1
                local function okA(s2, u2)
                    local c2 = Course.at(s2, pc)
                    local hwc = (c2.hw ~= 0 and c2.hw) or 14
                    if not (pl.how == "zip" or reachOK(s0, u0, s2, u2)) then return false end
                    if abs(u2) > hwc - 3 then return false end
                    local cc = clear(s2, u2, hwc, 40)
                    return cc ~= nil and abs(cc - u2) < 0.01
                end
                local f2 = sightFix(Pp, Cq, { s = s, u = uu, r = r }, okA, tech and 3 or 8)
                if f2 then
                    if f2.moved then st.moved = st.moved + 1; s = f2.s; uu = f2.u; x = Course.at(s, pc).cx + uu end
                else
                    st.failed = st.failed + 1
                end
            end
        end
        cursor = { s = s, u = uu }; lastHow = pl.how
        local _ = lastHow
        push({ id = RG.nextId(), s = s, u = uu, x = x, y = floatY(x, s, r, -1e9), r = r, tag = pick[2], air = false, born = lastT, grow = -1, pass = -1, hit = false, splash = -1 })
    end

    -- ---- the cross-country line (L544-704): one way down through the trees beside the run, found once
    -- TODO(port): the search costs 3-5 s of Lua against the original's ~0.35 s of JS (slices of the sight-fix pass reach
    -- ~30 ms); it runs as a coroutine a slice per frame,
    -- started as soon as the 挑战 panel is up (Pl.xPump), and finished at once only where nothing pumped it)
    local sliceT0, sliceBudget = 0, 1e9
    local function maybeYield()
        if coroutine.isyieldable() and os.clock() - sliceT0 > sliceBudget then coroutine.yield() end
    end
    local compute
    local job = nil          -- { co, df, sE }
    --- Whether the cross-country plan for level df (default the line's) is ready.
    function Pl.xReady(df)
        df = df or L.diff or "b"
        local sE = lineEnd()
        return L.xp ~= nil and L.xp.sE == sE and L.xp.df == df
    end
    --- Work on the cross-country plan for level df for at most budget seconds. Returns true once it is ready.
    function Pl.xPump(df, budget)
        df = df or L.diff or "b"
        if Pl.xReady(df) then return true end
        local sE = lineEnd()
        if not job or job.df ~= df or job.sE ~= sE then
            job = { df = df, sE = sE, co = coroutine.create(function() compute(df) end) }
        end
        sliceT0, sliceBudget = os.clock(), budget or 0.01
        local ok, e = coroutine.resume(job.co)
        if not ok then print("[RingPlan] xPlan: " .. tostring(e)); job = nil; return false end
        if coroutine.status(job.co) == "dead" then job = nil end
        sliceBudget = 1e9
        return Pl.xReady(df)
    end
    function Pl.xPlan()
        local df = L.diff or "b"
        if Pl.xReady(df) then return L.xp end
        while not Pl.xPump(df, 1e9) do
            if not job then compute(df); break end
        end
        return L.xp
    end
    compute = function(df)
        local sE = lineEnd()
        local t0 = os.clock()
        local TC, NU, U0 = 4.5, 181, -90
        local n = floor(sE / 4) + 1
        local o = {}
        local rows, lanes, lk, dr = {}, {}, {}, {}
        local cost = {}
        local tcache = {}
        local gr = 7 + 13 * 7919
        local function grr() gr = (gr * 16807) % 2147483647; return (gr - 1) / 2147483646 end
        local sw = {}
        do
            local ss, sd = 180 + 200 * grr(), -1
            sw[#sw + 1] = { 0, sd }
            while ss < sE - 200 do
                local t2 = ss
                for _ = 1, 40 do
                    local c, c2 = Course.at(t2, pc), Course.at(t2 + 160, {})
                    if not (c.gul > 0.3 or c.mog > 0.3 or c2.gul > 0.3 or c2.mog > 0.3) then break end
                    t2 = t2 + 20
                end
                sd = -sd
                sw[#sw + 1] = { t2, sd }
                ss = t2 + 280 + 140 * grr()
            end
        end
        local wph = 6.283 * grr()
        local wl = 76 + 12 * grr()
        local GW = RG.GW or 0.8
        local function guide(s, hw)
            local i = 1
            while i + 1 <= #sw and sw[i + 1][1] <= s do i = i + 1 end
            local a = sw[i][2]
            local side = a
            if i > 1 then
                local f = cl((s - sw[i][1]) / 160, 0, 1)
                local e2 = f * f * (3 - 2 * f)
                side = -a + 2 * a * e2
            end
            return side * (hw + 22) + 10 * sin(wph + s / wl * 6.283) * cl((s - 80) / 120, 0, 1)
        end
        for k = 0, n - 1 do
            maybeYield()
            local s = k * 4
            local c = Course.at(s, pc)
            local cx, hw = c.cx, (c.hw ~= 0 and c.hw) or 14
            local cgul, cgw, cgoff, cgU, cmog = c.gul, c.gw, c.goff, c.gU, c.mog
            local j0 = floor(-s / TC)
            local tr = {}
            -- (neighbouring rows share most of their tree cells: each cell's candidate is asked once)
            for j = j0 - 2, j0 + 2 do
                local row = tcache[j]
                if not row then row = {}; tcache[j] = row end
                for i = floor((cx + U0 - 8) / TC), floor((cx - U0 + 8) / TC) do
                    local t = row[i]
                    if t == nil then
                        Course.treeInCell(i, j, o)
                        t = o.ok and { o.x, -o.z, o.r } or false
                        row[i] = t
                    end
                    if t then tr[#tr + 1] = t end
                end
            end
            tcache[j0 + 4] = nil
            rows[k + 1] = { s = s, cx = cx, hw = hw, tr = tr }
            local ln = Course.ways(s)
            table.remove(ln, 1)
            lanes[k + 1] = ln
            lk[k + 1] = Course.waysK and Course.waysK(s) or {}
            local fd = {}
            for bb = floor((s - 60) / 32), floor((s + 40) / 32) do
                for _, f in ipairs(feats(bb)) do
                    if f.kind == "drop" and f.lip - s > -18 and f.lip - s < 34 then
                        local have = false
                        for _, g in ipairs(fd) do if g == f then have = true end end
                        if not have then fd[#fd + 1] = f end
                    end
                end
            end
            dr[k + 1] = fd
            local dist, dens = {}, {}
            for ui = 0, NU - 1 do dist[ui] = 1e9; dens[ui] = 0 end
            for _, t in ipairs(tr) do
                local ds = t[2] - s
                if abs(ds) <= 8 then
                    local ui = max(0, floor(t[1] - cx - U0 - 8))
                    while ui < NU and ui + U0 + cx < t[1] + 8 do
                        local d = hypot(ui + U0 + cx - t[1], ds) - t[3]
                        if d < dist[ui] then dist[ui] = d end
                        if d < 7 and dens[ui] < 255 then dens[ui] = dens[ui] + 1 end
                        ui = ui + 1
                    end
                end
            end
            local base = k * NU
            for ui = 0, NU - 1 do
                local u = ui + U0
                local e = abs(u) - hw
                local d = dist[ui]
                local onl = false
                for _, lu in ipairs(ln) do if abs(u - lu) < 5 then onl = true end end
                local q = (d < 1.6 and 1e6 or 0) + (d < 3.5 and (3.5 - d) * 6 or 0)
                if dens[ui] > 5 then q = q + (dens[ui] - 5) * 1.8 elseif dens[ui] >= 2 then q = q - 1.2 end
                if e < -2 then q = q + 4.5 end
                if e > 40 and not onl then q = q + (e - 40) * (e - 40) * 0.5 + 20 end
                if onl and e > 0 then q = q - 4 end
                if e > 6 and e < 40 then q = q - 2.5 end
                if e >= -2 and e <= 6 then q = q + 1 end
                if s < 100 or s > sE - 120 then q = q + abs(u) * 2
                else q = q + GW * min(20, abs(u - guide(s, hw))) end
                if cgul > 0.3 then
                    local ug = u - cgoff
                    local bell = exp(-(ug * ug) / (cgw * cgw))
                    local pr = (cgU > 0.001 and Course.uWall) and bell + (Course.uWall(ug, c) - bell) * cgU or bell
                    local rim = (cgU > 0.5 and 1.75 or 1.3) * cgw
                    if pr > 0.04 then q = q + 12 elseif abs(ug) < rim + 14 then q = q + 9 * (1 - (abs(ug) - rim) / 20) end
                end
                if cmog > 0.5 and e < 2 then q = q + 9 end
                for _, w in ipairs(lk[k + 1]) do if w.kind == "gully" and abs(u - w.u) < w.w * 0.9 then q = q - 4 end end
                for _, f in ipairs(fd) do
                    local ds = f.lip - s
                    if ds > -18 and ds < 34 and abs(u - f.u) < f.wid * 0.35 then q = q - 9 end
                end
                -- (the original keeps the costs in a Float32Array)
                cost[base + ui] = q
            end
        end
        local MUf32 = require("core.MathUtil").f32
        local acc = {}
        for ui = 0, NU - 1 do acc[ui] = MUf32(cost[ui]) end
        local back = {}
        for k = 1, n - 1 do
            if k % 16 == 0 then maybeYield() end
            local nx = {}
            local base = k * NU
            for ui = 0, NU - 1 do
                local b, bd = math.huge, 0
                for du = -3, 3 do
                    local pi = ui - du
                    if pi >= 0 and pi < NU then
                        local v = acc[pi] + 0.6 * du * du
                        if v < b then b = v; bd = du end
                    end
                end
                nx[ui] = MUf32(b + MUf32(cost[base + ui]))
                back[base + ui] = bd
            end
            acc = nx
        end
        local path = {}
        path[n - 1] = -U0
        for k = n - 1, 1, -1 do path[k - 1] = path[k] - back[k * NU + path[k]] end
        local pu = {}
        for k = 0, n - 1 do
            local a = 0
            for m = -2, 2 do a = a + path[min(n - 1, max(0, k + m))] + U0 end
            pu[k] = a / 5
        end
        local function PU(k) return pu[min(n - 1, max(0, k))] end
        -- the rings along it
        local lyk = P.lay(df)
        local xs = P.XSZ[lyk] or P.XSZ.a
        local sz, gk = xs[1], xs[2]
        local r0 = 1 + ({ z = 10, a = 11, b = 12, c = 13 })[lyk] * 7919
        local function rr() r0 = (r0 * 16807) % 2147483647; return (r0 - 1) / 2147483646 end
        local rings = {}
        local s, side = 40, 1
        local function R_(k) return rows[min(n - 1, k) + 1] end
        while true do
            local k0 = min(n - 1, round((s + 20) / 4))
            local lg = nil
            for _, w in ipairs(lk[k0 + 1]) do if w.kind == "gully" and abs(pu[k0] - w.u) < w.w * 1.2 then lg = w; break end end
            local dp = nil
            for _, f in ipairs(dr[k0 + 1]) do
                if f.lip > s + 4 and abs(PU(round(f.lip / 4)) - f.u) < f.wid * 0.5 then dp = f; break end
            end
            local cont = false
            if dp then
                for _, pr in ipairs({ { -5, sz[1] }, { 16, sz[1] } }) do
                    local ds, rr2 = pr[1], pr[2]
                    local ts = dp.lip + ds
                    if ts > sE - 70 then break end
                    rings[#rings + 1] = { s = ts, u = ds < 0 and dp.u or PU(round(ts / 4)), r = rr2, off = true, how = "drop" }
                end
                s = dp.lip + 16
                cont = true
            end
            if not cont then
                local kt = min(n - 1, round((s + 14) / 4))
                local near = 1e9
                local Rt = rows[kt + 1]
                for _, tt in ipairs(Rt.tr) do near = min(near, hypot(tt[1] - Rt.cx - pu[kt], tt[2] - Rt.s) - tt[3]) end
                if near < 7 and not lg then
                    local pl0 = rings[#rings]
                    local p0 = (pl0 and pl0.s >= s - 1) and pl0 or { s = s, u = PU(round(s / 4)) }
                    local pick = 10
                    for _, st in ipairs({ 20, 18, 16, 14, 12, 10 }) do
                        local s2 = p0.s + st
                        local k2 = min(n - 1, round(s2 / 4))
                        local x2 = rows[k2 + 1].cx + pu[k2]
                        local x1 = Course.at(p0.s, pc).cx + p0.u
                        local ok = true
                        local j = 1
                        while j < st and ok do
                            local f = j / st
                            local xsj, ssj = x1 + (x2 - x1) * f, p0.s + j
                            local kk = min(n - 1, round(ssj / 4))
                            for _, tt in ipairs(rows[kk + 1].tr) do
                                if hypot(tt[1] - xsj, tt[2] - ssj) - tt[3] < 1.0 then ok = false; break end
                            end
                            j = j + 1
                        end
                        if ok then pick = st; break end
                    end
                    s = p0.s + pick
                else
                    s = s + (lg and (30 + 8 * rr()) * gk or (34 + 14 * rr()) * gk)
                end
                if s > sE - 70 then break end
                local placed = false
                if lg then
                    side = -side
                    local kq = min(n - 1, round(s / 4))
                    local w = nil
                    for _, q in ipairs(lk[kq + 1]) do if q.kind == "gully" and abs(pu[kq] - q.u) < q.w * 1.6 then w = q; break end end
                    w = w or lg
                    local tu = P.easyL(lyk) and w.u or w.u + side * w.w * (0.6 + 0.5 * (P.WALLK[lyk] or 0.6))
                    local Rq = rows[kq + 1]
                    local xr = Rq.cx + tu
                    local room = 1e9
                    for _, tt in ipairs(Rq.tr) do room = min(room, hypot(tt[1] - xr, tt[2] - Rq.s) - tt[3]) end
                    if room > sz[2] + 0.8 then rings[#rings + 1] = { s = Rq.s, u = tu, r = sz[2], off = true, how = "lane" }; placed = true end
                end
                if not placed then
                    local k = min(n - 1, round(s / 4))
                    local R = rows[k + 1]
                    local u = (#rings > 0) and pu[k] or 0
                    if #rings > 0 then
                        local lt, rt = -1e9, 1e9
                        local xw = R.cx + u
                        for _, tt in ipairs(R.tr) do
                            if abs(tt[2] - R.s) <= 3 then
                                local dx = tt[1] - xw
                                if dx < 0 and dx > -8 and tt[1] + tt[3] > lt then lt = tt[1] + tt[3] end
                                if dx >= 0 and dx < 8 and tt[1] - tt[3] < rt then rt = tt[1] - tt[3] end
                            end
                        end
                        if lt > -1e8 and rt < 1e8 and rt - lt < 14 then u = (lt + rt) / 2 - R.cx end
                    end
                    local x = R.cx + u
                    local cg = Course.at(R.s, pc)
                    local onRim = cg.gul > 0.3 and abs(u - cg.goff) < (cg.gU > 0.5 and 1.75 or 1.3) * cg.gw + 6
                    if not onRim then
                        local r = (rr() < 0.5) and sz[1] or sz[2]
                        local room = 1e9
                        for _, t in ipairs(R.tr) do room = min(room, hypot(t[1] - x, t[2] - R.s) - t[3]) end
                        while r > 1.0 and room < r + 0.8 do r = (r > 2) and 1.5 or 1.0 end
                        if room >= 2 then rings[#rings + 1] = { s = R.s, u = u, r = r, off = abs(u) > R.hw } end
                    end
                end
            end
        end
        local _ = R_
        -- each ring seen from the chase camera coming up on the one before (L647-677)
        do
            local st, tn2 = RG.sightStat, {}
            local function okX(r)
                return function(s2, u2)
                    local c2 = Course.at(s2, pc)
                    if c2.gul > 0.3 and abs(u2 - c2.goff) < (c2.gU > 0.5 and 1.75 or 1.3) * c2.gw + 6 then return false end
                    Course.nearTree(c2.cx + u2, -s2, tn2)
                    return not (tn2.ok and not tn2.soft and tn2.d < max(2, r + 0.8))
                end
            end
            local function X(q) return { x = Course.at(q.s, pc).cx + q.u, s = q.s, r = q.r } end
            local i = 2
            while i <= #rings do
                maybeYield()
                local q, c = rings[i], rings[i - 1]
                local skipIt = (q.how == "drop" or c.how == "drop")
                if not skipIt then
                    local Pp = (i >= 3) and X(rings[i - 2]) or { x = Course.at(c.s - 30, pc).cx, s = c.s - 30 }
                    st.tried = st.tried + 1
                    local f = sightFix(Pp, X(c), q, okX(q.r), 12)
                    if not f and i >= 3 and c.how ~= "lane" then
                        local PP = (i >= 4) and X(rings[i - 3]) or { x = Course.at(rings[i - 2].s - 30, pc).cx, s = rings[i - 2].s - 30 }
                        local okC = okX(c.r)
                        local done = false
                        for _, ds in ipairs({ 0, -4, 4 }) do
                            for _, du in ipairs({ 1.5, -1.5, 3, -3, 4.5, -4.5, 6, -6 }) do
                                local c2 = { s = c.s + ds, u = c.u + du, r = c.r }
                                if not (c2.s - rings[i - 2].s < 8 or q.s - c2.s < 8 or not okC(c2.s, c2.u)) then
                                    if sightOK(PP, X(rings[i - 2]), { x = Course.at(c2.s, pc).cx + c2.u, s = c2.s, r = c2.r }) then
                                        for _, ds2 in ipairs({ 0, -6, -12 }) do
                                            for _, du2 in ipairs({ 0, 3, -3, 6, -6 }) do
                                                local s2, u2 = q.s + ds2, q.u + du2
                                                if not (s2 - c2.s < 8 or not okX(q.r)(s2, u2)) then
                                                    if sightOK(X(rings[i - 2]), X(c2), { x = Course.at(s2, pc).cx + u2, s = s2, r = q.r }) then
                                                        c.s = c2.s; c.u = c2.u
                                                        f = { s = s2, u = u2, moved = true }
                                                        done = true
                                                        break
                                                    end
                                                end
                                            end
                                            if done then break end
                                        end
                                    end
                                end
                                if done then break end
                            end
                            if done then break end
                        end
                    end
                    local inserted = false
                    if not f and q.s - c.s >= 18 then
                        local m = nil
                        local s2 = c.s + 8
                        while s2 <= q.s - 8 and not m do
                            for _, du in ipairs({ 0, 1.5, -1.5, 3, -3, 4.5, -4.5, 6, -6, 8, -8 }) do
                                local u2 = c.u + (q.u - c.u) * (s2 - c.s) / (q.s - c.s) + du
                                if okX(sz[2])(s2, u2) then
                                    local M = { x = Course.at(s2, pc).cx + u2, s = s2, r = sz[2] }
                                    if sightOK(Pp, X(c), M) and sightOK(X(c), M, X(q)) then
                                        local hwm = Course.at(s2, pc).hw
                                        m = { s = s2, u = u2, r = sz[2], off = abs(u2) > ((hwm ~= 0 and hwm) or 14), how = "sight" }
                                        break
                                    end
                                end
                            end
                            s2 = s2 + 3
                        end
                        if m then table.insert(rings, i, m); st.moved = st.moved + 1; inserted = true end
                    end
                    if not inserted then
                        if not f then st.failed = st.failed + 1
                        elseif f.moved then
                            st.moved = st.moved + 1
                            q.s = f.s; q.u = f.u
                            local hwq = Course.at(q.s, pc).hw
                            q.off = abs(q.u) > ((hwq ~= 0 and hwq) or 14)
                        end
                    end
                end
                i = i + 1
            end
        end
        -- each ring reachable from the one before (L680-688)
        do
            local tn3 = {}
            local function room(s2, u2, r)
                local c2 = Course.at(s2, pc)
                if c2.gul > 0.3 and abs(u2 - c2.goff) < (c2.gU > 0.5 and 1.75 or 1.3) * c2.gw + 6 then return false end
                Course.nearTree(c2.cx + u2, -s2, tn3)
                return not (tn3.ok and not tn3.soft and tn3.d < max(2, r + 0.8))
            end
            local i = 2
            while i <= #rings do
                local q, c = rings[i], rings[i - 1]
                if not (q.how == "drop" or c.how == "drop" or reachOK(c.s, c.u, q.s, q.u)) then
                    local ok = false
                    local nx = rings[i + 1]
                    local s2 = q.s + 3
                    while s2 <= q.s + 40 and (not nx or s2 < nx.s - 8) and s2 <= sE - 70 do
                        local u2 = PU(round(s2 / 4))
                        if reachOK(c.s, c.u, s2, u2) and room(s2, u2, q.r) then
                            q.s = s2; q.u = u2
                            local hwq = Course.at(s2, pc).hw
                            q.off = abs(u2) > ((hwq ~= 0 and hwq) or 14)
                            ok = true
                            break
                        end
                        s2 = s2 + 3
                    end
                    if ok then RG.reachStat.moved = RG.reachStat.moved + 1
                    else table.remove(rings, i); i = i - 1; RG.reachStat.dropped = RG.reachStat.dropped + 1 end
                end
                i = i + 1
            end
        end
        -- even spacing (L692-700)
        do
            local keep = {}
            local last = nil
            local i = 1
            while i <= #rings do
                local q = rings[i]
                local pair = (q.how == "drop" and rings[i + 1] and rings[i + 1].how == "drop") and 2 or 1
                if not last then
                    for j = 0, pair - 1 do keep[#keep + 1] = rings[i + j] end
                    last = rings[i + pair - 1]
                else
                    local g = gapAt(lyk, last.s + 60)
                    local d = q.s - last.s
                    local nx = rings[i + pair]
                    if not (d < g * 0.8 or (nx and abs(nx.s - last.s - g) < abs(d - g) and nx.s - last.s < g * 1.25)) then
                        for j = 0, pair - 1 do keep[#keep + 1] = rings[i + j] end
                        last = rings[i + pair - 1]
                    end
                end
                i = i + pair
            end
            rings = keep
        end
        local off = 0
        for k = 0, n - 1 do if abs(pu[k]) > rows[k + 1].hw then off = off + 1 end end
        local path1 = {}
        for k = 0, n - 1 do path1[k + 1] = pu[k] end
        L.xp = { sE = sE, df = df, rings = rings, path = path1, off = off / n, ms = (os.clock() - t0) * 1000 }
        return L.xp
    end

    return Pl
end

return P
