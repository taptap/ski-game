-- The route card's picture: port of Cold Smoke src/94_routecard.js RouteCard.draw with the style the game uses
-- (e, 平面线稿·游戏配色: drawD with THEMES.game, L267-L454) and its helpers (stats L32-L41, at L67). The other
-- styles (a-d) were the owner's samples, never shown to players.
--
-- The Canvas 2D drawing becomes NanoVG drawn into a render-target Texture2D (modes/RouteCard.lua owns the context).
-- The heavy parts are worked out beforehand, a slice per frame (job:step(budget)): the strips' flat height bands
-- as small images (Image -> Texture2D, drawn smoothed as the canvas did), the contours (marching squares, only the
-- levels that cross a cell), the forest marks; RCD.render(ctx, job) then draws everything in one NanoVG frame.
--
-- Data d (built by modes/RouteCard.lua at the finish, as the original's): track { {x, s, y, speed, air}, ... } every
-- 0.1 s, rings { {s, x, y, pass}, ... }, segs { {s0, len, type} }, names, cx { {s, cx, hw} }, H(x, s) / T(x, s) the
-- sampled height and forest density (nil outside), line, diff, mountain, score, t, split, date (ms), seed, player.

local floor, ceil, min, max, abs, sqrt = math.floor, math.ceil, math.min, math.max, math.abs, math.sqrt
local unpackT = table.unpack

local RCD = {}

local function cl(v, a, b) return v < a and a or (v > b and b or v) end
local function mix(a, b, u) return a + (b - a) * u end
local function lerpC(a, b, u) return { mix(a[1], b[1], u), mix(a[2], b[2], u), mix(a[3], b[3], u) } end
local function hypot(a, b, c) c = c or 0; return sqrt(a * a + b * b + c * c) end
local function round(x) return floor(x + 0.5) end
local M32 = 0xffffffff
-- the original's xorshift (rnd(seed))
local function rnd(seed)
    local s = floor(seed) & M32
    if s == 0 then s = 1 end
    return function()
        s = (s ~ (s << 13)) & M32
        s = s ~ (s >> 17)
        s = (s ~ (s << 5)) & M32
        return s / 4294967296
    end
end
local function fmt(t)
    t = max(0, t)
    local m = floor(t / 60)
    local r = t - m * 60
    return m .. ":" .. (r < 10 and "0" or "") .. string.format("%.2f", r)
end
local function thousands(n)
    local s = tostring(floor(n + 0.5))
    local neg = s:sub(1, 1) == "-"
    if neg then s = s:sub(2) end
    s = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if s:sub(1, 1) == "," then s = s:sub(2) end
    return (neg and "-" or "") .. s
end
RCD.fmt = fmt

-- the colours of the game's own look (THEMES.game)
local TH = {
    ink = { 244, 247, 251, 1 }, grey = { 244, 247, 251, 0.62 }, line = { 255, 208, 138, 1 }, label = { 244, 247, 251, 1 },
    kmText = { 244, 247, 251, 0.75 }, forest = { 30, 42, 58 }, snow = { 150, 166, 192 }, low = { 96, 112, 142 }, off = { 24, 32, 46 },
    cLine = { 232, 240, 250, 0.42 }, cMajor = { 232, 240, 250, 0.7 }, piste = { 206, 218, 234, 0.32 }, pisteEdge = { 16, 24, 40, 0.38 },
    frame = { 244, 247, 251, 0.22 }, air = { 244, 247, 251, 1 }, miss = { 255, 157, 140, 1 }, disc = { 5, 8, 13, 0.85 },
    discRing = { 244, 247, 251, 0.75 }, discText = { 244, 247, 251, 1 }, bestDisc = { 255, 208, 138, 1 }, bestText = { 27, 20, 8, 1 },
    halo = { 5, 8, 13, 0.42 }, speedFill = { 255, 208, 138, 0.78 },
}
RCD.TH = TH

-- ---------------------------------------------------------------- the run in numbers and the card's code (L32-L41)
function RCD.stats(d)
    local T = d.track
    local n = #T
    local dist, air, vmax = 0, 0, 0
    for i = 2, n do
        dist = dist + hypot(T[i][1] - T[i - 1][1], T[i][2] - T[i - 1][2], T[i][3] - T[i - 1][3])
        if T[i][5] ~= 0 then air = air + 0.1 end
        vmax = max(vmax, T[i][4])
    end
    local h = 2166136261
    local function mixh(v)
        h = h ~ (floor(v) & 0xffff)
        h = (h * 16777619) & M32
    end
    for i = 1, n, 7 do mixh(round(T[i][1] * 10)); mixh(round(T[i][2])) end
    mixh(d.seed or 0)
    local A = "0123456789ABCDEFGHJKLMNPQRSTUVWXYZ"
    local code = ""
    for i = 0, 7 do
        -- (JS: (h >>> 4i ^ h >>> (28 - 3i)) % 34 on an int32: a negative one indexes nothing)
        local v = ((h >> (i * 4)) ~ (h >> (28 - i * 3))) & M32
        if v < 0x80000000 then local k = v % 34; code = code .. A:sub(k + 1, k + 1) end
    end
    local passed = 0
    for _, r in ipairs(d.rings) do if r.pass then passed = passed + 1 end end
    return { dist = dist, air = air, vmax = vmax, drop = T[1][3] - T[n][3], passed = passed, tot = #d.rings,
        code = code:sub(1, 4) .. "·" .. code:sub(5), sMax = T[n][2] }
end

-- the track point nearest a course distance s (track s only grows: binary search) -> 1-based index
local function at(T, s)
    local a, b = 1, #T
    while b - a > 1 do
        local m = (a + b) // 2
        if T[m][2] < s then a = m else b = m end
    end
    return a
end
RCD.at = at

-- ---------------------------------------------------------------- preparation, a slice at a time
--- A job that works out everything the picture needs. job:step(budget s) -> true once done.
---@param d table
---@param W number
---@param H number
function RCD.prepare(d, W, H)
    local job = { d = d, W = W, H = H, done = false, cols = {} }
    local co = coroutine.create(function()
        local st = RCD.stats(d)
        job.st = st
        local u = W / 1200
        job.u = u
        local T = d.track
        local n = #T
        local sA, sB = T[1][2], st.sMax
        local N = cl(round((sB - sA) / 1450), 2, 6)
        local cX0, cX1, gap, cY0, cY1 = 48 * u, (W / u - 48) * u, 24 * u, 500 * u, (H / u - 300) * u
        local cw, ch = (cX1 - cX0 - gap * (N - 1)) / N, cY1 - cY0
        local seg = (sB - sA + 40) / N
        local k = ch / seg
        job.N, job.cX0, job.cX1, job.gap, job.cY0, job.cY1, job.cw, job.ch, job.seg, job.k, job.sA, job.sB = N, cX0, cX1, gap, cY0, cY1, cw, ch, seg, k, sA, sB
        local hmax, hmin, BAND = T[1][3] + 60, T[n][3] - 60, 100
        job.hmax, job.hmin = hmax, hmin
        for c = 0, N - 1 do
            local s0 = sA - 20 + c * seg
            local s1 = s0 + seg
            local i0, i1 = at(T, s0), at(T, s1)
            local ms, mx, m = 0, 0, 0
            for i = i0, i1 do ms = ms + T[i][2]; mx = mx + T[i][1]; m = m + 1 end
            ms = ms / m; mx = mx / m
            local a, b = 0, 0
            for i = i0, i1 do a = a + (T[i][2] - ms) * (T[i][1] - mx); b = b + (T[i][2] - ms) * (T[i][2] - ms) end
            local sl = b > 1 and a / b or 0
            local left = cX0 + c * (cw + gap)
            local mid = left + cw / 2
            local function xc(s) return mx + sl * (s - ms) end
            local C = { c = c, s0 = s0, s1 = s1, left = left, mid = mid, xc = xc }
            C.X = function(x, s) return mid + (x - xc(s)) * k end
            C.Y = function(s) return cY0 + (s - s0) * k end
            job.cols[c + 1] = C
        end
        -- the ground of each strip: one flat tone per 100 m band of height (higher whiter)
        for _, C in ipairs(job.cols) do
            local R = 2
            local sw, sh = ceil(cw / R), ceil(ch / R)
            local Hh = {}
            for j = 0, sh - 1 do
                local s = C.s0 + (j * R) / k
                local xcs = C.xc(s)
                for i = 0, sw - 1 do
                    local x = xcs + (i * R - cw / 2) / k
                    local hs, q = 0, 0
                    local v = d.H(x, s); if v then hs = hs + v; q = q + 1 end
                    v = d.H(x + 9, s); if v then hs = hs + v; q = q + 1 end
                    v = d.H(x - 9, s); if v then hs = hs + v; q = q + 1 end
                    v = d.H(x, s + 9); if v then hs = hs + v; q = q + 1 end
                    v = d.H(x, s - 9); if v then hs = hs + v; q = q + 1 end
                    Hh[j * sw + i] = q > 0 and hs / q or false
                end
                coroutine.yield()
            end
            local img = Image()
            img:SetSize(sw, sh, 4)
            local offC = TH.off[1] | (TH.off[2] << 8) | (TH.off[3] << 16) | (255 << 24)
            local cache = {}
            for j = 0, sh - 1 do
                for i = 0, sw - 1 do
                    local h = Hh[j * sw + i]
                    if not h then img:SetPixelInt(i, j, offC)
                    else
                        local band = floor((h - hmin) / BAND)
                        local col = cache[band]
                        if not col then
                            local top = cl(band * BAND / (hmax - hmin), 0, 1)
                            local cc = lerpC(TH.low, TH.snow, top ^ 0.7)
                            col = (cl(round(cc[1]), 0, 255)) | (cl(round(cc[2]), 0, 255) << 8) | (cl(round(cc[3]), 0, 255) << 16) | (255 << 24)
                            cache[band] = col
                        end
                        img:SetPixelInt(i, j, col)
                    end
                end
                if j % 64 == 0 then coroutine.yield() end
            end
            local tex = Texture2D:new()
            tex:SetNumLevels(1)
            tex:SetFilterMode(FILTER_BILINEAR)
            tex:SetAddressMode(COORD_U, ADDRESS_CLAMP); tex:SetAddressMode(COORD_V, ADDRESS_CLAMP)
            tex:SetData(img, true)
            C.tex, C.sw, C.sh, C.R = tex, sw, sh, R
            -- the forest as tree marks: a round crown every ~11 m where the wood is (L311-L315)
            C.trees = {}
            if d.T then
                local TS = 11
                local rr = rnd(C.c * 7919 + 17)
                local s = C.s0 - TS
                while s < C.s1 + TS do
                    local x = C.xc(s) - cw / 2 / k - TS
                    while x < C.xc(s) + cw / 2 / k + TS do
                        local jx = x + (rr() - 0.5) * TS * 0.8
                        local js = s + (rr() - 0.5) * TS * 0.8
                        local tr = d.T(jx, js)
                        local q = rr()
                        if not (tr < 0.42 or q > (tr - 0.3) * 1.6) then
                            C.trees[#C.trees + 1] = { C.X(jx, js), C.Y(js), (2.2 + 0.8 * rr()) * u }
                        end
                        x = x + TS
                    end
                    s = s + TS
                end
            end
            coroutine.yield()
            -- contours every 20 m (L317-L335): only the levels that cross each cell
            local step = 2
            local gx, gy = ceil(sw / step), ceil(sh / step)
            local function Gv(i, j) return Hh[min(sh - 1, j * step) * sw + min(sw - 1, i * step)] end
            local levels = {}
            for j = 0, gy - 2 do
                for i = 0, gx - 2 do
                    local a, b, c, dd = Gv(i, j), Gv(i + 1, j), Gv(i + 1, j + 1), Gv(i, j + 1)
                    if a and b and c and dd then
                        local lo, hi = min(a, b, c, dd), max(a, b, c, dd)
                        local lv = ceil(hmin / 20) * 20
                        if lo > lv then lv = lv + ceil((lo - lv) / 20) * 20 end
                        while lv <= hi and lv < hmax do
                            if not ((a > lv) == (b > lv) and (b > lv) == (c > lv) and (c > lv) == (dd > lv)) then
                                local x0, y0 = C.left + i * step * R, cY0 + j * step * R
                                local x1, y1 = x0 + step * R, y0 + step * R
                                local E = {}
                                local function ed(va, vb, pax, pay, pbx, pby)
                                    local t = (lv - va) / (vb - va)
                                    E[#E + 1] = mix(pax, pbx, t); E[#E + 1] = mix(pay, pby, t)
                                end
                                if (a > lv) ~= (b > lv) then ed(a, b, x0, y0, x1, y0) end
                                if (b > lv) ~= (c > lv) then ed(b, c, x1, y0, x1, y1) end
                                if (c > lv) ~= (dd > lv) then ed(c, dd, x1, y1, x0, y1) end
                                if (dd > lv) ~= (a > lv) then ed(dd, a, x0, y1, x0, y0) end
                                local L = levels[lv]
                                if not L then L = {}; levels[lv] = L end
                                for q = 1, #E - 3, 4 do L[#L + 1] = E[q]; L[#L + 1] = E[q + 1]; L[#L + 1] = E[q + 2]; L[#L + 1] = E[q + 3] end
                            end
                            lv = lv + 20
                        end
                    end
                end
                if j % 24 == 0 then coroutine.yield() end
            end
            C.levels = levels
            coroutine.yield()
        end
        job.done = true
    end)
    function job.step(budget)
        if job.done then return true end
        local t0 = os.clock()
        while not job.done and os.clock() - t0 < budget do
            local ok, e = coroutine.resume(co)
            if not ok then job.err = tostring(e); job.done = true; print("[RouteCardDraw] " .. job.err) end
            if coroutine.status(co) == "dead" then job.done = true end
        end
        return job.done
    end
    function job.dispose()
        for _, C in ipairs(job.cols) do if C.tex then C.tex = nil end end
    end
    return job
end

-- ---------------------------------------------------------------- NanoVG helpers
local function rgba(c, a) return nvgRGBA(floor(c[1] + 0.5), floor(c[2] + 0.5), floor(c[3] + 0.5), floor(255 * (a or c[4] or 1) + 0.5)) end
local function font(ctx, face, px, ls)
    nvgFontFace(ctx, face)
    nvgFontSize(ctx, px)
    nvgTextLetterSpacing(ctx, ls or 0)
end
local function text(ctx, s, x, y, align)
    nvgTextAlign(ctx, (align or NVG_ALIGN_LEFT) + NVG_ALIGN_BASELINE)
    return nvgText(ctx, x, y, s)
end
-- text on a soft halo (the canvas' strokeText with a wide stroke under the fill)
-- TODO(port): NanoVG has no text stroke: a blurred copy stands in for the 4 px halo
local function haloText(ctx, s, x, y, align, col, halo)
    nvgFontBlur(ctx, 2.5)
    nvgFillColor(ctx, rgba(halo))
    for _ = 1, 3 do text(ctx, s, x, y, align) end
    nvgFontBlur(ctx, 0)
    nvgFillColor(ctx, rgba(col))
    text(ctx, s, x, y, align)
end
local function dashed(ctx, pts, on, off)
    -- pts: flat {x1, y1, x2, y2, ...}; a stroked dash pattern along the polyline
    local carry, drawing = 0, true
    nvgBeginPath(ctx)
    for q = 1, #pts - 3, 2 do
        local ax, ay, bx, by = pts[q], pts[q + 1], pts[q + 2], pts[q + 3]
        local L = hypot(bx - ax, by - ay)
        local t = 0
        while t < L do
            local len = (drawing and on or off) - carry
            local t2 = min(L, t + len)
            if drawing then
                nvgMoveTo(ctx, ax + (bx - ax) * t / L, ay + (by - ay) * t / L)
                nvgLineTo(ctx, ax + (bx - ax) * t2 / L, ay + (by - ay) * t2 / L)
            end
            if t2 - t >= len - 1e-9 then drawing = not drawing; carry = 0 else carry = carry + (t2 - t) end
            t = t2
        end
    end
    nvgStroke(ctx)
end

-- ---------------------------------------------------------------- the drawing (drawD, L267-L433, THEMES.game)
--- Draw the prepared card into the current NanoVG frame (W x H). images: table to keep the NanoVG image handles in.
function RCD.render(ctx, job, images, words)
    local d, st, W, H, u = job.d, job.st, job.W, job.H, job.u
    local T = d.track
    local n = #T
    local N, cY0, cY1, cw, ch, k, sA = job.N, job.cY0, job.cY1, job.cw, job.ch, job.k, job.sA
    local cols = job.cols
    local INK, GREY, RED = TH.ink, TH.grey, TH.line
    local LAT3, LAT4, LAT5, LAT6, SONG4, SONG5 = "rc-lat3", "rc-lat4", "rc-lat5", "rc-lat5", "rc-song3", "rc-song5"
    -- the dusk the menus sit on: a deep blue, warmer low on the left where the sun has gone down, a faint snow grain
    nvgBeginPath(ctx); nvgRect(ctx, 0, 0, W, H * 0.6)
    nvgFillPaint(ctx, nvgLinearGradient(ctx, 0, 0, 0, H * 0.6, nvgRGBA(20, 28, 43, 255), nvgRGBA(31, 42, 61, 255))); nvgFill(ctx)
    nvgBeginPath(ctx); nvgRect(ctx, 0, H * 0.6, W, H * 0.4)
    nvgFillPaint(ctx, nvgLinearGradient(ctx, 0, H * 0.6, 0, H, nvgRGBA(31, 42, 61, 255), nvgRGBA(44, 56, 80, 255))); nvgFill(ctx)
    nvgBeginPath(ctx); nvgRect(ctx, 0, 0, W, H)
    nvgFillPaint(ctx, nvgRadialGradient(ctx, W * 0.12, H * 0.08, 0, W * 0.5, nvgRGBA(255, 214, 160, 41), nvgRGBA(255, 214, 160, 0))); nvgFill(ctx)
    do
        local R = rnd(91)
        for _ = 1, 420 do
            local a = 0.03 + R() * 0.07
            local x, y = R() * W, R() * H
            nvgBeginPath(ctx); nvgRect(ctx, x, y, 1.2 * u, 1.2 * u); nvgFillColor(ctx, nvgRGBA(244, 247, 251, floor(a * 255 + 0.5))); nvgFill(ctx)
        end
    end
    -- the strips
    for _, C in ipairs(cols) do
        nvgSave(ctx)
        nvgScissor(ctx, C.left, cY0, cw, ch)
        if C.tex then
            local img = nvgCreateVideo(ctx, C.tex)
            if img and img ~= 0 then
                images[#images + 1] = img
                local w2, h2 = C.sw * C.R, C.sh * C.R
                nvgBeginPath(ctx); nvgRect(ctx, C.left, cY0, w2, h2)
                nvgFillPaint(ctx, nvgImagePattern(ctx, C.left, cY0, w2, h2, 0, img, 1)); nvgFill(ctx)
            end
        end
        -- tree marks
        nvgBeginPath(ctx)
        for _, t in ipairs(C.trees or {}) do nvgCircle(ctx, t[1], t[2], t[3]) end
        nvgFillColor(ctx, rgba(TH.forest, 1)); nvgFill(ctx)
        -- contours, heavier and brighter the higher they are
        for lv, L in pairs(C.levels or {}) do
            if #L > 0 then
                local major = lv % 100 == 0
                local hz = cl((lv - job.hmin) / (job.hmax - job.hmin), 0, 1)
                nvgBeginPath(ctx)
                for q = 1, #L - 3, 4 do nvgMoveTo(ctx, L[q], L[q + 1]); nvgLineTo(ctx, L[q + 2], L[q + 3]) end
                local cc = major and TH.cMajor or TH.cLine
                nvgStrokeColor(ctx, rgba(cc, cc[4] * (0.35 + 0.65 * hz)))
                nvgStrokeWidth(ctx, (major and (1.0 + 1.3 * hz) or (0.45 + 0.8 * hz)) * u)
                nvgStroke(ctx)
            end
        end
        -- the groomed run: a band with fine dashed edges
        if d.cx then
            local pts = {}
            for _, q in ipairs(d.cx) do if q[1] >= C.s0 - 10 and q[1] <= C.s1 + 10 then pts[#pts + 1] = q end end
            if #pts > 1 then
                nvgBeginPath(ctx)
                for i, q in ipairs(pts) do local x, y = C.X(q[2] - q[3], q[1]), C.Y(q[1]); if i == 1 then nvgMoveTo(ctx, x, y) else nvgLineTo(ctx, x, y) end end
                for i = #pts, 1, -1 do local q = pts[i]; nvgLineTo(ctx, C.X(q[2] + q[3], q[1]), C.Y(q[1])) end
                nvgClosePath(ctx)
                nvgFillColor(ctx, rgba(TH.piste)); nvgFill(ctx)
                nvgStrokeColor(ctx, rgba(TH.pisteEdge)); nvgStrokeWidth(ctx, 0.8 * u)
                for _, sg in ipairs({ -1, 1 }) do
                    local fl = {}
                    for _, q in ipairs(pts) do fl[#fl + 1] = C.X(q[2] + sg * q[3], q[1]); fl[#fl + 1] = C.Y(q[1]) end
                    dashed(ctx, fl, 3 * u, 3 * u)
                end
            end
        end
        nvgRestore(ctx)
        -- the strip's frame and how far down the mountain it starts
        nvgBeginPath(ctx); nvgRect(ctx, C.left, cY0, cw, ch); nvgStrokeColor(ctx, rgba(TH.frame)); nvgStrokeWidth(ctx, 1 * u); nvgStroke(ctx)
        nvgFillColor(ctx, rgba(GREY)); font(ctx, LAT5, 11 * u, 0.2 * 11 * u)
        local a0 = max(0, C.s0 - sA) / 1000
        local a1 = min(job.sB, C.s1) - sA
        text(ctx, string.format("%.1f", a0) .. " – " .. (a1 > 0 and string.format("%.1f", a1 / 1000) or "0") .. " KM", C.left, cY0 - 10 * u)
    end
    -- the line itself, strip by strip: a band as wide as the speed; in the air a fine dashed line
    local function colOf(s) return cols[cl(floor((s - (sA - 20)) / job.seg), 0, N - 1) + 1] end
    local function wv(v) return (1.6 + 8.4 * cl(v / max(20, st.vmax), 0, 1) ^ 1.3) * u end
    local PS = {}
    for i = 1, n do local C = colOf(T[i][2]); PS[i] = { C.X(T[i][1], T[i][2]), C.Y(T[i][2]), C.c } end
    local function sm(f, i, r)
        local a, q = 0, 0
        for kk = max(1, i - r), min(n, i + r) do if PS[kk][3] == PS[i][3] then a = a + f(kk); q = q + 1 end end
        return a / q
    end
    local runs = {}
    do
        local cur = nil
        for i = 1, n do
            local air = T[i][5] ~= 0
            local key = PS[i][3] .. (air and "a" or "g")
            if not cur or cur.key ~= key then cur = { key = key, air = air, c = PS[i][3], idx = {} }; runs[#runs + 1] = cur end
            cur.idx[#cur.idx + 1] = i
        end
    end
    for _, rn in ipairs(runs) do
        local I = rn.idx
        if #I >= 2 then
            if rn.air then
                local fl = {}
                for _, i in ipairs(I) do fl[#fl + 1] = PS[i][1]; fl[#fl + 1] = PS[i][2] end
                nvgStrokeColor(ctx, rgba(TH.air)); nvgStrokeWidth(ctx, 1.2 * u)
                dashed(ctx, fl, 2 * u, 2.6 * u)
            else
                local L2, R2 = {}, {}
                for _, i in ipairs(I) do
                    local x = sm(function(q) return PS[q][1] end, i, 2)
                    local y = sm(function(q) return PS[q][2] end, i, 2)
                    local j0, j1 = max(I[1], i - 2), min(I[#I], i + 2)
                    local tx, ty = PS[j1][1] - PS[j0][1], PS[j1][2] - PS[j0][2]
                    local tl = hypot(tx, ty); if tl == 0 then tl = 1 end
                    tx = tx / tl; ty = ty / tl
                    local hw = sm(function(q) return wv(T[q][4]) end, i, 6) / 2
                    L2[#L2 + 1] = { x - ty * hw, y + tx * hw }; R2[#R2 + 1] = { x + ty * hw, y - tx * hw }
                end
                nvgBeginPath(ctx)
                for q, p in ipairs(L2) do if q == 1 then nvgMoveTo(ctx, p[1], p[2]) else nvgLineTo(ctx, p[1], p[2]) end end
                for q = #R2, 1, -1 do nvgLineTo(ctx, R2[q][1], R2[q][2]) end
                nvgClosePath(ctx)
                nvgFillColor(ctx, rgba(RED)); nvgFill(ctx)
                for _, i in ipairs({ I[1], I[#I] }) do
                    nvgBeginPath(ctx); nvgCircle(ctx, PS[i][1], PS[i][2], wv(T[i][4]) / 2); nvgFill(ctx)
                end
            end
        end
    end
    for _, r in ipairs(d.rings) do
        if not r.pass then
            local C = colOf(r.s)
            nvgBeginPath(ctx); nvgCircle(ctx, C.X(r.x, r.s), C.Y(r.s), 2.4 * u)
            nvgStrokeColor(ctx, rgba(TH.miss)); nvgStrokeWidth(ctx, 1 * u); nvgStroke(ctx)
        end
    end
    -- every kilometre: a tick across the line and the number
    font(ctx, LAT5, 10 * u, 0)
    do
        local acc, km = 0, 1
        for i = 2, n do
            acc = acc + hypot(T[i][1] - T[i - 1][1], T[i][2] - T[i - 1][2])
            if acc >= km * 1000 then
                local p = PS[i]
                nvgBeginPath(ctx); nvgMoveTo(ctx, p[1] - 9 * u, p[2]); nvgLineTo(ctx, p[1] - 4 * u, p[2])
                nvgStrokeColor(ctx, rgba(TH.label)); nvgStrokeWidth(ctx, 1 * u); nvgStroke(ctx)
                nvgFillColor(ctx, rgba(TH.kmText)); text(ctx, km .. "K", p[1] - 11 * u, p[2] + 3.5 * u, NVG_ALIGN_RIGHT)
                km = km + 1
            end
        end
    end
    -- stations: a numbered disc on the line, the name and this run's time for it beside
    local sp = d.split or {}
    local segT = {}
    for i, t in ipairs(sp) do segT[i] = t - (i > 1 and sp[i - 1] or 0) end
    local best, bv = -1, 0
    for i, t in ipairs(segT) do
        local sg = d.segs[i]
        if sg and t > 0 then local v = sg.len / t; if v > bv then bv = v; best = i end end
    end
    local stns = {}
    for i, sg in ipairs(d.segs) do if i <= #d.names then stns[#stns + 1] = { s = sg.s0, name = d.names[i] } end end
    for i, q in ipairs(stns) do
        local s = max(sA + 3, q.s)
        local p = PS[at(T, s)]
        local C = cols[p[3] + 1]
        local right = p[1] < C.mid
        nvgBeginPath(ctx); nvgCircle(ctx, p[1], p[2], 8 * u)
        nvgFillColor(ctx, rgba(i == best and TH.bestDisc or TH.disc)); nvgFill(ctx)
        nvgStrokeColor(ctx, rgba(TH.discRing)); nvgStrokeWidth(ctx, 1.5 * u); nvgStroke(ctx)
        font(ctx, LAT6, 9.5 * u, 0)
        nvgFillColor(ctx, rgba(i == best and TH.bestText or TH.discText)); text(ctx, tostring(i), p[1], p[2] + 3.4 * u, NVG_ALIGN_CENTER)
        local tx = right and p[1] + 14 * u or p[1] - 14 * u
        local al = right and NVG_ALIGN_LEFT or NVG_ALIGN_RIGHT
        font(ctx, SONG5, 14 * u, 0)
        haloText(ctx, (q.name:gsub("^%d+ ", "")), tx, p[2] + 1 * u, al, TH.label, TH.halo)
        if segT[i] and segT[i] > 0 then
            font(ctx, LAT5, 11 * u, 0)
            haloText(ctx, fmt(segT[i]), tx, p[2] + 15 * u, al, i == best and RED or GREY, TH.halo)
        end
    end
    -- the fastest moment and the longest flight, each with a leader line
    do
        local im = 1
        for i = 1, n do if T[i][4] > T[im][4] then im = i end end
        local la, lb, a0 = 0, 0, -1
        for i = 1, n do
            if T[i][5] ~= 0 then
                if a0 < 0 then a0 = i end
                if i - a0 > lb - la then la = a0; lb = i end
            else a0 = -1 end
        end
        local function note(i, txt)
            local p = PS[i]
            local C = cols[p[3] + 1]
            local right = p[1] < C.mid
            local x2 = right and (C.left + cw - 6 * u) or (C.left + 6 * u)
            local y2 = p[2] > cY1 - 60 * u and p[2] - 46 * u or p[2] + 26 * u
            nvgBeginPath(ctx); nvgMoveTo(ctx, p[1], p[2]); nvgLineTo(ctx, x2, y2)
            nvgStrokeColor(ctx, rgba(TH.label)); nvgStrokeWidth(ctx, 0.8 * u); nvgStroke(ctx)
            font(ctx, LAT5, 11 * u, 0)
            haloText(ctx, txt, x2, y2 + 13 * u, right and NVG_ALIGN_RIGHT or NVG_ALIGN_LEFT, TH.label, TH.halo)
        end
        note(im, (words("最快") .. " " .. string.format("%.0f", T[im][4] * 3.6) .. " KM/H"):upper())
        if lb - la >= 5 then note(round((la + lb) / 2), (words("腾空") .. " " .. string.format("%.1f", (lb - la) * 0.1) .. " S"):upper()) end
    end
    -- start and finish
    do
        local p0, p1 = PS[1], PS[n]
        nvgBeginPath(ctx); nvgMoveTo(ctx, p0[1] - 7 * u, p0[2] - 9 * u); nvgLineTo(ctx, p0[1] + 7 * u, p0[2] - 9 * u); nvgLineTo(ctx, p0[1], p0[2] + 2 * u); nvgClosePath(ctx)
        nvgFillColor(ctx, rgba(TH.label)); nvgFill(ctx)
        nvgBeginPath(ctx); nvgCircle(ctx, p1[1], p1[2], 7 * u); nvgStrokeColor(ctx, rgba(TH.label)); nvgStrokeWidth(ctx, 2 * u); nvgStroke(ctx)
        nvgBeginPath(ctx); nvgCircle(ctx, p1[1], p1[2], 3 * u); nvgFillColor(ctx, rgba(RED)); nvgFill(ctx)
    end
    -- between the strips: where the line goes on
    font(ctx, "rc-sans", 10 * u, 0)
    nvgFillColor(ctx, rgba(GREY))
    for c = 1, N - 1 do
        local a, b = cols[c], cols[c + 1]
        text(ctx, "↓", a.mid, cY1 + 18 * u, NVG_ALIGN_CENTER)
        text(ctx, "↓", b.mid + cw * 0.36, cY0 - 26 * u, NVG_ALIGN_CENTER)
    end
    -- the panel: the result card's glass behind the words
    do
        local x, y, w, h, r = 36 * u, 36 * u, W - 72 * u, 430 * u, 12 * u
        nvgBeginPath(ctx); nvgRoundedRect(ctx, x, y, w, h, r)
        nvgFillColor(ctx, nvgRGBA(5, 8, 13, 133)); nvgFill(ctx)
        nvgStrokeColor(ctx, nvgRGBA(244, 247, 251, 56)); nvgStrokeWidth(ctx, 1 * u); nvgStroke(ctx)
    end
    nvgFillColor(ctx, rgba(INK)); font(ctx, SONG5, 56 * u, 0); text(ctx, d.line, 72 * u, 128 * u)
    nvgFillColor(ctx, rgba(GREY)); font(ctx, SONG4, 17 * u * 1.2, 0.3 * 17 * u); text(ctx, d.diff .. " · " .. d.mountain, 74 * u, 166 * u)
    nvgBeginPath(ctx); nvgRect(ctx, 72 * u, 188 * u, 34 * u, 3 * u); nvgFillColor(ctx, rgba(RED)); nvgFill(ctx)
    nvgFillColor(ctx, rgba(INK)); font(ctx, LAT3, 100 * u, 0); text(ctx, fmt(d.score), 66 * u, 300 * u)
    local bon = d.t - d.score
    if bon > 0.01 then
        local b1 = string.format("%.1f", bon):gsub("%.0$", "")
        nvgFillColor(ctx, rgba(GREY)); font(ctx, SONG4, 13 * u * 1.25, 0.1 * 13 * u)
        text(ctx, words("用时") .. " " .. fmt(d.t) .. "  " .. words("光圈奖励") .. " −" .. b1 .. (words.en() and " s" or " 秒"), 72 * u, 336 * u)
    end
    nvgFillColor(ctx, rgba(INK)); font(ctx, SONG4, 20 * u, 0.12 * 20 * u); text(ctx, d.player or words("雪友"), 72 * u, 376 * u)
    do
        local items = { { st.passed .. "/" .. st.tot, words("光圈") }, { string.format("%.0f", st.vmax * 3.6), words("最快 km/h") },
            { string.format("%.2f", st.dist / 1000), words("滑行 km") }, { thousands(st.drop), words("落差 m") }, { string.format("%.1f", st.air), words("腾空 s") } }
        for i, it in ipairs(items) do
            local x = (700 + ((i - 1) % 2) * 210) * u
            local y = (140 + floor((i - 1) / 2) * 96) * u
            nvgFillColor(ctx, rgba(INK)); font(ctx, LAT3, 36 * u, 0); text(ctx, it[1], x, y)
            nvgFillColor(ctx, rgba(GREY)); font(ctx, SONG4, 14 * u, 0.12 * 12 * u); text(ctx, it[2], x, y + 26 * u)
        end
    end
    -- the key
    do
        local L = 700 * u
        local ky = (H / u - 254) * u
        nvgFillColor(ctx, rgba(GREY)); font(ctx, LAT5, 10.5 * u, 0.4 * 10.5 * u); text(ctx, "LEGEND", L, ky)
        ky = ky + 24 * u
        nvgLineCap(ctx, NVG_ROUND)
        for i, kmh in ipairs({ 30, 70, 110 }) do
            local x = L + (i - 1) * 70 * u
            nvgBeginPath(ctx); nvgMoveTo(ctx, x, ky); nvgLineTo(ctx, x + 34 * u, ky)
            nvgStrokeColor(ctx, rgba(RED)); nvgStrokeWidth(ctx, wv(kmh / 3.6)); nvgStroke(ctx)
            nvgFillColor(ctx, rgba(GREY)); font(ctx, LAT4, 10.5 * u, 0); text(ctx, tostring(kmh), x + 38 * u, ky + 4 * u)
        end
        nvgLineCap(ctx, NVG_BUTT)
        nvgFillColor(ctx, rgba(INK)); font(ctx, SONG4, 12 * u, 0); text(ctx, words("线宽 = 速度 km/h"), L + 214 * u, ky + 4 * u)
        ky = ky + 28 * u
        nvgStrokeColor(ctx, rgba(TH.air)); nvgStrokeWidth(ctx, 1.2 * u); dashed(ctx, { L, ky, L + 34 * u, ky }, 2 * u, 2.6 * u)
        text(ctx, words("腾空"), L + 42 * u, ky + 4 * u)
        nvgBeginPath(ctx); nvgCircle(ctx, L + 102 * u, ky, 2.6 * u); nvgStrokeColor(ctx, rgba(TH.miss)); nvgStrokeWidth(ctx, 1 * u); nvgStroke(ctx)
        text(ctx, words("漏掉的圈"), L + 110 * u, ky + 4 * u)
        nvgBeginPath(ctx); nvgCircle(ctx, L + 190 * u, ky, 8 * u); nvgFillColor(ctx, rgba(TH.bestDisc)); nvgFill(ctx)
        nvgFillColor(ctx, rgba(INK)); text(ctx, words("最快的一站"), L + 203 * u, ky + 4 * u)
    end
    -- speed over the run: the filled area is the speed, the station marks under it
    do
        local sxA, sy0, sh2 = 72 * u, (H / u - 250) * u + 20 * u, 104 * u * 0.8
        local sxL = 560 * u
        local sx1 = sxA + sxL
        local Dd, acc = { 0 }, 0
        for i = 2, n do acc = acc + hypot(T[i][1] - T[i - 1][1], T[i][2] - T[i - 1][2]); Dd[i] = acc end
        nvgBeginPath(ctx); nvgMoveTo(ctx, sxA, sy0 + sh2)
        for i = 1, n, 3 do nvgLineTo(ctx, sxA + Dd[i] / acc * sxL, sy0 + sh2 - T[i][4] / st.vmax * sh2) end
        nvgLineTo(ctx, sx1, sy0 + sh2); nvgClosePath(ctx)
        nvgFillColor(ctx, rgba(TH.speedFill)); nvgFill(ctx)
        nvgBeginPath(ctx); nvgMoveTo(ctx, sxA, sy0 + sh2); nvgLineTo(ctx, sx1, sy0 + sh2)
        nvgStrokeColor(ctx, rgba(INK)); nvgStrokeWidth(ctx, 0.8 * u); nvgStroke(ctx)
        for i, q in ipairs(stns) do
            local j = at(T, max(sA + 3, q.s))
            local x = sxA + Dd[j] / acc * sxL
            nvgBeginPath(ctx); nvgMoveTo(ctx, x, sy0 + sh2); nvgLineTo(ctx, x, sy0 + sh2 + 5 * u); nvgStroke(ctx)
            nvgFillColor(ctx, rgba(GREY)); font(ctx, LAT5, 8.5 * u, 0); text(ctx, tostring(i), x, sy0 + sh2 + 15 * u, NVG_ALIGN_CENTER)
        end
        nvgFillColor(ctx, rgba(GREY)); font(ctx, SONG4, 11 * u, 0); text(ctx, words("一路的速度"), sxA, sy0 - 8 * u)
    end
    -- the foot: the game, the card's code and the date
    do
        local ds = os.date("%Y.%m.%d %H:%M", floor((d.date or os.time() * 1000) / 1000))
        nvgFillColor(ctx, rgba(INK)); font(ctx, SONG5, 22 * u, 0.3 * 22 * u); text(ctx, "雪迹", 72 * u, H - 62 * u)
        nvgFillColor(ctx, rgba(GREY)); font(ctx, LAT5, 10 * u, 0.4 * 10 * u); text(ctx, "COLD SMOKE", 72 * u + 74 * u, H - 63 * u)
        font(ctx, LAT5, 11 * u, 0.2 * 11 * u); text(ctx, "#" .. st.code .. "   " .. ds, W - 72 * u, H - 62 * u, NVG_ALIGN_RIGHT)
    end
end

return RCD
