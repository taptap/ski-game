-- Laying the mountain out: which kind of run comes next (the classic route, then the deal), each run's parameters,
-- its jumps, and the richer terrain on it (pitch, sides, drops, rocks / snow bumps, lanes). Port of Cold Smoke's
-- src/03_course.js L146-437 and L548. Not a module of its own: core/Course.lua calls the returned installer.
--
-- Random streams (mulberry32, MathUtil.RNG), independent of each other as in the original:
--   rng  = RNG(FIRST ^ KEY)                        run lengths, parameters and seeds, the old deck, the old kicker line
--   toss = RNG(KEY + 57)                           the deal
--   trng = RNG((KEY ^ 0x7e4a11) + 131 * lv byte)   the richer terrain
--   jrng = RNG((KEY ^ 0x51a7e3) + 977)             the staggered jumps
--   RNG(run seed ^ 0x5b0a17)                       the home mountain's snow bumps on that run
-- Every draw of the original is made, in its order, including those whose results the default Variants never use.

local MU = require("core.MathUtil")

local floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max
local clamp, RNG = MU.clamp, MU.RNG
local M32 = 0xffffffff
local PI = math.pi
local HOME, FIRST = 261111, 20261111

return function(C, I)
    local SEG_TYPES, SEG_KEYS, SEG_PACE, TERR_LV, TERR_K, SLOPE_K, ROUTE = C.SEG_TYPES, C.SEG_KEYS, C.SEG_PACE, C.TERR_LV, C.TERR_K, C.SLOPE_K, C.ROUTE
    local SEG_ORDER = I.SEG_ORDER
    local NKEYS = #SEG_KEYS
    local FEATS = I.FEATS
    local P = I.P             -- shared with Course.lua: P.planned = metres laid out so far
    local segs = C.segs
    local planned = 0
    local lastTypes, deck, pairs_ = {}, {}, {}
    local hand, dealt = {}, {}
    local rng, toss, trng, jrng
    local LV = TERR_LV.b
    local zoneN = 0           -- never reset (as in the original): zone numbers run on across setSeed calls

    -- ---------------------------------------------------------------- classic layout: the next station (L169)

    local function routeType()
        local st = ROUTE[#segs + 1]
        dealt[#dealt + 1] = st.type
        hand = {}
        return st.type
    end

    -- ---------------------------------------------------------------- the deal (L188-216)

    local DECK = { 'steeps', 'glade', 'kickers', 'moguls', 'gully', 'rollers', 'steeps', 'bowl', 'powder', 'kickers', 'ridge' }
    local SLOW = { glade = true, moguls = true, rollers = true, powder = true }
    local TWICE = { steeps = true, kickers = true }
    local TOSS = 57

    local function contains(list, v, from)
        for i = from or 1, #list do if list[i] == v then return true end end
        return false
    end

    local function deal()
        if #dealt == 0 then
            hand = { 'bowl' }
        elseif #hand == 0 then
            local first = #dealt == 1
            local half = first and 4 or 5
            local was = table.concat(dealt, '>', max(1, #dealt - 11), #dealt)   -- dealt.slice(-12).join('>')
            local atI = 1
            if first and toss() < 0.5 then atI = 0 end
            local n = 0
            while true do
                local pool = {}
                for _, t in ipairs(DECK) do if t ~= 'bowl' or not first then pool[#pool + 1] = t end end
                local a = {}
                for i = max(1, #dealt - 4), #dealt do a[#a + 1] = dealt[i] end   -- dealt.slice(-5)
                hand = {}
                if n > 600 then hand = pool; break end
                for i = #pool - 1, 1, -1 do   -- (0-based i from length-1 down to 1)
                    local j = floor(toss() * (i + 1))
                    pool[i + 1], pool[j + 1] = pool[j + 1], pool[i + 1]
                end
                local function fits(t)
                    local i, p = #hand, a[#a]
                    if SLOW[t] and SLOW[p] then return false end
                    if contains(a, t, max(1, #a - (TWICE[t] and 3 or 5) + 1)) then return false end
                    if TWICE[t] and ((i < half) == contains(hand, t)) then return false end
                    if first and i < 2 and ((i == atI) ~= (t == 'steeps')) then return false end
                    if n < 60 and string.find(was, p .. '>' .. t, 1, true) then return false end
                    return true
                end
                while true do
                    local k = nil
                    for idx = 1, #pool do if fits(pool[idx]) then k = idx; break end end
                    if not k then break end
                    local t = table.remove(pool, k)
                    hand[#hand + 1] = t
                    a[#a + 1] = t
                end
                if #pool == 0 then break end
                n = n + 1
            end
        end
        local t = table.remove(hand, 1)
        dealt[#dealt + 1] = t
        return t
    end

    -- ---------------------------------------------------------------- features (L270-326, L474-480, L548)

    local function addFeat(f)
        local b0, b1 = floor((f.s - 4) / 32), floor((f.s + f.len + 30) / 32)
        for b = b0, b1 do
            local a = FEATS[b]
            if not a then a = {}; FEATS[b] = a end
            a[#a + 1] = f
        end
    end

    --- anything already standing within [sa, sb] down the run and `room` metres of u across it?
    local function busy(sa, sb, u, room)
        for b = floor((sa - 30) / 32), floor(sb / 32) do
            local fb = FEATS[b]
            if fb then
                for i = 1, #fb do
                    local f = fb[i]
                    local fa, fb2 = f.s, f.s + f.len
                    local half = (f.kind == 'rock') and f.rad or (f.wid or 10) * 0.5
                    if fb2 > sa and fa < sb and abs(f.u - u) < room + half then return true end
                end
            end
        end
        return false
    end

    -- jump sizes (Variants 'jumps' b): S a row of small humps, M a flagged kicker, L a big flagged kicker.
    -- Random draws happen in the original's property order (len, wid, h).
    local function jumpS(seg, s, u, r, zone, n)       -- a row of n small humps from s
        local k = (zone ~= 0) and 1 or 1.2
        for i = 0, n - 1 do
            local fh = 0.85 + 0.25 * r()
            local flen = 8.0 * k
            fh = fh * k
            local fs = s + i * (11 + 2 * r()) * k
            local fu = u + (r() - 0.5) * 1.2
            addFeat({ s = fs, u = fu, kind = 'kicker', sz = 'S', zone = zone, last = (i == n - 1), len = flen, wid = 5.5, h = fh })
        end
    end

    local function jumpM(r, f)
        f.len = 14 + 2 * r(); f.wid = 8 + 1.5 * r(); f.h = 1.5 + 0.3 * r(); f.mark = true
        return f
    end

    local function jumpL(r, f)
        f.len = 22 + 3 * r(); f.wid = 10 + 2 * r(); f.h = 2.9 + 0.4 * r(); f.mark = true; f.land = 1.6
        return f
    end

    --- a kicker run: three lanes (S humps, M kickers, L kickers) staggered down the hill (L290-311)
    local function jumpZones(seg, len)
        local r = jrng
        local side = (r() < 0.5) and -1 or 1
        local e = seg.s0 + len - 60
        local uS, uM, uL = -side * 15, 0, side * 15
        local sM, sL, sS = seg.s0 + 55, seg.s0 + 75, seg.s0 + 60
        while sM + 45 < e or sL + 60 < e do
            zoneN = zoneN + 1
            local zone = zoneN
            if sS + 55 < e then
                local u = uS + (r() - 0.5) * 1.6
                local n = 4 + ((r() < 0.5) and 1 or 0)
                jumpS(seg, sS, u, r, zone, n)
                sS = sS + (95 + 15 * r())
            end
            if sM + 45 < e then
                local f = jumpM(r, {})
                f.s = sM; f.u = uM + (r() - 0.5) * 2.2; f.kind = 'kicker'; f.sz = 'M'; f.zone = zone
                addFeat(f)
                sM = sM + (62 + 8 * r())
            end
            if sL + 60 < e then
                local f = jumpL(r, {})
                f.s = sL; f.u = uL + (r() - 0.5) * 2.0; f.kind = 'kicker'; f.sz = 'L'; f.zone = zone
                addFeat(f)
                sL = sL + (90 + 12 * r())
            end
        end
    end

    --- the other runs: a jump or two beside the main line (L315-326)
    local function roadside(seg, type, len)
        local r = jrng
        local p = seg.p
        local hw = p.hw
        local from, span = seg.s0 + 80, len - 180
        if span < 60 then return end
        -- (the original builds { rollers: .., bowl: .., powder: .., ridge: 1 }[type]: all three draws always happen)
        local nRollers = 1 + ((r() < 0.5) and 1 or 0)
        local nBowl = 1 + ((r() < 0.6) and 1 or 0)
        local nPowder = 1 + ((r() < 0.4) and 1 or 0)
        local n = (type == 'rollers' and nRollers) or (type == 'bowl' and nBowl) or (type == 'powder' and nPowder) or (type == 'ridge' and 1) or 0
        for i = 0, n - 1 do
            local s = from + span * (i + 0.15 + 0.7 * r()) / n
            local sd = (r() < 0.5) and -1 or 1
            local q = r()
            if (type == 'bowl' or type == 'powder') and q < 0.45 then
                local h = 0.9 + 0.2 * r()
                addFeat({ s = s, u = sd * (hw - 9), len = 9, wid = 6.5, h = h, yaw = -sd * 0.2, kind = 'kicker', sz = 'side' })
            elseif type == 'bowl' and q < 0.8 then
                local f = jumpM(r, {})
                local u0 = sd * min(14, hw * 0.45)
                f.s = s; f.u = u0; f.kind = 'kicker'; f.sz = 'M'
                addFeat(f)
                if s + 85 < seg.s0 + len - 60 then
                    local f2 = jumpM(r, {})
                    f2.s = s + 64 + 6 * r(); f2.u = u0 + (r() - 0.5) * 2; f2.kind = 'kicker'; f2.sz = 'M'
                    addFeat(f2)
                end
            else
                jumpS(seg, s, sd * min(type == 'ridge' and 7 or 14, hw * 0.5), r, 0, type == 'ridge' and 2 or 3)
            end
        end
    end

    -- ---------------------------------------------------------------- the richer mountain (L327-437)

    local function enrich(seg, type)
        local k, p, r = TERR_K[type], seg.p, trng
        local s1 = seg.s0 + seg.len
        local from = (seg.idx == 0) and 240 or (seg.s0 + 50)
        local to = s1 - 60
        -- the pitch: easier and steeper stretches, each 60-150 m, scaled so the run falls as far as it did
        local A = LV.pitch * k[1]
        if A > 0.01 then
            local pk = {}
            local s = from + r() * 30
            local up = (r() < 0.5) and 1 or -1
            while s < to - 60 do
                local m = 1 + up * A * (0.55 + 0.45 * r())
                local tl
                if up > 0 then tl = 24 + r() * 14 else tl = 18 + r() * 16 end
                pk[#pk + 1] = { s = s, m = m, tl = tl }
                s = s + (60 + r() * 90)
                up = -up
            end
            if #pk > 0 then
                pk[#pk + 1] = { s = min(s, to), m = 1, tl = 24 }
                local a, w = 0, 0
                for i = 1, #pk - 1 do
                    local L = pk[i + 1].s - pk[i].s
                    a = a + pk[i].m * L
                    w = w + L
                end
                for i = 1, #pk - 1 do pk[i].m = clamp(pk[i].m * w / a, 0.16 / p.slope, 0.72 / p.slope) end
                seg.pk = pk
            end
        end
        -- the sides: stretches of 70-150 m that are plain, lean to one side, or have one edge curled up into a wall
        if k[2] > 0 then
            local xs = {}
            local s = from + r() * 40
            while s < to - 50 do
                local q = r()
                local a = (r() < 0.5) and -1 or 1
                local b = (r() < 0.5) and -1 or 1
                local ta = 0.6 + 0.4 * r()
                local tb = 0.6 + 0.4 * r()
                local tilt = 0
                if (q > 0.3 and q < 0.6) or q > 0.9 then tilt = a * LV.tilt * k[2] * ta end
                local bank = 0
                if q > 0.6 then bank = b * LV.bank * k[2] * tb end
                xs[#xs + 1] = { s = s, tilt = tilt, bank = bank }
                s = s + (70 + r() * 80)
            end
            if #xs > 0 then
                xs[#xs + 1] = { s = min(s, to), tilt = 0, bank = 0 }
                seg.xs = xs
            end
        end
        -- drops: a ledge 8-15 m wide toward one edge, a run-in onto it, a landing below steeper than the run
        local R = LV.rocks * k[3]
        if LV.drops > 0 and k[3] >= 0.6 and p.hw > 20 and p.kick == 0 then
            local n = floor(LV.drops * k[3] + r())
            for _ = 0, n - 1 do
                local D = LV.dropH[1] + r() * (LV.dropH[2] - LV.dropH[1])
                local wid = 8 + r() * 7
                local side = (r() < 0.5) and -1 or 1
                local u = side * (p.hw - wid * 0.5 - 2 - r() * 5)
                local m0 = max(from + 60, 700)
                local sl = m0 + r() * max(1, to - m0 - 60)
                if not (sl > to - 60) and not busy(sl - 80, sl + 50, u, wid * 0.5 + 6) then
                    addFeat({ s = sl - 40, len = 58, lip = sl, u = u, wid = wid, h = D, kind = 'drop' })
                end
            end
        end
        -- boulders capped with snow (on the home mountain: jumpable snow bumps instead, 2026-11-28)
        local ch1Bumps = C.seed == HOME
        if R > 0.01 then
            local n = floor(R * (seg.len / 110) * (0.6 + 0.8 * r()))
            for i = 0, n - 1 do
                local sc = from + r() * max(1, to - from)
                local edge = (r() < 0.7) or p.hw < 24 or C.lv == 'a'
                local side = (r() < 0.5) and -1 or 1
                local g = 1
                if r() < 0.3 then g = 2 + floor(r() * 2) end
                local u
                if edge then u = side * (p.hw * (0.66 + 0.3 * r())) else u = side * (p.hw * (0.36 + 0.32 * r())) end
                for _ = 0, g - 1 do
                    local rad = 1.2 + 1.8 * r()
                    local h = (0.5 + 0.9 * r()) * ((C.lv == 'c') and 1.3 or 1) * min(1, rad / 1.6)
                    local keep
                    if edge then keep = (i & 1) == 0 else keep = (C.lv == 'c') and (i % 3 == 0) end
                    if keep and not busy(sc - rad - 6, sc + rad + 6, u, rad + 3) then
                        if ch1Bumps then
                            local bLen = clamp(rad * 3.8 + 2.5, 5.5, 13.0)
                            local bWid = clamp(rad * 2.6 + 2.2, 4.5, 9.5)
                            local bH = clamp(h * 1.15, 0.55, 1.45)
                            local bYaw = 0
                            if edge then
                                local us = u
                                if us == 0 or MU.isnan(us) then us = 1 end      -- (JS `u || 1`)
                                bYaw = -MU.sign(us) * (0.10 + 0.14 * math.fmod(rad, 1))
                            end
                            addFeat({ s = sc - bLen * 0.7, u = u, len = bLen, wid = bWid, h = bH, yaw = bYaw, kind = 'kicker', sz = 'bump' })
                        else
                            addFeat({ s = sc - 2.2 * rad, len = 3.4 * rad, cs = sc, u = u, rad = rad, h = edge and h * 0.75 or h, kind = 'rock', snow = edge })
                        end
                    end
                    sc = sc + (r() - 0.3) * 7
                    u = u + (r() - 0.5) * 6
                end
            end
        end
        -- extra jumpable snow bumps across the home mountain, on a stream of the run's own
        if ch1Bumps and p.kick == 0 and type ~= 'moguls' then
            local br = RNG((seg.seed ~ 0x5b0a17) & M32)
            local bFrom = (seg.idx == 0) and 85 or (seg.s0 + 45)
            local bTo = s1 - 55
            local bSpan = bTo - bFrom
            if bSpan > 60 then
                local density
                if seg.idx == 0 then density = 32
                elseif type == 'bowl' or type == 'powder' or type == 'rollers' then density = 48
                else density = 68 end
                local count = floor(bSpan / density)
                for i = 0, count - 1 do
                    local sc = bFrom + bSpan * ((i + 0.15 + 0.7 * br()) / count)
                    local sd = (br() < 0.5) and -1 or 1
                    local uFrac
                    if seg.idx == 0 then uFrac = 0.12 + 0.74 * br() else uFrac = 0.18 + 0.66 * br() end
                    local u = sd * min(p.hw - 4.5, p.hw * uFrac)
                    local tier = br()
                    local bLen, bWid, bH
                    if tier < 0.45 then
                        bLen = 5.2 + 1.8 * br(); bWid = 4.2 + 1.6 * br(); bH = 0.52 + 0.24 * br()
                    elseif tier < 0.80 then
                        bLen = 7.4 + 2.4 * br(); bWid = 5.8 + 1.8 * br(); bH = 0.82 + 0.32 * br()
                    else
                        bLen = 10.2 + 3.2 * br(); bWid = 7.6 + 2.2 * br(); bH = 1.22 + 0.42 * br()
                    end
                    local bYaw
                    if abs(u) > p.hw * 0.55 then bYaw = -sd * (0.12 + 0.10 * br()) else bYaw = (br() - 0.5) * 0.08 end
                    if not busy(sc - bLen * 0.8 - 6, sc + bLen * 1.4 + 6, u, bWid * 0.5 + 3.5) then
                        addFeat({ s = sc - bLen * 0.5, u = u, len = bLen, wid = bWid, h = bH, yaw = bYaw, kind = 'kicker', sz = 'bump' })
                    end
                end
            end
        end
        -- other ways down: lanes that leave the run, go their own way beside it and come back
        if k[2] > 0 and seg.len > 260 then
            local ln = {}
            for _, side in ipairs({ -1, 1 }) do
                for layer = 0, ceil(LV.lanes) - 1 do
                    local pr = (layer + 1 <= LV.lanes) and 1 or (LV.lanes - layer)
                    local s = seg.s0 + ((seg.idx ~= 0) and 10 or 260) + r() * 60
                    while s < s1 - 120 do
                        local L = 180 + r() * 200
                        local kind = (r() < 0.4) and 'gully' or 'trees'
                        local w
                        if kind == 'gully' then w = 6 + r() * 3 else w = 4.5 + r() * 4 end
                        local off = side * (p.hw + w + 10 + r() * 14 + layer * (26 + r() * 12))
                        local there = r() < pr
                        if there then
                            local ph = r() * 50
                            local L1 = 55 + r() * 30
                            local L2 = 60 + r() * 30
                            ln[#ln + 1] = { s0 = s, s1 = s + L, off = off, w = w, kind = kind, ph = ph, L1 = L1, L2 = L2 }
                        end
                        s = s + (L + 30 + r() * 90)
                    end
                end
            end
            if #ln > 0 then seg.ln = ln end
        end
    end

    -- ---------------------------------------------------------------- planning (L218-269)

    local function planTo(sEnd)
        while planned < sEnd do
            local nseg = #segs
            local type
            if nseg == 0 then
                type = 'bowl'
            else
                -- the deal of the first mountain: still run so that rng draws what it drew (played only with C.classic)
                if #deck == 0 then
                    deck = {}
                    for _, t in ipairs(SEG_ORDER) do if SEG_TYPES[t].enc == 0 then deck[#deck + 1] = t end end
                    for i = #deck - 1, 1, -1 do
                        local j = floor(rng() * (i + 1))
                        deck[i + 1], deck[j + 1] = deck[j + 1], deck[i + 1]
                    end
                    if nseg == 1 then
                        for i = 1, #deck do if deck[i] == 'bowl' then table.remove(deck, i); break end end
                    end
                end
                local prev = lastTypes[#lastTypes]
                local k = -1
                for i = #deck, 1, -1 do
                    local t = deck[i]
                    if not contains(lastTypes, t) then
                        if k < 0 then k = i end
                        if not contains(pairs_, prev .. '>' .. t) then k = i; break end
                    end
                end
                if k < 0 then k = #deck end
                type = table.remove(deck, k)
                pairs_[#pairs_ + 1] = prev .. '>' .. type
                if #pairs_ > 18 then table.remove(pairs_, 1) end
            end
            if not C.classic then
                if nseg < #ROUTE then type = routeType() else type = deal() end   -- (Variants 'route' b)
            end
            if C.forceType then type = C.forceType end
            lastTypes[#lastTypes + 1] = type
            if #lastTypes > 5 then table.remove(lastTypes, 1) end
            local base, p = SEG_TYPES[type], {}
            for i = 1, NKEYS do local key = SEG_KEYS[i]; p[key] = base[key] end
            p.slope = p.slope * (0.93 + rng() * 0.14)
            p.hw = p.hw * (0.85 + rng() * 0.3)
            p.rollL = p.rollL * (0.85 + rng() * 0.3)
            p.rollA = p.rollA * (0.85 + rng() * 0.3)
            p.gAmp = p.gAmp * (0.85 + rng() * 0.3)
            p.gul = p.gul * (0.85 + rng() * 0.3)
            p.mean = p.mean * (0.85 + rng() * 0.3)
            p.slope = min(0.68, p.slope * LV.slope); p.hw = p.hw * LV.hw; p.mog = p.mog * LV.mog; p.rollA = p.rollA * min(1, LV.slope)
            local SK = SLOPE_K[C.slopeVariant] or SLOPE_K.a
            if SK.k ~= 1 then p.slope = p.slope * SK.k end
            local len
            if nseg == 0 then len = 590 else len = SEG_PACE[type] * (27 + rng() * 6) end   -- about half a minute each
            if nseg > 0 then len = len * LV.pace end
            if SK.pace ~= 1 and nseg > 0 then len = len * SK.pace end
            local st = (nseg < #ROUTE) and ROUTE[nseg + 1] or nil
            if st then
                if st.sec and nseg > 0 then len = len * (st.sec / 30) end
                if st.enc then p.enc = st.enc end
                if st.U then p.gU = 1; p.gul = 6 * (0.92 + 0.16 * rng()); p.gw = 10; p.gAmp = 8; p.forest = 0.9; p.enc = 0.5 end
            end
            if p.kick > 0 then p.hw = max(p.hw, 31) end      -- (three lanes side by side need the room)
            local seg = { type = type, s0 = planned, len = len, p = p, idx = nseg, seed = floor(rng() * 1e9) }
            if st then seg.st = st; seg.ph = (rng() < 0.5) and 0 or PI end
            segs[nseg + 1] = seg
            if p.kick > 0 then
                -- the old single line of kickers: drawn either way (s, u, len, wid, h), unused with 'jumps' b
                local n = floor((len - 160) / 105)
                for _ = 0, n - 1 do rng(); rng(); rng(); rng(); rng() end
                jumpZones(seg, len)
            end
            if type == 'rollers' or type == 'powder' or (type == 'bowl' and #segs > 1) then
                local n = 1 + floor(rng() * 2)
                for _ = 0, n - 1 do
                    local fs = seg.s0 + 120 + rng() * (len - 240)
                    local fu = (rng() - 0.5) * 30
                    local fh = 1.1 + rng() * 0.6
                    addFeat({ s = fs, u = fu, len = 12, wid = 10, h = fh, kind = 'kicker' })
                end
            end
            if p.kick == 0 and #segs > 1 then roadside(seg, type, len) end
            enrich(seg, type)
            planned = planned + len
            P.planned = planned
        end
    end


    --- Start a new layout for the current key (Course.setSeed has set C.seed and C.lv)
    function I.resetPlan(KEYU, KEY)
        segs = {}; C.segs = segs
        planned = 0; P.planned = 0
        lastTypes, deck, pairs_ = {}, {}, {}
        hand, dealt = {}, {}
        rng = RNG(FIRST ~ KEYU)
        toss = RNG(KEY + TOSS)
        LV = TERR_LV[C.lv]
        trng = RNG((KEYU ~ 0x7e4a11) + 131 * string.byte(C.lv))
        jrng = RNG((KEYU ~ 0x51a7e3) + 977)
    end
    I.planTo = planTo
end
