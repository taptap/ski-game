-- The mountain: an endless course made of ~30 s segments. Port of Cold Smoke's src/03_course.js, in three files
-- attached to one module table: this one (tables, seed and keyed noise, segments, the per-metre chunk cache, at,
-- lanes), core/CoursePlan.lua (the layout: route, deal, jumps, richer terrain) and core/CourseHeight.lua (the height
-- field, trees, rocks).
--
-- World: x right, y up, the fall line runs toward -z; s = -z is the distance travelled downhill. Everything is
-- plain double precision, as in the original. The same seed must give the same mountain bit for bit, so:
--   * every 32-bit hash step is masked (MathUtil), the keyed noise below reproduces the original's shadowed helpers;
--   * the per-metre chunk cache was a Float32Array in JS: values are rounded with MathUtil.f32 when written;
--   * every random draw of the original is kept in order, including the "dry" ones whose results are unused with
--     the default Variants (the old deck, the old kicker line, the roadside table): skipping one shifts all later draws.
-- Only the Variants defaults players see are ported (docs/port/01-gameplay-core.md Appendix A): terr b (richer
-- terrain), route b (classic layout), rclear b, jumps b, mogf b, slope a. tdiff and slope stay selectable through
-- Course.tdiff / Course.slopeVariant (read by setSeed / planning) because they are plain table lookups.
--
-- Indexing: segment tables keep the original's 0-based `idx` (Course.segs[idx + 1] is the segment itself).

local MU = require("core.MathUtil")

