-- Grains: the glinting crystals and the clumps in thrown snow (port of Cold Smoke src/10b_grains.js).
--   crystals - single plates a millimetre or two across: they outrun the smoke, ride the air and settle; most of the time
--              a faint point of forward-scattered light, now and then a flash (a chance event per slice of time).
--   clumps   - lumps of the surface a few centimetres across: true arcs, a lit and a shaded side, tumbling, shedding a
--              wisp, bursting where they come down (worked out as they are thrown: Course.height), leaving a pock.
-- Both are fed by the spray's emission events (Spray.onEmit) and can be thrown directly (Grains.crystals / clumps).
-- Same constants and the same RNG(4211) stream as the original; original frame, world coordinates.
--
-- Use: Grains.init(scene, Spray) after Spray.init; Grains.step(gameT) and Grains.frame(gameT, dt) once a frame (after
-- Spray.frame); Grains.reset() with Spray.reset(). Spray.frame calls Grains.pump(gameT) before its flush: the work
-- thrown into the future (lazy crystal batches, clumps on a tape) is done there, by the frame it can first be seen.

local MU = require("core.MathUtil")
local Course = require("core.Course")
local Globals = require("render.Globals")
-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function setV4(m, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    m:SetShaderParameter(name, V4S)
end
local SprayRing = require("fx.SprayRing")
local SprayMesh = require("fx.SprayMesh")

local floor, abs, sqrt, exp, min, max = math.floor, math.abs, math.sqrt, math.exp, math.min, math.max
local cos, sin = math.cos, math.sin
local lerp, smooth, TAU = MU.lerp, MU.smooth, MU.TAU

local G = {
    NC = 49152, NK = 8192, enabled = true,
    -- the crystals' light: how many flash in a slice of time (toward the sun), how bright a flash is, the forward glow
    flashP = 0.16, flashK = 70, glowK = 0.05, lampK = 9, shutK = 0.5, clumpShut = 1.5,
    -- (occK: how much of the cloud's optical depth in front of a crystal hides it; rmin: smallest radius, px at 1170)
    occK = 0.6, rmin = 0.75,
    -- (gritK: how bright a grain is just for being white snow in the sun, between its flashes)
    gritK = 0.25,
    stats = { crystals = 0, clumps = 0, impacts = 0, deposits = 0, live = 0, liveK = 0 },
}
-- Variants (05 D4: defaults only): sparkle 'b', clumps 'b'
local GRK, SPK, CLK, GNK = 1, 1, 1, 1
local poolK = 1
local impacts = {}          -- clumps on their way down: when and where each lands (for the pock it leaves)

---@type table|nil
local crystalsR, clumpsR = nil, nil
local Spray = nil

-- ---------------------------------------------------------------- the RNG
-- The original's RNG(4211): mulberry32, the same bits as MU.RNG, with its state in reach. The state is a counter
-- (+0x6D2B79F5 a draw), so the draws a batch of crystals will take can be skipped now (exactly) and drawn later from
-- the state the batch starts at (draw11), and every other draw keeps its value.
local INC, M32 = 0x6D2B79F5, 0xffffffff
local rs = 4211
local function rnd()
    local a = (rs + INC) & M32
    rs = a
    local t = ((a ~ (a >> 15)) * (a | 1)) & M32
    t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    return ((t ~ (t >> 14)) & M32) / 4294967296.0
end
local DRAWS = 11            -- draws a crystal takes (10 in the batch loop, then u)
-- the 11 draws of one crystal from state a, in order (one call instead of eleven): the state after, then the draws
local function draw11(a)
    local t, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r1 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r2 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r3 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r4 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r5 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r6 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r7 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r8 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r9 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r10 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    a = (a + INC) & M32; t = ((a ~ (a >> 15)) * (a | 1)) & M32; t = t ~ ((t + (((t ~ (t >> 7)) * (t | 61)) & M32)) & M32)
    r11 = ((t ~ (t >> 14)) & M32) / 4294967296.0
    return a, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11
end

-- ---------------------------------------------------------------- crystals

-- m crystals of one batch drawn from RNG state st (returns the state after them): the original G.crystals loop and
-- crystal() with the same expressions in the same order. Positions, velocities world; brake = how far the air lets
-- the throw carry, vs = the speed it settles at, life (s), light (pw / div).
local function drawCrystals(st, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div)
    local ring = crystalsR
    local an = ring.anchor
    local ax, ay, az = an[1], an[2], an[3]
    local third = 1 / 3
    for _ = 1, m do
        local d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, u
        st, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, u = draw11(st)
        local a = d1 * TAU
        local b = d2 * 2 - 1
        local s = sqrt(1 - b * b)
        local rr = r * d3 ^ third
        local g = 0.65 + 0.7 * d4
        local jx, jy, jz = cos(a) * s, b, sin(a) * s
        local js = sp * sqrt(d5)
        local t0 = t + dt * d6
        local br = brake * (0.6 + 0.8 * d7)
        local vv = vs1 + (vs2 - vs1) * d8 ^ 1.5
        local lf = life * (0.6 + 0.8 * d9)
        local pwr = pw * (0.5 + d10) / div
        ring:put(Vector4(px + jx * rr - ax, py + jy * rr - ay, pz + jz * rr - az, t0),
            Vector4(vx * g + jx * js, vy * g + jy * js, vz * g + jz * js, u), Vector4(br, vv, lf, pwr), nil, t0, lf)
    end
    return st
end

-- Batches launching later wait here as { state, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt,
-- div }: a record cannot be seen before its launch (the shader draws 0 < age < life), so a batch is drawn by the
-- frame whose clock passes its first launch time (G.pump), and before that a few hundred a frame (G.lazyBudget).
local lazy = {}
G.lazyBudget = 160          -- crystals drawn ahead of time per frame (~0.5 ms)
G.lazyLead = 0.6            -- ... of batches launching within this many seconds (records waiting in the ring early
                            -- would shift which ones an overfull ring overwrites)

local function clockNow()
    local S = Spray
    if S and S.clock then return S.clock() end
    return -math.huge
end

-- m crystals (count already drawn): at once when they launch by now, else as a batch for later
local function crystalsN(m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div)
    if m <= 0 then return end
    G.stats.crystals = G.stats.crystals + m
    if t < clockNow() then
        rs = drawCrystals(rs, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div)
        return
    end
    lazy[#lazy + 1] = { rs, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div }
    rs = (rs + DRAWS * m * INC) & M32
end
-- the same for a batch whose draws were set aside earlier (state st: a clump thrown into the future, see below)
local function crystalsAt(st, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div)
    if m <= 0 then return end
    G.stats.crystals = G.stats.crystals + m
    if t < clockNow() then
        drawCrystals(st, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div)
        return
    end
    lazy[#lazy + 1] = { st, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, vs1, vs2, pw, dt, div }
end

-- draw k crystals of batch q (all when k >= its count); false when it is used up
local function drawBatch(q, k)
    local m = q[2]
    if k > m then k = m end
    q[1] = drawCrystals(q[1], k, q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10], q[11], q[12], q[13], q[14], q[15],
        q[16], q[17], q[18])
    q[2] = m - k
    return m - k > 0
end

-- every waiting batch whose first launch is before `now`, then up to G.lazyBudget crystals of the next ones to launch
-- (within G.lazyLead s)
local function pumpCrystals(now)
    local n = #lazy
    if n == 0 then return end
    local k = 0
    for i = 1, n do
        local q = lazy[i]
        if q[3] < now then drawBatch(q, q[2]) else k = k + 1; lazy[k] = q end
    end
    for i = k + 1, n do lazy[i] = nil end
    local budget = G.lazyBudget
    local lead = now + G.lazyLead
    while budget > 0 and k > 0 do
        local bi, bt = 1, lazy[1][3]
        for i = 2, k do if lazy[i][3] < bt then bi, bt = i, lazy[i][3] end end
        if bt >= lead then break end
        local q = lazy[bi]
        local take = q[2] < budget and q[2] or budget
        budget = budget - take
        if not drawBatch(q, take) then
            table.remove(lazy, bi)
            k = k - 1
        end
    end
end

--- Grains.crystals(t, p, v, n, opts): n crystals thrown from about p (world) at about v. opts: spread (m/s, 0.6),
--- r (m round p, 0.1), life (s, 3), brake (m, 1.6), vs ({slowest, fastest}, {0.3, 1.0}), power (1), dt (spread in time)
function G.crystals(t, p, v, n, opts)
    if not crystalsR or not G.enabled then return 0 end
    local o = opts or {}
    local sp = o.spread ~= nil and o.spread or 0.6
    local r = o.r ~= nil and o.r or 0.1
    local life = (o.life ~= nil and o.life ~= 0) and o.life or 3
    local brake = (o.brake ~= nil and o.brake ~= 0) and o.brake or 1.6
    local vs = o.vs or { 0.3, 1.0 }
    local pw = (o.power ~= nil and o.power ~= 0) and o.power or 1
    local dt = o.dt or 0
    local qk = Spray and Spray.quality.glitter or 1
    local m = n * SPK * poolK * qk
    local whole = floor(m)
    m = whole + (rnd() < m - whole and 1 or 0)
    crystalsN(m, t, p[1], p[2], p[3], v[1], v[2], v[3], sp, r, life, brake, vs[1], vs[2], pw, dt, sqrt(poolK * qk))
    return m
end

-- ---------------------------------------------------------------- clumps

local GR = 9.81
-- The snow under the arcs: Course.height on a 0.25 m lattice, bilinear. The march below asks ~500 times a frame in
-- hard turns and Course.height costs ~7 us in Lua (~3 ms a frame); the lattice is kept across frames (the spray comes
-- down on the same few metres frame after frame) and rebuilt for a new mountain. Error: ~0 on groomed snow, under a
-- centimetre on moguls (curvature x cell^2 / 8), i.e. a clump comes down a fraction of a millisecond sooner or later.
local HCELL = 0.25
local hc, hcN, hcSeed = {}, 0, nil
local function hNode(ix, iz)
    local k = ix * 67108864 + iz
    local h = hc[k]
    if h == nil then
        h = Course.height(ix * HCELL, iz * HCELL, 0.5)
        hc[k] = h
        hcN = hcN + 1
    end
    return h
end
local function groundH(x, z)
    if hcSeed ~= Course.seed or hcN > 40000 then hc, hcN, hcSeed = {}, 0, Course.seed end
    local fx, fz = x / HCELL, z / HCELL
    local ix, iz = floor(fx), floor(fz)
    fx, fz = fx - ix, fz - iz
    local h00, h10 = hNode(ix, iz), hNode(ix + 1, iz)
    local h01, h11 = hNode(ix, iz + 1), hNode(ix + 1, iz + 1)
    return (h00 + (h10 - h00) * fx) * (1 - fz) + (h01 + (h11 - h01) * fx) * fz
end
G.groundH = groundH
-- When it comes down: march its arc against the snow, then close in on the crossing. The arc is the clump shader's
-- closed form p + (v - vT) tau (1 - e^(-t/tau)) + vT t, with p = (px, py, pz), v - vT = (dx, dy, dz), vT = (wx, wy, wz);
-- groundH is inlined with the cell's four heights kept while the arc stays in it (the same nodes, the same sums).
local function impactT(px, py, pz, dx, dy, dz, wx, wy, wz, tau, dt, nb)
    if hcSeed ~= Course.seed or hcN > 40000 then hc, hcN, hcSeed = {}, 0, Course.seed end
    local cx, cz, h00, h10, h01, h11 = nil, nil, 0, 0, 0, 0
    local ta, tb = 0, 0
    local t = dt
    while t < 3.5 do
        local f = tau * (1 - exp(-t / tau))
        local x, y, z = px + dx * f + wx * t, py + dy * f + wy * t, pz + dz * f + wz * t
        local fx, fz = x / HCELL, z / HCELL
        local ix, iz = floor(fx), floor(fz)
        fx, fz = fx - ix, fz - iz
        if ix ~= cx or iz ~= cz then
            cx, cz = ix, iz
            h00, h10, h01, h11 = hNode(ix, iz), hNode(ix + 1, iz), hNode(ix, iz + 1), hNode(ix + 1, iz + 1)
        end
        if y <= (h00 + (h10 - h00) * fx) * (1 - fz) + (h01 + (h11 - h01) * fx) * fz then tb = t; break end
        ta = t
        t = t + dt
    end
    if tb == 0 then return 3.5 end
    for _ = 1, nb do
        local tm = 0.5 * (ta + tb)
        local f = tau * (1 - exp(-tm / tau))
        local x, y, z = px + dx * f + wx * tm, py + dy * f + wy * tm, pz + dz * f + wz * tm
        local fx, fz = x / HCELL, z / HCELL
        local ix, iz = floor(fx), floor(fz)
        fx, fz = fx - ix, fz - iz
        if ix ~= cx or iz ~= cz then
            cx, cz = ix, iz
            h00, h10, h01, h11 = hNode(ix, iz), hNode(ix + 1, iz), hNode(ix, iz + 1), hNode(ix + 1, iz + 1)
        end
        if y <= (h00 + (h10 - h00) * fx) * (1 - fz) + (h01 + (h11 - h01) * fx) * fz then tb = tm else ta = tm end
    end
    return tb
end
local function windNow()
    local CO = package.loaded["camera.CameraOut"]
    local w = CO and CO.state and CO.state.wind
    if w then return w[1], w[3] end
    return 1.2, 0.4
end

-- Clumps thrown into the future (a bough's load comes off 0.08 s after the bomb, a landing ring a second later, every
-- piece a big clump breaks into where it lands): nothing of them is seen before their launch (the shader draws
-- 0 < age), so the arc march, the records, their puffs and crystals can wait for the frame whose clock passes the
-- launch (G.pump; before that a few a frame). Every draw they take is made NOW, in the original order, onto a tape:
-- Grains' own, the spray's three for each puff (Spray.puffDraw), and for each batch of crystals its count draw and the
-- state its crystals start at (the stream skips them). The clump is then made from the tape (`tape` set: R = tnext),
-- the same function and the same sums as a clump made at once. A tape also carries the wind the clump was thrown in
-- and where it finishes in the original order (`cseq`: the pocks are left in that order).
local tape, tp = nil, 0
local twx, twz = 0.0, 0.0
local function tnext() tp = tp + 1; return tape[tp] end
local cseq = 0
local jobs = {}             -- { t0, p, v, size, o, tape, wind x, wind z }
G.clumpBudget = 4           -- clumps of the next to launch made per frame ahead of time

local function pieceOpts(pow) return { trail = false, burst = 0.5, split = false, powder = pow } end

-- the count draw of a batch of crystals (G.crystals with its options): onto the tape with the state and the light
local function tapeCrystals(T, cnt)
    local n = #T
    if not crystalsR or not G.enabled then T[n + 1], T[n + 2], T[n + 3] = 0, 0, 1; return end
    local qk = Spray and Spray.quality.glitter or 1
    local m = cnt * SPK * poolK * qk
    local whole = floor(m)
    m = whole + (rnd() < m - whole and 1 or 0)
    T[n + 1], T[n + 2], T[n + 3] = m, rs, sqrt(poolK * qk)
    rs = (rs + DRAWS * m * INC) & M32
end
-- every draw clump() takes, in its order (it must follow clump() draw for draw)
local function tapeClump(T, size, o)
    local n = #T
    T[n + 1], T[n + 2], T[n + 3], T[n + 4] = rnd(), rnd(), rnd(), rnd()     -- vt, u, spin's sign, spin
    local S = Spray
    if S and o.trail ~= false and size > 0.02 then
        local nt = size > 0.045 and 2 or 1
        for _ = 1, nt do
            n = #T
            T[n + 1] = rnd()                                                -- tk
            T[n + 2], T[n + 3], T[n + 4] = S.puffDraw()
        end
        T[#T + 1] = rnd()                                                   -- tc
        tapeCrystals(T, 2 + 40 * size)
    end
    if S and o.burst ~= 0 then
        local b = (o.burst ~= nil and o.burst ~= 0) and o.burst or 1
        n = #T
        T[n + 1], T[n + 2] = rnd(), rnd()                                    -- up, f
        T[n + 3], T[n + 4], T[n + 5] = S.puffDraw()
        tapeCrystals(T, (5 + 160 * size) * b)
    end
    local pow = o.powder or 0
    if o.split ~= false and size > 0.045 and pow < 0.5 then
        local d = rnd()
        T[#T + 1] = d
        if d < 0.7 then
            local d2 = rnd()
            T[#T + 1] = d2
            local np = 2 + (d2 < 0.4 and 1 or 0)
            for _ = 1, np do
                n = #T
                T[n + 1], T[n + 2], T[n + 3] = rnd(), rnd(), rnd()            -- an, sk, vy
                local d4 = rnd()
                T[n + 4] = d4                                               -- sz
                tapeClump(T, size * (0.35 + 0.25 * d4), pieceOpts(pow))
            end
        end
    end
    cseq = cseq + 1
    T[#T + 1] = cseq
end

-- a pock to leave at time t, in the original order (q)
local function impactAt(q, t, ipx, ipy, ipz, d1, d3, size, pow)
    local m = { t = t, p = { ipx, ipy, ipz }, d = { d1, d3 }, s = size, pow = pow, q = q }
    local i = #impacts
    while i >= 1 and impacts[i].q > q do i = i - 1 end
    table.insert(impacts, i + 1, m)
end

-- G.crystals(t, {px, py, pz}, {vx, vy, vz}, cnt, {spread = sp, r = r, life = life, brake = brake}) of a clump: now, or
-- from the tape
local function clumpCrystals(t, px, py, pz, vx, vy, vz, cnt, sp, r, life, brake)
    if tape then
        local m, st, div = tnext(), tnext(), tnext()
        crystalsAt(st, m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, 0.3, 1.0, 1, 0, div)
        return
    end
    if not crystalsR or not G.enabled then return end
    local qk = Spray and Spray.quality.glitter or 1
    local m = cnt * SPK * poolK * qk
    local whole = floor(m)
    m = whole + (rnd() < m - whole and 1 or 0)
    crystalsN(m, t, px, py, pz, vx, vy, vz, sp, r, life, brake, 0.3, 1.0, 1, 0, sqrt(poolK * qk))
end

local function puffNow(S, t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake)
    if tape then
        local u = tnext()
        local ra = tnext()
        local rb = tnext()
        S.puffWith(u, ra, rb, t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake)
    else
        S.puff(t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake)
    end
end

local throw

-- one clump: p, v world; size = across (m). o: trail (a wisp shed on the way, default true), burst (its puff where it
-- lands, 1), powder 0..1, split (may break into pieces, true), nodep (granule: no mark where it lands)
local function clump(t0, p, v, size, o)
    local R = tape and tnext or rnd
    local vt = 7 + 5 * sqrt(min(size / 0.08, 1)) * (0.8 + 0.4 * R())
    local tau = vt / GR
    local w1, w3
    if tape then w1, w3 = twx, twz else w1, w3 = windNow() end
    local wk = 0.12
    local wx, wy, wz = w1 * wk, -vt, w3 * wk
    local px, py, pz = p[1], p[2], p[3]
    local dx, dy, dz = v[1] - wx, v[2] - wy, v[3] - wz
    local T = o.nodep and impactT(px, py, pz, dx, dy, dz, wx, wy, wz, tau, 0.08, 4)
        or impactT(px, py, pz, dx, dy, dz, wx, wy, wz, tau, 0.03, 6)
    local u = R()
    local spin = (R() < 0.5 and -1 or 1) * (3 + 12 * R())
    G.stats.clumps = G.stats.clumps + 1
    local a = clumpsR.anchor
    clumpsR:rec(Vector4(px - a[1], py - a[2], pz - a[3], t0), Vector4(v[1], v[2], v[3], u),
        Vector4(tau, vt, T, size), Vector4(wx, wz, spin, 0))
    clumpsR:times(t0, T)
    local ex = exp(-T / tau)
    local fT = tau * (1 - ex)
    local ipx, ipy, ipz = px + dx * fT + wx * T, py + dy * fT + wy * T, pz + dz * fT + wz * T
    local vi1, vi2, vi3 = dx * ex + wx, dy * ex + wy, dz * ex + wz
    local pow = o.powder or 0
    local S = Spray
    -- it sheds as it goes: a wisp or two of smoke left hanging along its arc, and a crumb or two that glitter after it
    if S and o.trail ~= false and size > 0.02 then
        local nt = size > 0.045 and 2 or 1
        for k = 1, nt do
            local tk = T * (k / (nt + 1)) * (0.7 + 0.3 * R())
            local ek = exp(-tk / tau)
            local fk = tau * (1 - ek)
            puffNow(S, t0 + tk, px + dx * fk + wx * tk, py + dy * fk + wy * tk, pz + dz * fk + wz * tk,
                (dx * ek + wx) * 0.12, (dy * ek + wy) * 0.12, (dz * ek + wz) * 0.12, 0.88, 0.02 + 0.35 * size,
                0.25 + 9 * size, 1.4, 0.45, 0.3)
        end
        local tc = t0 + T * 0.5 * R()
        local tq = T * 0.4
        local fq = tau * (1 - exp(-tq / tau))
        clumpCrystals(tc, px + dx * fq + wx * tq, py + dy * fq + wy * tq, pz + dz * fq + wz * tq, vi1 * 0.1, 0.2, vi3 * 0.1,
            2 + 40 * size, 0.3, 0.05, 2, 1.6)
    end
    if S and o.burst ~= 0 then
        -- where it lands: it bursts. On hard snow into a low puff and a skitter of crumbs; in powder it plunges
        local b = (o.burst ~= nil and o.burst ~= 0) and o.burst or 1
        local up = lerp(0.35, 1.1, pow) * (0.7 + 0.6 * R())
        local h = 0.25 + 0.15 * pow
        local f = 0.55 + 0.3 * R()
        puffNow(S, t0 + T, ipx, ipy + 0.03, ipz, vi1 * h, up, vi3 * h, f, 0.03 + 0.9 * size,
            min(1.4 + 38 * size, 4.5) * b * (0.8 + 0.5 * pow), 1, 0.6 + 0.4 * pow, 0.5)
        clumpCrystals(t0 + T, ipx, ipy + 0.03, ipz, vi1 * 0.15, 0.6 + 0.6 * pow, vi3 * 0.15, (5 + 160 * size) * b, 0.9, 0.04,
            1.8, 0.6)
    end
    if o.split ~= false and size > 0.045 and pow < 0.5 and R() < 0.7 then
        -- a big one on firm snow does not stop where it hits: it breaks, and the pieces skip on down the slope
        local np = 2 + (R() < 0.4 and 1 or 0)
        for _ = 1, np do
            local an = (R() - 0.5) * 1.2
            local ca, sa = cos(an), sin(an)
            local sk = 0.3 + 0.25 * R()
            local vx, vz = (vi1 * ca - vi3 * sa) * sk, (vi1 * sa + vi3 * ca) * sk
            local vy = abs(vi2) * (0.15 + 0.2 * R()) + 0.4
            local sz = size * (0.35 + 0.25 * R())
            throw(t0 + T, { ipx, ipy + 0.03, ipz }, { vx, vy, vz }, sz, pieceOpts(pow))
        end
    end
    local q
    if tape then q = tnext() else cseq = cseq + 1; q = cseq end
    if not o.nodep then impactAt(q, t0 + T, ipx, ipy, ipz, vi1, vi3, size, pow) end
    return T
end

-- A granule launched already (the sugar the edge scrapes off: clump(t0, p, v, size, { trail = false, burst = 0,
-- split = false, nodep = true }) made at once) with the wind given: the same draws and sums, without the tables
local function granule(t0, px, py, pz, vx, vy, vz, size, w1, w3)
    local vt = 7 + 5 * sqrt(min(size / 0.08, 1)) * (0.8 + 0.4 * rnd())
    local tau = vt / GR
    local wk = 0.12
    local wx, wy, wz = w1 * wk, -vt, w3 * wk
    local T = impactT(px, py, pz, vx - wx, vy - wy, vz - wz, wx, wy, wz, tau, 0.08, 4)
    local u = rnd()
    local spin = (rnd() < 0.5 and -1 or 1) * (3 + 12 * rnd())
    G.stats.clumps = G.stats.clumps + 1
    local a = clumpsR.anchor
    clumpsR:rec(Vector4(px - a[1], py - a[2], pz - a[3], t0), Vector4(vx, vy, vz, u),
        Vector4(tau, vt, T, size), Vector4(wx, wz, spin, 0))
    clumpsR:times(t0, T)
    cseq = cseq + 1
end

-- a clump thrown at t0: made at once when it is launched already (or while a tape is played: its pieces are on it),
-- else its draws now and the rest when its time comes
throw = function(t0, p, v, size, o)
    if tape or t0 < clockNow() or (Spray and not Spray.puffDraw) then return clump(t0, p, v, size, o) end
    local T = {}
    tapeClump(T, size, o)
    local w1, w3 = windNow()
    jobs[#jobs + 1] = { t0, p, v, size,
        { trail = o.trail, burst = o.burst, split = o.split, nodep = o.nodep, powder = o.powder }, T, w1, w3 }
end

local function runJob(j)
    tape, tp = j[6], 0
    twx, twz = j[7], j[8]
    local ok, err = pcall(clump, j[1], j[2], j[3], j[4], j[5])
    tape = nil
    if not ok then print("[Grains] deferred clump failed: " .. tostring(err)) end
end

--- Grains.clumps(t, p, v, n, size, opts): n clumps of about `size` (m) thrown from about p at about v (world).
--- opts: spread (m/s, 1.0), r (m, 0.15), powder 0..1, trail, burst, split, dt
function G.clumps(t, p, v, n, size, opts)
    if not clumpsR or not G.enabled then return 0 end
    local o = opts or {}
    local sp = o.spread ~= nil and o.spread or 1.0
    local r = o.r ~= nil and o.r or 0.15
    local dt = o.dt or 0
    local m = n * CLK
    local whole = floor(m)
    m = whole + (rnd() < m - whole and 1 or 0)
    for _ = 1, m do
        local a = rnd() * TAU
        local b = rnd() * 2 - 1
        local s = sqrt(1 - b * b)
        local g = 0.75 + 0.55 * rnd()
        local js = sp * sqrt(rnd())
        local jx, jy, jz = cos(a) * s, b, sin(a) * s
        local rr = r * sqrt(rnd())
        -- sizes: most a couple of centimetres, a few the size of a fist
        local sz = min(size * exp(0.5 * (rnd() + rnd() + rnd() - 1.5)), 0.08)
        local t0 = t + dt * rnd()
        throw(t0, { p[1] + jx * rr, p[2] + abs(jy) * rr * 0.3, p[3] + jz * rr }, { v[1] * g + jx * js, v[2] * g + jy * js * 0.6, v[3] * g + jz * js }, sz, o)
    end
    return m
end

--- Once a frame before the rings are flushed (Spray.frame does it, before its own flush, since clumps throw puffs):
--- the clumps thrown into the future whose launch is before `now` (in the order thrown), then G.clumpBudget of the
--- next to launch; then the crystals likewise (every batch launching before `now`, then G.lazyBudget crystals of
--- those launching within G.lazyLead s).
function G.pump(now)
    local n = #jobs
    if n > 0 then
        local k = 0
        local due = nil
        for i = 1, n do
            local j = jobs[i]
            if j[1] < now then due = due or {}; due[#due + 1] = j else k = k + 1; jobs[k] = j end
        end
        for i = k + 1, n do jobs[i] = nil end
        if due then for i = 1, #due do runJob(due[i]) end end
        local budget = G.clumpBudget
        while budget > 0 and #jobs > 0 do
            local bi, bt = 1, jobs[1][1]
            for i = 2, #jobs do if jobs[i][1] < bt then bi, bt = i, jobs[i][1] end end
            local j = table.remove(jobs, bi)
            runJob(j)
            budget = budget - 1
        end
    end
    pumpCrystals(now)
end

--- Each frame: the clumps that have come down by now leave a pock in the snow (Tracks.deposit, when it is there).
function G.step(now)
    if #impacts == 0 then return end
    local Tr = package.loaded["terrain.Tracks"]
    local dep = Tr and type(Tr.deposit) == "function"
    for i = #impacts, 1, -1 do
        local m = impacts[i]
        if m.t <= now then
            table.remove(impacts, i)
            G.stats.impacts = G.stats.impacts + 1
            if dep and now - m.t < 1 then
                local l = MU.hypot(m.d[1], m.d[2]); if l == 0 then l = 1 end
                Tr.deposit("pock", m.p, { m.d[1] / l, m.d[2] / l }, m.s)
                G.stats.deposits = G.stats.deposits + 1
            end
        end
    end
end

-- ---------------------------------------------------------------- fed by the spray (10b_grains.js G.onEmit)

local lastT, accC, accK, accG = -9.0, 0.0, 0.0, 0.0
function G.onEmit(e)
    if not G.enabled or not e or not e.p then return end
    local t0c = os.clock()
    local k = e.kind
    local rate = max(0, min(e.rate or 0, 2.5))
    local pw = e.powder or 0
    local v = e.v or { 0, 0, 0 }
    local sp = MU.hypot(v[1], v[2], v[3])
    local f = e.f or { 0, -1 }
    local r = e.r or { 1, 0 }
    local spread = (e.spread ~= nil and e.spread ~= 0) and e.spread or 0.5
    if k == "carve" or k == "skid" or k == "powder" then
        local dt = e.t - lastT
        lastT = e.t
        dt = (dt > 0 and dt < 0.1) and dt or 1 / 120
        accC = accC + rate ^ 0.9 * 12000 * (0.7 + 0.6 * pw) * dt
        local sk = k == "skid" and 1 or 0
        local hard = max(0, rate - 0.35)
        accK = accK + hard ^ 1.3 * 26 * (0.9 + 2.6 * pw * pw + 0.5 * sk) * dt
        -- the granules: the sugar the edge scrapes off the surface (small solid specks, no mark where they land)
        accG = accG + 220 * smooth(3, 6, sp) * (1 - smooth(0.25, 0.9, pw)) * GNK * dt
        accG = accG + rate ^ 1.1 * 1800 * (0.6 + 0.6 * pw + 0.6 * (1 - smooth(0.25, 0.9, pw))) * smooth(2, 8, sp) * GNK * dt
        if accG >= 1 then
            local n = min(floor(accG), 320)
            accG = accG - floor(accG)
            local nowC = clockNow()
            local w1, w3 = windNow()
            local ex, ey, ez = e.p[1], e.p[2], e.p[3]
            for _ = 1, n do
                local al = lerp(-0.8, 0.5, rnd())
                local g = 0.7 + 0.7 * rnd() ^ 0.8
                local el = (rnd() - 0.25) * spread
                local sz = 0.004 + 0.018 * rnd() ^ 3
                local t0 = e.t - rnd() / 120
                local vx = v[1] * g + (rnd() - 0.5) * 1.6
                local vy = v[2] * g + el * sp * 0.7 + 0.6 * rnd()
                local vz = v[3] * g + (rnd() - 0.5) * 1.6
                if t0 < nowC then
                    granule(t0, ex + f[1] * al, ey + 0.03, ez + f[2] * al, vx, vy, vz, sz, w1, w3)
                else
                    throw(t0, { ex + f[1] * al, ey + 0.03, ez + f[2] * al }, { vx, vy, vz }, sz,
                        { trail = false, burst = 0, split = false, nodep = true, powder = pw })
                end
            end
        end
        if accC >= 1 then
            local n = floor(accC)
            accC = accC - n
            -- (each one is G.crystals(t0, p, v, 1, {spread, r = 0.06, life, brake}) of the original: the option values
            -- and the count's draw are the same, worked out once for the emission)
            local cSp = 0.35 + 0.3 * sp * 0.1
            local cLife = lerp(1.8, 4.5, pw)
            if cLife == 0 then cLife = 3 end
            local cBrake = lerp(1.6, 3.4, min(rate, 1.5) / 1.5)
            if cBrake == 0 then cBrake = 1.6 end
            local qk = Spray and Spray.quality.glitter or 1
            local mc = 1 * SPK * poolK * qk
            local whole = floor(mc)
            local div = sqrt(poolK * qk)
            local ex, ey, ez = e.p[1], e.p[2], e.p[3]
            for _ = 1, n do
                local al = lerp(-0.85, 0.55, rnd())
                local g = 0.85 + 0.95 * rnd() ^ 0.7
                local el = (rnd() - 0.4) * spread
                local vx = v[1] * g + (rnd() - 0.5) * 0.8
                local vy = v[2] * g + el * sp * 0.6 + 0.25 * rnd()
                local vz = v[3] * g + (rnd() - 0.5) * 0.8
                local t0 = e.t - rnd() / 120
                if crystalsR then
                    local m = whole + (rnd() < mc - whole and 1 or 0)
                    crystalsN(m, t0, ex + f[1] * al, ey + 0.02, ez + f[2] * al, vx, vy, vz, cSp, 0.06, cLife, cBrake, 0.3,
                        1.0, 1, 0, div)
                end
            end
        end
        if accK >= 1 then
            local n = floor(accK)
            accK = accK - n
            for _ = 1, n do
                local al = lerp(-0.7, 0.4, rnd())
                local g = 0.85 + 0.5 * rnd()
                local vy = v[2] * g + 0.5 * rnd()
                G.clumps(e.t, { e.p[1] + f[1] * al, e.p[2] + 0.03, e.p[3] + f[2] * al }, { v[1] * g, vy, v[3] * g }, 1,
                    lerp(0.025, 0.04, pw) * (1 + 0.4 * sk), { spread = 0.9 + 0.1 * sp, powder = pw, r = 0.1 })
            end
        end
    elseif k == "land" or k == "fall" then
        -- two fans out from under the skis: crystals in a glittering burst, clumps thrown low to each side
        local jet, fs = 2.2 + 2.0 * rate, sp * 0.3
        local fu = MU.hypot(f[1], f[2]); if fu == 0 then fu = 1 end
        local fx, fz = f[1] / fu, f[2] / fu
        for _, side in ipairs({ -1, 1 }) do
            local vv = { r[1] * side * jet * 0.8 + fx * fs, 0.9 + 0.8 * rate, r[2] * side * jet * 0.8 + fz * fs }
            G.crystals(e.t, { e.p[1], e.p[2] + 0.04, e.p[3] }, vv, 260 * rate * (0.7 + 0.6 * pw),
                { spread = 1.6, r = 0.5, life = lerp(1.8, 4.5, pw), brake = 1.4 })
            G.clumps(e.t, { e.p[1] + r[1] * side * 0.2, e.p[2] + 0.04, e.p[3] + r[2] * side * 0.2 },
                { vv[1], 0.7 + 1.4 * rate * (0.6 + 0.6 * pw), vv[3] }, rate * (4 + 9 * pw), lerp(0.03, 0.045, pw),
                { spread = 1.4, powder = pw, r = 0.5, dt = 0.1 })
        end
    elseif k == "sift" then
        G.crystals(e.t, e.p, v, 220 * rate, { spread = 0.7, r = 0.8, life = 4, brake = 0.6, vs = { 0.3, 0.8 } })
        G.clumps(e.t, e.p, v, 2.5 * rate, 0.035, { spread = 0.6, r = 0.7, powder = 1 })
    elseif k == "pole" then
        G.crystals(e.t, e.p, v, 25 * max(rate, 0.5), { spread = 0.6, r = 0.05, life = 1.6, brake = 0.4 })
    end
    G.stats.ms = (G.stats.ms or 0) + (os.clock() - t0c) * 1000
end

-- ---------------------------------------------------------------- rendering

local R = { node = nil, mats = {}, meshes = {}, spans = {} }

local function newMat(shader, order)
    local m = Material:new()
    assert(m:SetSurfaceShader(shader), "Grains: cannot load " .. shader)
    m.renderOrder = order
    Globals.register(m)
    return m
end

--- Set up the rings and materials and listen to the spray. spray: fx/Spray (after Spray.init).
---@param scene Scene
---@param spray table
function G.init(scene, spray)
    Spray = spray
    -- (a phone gets half the crystals, each then worth twice the light: set G.NC = 20480 before init there)
    poolK = G.NC / 49152
    crystalsR = SprayRing.new(G.NC, 3)
    clumpsR = SprayRing.new(G.NK, 4)
    crystalsR.early = true      -- (the lazy batches spread their own uploads)
    R.node = scene:CreateChild("Grains")
    R.mats.crystal = newMat("Shaders/BLGL/Spray/GrainCrystal.shader", 230)
    R.mats.clump = newMat("Shaders/BLGL/Spray/GrainClump.shader", 235)
    R.mats.crystal:SetSurfaceTexture("recs", crystalsR.tex)
    R.mats.clump:SetSurfaceTexture("recs", clumpsR.tex)
    local tex = spray.textures()
    for _, m in pairs(R.mats) do
        m:SetSurfaceTexture("spray_acc", tex.acc)
        m:SetSurfaceTexture("spray_sun", tex.sunTau)
    end
    R.meshes.crystal = SprayMesh.model(G.NC)
    R.meshes.clump = SprayMesh.model(G.NK)
    for k, mesh in pairs(R.meshes) do
        local n = R.node:CreateChild(k)
        local sm = n:CreateComponent("StaticModel")
        sm.model = mesh.model
        sm:SetMaterial(R.mats[k])
        sm.castShadows = false
    end
    spray.onEmit[#spray.onEmit + 1] = G.onEmit
    spray.grains = G
end

local spansTmp = {}
--- Once a frame after Spray.frame: upload, trim, uniforms. gameT: the game clock, dt: game frame time.
function G.frame(gameT, dt)
    if not crystalsR then return end
    G.step(gameT)
    local CO = package.loaded["camera.CameraOut"]
    local o = { 0.0, 0.0, 0.0 }
    if CO then o[1], o[2], o[3] = CO.origin() end
    crystalsR:flush(gameT); clumpsR:flush(gameT)
    crystalsR:trim(gameT); clumpsR:trim(gameT)
    crystalsR:reanchor(o); clumpsR:reanchor(o)
    G.stats.live, G.stats.liveK = crystalsR.n, clumpsR.n
    SprayMesh.setSpans(R.meshes.crystal, crystalsR:spans(spansTmp))
    SprayMesh.setSpans(R.meshes.clump, clumpsR:spans(spansTmp))
    -- by night the moon's flashes are few and faint (Spray.nt); under heavy weather the glitter goes with the haze
    local nt = Spray.nt or 0
    local W = package.loaded["sky.Weather"]
    local wk = (W and W.k) or 0
    local sunK = (1 - 0.97 * nt) * (1 - 0.6 * wk)
    local tex = Spray.textures()
    local ow, oh = max(1, tex.accSize[1]) - 1, max(1, tex.accSize[2]) - 1
    local _, H = Globals.renderSize()
    local v4 = setV4
    Spray.applyCommon(R.mats.crystal, crystalsR, o)
    Spray.applyCommon(R.mats.clump, clumpsR, o)
    v4(R.mats.crystal, "u_cp", G.flashP, G.flashK, sunK, G.shutK)
    v4(R.mats.crystal, "u_cq", ow, oh, G.glowK, G.lampK)
    v4(R.mats.crystal, "u_cr", G.occK, G.gritK * GRK, G.rmin * max(1, H / 1170), G.NC)
    v4(R.mats.crystal, "u_ce", (G.enabled and SPK > 0) and 1 or 0, 0, 0, 0)
    v4(R.mats.clump, "u_kp", G.clumpShut, G.NK, G.enabled and 1 or 0, nt)
    v4(R.mats.clump, "u_kq", ow, oh, 0, 0)
end

--- (headless tests and benches) Use these rings and this spray table without the GPU side: no materials, no meshes;
--- drive with G.step / the rings' flush yourself.
function G.attach(spray, crystals, clumps)
    Spray = spray
    poolK = G.NC / 49152
    crystalsR, clumpsR = crystals, clumps
    crystalsR.early = true
end

--- Every record dead (10b_grains.js G.clear).
function G.reset()
    local CO = package.loaded["camera.CameraOut"]
    local o = { 0.0, 0.0, 0.0 }
    if CO then o[1], o[2], o[3] = CO.origin() end
    if crystalsR then crystalsR:clear(o); clumpsR:clear(o) end
    for i = #impacts, 1, -1 do impacts[i] = nil end
    for i = #lazy, 1, -1 do lazy[i] = nil end
    for i = #jobs, 1, -1 do jobs[i] = nil end
end

return G
