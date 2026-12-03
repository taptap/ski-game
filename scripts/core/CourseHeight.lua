-- The height field, trees and rocks of the mountain. Port of Cold Smoke's src/03_course.js L650-963
-- (relief, gullies, uWall, height, strata, normal, snowTop, nearLift, bumps, mountain, mogChan, tree grid,
-- markers, rockAt, rockHit). Not a module of its own: core/Course.lua calls the returned installer with its
-- module table C and its internal state I, and every function lands on C.
--
-- Numbers follow the original expression by expression (same operand order), so results match V8 except
-- where the C runtime's sin/cos/exp/pow/tan/atan differ from V8's in the last bit.
-- Hot path: C.height interpolates the chunk fields straight into locals (the original wrote them into the
-- shared `cur` table of at(); nothing inside height read that table back, so the result is the same, but
-- C.height no longer leaves its fields in the table that Course.at(s) returns without an `out`).

local MU = require("core.MathUtil")

local floor, abs, sqrt, exp, sin, cos, tan, min = math.floor, math.abs, math.sqrt, math.exp, math.sin, math.cos, math.tan, math.min
local fmod = math.fmod
local smooth, lerp = MU.smooth, MU.lerp
local jshypot, hashU = MU.jshypot, MU.hashU
local isnan = MU.isnan      -- (exact: this VM's NaN comparisons are not IEEE, docs/port/verify-nan.md)
local M32 = 0xffffffff
local PI, TAU = math.pi, math.pi * 2

return function(C, I)
    local FEATS, chunks, chunk, at, edgeE = I.FEATS, I.chunks, I.chunk, I.at, I.edgeE
    local vn1z, vn2z, k1, k2, hash2U = I.vn1z, I.vn2z, I.k1, I.k2, I.hash2U
    local CH = I.CH
    local CHm1 = CH - 1
    local APRON = 36          -- metres of open slope beside the run before its banks climb
    local TREE_CELL = C.TREE_CELL
    local UF, UW = 0.1, 1.6   -- the U gully: floor and wall widths, in gully widths

    -- the shape of a mogul field (Variants 'mogf'; b, a resort field, is the default and the one used)
    local MOGF = {
        a = { L = 5.2, W = 4.2, H = 0.92, B0 = 0.58, B1 = 0.84, Q = 0.62, R = 0, J = 0.13, I = 1 },
        b = { L = 5.6, W = 5.0, H = 0.58, B0 = 0.65, B1 = 0.7, Q = 0.58, R = 0.7, J = 0.22, I = 1 },
        c = { L = 3.7, W = 4.0, H = 0.8, B0 = 0.88, B1 = 0.24, Q = 0.55, R = 0.6, J = 0.04, I = 1 },
    }
    C.MOGF = MOGF
    function C.mogShape() return MOGF.b end
    local MG = MOGF.b
    local M_L, M_W, M_H, M_B0, M_B1, M_Q, M_R, M_J = MG.L, MG.W, MG.H, MG.B0, MG.B1, MG.Q, MG.R, MG.J

    -- (Gates.enabled is always true in the original, so nearTree does not count the jump-marking saplings;
    -- set this to true to have them as soft trees again)
    C.markerTrees = false

    -- ------------------------------------------------------------ per-seed constants of the keyed noise
    local Z1_9, Z1_41, Z1_81, Z1_82, Z1_83, Z1_MOG, Z1_ISL = 0, 0, 0, 0, 0, 0, 0
    local Z2_3, Z2_4, Z2_5, Z2_6 = 0, 0, 0, 0
    local Z2_21, Z2_22, Z2_23, Z2_24, Z2_26, Z2_27, Z2_28, Z2_29, Z2_30 = 0, 0, 0, 0, 0, 0, 0, 0, 0
    local Z2_71, Z2_72, Z2_73, Z2_74, Z2_75, Z2_76, Z2_79 = 0, 0, 0, 0, 0, 0, 0
    local G1213, G911, G577, G353 = 0, 0, 0, 0   -- gully grid seeds, already xor-ed with the key
    local nearbyCells = {}                       -- 64 x 64 tree cells, as the original's nearbyCells

    I.onSeed[#I.onSeed + 1] = function()
        Z1_9, Z1_41, Z1_81, Z1_82, Z1_83 = k1(9), k1(41), k1(81), k1(82), k1(83)
        Z1_MOG, Z1_ISL = k1(C.seed + 31), k1(C.seed + 9)
        Z2_3, Z2_4, Z2_5, Z2_6 = k2(3), k2(4), k2(5), k2(6)
        Z2_21, Z2_22, Z2_23, Z2_24, Z2_26 = k2(21), k2(22), k2(23), k2(24), k2(26)
        Z2_27, Z2_28, Z2_29, Z2_30 = k2(27), k2(28), k2(29), k2(30)
        Z2_71, Z2_72, Z2_73, Z2_74, Z2_75, Z2_76, Z2_79 = k2(71), k2(72), k2(73), k2(74), k2(75), k2(76), k2(79)
        local key = I.keyU()
        G1213, G911, G577, G353 = 1213 ~ key, 911 ~ key, 577 ~ key, 353 ~ key
        for k in pairs(nearbyCells) do nearbyCells[k] = nil end
    end

    --- (read-only, for terrain/CourseGpu.lua: the GPU evaluation of height / treeDensity) this seed's keyed-noise
    --- constants as unsigned 32-bit integers, and the shape constants the shader needs. Changes nothing.
    I.heightKeys = function()
        return {
            Z1_9 = Z1_9, Z1_41 = Z1_41, Z1_81 = Z1_81, Z1_82 = Z1_82, Z1_83 = Z1_83, Z1_MOG = Z1_MOG, Z1_ISL = Z1_ISL,
            Z2_3 = Z2_3, Z2_4 = Z2_4, Z2_5 = Z2_5, Z2_6 = Z2_6,
            Z2_21 = Z2_21, Z2_22 = Z2_22, Z2_23 = Z2_23, Z2_24 = Z2_24, Z2_26 = Z2_26, Z2_27 = Z2_27, Z2_28 = Z2_28,
            Z2_29 = Z2_29, Z2_30 = Z2_30,
            Z2_71 = Z2_71, Z2_72 = Z2_72, Z2_73 = Z2_73, Z2_74 = Z2_74, Z2_75 = Z2_75, Z2_76 = Z2_76, Z2_79 = Z2_79,
            G1213 = G1213, G911 = G911, G577 = G577, G353 = G353,
            APRON = APRON, UF = UF, UW = UW, MOG = MG,
        }
    end

    -- ------------------------------------------------------------ large shapes away from the run (L650-671)

    --- ridges, peaks and the walls of the valley (e = distance beyond the edge of the run)
    local function relief(x, z, e, cell)
        local m = smooth(30, 900, e)
        local mx, mz = x / 1400, z / 1400
        local r1 = 1 - abs(vn2z(mx, mz, Z2_71))
        local r2 = 1 - abs(vn2z(mx * 2.3 + 5.1, mz * 2.3, Z2_72))
        local r3t = 30
        if cell < 40 then
            local r3 = 1 - abs(vn2z(mx * 5.1, mz * 5.1 + 2.2, Z2_73))
            r3t = r3 * r3 * 60
        end
        return m * m * (r1 * r1 * 520 + r2 * r2 * 170 + r3t) * (0.35 + 0.65 * smooth(0, 1500, e + 400 * vn2z(mz * 0.7, mx * 0.7, Z2_74)))
    end

    --- gullies laid across the slope in a jittered grid; returns value (-1..1), d/dx, d/dz (the original's _er)
    local function gullies(px, pz, dx, dz, seedKey)
        local ix, iz = floor(px), floor(pz)
        local fx, fz = px - ix - 0.5, pz - iz - 0.5
        local v, gx, gz, wt = 0.0, 0.0, 0.0, 0.0
        for j = -1, 1 do
            local nzj = (((iz + j) & M32) * 668265263) & M32           -- Math.imul(iz + j, 668265263)
            for i = -1, 1 do
                local n = ((((ix + i) & M32) * 374761393) & M32) ~ nzj ~ seedKey
                n = ((n ~ (n >> 13)) * 1274126177) & M32
                n = n ~ (n >> 16)
                local qx = fx - i - ((n & 0xffff) / 65536 - 0.5) * 0.5
                local qz = fz - j - ((n >> 16) / 65536 - 0.5) * 0.5
                local d = 1 - (qx * qx + qz * qz) / 1.5625
                if d > 0 then
                    local wgt = d * d * d
                    local ph = (qx * dx + qz * dz) * TAU
                    local sn = sin(ph)
                    v = v + cos(ph) * wgt
                    gx = gx - sn * dx * wgt
                    gz = gz - sn * dz * wgt
                    wt = wt + wgt
                end
            end
        end
        wt = 1 / wt
        return v * wt, gx * wt, gz * wt
    end

    --- the U gully (classic layout): depth 0..1 (times gul) at ug metres from the trough's line (L680-686)
    local function uWallv(ug, gw, goff)
        local a = abs(ug)
        local fw, w = UF * gw, UW * gw
        local sd = MU.clamp(((ug > 0) and 1 or -1) * goff / 8, -1, 1)
        local prof
        if a <= fw then prof = 1 elseif a >= fw + w then prof = 0 else prof = 0.5 + 0.5 * cos(PI * (a - fw) / w) end
        return prof - 0.22 * sd * smooth(fw, fw + w, a) * (1 - smooth(fw + w + 2, fw + w + 12, a))
    end
    --- public form: c is an at() table (uses c.gw, c.goff)
    function C.uWall(ug, c) return uWallv(ug, c.gw, c.goff) end

    -- where the bumps of a mogul field stand (0..1): short of the edges, except along one smooth line (L811-812)
    local function mogField(u, s, hw)
        return smooth(hw * 1.1, hw * 0.8, abs(u)) * smooth(2.4, 6.5, abs(u - 0.5 * hw * vn1z(s / 105 + 7.3, Z1_MOG)))
    end
    --- the smooth line's centre across a mogul field (for whoever lays a way through the bumps)
    function C.mogChan(s, hw) return 0.5 * hw * vn1z(s / 105 + 7.3, Z1_MOG) end

    local function dropLip(f, du)
        return 1.6 * vn1z(du / 3.3 + f.lip * 0.17, Z1_81) + 0.6 * vn1z(du / 1.1 + f.lip * 0.29, Z1_82)
    end

    --- the lie of the rock: which bed of the mountain a point belongs to (same function as the terrain shader)
    local function strata(x, y, z)
        local k = TAU / 1024
        local u = y / 64 + 0.84 * sin(k * (x + z) + 1.1 * sin(k * (x - z) + 0.7)) + 0.32 * sin(2 * k * x + 1.7 * sin(k * z)) + 0.20 * sin(3 * k * z + 1.3 * sin(k * x) + 1.1) + 0.09 * sin(4 * k * (x - z) + 2.0 * sin(k * (x + z)))
        local ph = 2.1 * sin(k * (x - z) + 0.4) + 1.3 * sin(2 * k * z + 1.1 * sin(k * x))
        return u + 0.22 * sin(1.9634954 * u + 1.7 + ph) + 0.035 * sin(5.1050881 * u + 0.6 - 0.8 * ph)
    end
    C.strata = strata

    -- ------------------------------------------------------------ the height field (L688-806)

    --- Height of the snow at (x, z). cell = sampling spacing of the caller (m): wavelengths it cannot resolve are
    --- skipped (physics uses 0.5; moguls only exist for cell <= 1, gullies of the walls need cell <= 40/16/4).
    local function height(x, z, cell)
        -- (NaN / inf in: NaN out, as in JS, where a NaN or -inf z overflows the stack instead (chunk recursion).
        -- `x - x` is NaN exactly for a NaN / inf x; one exact test for both, as `~= 0` is not one here)
        if isnan((x - x) + (z - z)) then return 0 / 0 end
        local s = -z
        local ci = floor(s / CH)
        local c = chunks[ci] or chunk(ci)
        local fs = s - ci * CH
        local i = floor(fs)
        if i > CHm1 then i = CHm1 end
        local f = fs - i
        local o = i * 20
        local v
        v = c[o + 1]; local baseY = v + (c[o + 21] - v) * f
        v = c[o + 2]; local cx = v + (c[o + 22] - v) * f
        v = c[o + 3]; local hw = v + (c[o + 23] - v) * f
        v = c[o + 4]; local dish = v + (c[o + 24] - v) * f
        v = c[o + 5]; local shoulder = v + (c[o + 25] - v) * f
        v = c[o + 6]; local gul = v + (c[o + 26] - v) * f
        v = c[o + 7]; local gw = v + (c[o + 27] - v) * f
        v = c[o + 8]; local goff = v + (c[o + 28] - v) * f
        v = c[o + 9]; local roll = v + (c[o + 29] - v) * f
        v = c[o + 10]; local mog = v + (c[o + 30] - v) * f
        v = c[o + 13]; local powder = v + (c[o + 33] - v) * f
        v = c[o + 14]; local ridge = v + (c[o + 34] - v) * f
        v = c[o + 15]; local wall = v + (c[o + 35] - v) * f
        v = c[o + 16]; local rtail = v + (c[o + 36] - v) * f
        v = c[o + 17]; local tilt = v + (c[o + 37] - v) * f
        v = c[o + 18]; local bank = v + (c[o + 38] - v) * f
        v = c[o + 19]; local enc = v + (c[o + 39] - v) * f
        v = c[o + 20]; local gU = v + (c[o + 40] - v) * f

        local u = x - cx
        local au = abs(u)
        local h = baseY
        local e, lg, _, lh = edgeE(s, u, au - hw, hw)
        -- the dish levels off into the apron gently instead of at a crease
        do
            local r = au / hw
            local r1 = r - 1
            local k
            if r1 < 0 then k = r * r elseif r1 < 0.6 then k = 1 + 2 * r1 - r1 * r1 / 0.6 else k = 1.6 end
            h = h + dish * k
        end
        -- a run that leans to one side, and one edge curled up into a wall
        if tilt ~= 0 then h = h + tilt * u / sqrt(1 + u * u / (1.44 * hw * hw)) end
        if bank ~= 0 then
            local q = (((bank > 0) and u or -u) / hw - 0.45) / 1.2
            if q < 0 then q = 0 elseif q > 1 then q = 1 end
            h = h + abs(bank) * q * q * q * (10 - 15 * q + 6 * q * q)
        end
        -- forested banks either side; on a ridge they fall away instead
        local rf = ridge
        if e > 15 then rf = ridge + (rtail - ridge) * smooth(15, 60, e) end
        if e > 0 then
            -- an apron of open, skiable slope first (rising 5 cm a metre), then the banks climb
            local ap = APRON * (1 - rf) * (1 - enc)
            local ea = (e - ap > 0) and (e - ap) or 0
            if ap > 0 then h = h + 0.05 * ((e < ap) and e or ap) end
            local t = ea / 55
            local rise = 55 * (t * t / (1 + t))
            local near = 150 * (1 - exp(-rise / 150))
            -- a ridge: hollows beside the crest, one below another down the mountain (q: where in its hollow)
            local ph = fmod(s / 240, 1)
            local q
            if ph < 0.8 then q = 0.5 + 0.5 * cos(PI * ph / 0.8) else q = 0.5 - 0.5 * cos(PI * (ph - 0.8) / 0.2) end
            local rs = (rtail - 0.74) / 0.26
            if rs < 0 then rs = 0 elseif rs > 1 then rs = 1 end
            local rh = ((ridge < rs) and rs or ridge) * q
            local ef = e - 170
            if ef < 0 then ef = 0 end
            local tf = ef / 55
            local riseF = 55 * (tf * tf / (1 + tf))
            h = h + (near * shoulder * (1 - rf) - rh * (20 * (1 - exp(-e * e / 1300)) - 9 * smooth(100, 170, e))
                - rf * (0.62 * exp(-ef / 260) * riseF + 11 * (1 - exp(-ef * ef / 400))) + 0.36 * wall * (rise - near))
        end
        -- big mountain relief far from the run (side walls, peaks)
        if e > 30 then
            local m = smooth(30, 900, e)
            local hm = relief(x, z, e, cell)
            local w = smooth(70, 420, e)
            -- gullies and the ribs between them, cut straight down the fall line of the large shapes
            if w > 0.01 then
                local sg = (u > 0) and 1 or -1
                local D = 24
                local gx = (relief(x + D, z, e + sg * D, cell) - hm) / D + sg * lerp(shoulder * (1 - rf), 0.36 * wall, smooth(60, 300, e))
                local gz = (relief(x, z + D, e, cell) - hm) / D + 0.36
                local sl = jshypot(gx, gz)
                local K = 1.7 * min(1, 1.4 / (sl + 1e-6))
                local dx, dz = gz * K, -gx * K
                -- four sizes, each bent by the ones before it
                local q0, q1, q2 = gullies(x / 700 + 3.9, z / 700 + 8.2, dx, dz, G1213)
                local r = 0.5 - 0.5 * q0
                if r < 0 then r = 0 end
                local g = 52 * m * (1.27 - 2 * sqrt(r))
                local ex, ez = q1 * 0.5, q2 * 0.5
                if cell <= 40 then
                    q0, q1, q2 = gullies(x / 260, z / 260, dx + ez * 1.4, dz - ex * 1.4, G911)
                    r = 0.5 - 0.5 * q0
                    if r < 0 then r = 0 end
                    g = g + 22 * (1.27 - 2 * sqrt(r))
                    ex = ex + q1; ez = ez + q2
                end
                if cell <= 16 then
                    q0, q1, q2 = gullies(x / 124 + 17.3, z / 124 - 5.1, dx + ez * 1.4, dz - ex * 1.4, G577)
                    r = 0.5 - 0.5 * q0
                    if r < 0 then r = 0 end
                    g = g + 10 * (1.27 - 2 * sqrt(r))
                    ex = ex + q1 * 1.05; ez = ez + q2 * 1.05
                end
                if cell <= 4 then
                    q0 = gullies(x / 59 - 8.7, z / 59 + 31.9, dx + ez * 1.4, dz - ex * 1.4, G353)
                    r = 0.5 - 0.5 * q0
                    if r < 0 then r = 0 end
                    g = g + 4.2 * (1.27 - 2 * sqrt(r))
                end
                hm = hm + w * smooth(0.2, 0.7, sl) * (0.35 + 0.65 * m) * g
            end
            if cell < 12 and m > 0.05 then
                local fine = 0
                if cell < 4 then fine = m * 4 * vn2z(x / 23, z / 23, Z2_76) end
                hm = hm + (m * 14 * vn2z(x / 90, z / 90, Z2_75) + fine)
            end
            if w > 0.01 and cell <= 20 then
                -- rock bands along the beds of the rock (strata), the same number the terrain shader reads
                local t = strata(x, h + hm, z)
                local ft = floor(t)
                local fr = t - ft
                local k = w * (0.10 + 0.74 * smooth(-0.3, 0.3, vn2z((x + z) / 260 + ft * 3.31, (x - z) / 700 + ft * 1.73, Z2_79)))
                hm = hm + (smooth(0.22, 0.78, fr) - fr) * 64 * k
            end
            h = h + hm
        end
        if gul > 0.01 then
            local ug = u - goff
            local g = exp(-(ug * ug) / (gw * gw))
            if gU > 0.001 then g = g + (uWallv(ug, gw, goff) - g) * gU end
            h = h - gul * g
        end
        if lg > 0.001 then h = h - 2.4 * lg end
        if lh > 0.001 then h = h + 1.1 * lh end      -- (an island between two ways down stands a little proud)
        -- along a ridge the wind builds a low, broad drift on either edge of the crest
        if ridge > 0.01 then
            local q = (au - hw - 4) / 10
            if q > -3 and q < 3 then h = h + ridge * 0.8 * exp(-q * q) * (0.75 + 0.25 * vn1z(s / 37, Z1_41)) end
        end
        if roll ~= 0 then h = h + roll * smooth(hw * 1.5, hw * 0.7, au) end
        if mog > 0.01 and cell <= 1 then
            -- (C.mogK: the skier's legs soak up part of every bump; the physics sets it while it asks)
            local row = s / M_L
            local r0 = floor(row)
            local ph = (r0 & 1) * 0.5 + M_J * vn1z(r0 * 1.7, Z1_9)
            local col = u / M_W + ph
            local b0 = 0.5 + 0.5 * cos(col * TAU)
            local q = row - r0
            local along
            if q < M_Q then along = smooth(0, M_Q, q) else along = 1 - smooth(M_Q, 1, q) end
            local bx = b0 + M_R * (b0 - b0 * b0)
            local big = M_B0 + M_B1 * (hash2U(floor(col + 0.5) + 4096, r0 + 4096) & 0xffff) / 65536
            h = h + (C.mogK * mog * M_H * big * bx * along * mogField(u, s, hw) - mog * 0.2)
        end
        -- natural undulation
        h = h + 1.7 * vn2z(x / 61, z / 61, Z2_3)
        if cell <= 12 then h = h + 0.75 * vn2z(x / 27, z / 27, Z2_4) end
        if cell <= 5 then h = h + 0.32 * vn2z(x / 11.3, z / 11.3, Z2_5) end
        if cell <= 1.2 then h = h + 0.09 * vn2z(x / 3.1, z / 6.3, Z2_6) * (0.4 + powder) end
        -- kickers and other placed features
        local fb = FEATS[floor(s / 32)]
        if fb then
            for n = 1, #fb do
                local ft = fb[n]
                local kind = ft.kind
                if kind == 'rock' then
                    local q = jshypot((s - ft.cs) * ((s < ft.cs) and 0.45 or 1), u - ft.u) / ft.rad
                    if q < 1 then
                        local hr = ft.h * (0.45 * sqrt(1 - q * q) + 0.55 * smooth(1, 0.5, q))
                        local cap = C.rockCap
                        if cap > 0 then h = h + cap * (1 - exp(-hr / cap)) else h = h + hr end
                    end
                elseif kind == 'drop' then
                    -- run-in onto the step, the face (0.65 of the height in 1.4 m), then a landing that falls 0.35 more
                    local du = u - ft.u
                    local w2 = ft.wid * 0.5 + 1.5 * vn1z(ft.lip * 0.31 + ((du > 0) and 3.1 or 7.7), Z1_83)
                    local lat = smooth(w2 + 4, w2 - 1, abs(du))
                    if lat > 0 then
                        local d = s - ft.lip - dropLip(ft, du)
                        local k
                        if d < 0 then k = smooth(ft.s - ft.lip, -4, d)
                        elseif d < 1.4 then k = 1 - 0.65 * smooth(0, 1.4, d)
                        else k = 0.35 * (1 - smooth(1.4, 13, d)) end
                        h = h + ft.h * k * lat
                    end
                else
                    local dsf, duf = s - ft.s, u - ft.u
                    local yaw = ft.yaw
                    if yaw and yaw ~= 0 then      -- (a side hit: turned on the snow, its own along and across)
                        local cy, sy = cos(yaw), sin(yaw)
                        local a = dsf * cy + duf * sy
                        duf = duf * cy - dsf * sy
                        dsf = a
                    end
                    local t = dsf / ft.len
                    if not (t < -0.2 or t > 2.6) then
                        local lat
                        if ft.mark then lat = smooth(ft.wid * 0.5 + 3.3, ft.wid * 0.5 - 0.3, abs(duf))
                        else lat = smooth(ft.wid, ft.wid * 0.45, abs(duf)) end
                        if lat > 0 then
                            local k
                            if t < 1 then
                                if t <= 0 then k = 0
                                elseif ft.mark then k = t ^ 1.9
                                else k = t * t * (3 - 2 * t) * (0.55 + 0.45 * t) end
                            else
                                -- lip, then a dug-out landing
                                local q = (t - 1) * ft.len
                                local qb = ft.mark and 3.4 or 1.4
                                if q < qb then k = 1 - smooth(0, qb, q) * 1.25
                                else k = -0.25 * (1 - smooth(qb, 20 * (ft.land or 1), q)) end
                            end
                            h = h + ft.h * k * lat
                        end
                    end
                end
            end
        end
        return h
    end
    C.height = height

    --- the snow under a lens: the highest of the fine surface there and 0.6 m either way
    function C.snowTop(x, z)
        local H = C.height
        local m = H(x, z, 0.5)
        local v = H(x + 0.6, z, 0.5); if v > m then m = v end
        v = H(x - 0.6, z, 0.5); if v > m then m = v end
        v = H(x, z + 0.6, 0.5); if v > m then m = v end
        v = H(x, z - 0.6, 0.5); if v > m then m = v end
        return m
    end

    --- How far a lens at (px, py, pz) looking along the unit vector (fx, fy, fz) has to rise so that the near plane
    --- of its picture (near metres ahead, fovY high in radians, aspect wide, turned by roll) stands at least m
    --- clear of the fine snow at its four corners and its middle. 0 when it is clear. (The original took p and f
    --- as [x, y, z] arrays: nearLift(p, f, fovY, aspect, near, m = 0.05, roll = 0).)
    function C.nearLift(px, py, pz, fx, fy, fz, fovY, aspect, near, m, roll)
        m = m or 0.05
        roll = roll or 0
        local H = C.height
        local th = tan(fovY / 2)
        local hh = near * th
        local hw = hh * aspect
        local rl = jshypot(fx, fz)
        if rl == 0 or isnan(rl) then rl = 1e-6 end
        local rx, rz = -fz / rl, fx / rl
        local ux, uy, uz = -rz * fy, rz * fx - rx * fz, rx * fy      -- (up = right x forward, with right level)
        local cr, sr = cos(roll), sin(roll)
        local lift = H(px, pz, 0.5) + m - py
        -- (JS Math.max keeps a NaN and `NaN > 0 ? lift : 0` then gives 0; NaN comparisons are not IEEE here)
        local bad = isnan(lift)
        for a = -1, 1, 2 do
            for b = -1, 1, 2 do
                local ka = hw * a * cr - hh * b * sr
                local kb = hw * a * sr + hh * b * cr        -- (the corner, turned with the horizon's tilt)
                local nx = px + fx * near + rx * ka + ux * kb
                local ny = py + fy * near + uy * kb
                local nz = pz + fz * near + rz * ka + uz * kb
                local l = H(nx, nz, 0.5) + m - ny
                if isnan(l) then bad = true elseif l > lift then lift = l end
            end
        end
        if bad then return 0 end
        return (lift > 0) and lift or 0
    end

    local _py = {}

    --- strength of the mogul field at (x, z)
    function C.bumps(x, z)
        local c = at(-z, _py)
        return (c.mog > 0.01) and c.mog * mogField(x - c.cx, -z, c.hw) or 0
    end

    --- how far up into the mountain's own country a point lies (0 on the run and its shoulders, 1 high on the walls)
    function C.mountain(x, z)
        local c = at(-z)
        local u = x - c.cx
        local e = edgeE(-z, u, abs(u) - c.hw, c.hw)
        return smooth(30, 900, e)
    end

    --- Surface normal from 4 height samples d apart (default 0.3). Returns nx, ny, nz (the original returned a
    --- shared array).
    function C.normal(x, z, d)
        d = d or 0.3
        local H = C.height
        local hx = H(x + d, z, 0.5) - H(x - d, z, 0.5)
        local hz = H(x, z + d, 0.5) - H(x, z - d, 0.5)
        local nx, nz = -hx / (2 * d), -hz / (2 * d)
        local l = jshypot(nx, 1, nz)
        return nx / l, 1 / l, nz / l
    end

    -- ------------------------------------------------------------ trees: one candidate per jittered cell (L852-948)

    local _ridge, _enc = 0, 0

    --- trees keep clear of a drop (its run-in, face and landing) and stand off a boulder
    local function clearAt(s, u)
        local fb = FEATS[floor(s / 32)]
        if not fb then return 1 end
        local k = 1
        for i = 1, #fb do
            local f = fb[i]
            if f.kind == 'drop' then
                if s > f.s - 6 and s < f.s + f.len + 22 then k = min(k, smooth(f.wid * 0.5 + 4, f.wid * 0.5 + 10, abs(u - f.u))) end
            elseif f.kind == 'rock' then
                k = min(k, smooth(f.rad + 0.5, f.rad + 3, jshypot(s - f.cs, u - f.u)))
            end
        end
        return k
    end

    --- (Variants 'rclear' b) the lines the run is built round stay clear of trees
    local function keepClear(s, u, c)
        local k = 1
        local au = abs(u)
        if c.gul > 0.3 then
            local a = abs(u - c.goff)
            local r = (c.gU > 0.5) and ((UF + UW) * c.gw + 1) or (c.gw * 1.3)
            k = k * (1 - smooth(0.3, 1.5, c.gul) * (1 - smooth(r, r + 3, a)))
        end
        -- the run itself is bare snow from edge to edge, except the glade
        k = k * lerp(smooth(c.hw - 1, c.hw + 1.5, au), 1, smooth(0.3, 0.7, c.glade))
        if c.mog > 0.05 then
            k = k * lerp(1, smooth(4.5, 8, abs(u - 0.5 * c.hw * vn1z(s / 105 + 7.3, Z1_MOG))), smooth(0.05, 0.3, c.mog))
        end
        local b0 = floor(s / 32)
        for b = b0 - 1, b0 + 2 do
            local fb = FEATS[b]
            if fb then
                for i = 1, #fb do
                    local f = fb[i]
                    if f.kind == 'kicker' then
                        local mark = f.mark
                        if s > f.s - (mark and 60 or 25) and s < f.s + f.len + (mark and 35 or 15) then
                            k = k * smooth(f.wid * 0.5 + (mark and 3 or 2.5), f.wid * 0.5 + (mark and 7 or 5), abs(u - f.u))
                        end
                    end
                end
            end
        end
        return k
    end

    --- how densely trees stand at (x, z), 0..1
    function C.treeDensity(x, z)
        local s = -z
        if s < -400 then return 0 end
        local c = at(s)
        local u = x - c.cx
        local au = abs(u)
        local e, _, lb = edgeE(s, u, au - c.hw, c.hw)
        local d = 0
        if e > 3 then
            local patch = 0.55 + 0.45 * vn2z(x / 70, z / 70, Z2_21)
            d = c.forest * smooth(3, 26, e) * smooth(-0.25, 0.25, patch - 0.42)
            -- the apron is open forest, with lanes running down the fall line between the trees
            if e < APRON + 40 then
                local ln = abs(vn2z(x / 13, z / 70, Z2_28)) + 0.5 * abs(vn2z(x / 29, z / 140, Z2_29))
                d = d * ((0.55 + 0.45 * smooth(APRON * 0.7, APRON + 40, e)) * smooth(0.08, 0.22, ln))
            end
            -- an island between the run and a lane is forest
            if lb > 0 then
                local v = c.forest * 0.9 * lb * smooth(2, 5, e) * smooth(-0.35, 0.1, patch - 0.42)
                if v > d then d = v end
            end
            d = d * (1 - smooth(260, 620, e + 120 * vn2z(x / 300, z / 300, Z2_22)))       -- tree line
            d = d * (1 - c.ridge * smooth(0, 30, e))
        end
        -- (classic layout) a lane through the forest: the trees stand close at its edges
        if c.enc > 0.01 and e > 0.8 then
            local pt = 0.55 + 0.45 * vn2z(x / 70, z / 70, Z2_21)
            local v = c.enc * smooth(0.8, 4.5, e) * (0.8 + 0.2 * pt) * (1 - smooth(70, 140, e))
            if v > d then d = v end
        end
        -- (and the U gully: a row of trees along each rim)
        if c.gU > 0.01 then
            local a = abs(u - c.goff)
            local r = (UF + UW) * c.gw
            local v = 0.6 * c.gU * smooth(r + 2, r + 5, a) * (1 - smooth(r + 12, r + 20, a)) * smooth(-0.3, 0.2, vn2z(x / 17, z / 29, Z2_30))
            if v > d then d = v end
        end
        if c.glade > 0.01 then
            local lane = vn2z(x / 19, z / 46, Z2_23)
            local cl = vn2z(x / 55, z / 55, Z2_24)
            local g = c.glade * smooth(0.02, 0.36, lane) * smooth(-0.5, 0.1, cl) * smooth(c.hw + 6, c.hw - 8, au)
            if g * 0.46 > d then d = g * 0.46 end
        end
        -- lone groups standing out on the run itself
        if au < c.hw and s > 150 then
            local lane = 0.42 * c.hw * vn1z(s / 150 + 2.3, Z1_ISL)
            local isl = vn2z(x / 30 + 7.1, z / 46, Z2_26)
            local g = c.forest * smooth(0.50, 0.66, isl) * smooth(6, 11, abs(u - lane)) * smooth(150, 230, s) * (1 - c.ridge)
            local v = g * 0.7 * C.isl * (1 - c.enc)
            if v > d then d = v end
        end
        -- the ridge: wind-stunted spruce in loose groups along both edges of the crest
        _ridge, _enc = c.ridge, c.enc
        if c.ridge > 0.01 then
            local g = c.ridge * smooth(c.hw - 4.5, c.hw - 1.5, au) * smooth(c.hw + 8, c.hw + 3, au) * smooth(-0.2, 0.4, vn2z(x / 21, z / 34, Z2_27))
            if g * 0.55 > d then d = g * 0.55 end
        end
        if d > 0 and e < 14 then d = d * clearAt(s, u) end
        if d > 0 and au < c.hw + 6 then d = d * keepClear(s, u, c) end
        if s < 60 then d = d * smooth(8, 60, s + au) end       -- keep the start gate clear
        return d
    end

    local _t = { x = 0, z = 0, h = 0, r = 0, variant = 0, rot = 0, ok = false }

    --- The tree candidate of grid cell (ci, cj) (integers, cells of TREE_CELL m), written into out (default: a shared
    --- table): ok, x, z, h, r (trunk radius), variant (0..4), rot, seed.
    function C.treeInCell(ci, cj, out)
        out = out or _t
        out.ok = false
        local h0 = hash2U(ci, cj)
        local x = (ci + 0.15 + 0.7 * (h0 & 0xffff) / 65536) * TREE_CELL
        local z = (cj + 0.15 + 0.7 * (h0 >> 16) / 65536) * TREE_CELL
        local d = C.treeDensity(x, z)
        if d <= 0.01 then return out end
        local h1 = hashU(h0 + 0x51ed27)
        if (h1 & 0xffff) / 65536 > d * 0.9 then return out end
        local r2 = ((h1 >> 16) & 0xff) / 255
        local r3 = (h1 >> 24) / 255
        out.ok = true; out.x = x; out.z = z
        out.h = (6.5 + 9.5 * r2 * r2 + 2.5 * r3) * (1 - 0.6 * _ridge) * (1 + 0.4 * _enc)      -- (old, tall forest along a lane)
        out.r = out.h * 0.17
        out.variant = (h0 >> 5) % 5
        out.rot = r3 * TAU
        out.seed = h1
        return out
    end

    -- adjacent queries share the nine tree cells around them: 64 x 64 cache
    local function nearbyTree(ci, cj)
        local index = (cj & 63) * 64 + (ci & 63) + 1
        local cell = nearbyCells[index]
        if not cell or cell.ci ~= ci or cell.cj ~= cj then
            if not cell then cell = {}; nearbyCells[index] = cell end
            C.treeInCell(ci, cj, cell)
            cell.ci = ci; cell.cj = cj
        end
        return cell
    end

    --- Closest trunk to (x, z) in the 3 x 3 cells around it, written into out: ok, x, z, h, r, d (distance), soft.
    function C.nearTree(x, z, out)
        out = out or {}
        out.ok = false
        -- (non-finite position: no tree, as in JS for x; for a NaN / -inf z JS overflows the stack instead)
        if isnan((x - x) + (z - z)) then return out end
        local ci, cj = floor(x / TREE_CELL), floor(z / TREE_CELL)
        local best = 1e9
        for a = -1, 1 do
            for b = -1, 1 do
                local t = nearbyTree(ci + a, cj + b)
                if t.ok then
                    local d = jshypot(t.x - x, t.z - z)
                    if d < best then best = d; out.ok = true; out.x = t.x; out.z = t.z; out.h = t.h; out.r = t.r; out.d = d; out.soft = false end
                end
            end
        end
        -- (the saplings that mark a jump bend and shed their snow, they stop no one: soft. Off while Gates draws flags)
        if C.markerTrees then
            C.markers(-z - 8, -z + 8, function(mx, mz, mh)
                local d = jshypot(mx - x, mz - z)
                if d < best then best = d; out.ok = true; out.x = mx; out.z = mz; out.h = mh; out.r = mh * 0.17; out.d = d; out.soft = true end
            end)
        end
        return out
    end

    --- The spruce saplings that mark a jump: a pair where the run-in begins and a pair beside the lip.
    --- Calls fn(x, z, height, turn, feature) for each, for the jumps whose lip lies in [s0, s1].
    function C.markers(s0, s1, fn)
        if s1 >= I.planned() then I.planTo(s1 + 3000) end
        for b = floor(s0 / 32), floor((s1 + 24) / 32) do
            local fb = FEATS[b]
            if fb then
                for i = 1, #fb do
                    local f = fb[i]
                    if f.mark then
                        local sl = f.s + f.len * 0.94
                        if floor(sl / 32) == b then        -- (counted in the bucket that holds its lip)
                            if f.mx == nil then
                                f.mx = at(sl, _py).cx + f.u
                                f.mx0 = at(f.s + 1, _py).cx + f.u
                                f.mo = f.wid * 0.5 + 3.4
                                f.mh = 3.5 + 0.7 * fmod(f.s * 0.37, 1)
                            end
                            fn(f.mx - f.mo, -sl, f.mh, f.s * 1.3, f)
                            fn(f.mx + f.mo, -sl + 0.6, f.mh * 0.9, f.s * 2.9, f)
                            fn(f.mx0 - f.mo, -f.s - 1, f.mh * 0.82, f.s * 4.1, f)
                            fn(f.mx0 + f.mo, -f.s - 1.5, f.mh * 0.95, f.s * 5.3, f)
                        end
                    end
                end
            end
        end
    end

    -- ------------------------------------------------------------ rocks (L511-547; none on the home mountain)

    --- where a boulder shows bare rock (0..1)
    function C.rockAt(x, z)
        local s = -z
        local fb = FEATS[floor(s / 32)]
        if not fb then return 0 end
        local u = nil
        local k = 0
        for i = 1, #fb do
            local f = fb[i]
            if f.kind == 'rock' and not f.snow then
                if u == nil then u = x - at(s, _py).cx end
                local v = smooth(1.2, 0.85, jshypot((s - f.cs) * ((s < f.cs) and 0.45 or 1), u - f.u) / f.rad)
                if v > k then k = v end
            end
        end
        return k
    end

    local ROCK_WALL = 0.45
    local function rockQ0(f)        -- the q at which the drawn rock stands ROCK_WALL high
        if f.q0 == nil then
            local a, b = 0, 1
            for _ = 1, 18 do
                local q = (a + b) * 0.5
                local hr = f.h * (0.45 * sqrt(1 - q * q) + 0.55 * smooth(1, 0.5, q))
                if hr > ROCK_WALL then a = q else b = q end
            end
            f.q0 = (f.h > ROCK_WALL) and a or 0
        end
        return f.q0
    end

    --- A boulder standing more than ROCK_WALL above the snow is a wall: fills o with the point on its foot nearest
    --- (x, z) (o.x, o.z), its outward normal (o.nx, o.nz) and o.h, and returns the rock feature (nil where none).
    function C.rockHit(x, z, o)
        local s = -z
        local fb = FEATS[floor(s / 32)]
        if not fb then return nil end
        local c = at(s, _py)
        local u = x - c.cx
        for i = 1, #fb do
            local f = fb[i]
            if f.kind == 'rock' and not f.snow then
                local q0 = rockQ0(f)
                if q0 > 0 then
                    local k = (s < f.cs) and 0.45 or 1
                    local ds, du = (s - f.cs) * k, u - f.u
                    local q = jshypot(ds, du) / f.rad
                    -- (JS `if (q >= q0) continue` and `q > 1e-4 ? ...`: a NaN q (NaN x) goes on, as not far.
                    -- Exact here, where NaN comparisons are not IEEE)
                    local qn = isnan(q)
                    if q < q0 or qn then
                        local far = q > 1e-4 and not qn
                        local g = far and q0 / q or 0
                        local gs = far and ds or -1
                        local gu = far and du or 0
                        o.x = c.cx + f.u + (far and du * g or 0)
                        o.z = -(f.cs + (far and ds * g or -q0 * f.rad) / k)
                        local nx, nz = gu, -gs * k
                        local l = jshypot(nx, nz)
                        if l == 0 or isnan(l) then l = 1 end
                        o.nx = nx / l; o.nz = nz / l; o.h = f.h
                        return f
                    end
                end
            end
        end
        return nil
    end
end