local floor, abs, min, max = math.floor, math.abs, math.min, math.max
local sin, tan = math.sin, math.tan
local mtype = math.type
local smooth, smoother, clamp = MU.smooth, MU.smoother, MU.clamp
local hashU, u32, toInt32, f32 = MU.hashU, MU.u32, MU.toInt32, MU.f32
local isnan = MU.isnan      -- (exact: this VM's NaN comparisons are not IEEE, docs/port/verify-nan.md)
local M32 = 0xffffffff
local PHI = 0x9e3779b1
local U2F = 1 / 4294967296
local TAU = math.pi * 2

-- ---------------------------------------------------------------- tables (03_course.js L5-77)

local SEG_TYPES = {
    bowl = { slope = 0.36, hw = 30, dish = 1.6, shoulder = 0.34, gul = 0, gw = 14, gAmp = 0, rollA = 0, rollL = 40, mog = 0, forest = 0.85, glade = 0, powder = 0.25, ridge = 0, mean = 1.0, kick = 0, enc = 0, gU = 0 },
    steeps = { slope = 0.60, hw = 17, dish = 2.6, shoulder = 0.55, gul = 0, gw = 14, gAmp = 0, rollA = 0, rollL = 40, mog = 0, forest = 0.80, glade = 0, powder = 0.15, ridge = 0, mean = 0.55, kick = 0, enc = 0, gU = 0 },
    glade = { slope = 0.33, hw = 44, dish = 0.8, shoulder = 0.26, gul = 0, gw = 14, gAmp = 0, rollA = 0.25, rollL = 34, mog = 0, forest = 1.0, glade = 1, powder = 0.6, ridge = 0, mean = 0.8, kick = 0, enc = 0, gU = 0 },
    rollers = { slope = 0.31, hw = 26, dish = 1.2, shoulder = 0.32, gul = 0, gw = 14, gAmp = 0, rollA = 1.5, rollL = 30, mog = 0, forest = 0.7, glade = 0, powder = 0.2, ridge = 0, mean = 0.7, kick = 0, enc = 0, gU = 0 },
    gully = { slope = 0.36, hw = 24, dish = 0.6, shoulder = 0.42, gul = 5.5, gw = 9.5, gAmp = 13, rollA = 0, rollL = 40, mog = 0, forest = 0.8, glade = 0, powder = 0.3, ridge = 0, mean = 0.5, kick = 0, enc = 0, gU = 0 },
    kickers = { slope = 0.35, hw = 28, dish = 1.0, shoulder = 0.34, gul = 0, gw = 14, gAmp = 0, rollA = 0, rollL = 40, mog = 0, forest = 0.75, glade = 0, powder = 0.3, ridge = 0, mean = 0.5, kick = 1, enc = 0, gU = 0 },
    powder = { slope = 0.42, hw = 46, dish = 2.2, shoulder = 0.30, gul = 0, gw = 14, gAmp = 0, rollA = 0.5, rollL = 60, mog = 0, forest = 0.45, glade = 0.12, powder = 1, ridge = 0, mean = 0.9, kick = 0, enc = 0, gU = 0 },
    ridge = { slope = 0.30, hw = 14, dish = -0.8, shoulder = 0.30, gul = 0, gw = 14, gAmp = 0, rollA = 0.5, rollL = 46, mog = 0, forest = 0.15, glade = 0, powder = 0.2, ridge = 1, mean = 0.45, kick = 0, enc = 0, gU = 0 },
    moguls = { slope = 0.40, hw = 22, dish = 1.4, shoulder = 0.38, gul = 0, gw = 14, gAmp = 0, rollA = 0, rollL = 40, mog = 1, forest = 0.8, glade = 0, powder = 0.1, ridge = 0, mean = 0.6, kick = 0, enc = 0, gU = 0 },
    -- (classic layout only: a narrow lane through tall forest that winds; never dealt)
    corridor = { slope = 0.2, hw = 13, dish = 0.9, shoulder = 0.5, gul = 0, gw = 14, gAmp = 0, rollA = 0.3, rollL = 32, mog = 0, forest = 1.0, glade = 0, powder = 0.5, ridge = 0, mean = 0.4, kick = 0, enc = 1, gU = 0 },
}
-- Object.keys(SEG_TYPES) order of the original (the old deck is built in this order)
local SEG_ORDER = { 'bowl', 'steeps', 'glade', 'rollers', 'gully', 'kickers', 'powder', 'ridge', 'moguls', 'corridor' }
local SEG_KEYS = { 'slope', 'hw', 'dish', 'shoulder', 'gul', 'gw', 'gAmp', 'rollA', 'rollL', 'mog', 'forest', 'glade', 'powder', 'ridge', 'mean', 'kick', 'enc', 'gU' }
local NKEYS = #SEG_KEYS
local SEG_NAMES = { bowl = '开阔大坡', steeps = '陡坡', glade = '树林', rollers = '起伏', gully = '雪槽', kickers = '跳台', powder = '深粉雪', ridge = '山脊', moguls = '蘑菇', corridor = '林道' }
-- metres of mountain per second for each kind of run (test pilot); a run lasts about half a minute
local SEG_PACE = { bowl = 18.7, steeps = 28.6, glade = 11.6, rollers = 14.1, gully = 14.6, kickers = 17.0, powder = 10.8, ridge = 21.2, moguls = 15.3, corridor = 12.5 }
-- the richer mountain (Variants 'terr' b) at each difficulty (Variants 'tdiff')
local TERR_LV = {
    a = { slope = 0.82, hw = 1.22, pitch = 0.22, tilt = 0.035, bank = 1.4, drops = 0, dropH = { 0, 0 }, rocks = 0.5, isl = 0.6, mog = 0.75, pace = 0.81, lanes = 0.8 },
    b = { slope = 1.00, hw = 1.00, pitch = 0.42, tilt = 0.075, bank = 2.8, drops = 0.6, dropH = { 1.2, 2.0 }, rocks = 1.0, isl = 1.0, mog = 1.0, pace = 0.93, lanes = 1.4 },
    c = { slope = 1.10, hw = 0.86, pitch = 0.60, tilt = 0.12, bank = 4.0, drops = 1.4, dropH = { 1.8, 3.5 }, rocks = 1.6, isl = 1.4, mog = 1.2, pace = 1.04, lanes = 2.0 },
}
-- how much pitch, sides and rock each kind of run takes ({ pitch, sides, rock }; 1-based here)
local TERR_K = {
    bowl = { 1, 1, 1 }, steeps = { 0.7, 0.6, 0.5 }, glade = { 0.9, 0.7, 0.8 }, rollers = { 0.5, 0.8, 0.8 }, gully = { 0.9, 0.4, 0.6 },
    kickers = { 0.4, 0.5, 0.4 }, powder = { 1, 0.9, 1.2 }, ridge = { 0.8, 0, 0.3 }, moguls = { 0.6, 0.6, 0.3 }, corridor = { 0.5, 0, 0.3 },
}
-- Variants 'slope': slope scale and how much further a run of ~30 s then reaches
local SLOPE_K = { a = { k = 1, pace = 1 }, b = { k = 0.75, pace = 0.89 }, c = { k = 0.6, pace = 0.69 } }

local C = {
    seed = 261111, style = 'hanyan', alpine = false, segs = {}, feats = {}, mogK = 1, rockCap = 0, rich = false, lv = 'b', isl = 1,
    -- Variants kept selectable (read when the mountain is laid out); everything else is fixed to its default
    tdiff = 'b', slopeVariant = 'a',
    -- dev flags of the original (99_main.js ?seg= / ?classic): a mountain of one kind of run; the first mountain's own order
    forceType = nil, classic = false,
}
C.SEG_TYPES, C.SEG_KEYS, C.SEG_NAMES, C.SEG_PACE, C.TERR_LV, C.TERR_K, C.SLOPE_K = SEG_TYPES, SEG_KEYS, SEG_NAMES, SEG_PACE, TERR_LV, TERR_K, SLOPE_K
C.HREF_SLOPE = 0.36      -- reference plane removed from heights before they go into float textures (global in JS)
C.TREE_CELL = 4.5        -- tree grid spacing (global in JS)

-- Internal state shared with core/CourseHeight.lua (not part of the public interface).
local I = {}

local FEATS = C.feats    -- bucket (floor(s / 32)) -> list of features; cleared in place so its identity never changes
local CH, NF = 2048, 20  -- metres per cache chunk, fields per metre
local TR = 90            -- transition length between segments (m)
local TR2 = TR / 2
local AIM = 0.14         -- the city in the clouds stands this far (rad) right of straight down the mountain
local HOME, FIRST = 261111, 20261111

local segs = C.segs      -- the segment list (CoursePlan appends to it; setSeed swaps in a new one)
local P = { planned = 0 } -- metres laid out so far (written by CoursePlan)
local lastSeg = nil      -- segAt cache

-- ---------------------------------------------------------------- keyed hash / noise (L106-115)
-- The original shadows vnoise1 / vnoise2 / hash2U inside the module so that every field is keyed by the seed:
--   vnoise1(x, t) = vn1(x, (t < seed ? t : t - seed + FIRST) ^ KEY), vnoise2(x, y, t) = vn2(x, y, t ^ KEY),
--   hash2U(a, b) = h2U(a + KEY, b + KZ).
-- Value noise hashes its seed once per lattice corner; here that per-seed part, imul(hashU(seed), PHI), is
-- computed once per (seed, tag) and passed in ("z" constants). Results are identical to the plain helpers.

local KEY, KZ, KEYU = 0, 0, 0     -- KEY/KZ as JS int32 (signed), KEYU = KEY as uint32

--- uint32 hash, input already in [0, 2^32)
local function H(x)
    x = x ~ (x >> 16)
    x = (x * 0x7feb352d) & M32
    x = x ~ (x >> 15)
    x = (x * 0x846ca68b) & M32
    return x ~ (x >> 16)
end

--- per-seed constant of the keyed vnoise1 for tag t
local function k1(t)
    local s = (t < C.seed) and t or (t - C.seed + FIRST)
    return (H(u32(s) ~ KEYU) * PHI) & M32
end
--- per-seed constant of the keyed vnoise2 for tag t
local function k2(t)
    return (H(u32(t) ~ KEYU) * PHI) & M32
end

--- vnoise1 with a precomputed seed constant z (from k1): quintic fade, range [-1, 1]
local function vn1z(x, z)
    local i = floor(x)
    local f = x - i
    local u = f * f * f * (f * (f * 6 - 15) + 10)
    local t = (i + z) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local a = t * U2F
    t = (i + 1 + z) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local b = t * U2F
    return (a + (b - a) * u) * 2 - 1
end

--- vnoise2 with a precomputed seed constant z (from k2): quintic fade, range [-1, 1]
local function vn2z(x, y, z)
    local ix, iy = floor(x), floor(y)
    local fx, fy = x - ix, y - iy
    local ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
    local uy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
    local t = (iy + z) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local r0 = (t * PHI) & M32
    t = (iy + 1 + z) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local r1 = (t * PHI) & M32
    t = (ix + r0) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local a = t * U2F
    t = (ix + 1 + r0) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local b = t * U2F
    t = (ix + r1) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local c = t * U2F
    t = (ix + 1 + r1) & M32
    t = t ~ (t >> 16); t = (t * 0x7feb352d) & M32; t = t ~ (t >> 15); t = (t * 0x846ca68b) & M32; t = t ~ (t >> 16)
    local d = t * U2F
    local ab = a + (b - a) * ux
    local cd = c + (d - c) * ux
    return (ab + (cd - ab) * uy) * 2 - 1
end

-- generic keyed forms (cached per tag; the caches are emptied by setSeed)
local K1, K2 = {}, {}
local function vnoise1(x, t)
    local z = K1[t]
    if not z then z = k1(t); K1[t] = z end
    return vn1z(x, z)
end
local function vnoise2(x, y, t)
    local z = K2[t]
    if not z then z = k2(t); K2[t] = z end
    return vn2z(x, y, z)
end

--- the keyed hash2U of the module: h2U(a + KEY, b + KZ)
local function hash2U(a, b)
    local x = a + KEY
    if mtype(x) == "integer" then x = x & M32 else x = u32(x) end
    local y = b + KZ
    if mtype(y) == "integer" then y = y & M32 else y = u32(y) end
    return H((x + ((H(y) * PHI) & M32)) & M32)
end

-- seed constants used in this file (refreshed by setSeed)
local Z_HEAD1, Z_HEAD2, Z_LANE = 0, 0, 0

-- ---------------------------------------------------------------- mountains (L136-144)

C.mountains = {
    { id = 'hanyan', seed = HOME, zh = '寒烟山', en = 'Mount Cold Smoke', style = 'hanyan', alpine = false, released = true },
    { id = 'tianji', seed = 261126, zh = '天脊峰', en = 'Grand Crest', style = 'alpine', alpine = true, released = true },
    { id = 'danya', seed = 261127, zh = '丹崖谷', en = 'Red Rock Crest', style = 'redrock', alpine = true, released = true },
}
function C.mountainBySeed(n)
    local s
    if n == nil then s = C.seed else s = floor(tonumber(n) or 0) end
    for _, q in ipairs(C.mountains) do if q.seed == s then return q end end
    return nil
end
function C.mountainName(n)
    local m = C.mountainBySeed(n)
    return m and m.zh or ''
end

-- ---------------------------------------------------------------- classic layout (L146-186)

local ROUTE = {
    { type = 'bowl' },                                            -- start: the open bowl, the city in the cloud sea in view
    { type = 'corridor', sec = 26, wind = 0.5, lam = 240 },       -- into the forest: a narrow winding lane
    { type = 'steeps', aim = 1 },                                 -- out of the trees: the valley and the city at once
    { type = 'glade', enc = 0.45, wind = 0.25, lam = 300 },       -- glade: the view through the trees
    { type = 'kickers' },
    { type = 'gully', U = 1, wind = 0.3, lam = 360, sec = 32 },   -- the U gully: walls taller than the lens
    { type = 'ridge', aim = 1 },                                  -- the crest: the widest view
    { type = 'moguls' },
    { type = 'corridor', sec = 22, wind = 0.55, lam = 220 },      -- the second lane, tighter bends
    { type = 'powder', aim = 1 },
    { type = 'rollers', enc = 0.3, wind = 0.2, lam = 300 },
    { type = 'steeps', enc = 0.6, wind = 0.32, lam = 300 },       -- last: a steep lane in the forest
}
C.ROUTE = ROUTE

local planTo, segAt   -- forward declarations


local function headFree(s) return 0.3 * vn1z(s / 560 + 3.7, Z_HEAD1) + 0.1 * vn1z(s / 190 + 1.3, Z_HEAD2) end

local function headSeg(sg, s)
    local f = headFree(s)
    local st = sg.st
    if not st then return f end
    if st.aim then return AIM + 0.25 * f end
    if not st.wind then return f end
    local env = smooth(sg.s0 - 20, sg.s0 + 80, s) * (1 - smooth(sg.s0 + sg.len - 80, sg.s0 + sg.len + 20, s))
    return 0.35 * f + st.wind * env * sin(TAU * (s - sg.s0) / st.lam + sg.ph)
end

local function headAt(s)
    local sg = segAt(s)
    local a = headSeg(sg, s)
    local d0, d1 = s - sg.s0, sg.s0 + sg.len - s
    if d0 < TR2 and sg.idx > 0 then
        local t = 0.5 - 0.5 * smoother(0, TR2, d0)
        return a + (headSeg(segs[sg.idx], s) - a) * t
    end
    if d1 < TR2 then
        if sg.idx + 1 >= #segs then planTo(s + 3000) end
        local t = 0.5 - 0.5 * smoother(0, TR2, d1)
        return a + (headSeg(segs[sg.idx + 2], s) - a) * t
    end
    return a
end

-- ---------------------------------------------------------------- segments and parameters (L550-569)

segAt = function(s)
    if s < 0 then return segs[1] end
    if s >= P.planned then planTo(s + 3000) end
    local sg = lastSeg
    if sg and sg.s0 <= s then
        local nx = segs[sg.idx + 2]
        if nx == nil or nx.s0 > s then return sg end
    end
    local lo, hi = 0, #segs - 1
    while lo < hi do
        local m = (lo + hi + 1) >> 1
        if segs[m + 1].s0 <= s then lo = m else hi = m - 1 end
    end
    sg = segs[lo + 1]
    lastSeg = sg
    return sg
end
C.segAt = segAt

local _pp = {}
local function paramsAt(s, out)
    out = out or {}
    local sg = segAt(s)
    local a, b, t = sg.p, nil, 0
    local d0, d1 = s - sg.s0, sg.s0 + sg.len - s
    if d0 < TR2 and sg.idx > 0 then
        b = segs[sg.idx].p; t = 0.5 - 0.5 * smoother(0, TR2, d0)
    elseif d1 < TR2 then
        if sg.idx + 1 >= #segs then planTo(s + 3000) end
        b = segs[sg.idx + 2].p; t = 0.5 - 0.5 * smoother(0, TR2, d1)
    end
    if b then
        for i = 1, NKEYS do local k = SEG_KEYS[i]; out[k] = a[k] + (b[k] - a[k]) * t end
    else
        for i = 1, NKEYS do local k = SEG_KEYS[i]; out[k] = a[k] end
    end
    return out
end
C.paramsAt = paramsAt

--- paramsAt(s).ridge alone (same segment lookups, planning and arithmetic): for wallAt / tailAt
local function ridgeAt(s)
    local sg = segAt(s)
    local a = sg.p.ridge
    local d0, d1 = s - sg.s0, sg.s0 + sg.len - s
    if d0 < TR2 and sg.idx > 0 then
        local t = 0.5 - 0.5 * smoother(0, TR2, d0)
        return a + (segs[sg.idx].p.ridge - a) * t
    elseif d1 < TR2 then
        if sg.idx + 1 >= #segs then planTo(s + 3000) end
        local t = 0.5 - 0.5 * smoother(0, TR2, d1)
        return a + (segs[sg.idx + 2].p.ridge - a) * t
    end
    return a
end

-- the valley's walls stand at full height except along a ridge, spread over most of a kilometre (L573-577)
local function wallAt(s)
    local a, wt = 0, 0
    for k = -4, 4 do
        local w = 5 - abs(k)
        a = a + w * ridgeAt(s + k * 112.5)
        wt = wt + w
    end
    return 1 - 0.72 * a / wt
end

-- the ridge as it was up to 900 m above, fading with the distance (L583-587)
local function tailAt(s)
    local r = 0
    for k = 0, 36 do r = max(r, ridgeAt(s - k * 25) * (1 - smooth(0, 900, k * 25))) end
    return r
end

-- the pitch at s, as a factor on the run's own slope (L482-487)
local function pitchAt(s)
    local pk = segAt(s).pk
    if not pk then return 1 end
    local m = 1
    for i = 1, #pk do
        local q = pk[i]
        local h = q.tl * 0.5
        if s < q.s - h then break end
        local m0 = (i > 1) and pk[i - 1].m or 1
        m = m0 + (q.m - m0) * smooth(q.s - h, q.s + h, s)
    end
    return m
end

-- the sides at s: lean across the run, height of the wall on one edge (signed: + on the right) (L490-498)
local function sideAt(s)
    local xs = segAt(s).xs
    local tilt, bank = 0, 0
    if not xs then return 0, 0 end
    for i = 1, #xs do
        local q = xs[i]
        if s < q.s - 18 then break end
        local w = smooth(q.s - 18, q.s + 18, s)
        local t0 = (i > 1) and xs[i - 1].tilt or 0
        local b0 = (i > 1) and xs[i - 1].bank or 0
        tilt = t0 + (q.tilt - t0) * w
        bank = b0 + (q.bank - b0) * w
    end
    return tilt, bank
end

-- ---------------------------------------------------------------- lanes beside the run (L438-472)

local function lanesAt(s)
    local sg = segAt(s)
    local all = sg.lnAll
    if all == nil then
        local a = {}
        if sg.ln then for i = 1, #sg.ln do a[#a + 1] = sg.ln[i] end end
        if sg.idx > 0 then
            local pv = segs[sg.idx].ln
            if pv then for i = 1, #pv do a[#a + 1] = pv[i] end end
        end
        all = (#a > 0) and a or false
        sg.lnAll = all
    end
    return all
end

local function laneU(l, s)
    return l.off * smooth(l.s0, l.s0 + l.L1, s) * (1 - smooth(l.s1 - l.L2, l.s1, s))
        + 5 * vn1z(s / 85 + l.ph, Z_LANE) * smooth(l.s0, l.s0 + l.L1 * 1.5, s) * (1 - smooth(l.s1 - l.L2 * 1.5, l.s1, s))
end

--- How far beyond the nearest way down a point is (metres, negative inside): the edge of the run or of a lane.
--- Returns e, lg (depth in a gully lane 0..1), lb (island forest 0..1), lh (island swell). The original kept the
--- last three in module variables (_lg, _lb, _lh).
local function edgeE(s, u, e, hw)
    local lg, lb, lh = 0, 0, 0
    local e0 = e
    local ln = lanesAt(s)
    if not ln then return e, 0, 0, 0 end
    for i = 1, #ln do
        local l = ln[i]
        if not (s < l.s0 or s > l.s1) then
            local ul = laneU(l, s)
            local d = abs(u - ul)
            local el = d - l.w
            local ks = smooth(l.s0 + 0.2 * l.L1, l.s0 + 1.3 * l.L1, s) * (1 - smooth(l.s1 - 1.3 * l.L2, l.s1 - 0.2 * l.L2, s))
            do
                local k = 8
                local q = k - abs(e - el)
                if q < 0 then q = 0 end
                q = q / k
                e = ((e < el) and e or el) - q * q * k * 0.25
            end
            if e0 > 0 and el > 0 and u * ul > 0 and abs(u) < abs(ul) then
                local k = smooth(hw, hw + l.w + 8, abs(ul)) * ks
                local W = e0 + el
                if k > lb then lb = k end
                local v = k * (4 * e0 * el / (W * W)) * min(1, W / 36)
                if v > lh then lh = v end
            end
            if l.kind == 'gully' and d < l.w * 2.6 then
                local q = d / (l.w * 1.35)
                local v = math.exp(-q * q) * smooth(l.w * 2.6, l.w * 1.5, d) * smooth(hw + 2, hw + 2 * l.w + 6, abs(ul)) * ks
                if v > lg then lg = v end
            end
        end
    end
    return e, lg, lb, lh
end

--- the ways down at s as offsets from the centre line: { u, kind, w } for each lane that has left the run
function C.waysK(s)
    local out = {}
    local ln = lanesAt(s)
    if ln then
        for _, l in ipairs(ln) do
            if s > l.s0 + 20 and s < l.s1 - 20 then out[#out + 1] = { u = laneU(l, s), kind = l.kind, w = l.w } end
        end
    end
    return out
end
--- the ways down at s: the run (0) and each lane that has left it (for test pilots)
function C.ways(s)
    local out = { 0 }
    local ln = lanesAt(s)
    if ln then
        for _, l in ipairs(ln) do
            if s > l.s0 + 20 and s < l.s1 - 20 then out[#out + 1] = laneU(l, s) end
        end
    end
    return out
end

-- ---------------------------------------------------------------- chunk cache (L588-625)
-- Each chunk holds CH + 1 metres x NF fields in one flat array: field k (0-based, F table of the original) of
-- metre i is at [i * NF + k + 1]. Field 0 (baseY) holds the Float64 base64 value of the original; all other
-- fields are float32-rounded as the original's Float32Array. Running integrals are carried in `integ`, so
-- chunks are built in order; at most 12 are kept (the oldest inserted is dropped, as a JS Map iterates).

local chunks, integ = {}, {}
local chunkQ, chunkQh, chunkQt, chunkN = {}, 1, 0, 0

local function chunkStore(ci, c)
    chunks[ci] = c
    chunkQt = chunkQt + 1
    chunkQ[chunkQt] = ci
    chunkN = chunkN + 1
    if chunkN > 12 then
        local k = chunkQ[chunkQh]
        if k ~= ci then
            chunkQ[chunkQh] = nil
            chunkQh = chunkQh + 1
            chunks[k] = nil
            chunkN = chunkN - 1
        end
    end
end

local CH32 = CH // 32

-- A chunk ci >= 0 is built by one job that can stop between slices and go on later (C.chunkStep: ahead of need, a
-- millisecond a frame) or run to the end at once (chunk()). Either way it makes the same calls in the same order with
-- the same arithmetic - the running values y / rph / gph / cxI only wait in the job table between slices - so the
-- finished array is the same bit for bit. (Between slices other code may query the course: that only reads the plan
-- or extends it segment by segment, which does not depend on when it happens.)
local jobs = {}          -- ci -> unfinished job { ci, c, ph, k, W32, T32, y, rph, gph, cxI }
local cstat = { built = 0, slices = 0 }

local function newJob(ci, st)
    return { ci = ci, c = {}, ph = 1, k = 0, W32 = {}, T32 = {},
        y = st.baseY, rph = st.rollPh, gph = st.gPh, cxI = st.cxI }
end

-- carry job J on, slice after slice, until os.clock() passes `deadline` (nil: to the end); true when the chunk is done
local function runJob(J, deadline)
    local ci, c, W32, T32 = J.ci, J.c, J.W32, J.T32
    while true do
        local ph, k = J.ph, J.k
        if ph == 1 then
            -- the valley walls and the ridge tail: worked out every 32 m (float32), the metres between filled in
            local k1 = min(k + 15, CH32)
            for j = k, k1 do W32[j] = f32(wallAt(ci * CH + j * 32)) end
            if k1 == CH32 then J.ph, J.k = 2, 0 else J.k = k1 + 1 end
        elseif ph == 2 then
            local k1 = min(k + 3, CH32)
            for j = k, k1 do T32[j] = f32(tailAt(ci * CH + j * 32)) end
            if k1 == CH32 then J.ph, J.k = 3, 0 else J.k = k1 + 1 end
        elseif ph == 3 then
            for i = 0, CH do
                local j = min(CH32 - 1, i >> 5)
                local f = (i - j * 32) / 32
                c[i * NF + 15] = f32(W32[j] + (W32[j + 1] - W32[j]) * f)
                c[i * NF + 16] = f32(T32[j] + (T32[j + 1] - T32[j]) * f)
            end
            J.ph, J.k = 4, 0
        else
            local y, rph, gph, cxI = J.y, J.rph, J.gph, J.cxI
            local k1 = min(k + 63, CH)
            for i = k, k1 do
                local s = ci * CH + i
                local o = i * NF
                local p = paramsAt(s, _pp)
                c[o + 1] = y
                c[o + 2] = f32(cxI)
                c[o + 19] = f32(p.enc); c[o + 20] = f32(p.gU); c[o + 3] = f32(p.hw); c[o + 4] = f32(p.dish); c[o + 5] = f32(p.shoulder)
                c[o + 6] = f32(p.gul); c[o + 7] = f32(p.gw)
                c[o + 8] = f32(p.gAmp * sin(gph)); c[o + 9] = f32(p.rollA * sin(rph)); c[o + 10] = f32(p.mog); c[o + 11] = f32(p.forest)
                c[o + 12] = f32(p.glade); c[o + 13] = f32(p.powder); c[o + 14] = f32(p.ridge)
                local sd0, sd1 = sideAt(s)
                local nr = 1 - p.ridge
                c[o + 17] = f32(sd0 * nr)
                local bank = f32(sd1 * nr)
                -- (classic layout) a lane's bends are banked: the snow on the outside of each bend piled into a berm
                if p.enc > 0.3 then
                    local kb = clamp((headAt(s + 6) - headAt(s - 6)) / 12 * 75, -1, 1)
                    bank = f32(bank + -2.2 * kb * smooth(0.3, 0.8, p.enc))
                end
                c[o + 18] = bank
                if i < CH then
                    local p2 = paramsAt(s + 0.5, _pp)
                    y = y - p2.slope * pitchAt(s + 0.5)
                    rph = rph + TAU / p2.rollL
                    gph = gph + TAU / (78 + 42 * p2.gU)
                    -- (classic layout: the centre line is the heading summed metre by metre, eased in over 300 m)
                    cxI = cxI + tan(clamp(headAt(s + 0.5), -0.9, 0.9)) * smooth(0, 300, s + 0.5)
                end
            end
            J.y, J.rph, J.gph, J.cxI = y, rph, gph, cxI
            if k1 == CH then
                jobs[ci] = nil
                integ[ci + 1] = { baseY = y, rollPh = rph, gPh = gph, cxI = cxI }
                chunkStore(ci, c)
                cstat.built = cstat.built + 1
                return true
            end
            J.k = k1 + 1
        end
        cstat.slices = cstat.slices + 1
        if deadline and os.clock() >= deadline then return false end
    end
end

local function chunk(ci)
    local c = chunks[ci]
    if c then return c end
    if ci >= 0 then
        -- (a job already under way for this chunk is finished, not begun again)
        local J = jobs[ci]
        if not J then
            if ci > 0 and not integ[ci] then chunk(ci - 1) end
            J = newJob(ci, ci == 0 and { baseY = 0.0, rollPh = 0.0, gPh = 0.0, cxI = 0.0 } or integ[ci])
        end
        runJob(J, nil)
        return J.c
    end
    c = {}
    do
        -- above the start: a plain constant slope so there is something behind the camera
        local p = paramsAt(0, _pp)
        local hw, dish, shoulder, gw, forest, powder = f32(p.hw), f32(p.dish), f32(p.shoulder), f32(p.gw), f32(p.forest), f32(p.powder)
        local slope = p.slope
        for i = 0, CH do
            local s = ci * CH + i
            local o = i * NF
            c[o + 1] = -slope * s
            c[o + 2] = 0.0; c[o + 3] = hw; c[o + 4] = dish; c[o + 5] = shoulder; c[o + 6] = 0.0; c[o + 7] = gw
            c[o + 8] = 0.0; c[o + 9] = 0.0; c[o + 10] = 0.0; c[o + 11] = forest; c[o + 12] = 0.0; c[o + 13] = powder
            c[o + 14] = 0.0; c[o + 15] = f32(wallAt(max(0, s))); c[o + 16] = 0.0; c[o + 17] = 0.0; c[o + 18] = 0.0
            c[o + 19] = 0.0; c[o + 20] = 0.0
        end
    end
    chunkStore(ci, c)
    return c
end

--- Build chunk ci (2048 m from s = ci * 2048) ahead of need, a slice at a time: carry its build on for about ms
--- milliseconds (os.clock, at least one slice of 64 m) and return its array once it is complete (nil until then).
--- The result is exactly chunk(ci)'s; whatever asks for the chunk before it is done (at, height, ...) finishes it on
--- the spot. Missing chunks before it (the running integrals go in order) are built first, sliced the same way.
--- Chunks above the start (ci < 0) are cheap and built whole.
---@param ci integer
---@param ms number
---@return table|nil
function C.chunkStep(ci, ms)
    local c = chunks[ci]
    if c or ci < 0 then return c or chunk(ci) end
    local deadline = os.clock() + ms / 1000
    -- the first chunk up to ci whose start is known (integ is kept for every chunk ever built)
    local k = ci
    while k > 0 and not integ[k] and not jobs[k] do k = k - 1 end
    while k <= ci do
        if not chunks[k] or k == ci then
            local J = jobs[k]
            if not J then
                J = newJob(k, k == 0 and { baseY = 0.0, rollPh = 0.0, gPh = 0.0, cxI = 0.0 } or integ[k])
                jobs[k] = J
            end
            if not runJob(J, deadline) then return nil end
            if k == ci then return J.c end
            if os.clock() >= deadline then return nil end
        end
        k = k + 1
    end
    return chunks[ci]
end

--- (dev) chunk builds: { built = chunks finished, slices = slices run, building = ci of an unfinished job or nil }
function C.chunkStats()
    local b = nil
    for ci in pairs(jobs) do b = ci end
    return { built = cstat.built, slices = cstat.slices, building = b }
end

-- ---------------------------------------------------------------- at(): every field at s (L634-648)

local cur = { baseY = 0, cx = 0, hw = 40, dish = 0, shoulder = 0.3, gul = 0, gw = 10, goff = 0, roll = 0, mog = 0, forest = 0, glade = 0, powder = 0, ridge = 0, wall = 1, rtail = 0, tilt = 0, bank = 0, enc = 0, gU = 0, s = 0 }

--- Interpolate every field at s into `out` (default: one shared table, overwritten by the next call without out).
local function at(s, out)
    out = out or cur
    -- (NaN / inf: every field NaN. JS gives that for -inf; for NaN and +inf its chunk() recurses until the stack
    -- overflows: NaN fields here instead. `s - s` is NaN exactly for those; the exact test, as `~= 0` is not, here)
    if isnan(s - s) then
        for k in pairs(cur) do out[k] = 0 / 0 end
        out.s = s
        return out
    end
    local ci = floor(s / CH)
    local c = chunks[ci] or chunk(ci)
    local fs = s - ci * CH
    local i = floor(fs)
    if i > CH - 1 then i = CH - 1 end
    local f = fs - i
    local o = i * NF
    local a
    a = c[o + 1]; out.baseY = a + (c[o + 21] - a) * f
    a = c[o + 2]; out.cx = a + (c[o + 22] - a) * f
    a = c[o + 3]; out.hw = a + (c[o + 23] - a) * f
    a = c[o + 4]; out.dish = a + (c[o + 24] - a) * f
    a = c[o + 5]; out.shoulder = a + (c[o + 25] - a) * f
    a = c[o + 6]; out.gul = a + (c[o + 26] - a) * f
    a = c[o + 7]; out.gw = a + (c[o + 27] - a) * f
    a = c[o + 8]; out.goff = a + (c[o + 28] - a) * f
    a = c[o + 9]; out.roll = a + (c[o + 29] - a) * f
    a = c[o + 10]; out.mog = a + (c[o + 30] - a) * f
    a = c[o + 11]; out.forest = a + (c[o + 31] - a) * f
    a = c[o + 12]; out.glade = a + (c[o + 32] - a) * f
    a = c[o + 13]; out.powder = a + (c[o + 33] - a) * f
    a = c[o + 14]; out.ridge = a + (c[o + 34] - a) * f
    a = c[o + 15]; out.wall = a + (c[o + 35] - a) * f
    a = c[o + 16]; out.rtail = a + (c[o + 36] - a) * f
    a = c[o + 17]; out.tilt = a + (c[o + 37] - a) * f
    a = c[o + 18]; out.bank = a + (c[o + 38] - a) * f
    a = c[o + 19]; out.enc = a + (c[o + 39] - a) * f
    a = c[o + 20]; out.gU = a + (c[o + 40] - a) * f
    out.s = s
    return out
end
C.at = at

local _py = {}

--- which way the valley runs at s: the angle of its centre line off straight down (rad, + toward +x)
function C.yawAt(s)
    local a = at(s - 5, _py).cx
    return math.atan(at(s + 35, _py).cx - a, 40)
end

--- (for the game) how far off any way down the skier is: 0 or less on the run or in a lane
function C.offRun(x, z)
    local s = -z
    local c = at(s, _py)
    local u = x - c.cx
    return (edgeE(s, u, abs(u) - c.hw, c.hw))
end

-- ---------------------------------------------------------------- seed (L116-135)

local onSeed = {}     -- hooks run after the keys change (CourseHeight refreshes its seed constants and caches)

local function clearTable(t) for k in pairs(t) do t[k] = nil end end

--- Lay the mountain out again from seed n (anything that is not a number from 1 up: the same mountain again).
--- Whoever keeps things made from the course (terrain, trees, tracks, the game) has to be told.
function C.setSeed(n)
    n = tonumber(n)
    if n and not isnan(n) then      -- (JS: NaN >= 1 is false; here a NaN would pass `n >= 1`)
        n = floor(n)
        if n >= 1 then C.seed = (n - 1) % 999999 + 1 end
    end
    local mt = C.mountainBySeed(C.seed)
    C.style = (mt and mt.style) or 'hanyan'
    C.alpine = not not (mt and mt.alpine)
    KEYU = hashU(C.seed) ~ hashU(HOME)
    KEY = toInt32(KEYU)
    KZ = toInt32(MU.imul(KEY, PHI))
    clearTable(FEATS)
    clearTable(chunks); clearTable(chunkQ); chunkQh, chunkQt, chunkN = 1, 0, 0
    clearTable(integ); clearTable(jobs)
    clearTable(K1); clearTable(K2)
    C.lv = TERR_LV[C.tdiff] and C.tdiff or 'b'
    C.rich = true; C.isl = TERR_LV[C.lv].isl     -- (Variants 'terr' b: always the richer mountain)
    C.route = true; C.rclear = true; C.jb = true  -- (Variants 'route' b, 'rclear' b, 'jumps' b)
    I.resetPlan(KEYU, KEY)                        -- new segment list, deal state and random streams
    segs = C.segs; lastSeg = nil
    Z_HEAD1, Z_HEAD2, Z_LANE = k1(C.seed + 61), k1(C.seed + 62), k1(84)
    for _, fn in ipairs(onSeed) do fn() end
    planTo(4000)
    return C.seed
end
-- TODO(loop): 一起滑 (setLoop / loopTo / lapShift / lapOf / wantLoop, 03_course.js L965-1034) is not ported yet.
-- It only wraps the query functions (C.at, C.height, C.feats ...) and draws no random numbers, so leaving it out
-- changes no stream. When ported, setSeed must call setLoop(0, 0) first and loopTo(wantLoop) after, as L1034 does.
C.loop = nil
C.wantLoop = nil
function C.lapOf(_) return 0 end
function C.lapShift(p, _) return p end
C.reset = function(n) return C.setSeed(n) end

-- ---------------------------------------------------------------- internals for CoursePlan / CourseHeight

I.FEATS = FEATS
I.P = P
I.SEG_ORDER = SEG_ORDER
I.chunks = chunks
I.chunk = chunk
I.at = at
I.edgeE = edgeE
I.segAt = segAt
I.planned = function() return P.planned end
I.keyU = function() return KEYU end
I.k1, I.k2, I.vn1z, I.vn2z = k1, k2, vn1z, vn2z
I.vnoise1, I.vnoise2, I.hash2U = vnoise1, vnoise2, hash2U
I.onSeed = onSeed
I.CH, I.NF = CH, NF

require("core.CoursePlan")(C, I)      -- sets I.planTo and I.resetPlan
planTo = I.planTo
require("core.CourseHeight")(C, I)

--- (read-only accessor for the terrain's GPU port, terrain/CourseGpu.lua) the seed's keys and keyed-noise constants
--- (unsigned 32-bit), the chunk builder (chunk(ci) returns the cached flat array, see "chunk cache"; chunkStep(ci, ms)
--- the same a slice at a time), the keyed 1D noise and the lane lists. Calling these changes no result of the course.
function C.gpuInternals()
    local t = I.heightKeys()
    t.KEYU, t.KZU, t.ZLANE = KEYU, KZ & M32, Z_LANE
    t.chunk, t.CH, t.NF, t.vn1z, t.lanesAt = chunk, CH, NF, vn1z, lanesAt
    t.chunkStep = C.chunkStep
    return t
end

C.reset(C.seed)
return C
