-- The skier's own tracks: port of Cold Smoke's src/17_tracks.js (Tracks).
--
-- Two height maps of the snow the skier has been over, addressed by world position modulo their size (toroidal):
-- the near one (1024^2 texels over 12.8 m, rgba16f: R = B = height against untouched snow in metres, G = how loose and
-- turned-over the snow is) with a second texture of baked light (R = how far under the edge of a wall's shadow, 0.5 on
-- it; G = sky left; BA = slopes along world x and z), and the far one (the same texels over 51.2 m: R = 0.6 + 1.25 h,
-- G = loose; rgba16f here, the original's rgba8, values kept in 0..1 as there). The terrain (Terrain.shader,
-- SKI_TRACKS) reads them as light and, round the skier, as relief (the fine patch).
--
-- CPU side as the original: every step each ski in the snow makes a 20-float record (where it is, its axis, the
-- stretch it came, edge, depth, ...); the furrow of deep powder, pole plants and deposits (fans, crescents, pocks,
-- rolls) make records of their own. GPU side (the original draws instanced quads with blending) is compute here:
-- assets/Shaders/BLGL/TrackStampCS.shader (walls, then cuts, then deposits, per texel, in the original's order and
-- blend), TrackCopyCS (the box back into the map), TrackWipeCS (outside 'keep'), TrackMipCS (the mips, by hand),
-- TrackBakeCS (the near map's light). Positions are the original's (x right, y up, downhill = -z), absolute.
--
-- API:
--   Tracks.init(scene)            once, after the scene exists (before or after Terrain.init): maps, kernels, hooks
--                                 (G.tracks = Tracks for core/Pose.lua; Terrain.tracks = Tracks; the samplers
--                                 tTrk / tTrkL / tTrkF on every material of Terrain.materials())
--   Tracks.step(root, pose, S)    every frame, right after G.update (the original calls it in tick() after
--                                 Game.update, before Terrain.update): G.root, G.pose, G.s
--   Tracks.pre()                  every rendered frame, after the figure is solved (SkierPose.update): the GPU work
--                                 (the original's Tracks.pre in the render pre pass) and this frame's skis and legs
--                                 for the terrain's contact shadows and ski press
--   Tracks.reset() / clear()      start afresh (mountain swap, the skier put somewhere else, a new run)
--   Tracks.onOriginShift()        nothing to do: the maps are addressed by absolute world position (1024 m = 80 near
--                                 tiles = 20 far tiles, so the terrain's origin-mod-1024 coordinates agree)
--   Tracks.frame()                what the terrain reads (Terrain.lua calls it): on, pc, D, tk, tb, sa*, sb*, la*, lb*
--   Tracks.lift(x, z), Tracks.liftU(), Tracks.D, Tracks.deep   for whatever sits on the snow (Pose.lua, spray)
--   Tracks.deposit(kind, p, dir, size, delay)   thrown snow: 'fan' | 'crescent' | 'pock' | 'roll'
--   Tracks.stats()                { stepMs, preMs, dispatches, records } of the last frame; poles, furrows, deposits
--                                 made so far

local Course = require("core.Course")
local MU = require("core.MathUtil")
local G = require("core.Game")
local Clock = require("core.Clock")
local SnowLook = require("terrain.SnowLook")

local sqrt, abs, sin, cos, exp, min, max, floor, asin, tan = math.sqrt, math.abs, math.sin, math.cos, math.exp,
    math.min, math.max, math.floor, math.asin, math.tan
local clamp, smooth, lerp, fract = MU.clamp, MU.smooth, MU.lerp, MU.fract
local clock = os.clock

local function hypot(x, y) return sqrt(x * x + y * y) end

local T = { N = 1024, enabled = true, D = 0.045, deep = 0.0, autoDeposit = true, benchRepeat = 1 }
-- Variants 'sink' (how far a ski beds itself into firm snow, m) and 'pdepth' (how deep the skis ride in deep powder):
-- the defaults b
T.sink = "b"
T.pdepth = "b"
-- TODO(port): the settings UI for 'sink' / 'pdepth' (Variants) is not ported; Physics.lua has its own PDV = 0.18
local SINK = { a = 0.006, b = 0.013, c = 0.022 }
local PDEPTH = { a = 0.10, b = 0.18, c = 0.50 }
local SKI = { hw = 0.057, tail = 0.80, tip = 0.92 }
local BOARD = { hw = 0.13, tail = 0.58, tip = 0.60 }
T.ski = SKI
local function board() return G.boardOn ~= nil and G.boardOn() end

local MAXI, FL, REACH = 1024, 20, 2.4
local MAXR = 48             -- records per dispatch (TRK_MAXR in lib/Tracks.shaderinc: u_rec[240])
local MAXD = 256
local DEPK = { fan = 1, crescent = 2, pock = 3, roll = 4 }
local DEPS = { 0, 1.5, 0.8, 0.07, 0.06 }

local LN = { k = 0, span = 12.8, keep = 5.0, every = 0.8, clear = { 0, 0, 0, 0 }, enc = { 0, 1, 3, 0 } }
local LF = { k = 1, span = 51.2, keep = 22, every = 3, clear = { 0.6, 0, 0.6, 1 }, enc = { 0.6, 1.25, 5, 0 } }
local LIT0 = { 0, 1, 0, 0 }    -- no wall toward the sun, all of the sky, level snow
for _, L in ipairs({ LN, LF }) do L.sent = 0; L.fresh = true; L.wx = 0.0; L.wz = 0.0; L.dsent = 0 end

-- the records: cpu[r * FL + j + 1] (r, j from 0), wpos[r * 2 + 1], wpos[r * 2 + 2]
local cpu, wpos = {}, {}
for i = 1, MAXI * FL do cpu[i] = 0.0 end
for i = 1, MAXI * 2 do wpos[i] = 0.0 end
local count, base = 0, 0
local cx, cz, frame = 0.0, 0.0, 0
local pdx, pdz = 0.0, -1.0
local Dset, skidK, vNow, vT = false, 0.0, nil, 0
local saz = nil
local prev = { nil, nil }
local plPrev = { 0.0, 0.0 }
local fPrev = nil
local trail = {}
local ft = { { 0, 0, 0, 0 }, { 0, 0, 0, 0 } }
local su = { 0.0, -1.0, 0.0 }     -- the original's M.s: sun bearing on the map, its height above the slope
-- deposits: those still to come down (pend), and those down in the order they came (dep); depN counts all ever laid
local pend, dep = {}, {}
local depN, dSeed = 0, 0

local stats_ = { stepMs = 0.0, preMs = 0.0, dispatches = 0, records = 0, poles = 0, furrows = 0, deposits = 0 }

local function now() return G.t or 0.0 end

-- ---------------------------------------------------------------- CPU: records

local function newRecord(x, z)
    if count == MAXI then
        local h = FL * MAXI // 2
        for i = 1, h do cpu[i] = cpu[i + h] end
        for i = 1, MAXI do wpos[i] = wpos[i + MAXI] end
        count = MAXI // 2
        base = base + MAXI // 2
    end
    local o = count * FL
    wpos[count * 2 + 1] = x
    wpos[count * 2 + 2] = z
    count = count + 1
    for j = 1, FL do cpu[o + j] = 0.0 end
    cpu[o + 1] = fract(x / LN.span); cpu[o + 2] = fract(z / LN.span)
    cpu[o + 3] = fract(x / LF.span); cpu[o + 4] = fract(z / LF.span)
    return o
end

-- (the ride changed: board or skis. The tracks laid so far are wiped, and the stamps take the new width)
local function ride()
    local want = board() and BOARD or SKI
    if want == T.ski then return end
    T.ski = want
    T.reset()
end

function T.reset()
    LN.fresh, LF.fresh = true, true
    LN.sent, LF.sent = 0, 0
    count, base = 0, 0
    prev[1], prev[2] = nil, nil
    fPrev = nil
    trail = {}
    Dset = false
    skidK = 0.0
    T.deep = 0.0
    dep = {}
    depN = 0
    LN.dsent, LF.dsent = 0, 0
end
T.clear = T.reset

local function cross(a, b)
    return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end
local function norm(a)
    local l = sqrt(a[1] * a[1] + a[2] * a[2] + a[3] * a[3])
    if l == 0 then return { 0, 0, 0 } end
    return { a[1] / l, a[2] / l, a[3] / l }
end

local function skierWorld()
    if G.skierWorld then return G.skierWorld() end
    return nil
end

local AD = { fanD = 0.0, skidMax = 0.0, run = 0.0, pockT = 0.0 }

--- Thrown snow comes down: kind 'fan' | 'crescent' | 'pock' | 'roll'; p world {x, y, z}; dir {x, y, z} or {x, z};
--- size (m); delay (s of game time, optional).
function T.deposit(kind, p, dir, size, delay)
    local k = DEPK[kind]
    if not k or not p or not T.enabled then return end
    local ax, az = 0.0, -1.0
    if dir then ax = dir[1]; az = (#dir > 2) and dir[3] or dir[2] end
    local l = hypot(ax, az)
    if l < 1e-6 then ax, az = 0.0, -1.0 else ax, az = ax / l, az / l end
    local sz = size
    if not sz or sz == 0 then sz = DEPS[k + 1] end
    sz = max(sz, 0.01)
    dSeed = (dSeed + 1) % 4093
    if #pend < 512 then
        pend[#pend + 1] = { x = p[1], z = p[3], ax = ax, az = az, k = k, s = sz, sd = dSeed, t = now() + max(delay or 0, 0) }
    end
end

-- a deposit's quad margins (depExt)
local function depExt(d)
    local s, k = d.s, d.k
    local r0, r1
    if k == 1 then r0, r1 = 0.62 * s, s
    elseif k == 2 then r0, r1 = 0.7 * s, 0.7 * s
    elseif k == 3 then r0, r1 = 1.7 * s, 1.7 * s
    else r0, r1 = 1.6 * s + 0.02, 13 * s end
    return r0 - T.ski.hw, r1 - 0.8
end

local function depLand()
    local t = now()
    for i = #pend, 1, -1 do
        if pend[i].t <= t then
            dep[#dep + 1] = pend[i]; table.remove(pend, i); depN = depN + 1; stats_.deposits = stats_.deposits + 1
        end
    end
    local r2 = (LF.keep + 4) * (LF.keep + 4)
    while #dep > MAXD or (#dep > 0 and (dep[1].x - cx) ^ 2 + (dep[1].z - cz) ^ 2 > r2) do table.remove(dep, 1) end
end

-- what the skier's own skis leave of this sort: a skid's fans, a stop's crescent, the pocks beside a powder furrow
local function autoDeposits(S, px, pz, rx, rz, ax, az, dt)
    if not T.autoDeposit then return end
    local sp, pw, lat = S.speed or 0, S.powder or 0, abs(S.aReac or 0) / 9.81
    local sv = S.v[1] * rx + S.v[3] * rz
    local sk = skidK * smooth(2, 6, sp + 2)
    AD.fanD = AD.fanD + hypot(S.v[1], S.v[3]) * dt
    if sk > 0.45 and AD.fanD > 2.2 and sp > 3 then
        AD.fanD = 0
        local sg = sv >= 0 and 1 or -1
        local dx = rx * sg * 0.8 + S.v[1] / max(sp, 1) * 0.6
        local dz = rz * sg * 0.8 + S.v[3] / max(sp, 1) * 0.6
        T.deposit("fan", { px + rx * sg * 0.35, 0, pz + rz * sg * 0.35 }, { dx, 0, dz }, 1.2 + 1.6 * sk * smooth(4, 14, sp))
    end
    if sk > 0.5 and sp > 5 then AD.skidMax = max(AD.skidMax, sp); AD.run = 0 end
    if AD.skidMax > 0 then
        AD.run = AD.run + dt
        if sp < 1.6 then
            local vx, vz = S.v[1], S.v[3]
            if vx == 0 then vx = ax end
            if vz == 0 then vz = az end
            T.deposit("crescent", { px + ax * 0.55, 0, pz + az * 0.55 }, { vx, 0, vz }, 0.8 + 0.05 * AD.skidMax)
            AD.skidMax = 0
        elseif AD.run > 2.5 then AD.skidMax = 0 end
    end
    if T.deep > 0.3 and sp > 4 then
        AD.pockT = AD.pockT - dt * T.deep * (0.5 + 2.5 * smooth(0.3, 1.0, lat)) * 6
        while AD.pockT < 0 do
            AD.pockT = AD.pockT + 1
            local u = math.random()
            local sg = (S.aReac or 0) >= 0 and -1 or 1
            local side = (math.random() < 0.75 and sg or -sg) * (0.6 + 2.2 * u)
            local fwd = -1.5 + 3.5 * math.random()
            local x, z = px + rx * side + ax * fwd, pz + rz * side + az * fwd
            local r = 0.035 + 0.07 * math.random() * math.random()
            T.deposit(math.random() < 0.08 and "roll" or "pock", { x, 0, z }, { ax, 0, az }, r, 0.15 + 0.5 * math.random())
        end
    end
end

--- Every frame after G.update (the original's T.step, once per tick): the skier's frame G.root, pose G.pose and
--- physical state G.s.
function T.step(root, pose, S)
    local t0 = clock()
    ride()
    local px, pz = root.pos[1], root.pos[3]
    local mv = hypot(px - cx, pz - cz)
    if mv > 6 then T.reset() end          -- the skier was put somewhere else
    cx, cz = px, pz
    -- where the skier has been, a point every half metre, and which way the skier is heading
    do
        local n = #trail
        if n == 0 or hypot(px - trail[n - 1], pz - trail[n]) > 0.5 then
            if n >= 128 then table.remove(trail, 1); table.remove(trail, 1) end
            trail[#trail + 1] = px
            trail[#trail + 1] = pz
        end
    end
    local v = S.v
    local tl = hypot(v[1], v[3])
    if tl > 1 and mv < 6 then
        local k = 1 - exp(-mv / 1.5)
        pdx = pdx + (v[1] / tl - pdx) * k
        pdz = pdz + (v[3] / tl - pdz) * k
        local l = hypot(pdx, pdz)
        if l == 0 then l = 1 end
        pdx, pdz = pdx / l, pdz / l
    end
    if not T.enabled or not S.contact or S.air then
        prev[1], prev[2] = nil, nil
        stats_.stepMs = (clock() - t0) * 1000
        return
    end
    -- the skis' frame, as the skier builds it: X to the right, Y the snow normal, A along the skis
    local Y = norm(root.nrm)
    local X = norm(cross(root.fwd, Y))
    local A = cross(Y, X)
    local al = hypot(A[1], A[3])
    if al == 0 then al = 1 end
    local rx, rz = -A[3] / al, A[1] / al
    local e = pose.edge or 0
    local se = sin(e)
    local pw = S.powder or 0
    local hw = T.ski.hw
    local speed = S.speed or 0
    local kv = smooth(0.8, 3, speed)
    local flo = T.ski == BOARD and 0.35 or 1
    local pdv = PDEPTH[T.pdepth] or PDEPTH.b
    local soft = pdv * pw * pw * flo
    local deepT = smooth(0.11, 0.16, soft)
    -- (Variants 'snowr' b, part snr4: the edges squeeze up a berm along each side of the track)
    local sk4 = SnowLook.trackK(px, pz)
    local bermK = sk4 and 0.4 * clamp(sk4.berm, 0, 1) or 0
    local sb = tl > 0.5 and abs(v[1] * rx + v[3] * rz) / tl or 0
    local vs = T.sink .. pdv .. (sk4 and "k" or "")
    local firm = SINK[T.sink] or SINK.b
    local load = (S.load ~= nil and S.load ~= 0) and S.load or 9.8
    local Dt = (firm * (flo < 1 and 0.6 or 1) + soft * clamp(0.55 + 0.45 * load / 9.8, 0.7, 1.4) * lerp(1, 0.45, smooth(6, 18, speed)))
        * (1 + 0.15 * abs(se)) * (1 - 0.4 * min(1, sb / 0.5))
    -- (another version chosen: the depth goes over to it in half a second even if the skier is standing)
    if vs ~= vNow then
        if vNow ~= nil then vT = 40 end
        vNow = vs
    end
    local kD = Dset and max(1 - exp(-mv / 0.6), vT > 0 and 0.12 or 0) or 1
    T.D = T.D + (Dt - T.D) * kD
    T.deep = T.deep + (deepT - T.deep) * kD
    Dset = true
    local Wk = skierWorld()
    local J = Wk and Wk.J or nil
    -- the point of each base under the boot (figure space: x right, y up from the snow, z back), and whether that ski
    -- is in the snow at all
    for k = 0, 1 do
        local sg = k == 1 and 1 or -1
        local f = J and (k == 1 and J.footR or J.footL) or nil
        local q = ft[k + 1]
        if f then
            q[1], q[2], q[3] = f[1], f[2], f[3]
        else
            q[1] = sg * (pose.stance or 0.31) * 0.5
            q[2] = 0.05 * abs(se) + ((k == 1 and pose.liftR or pose.liftL) or 0)
            q[3] = -sg * (pose.lead or 0)
        end
        q[4] = (q[2] - hw * abs(se) > T.D - 0.003) and 0 or 1
    end
    -- (a board: one stamp, from its middle; the second is left in the air)
    -- TODO(port): J.boardC comes with the board's figure (08a_board.js, not ported yet); until then a board presses
    -- two board-wide stamps from the feet
    if T.ski == BOARD and J and J.boardC then
        local q, b = ft[1], J.boardC
        q[1], q[2], q[3] = b[1], b[2], b[3]
        q[4] = (q[2] - hw * abs(se) > T.D - 0.003) and 0 or 1
        local q2 = ft[2]
        q2[4] = 0; q2[1], q2[2], q2[3] = q[1], q[2], q[3]
    end
    local skd = 0
    for k = 0, 1 do
        local fq = ft[k + 1]
        local fx, lift, fz = fq[1], fq[2], fq[3]
        local ot = ft[2 - k]
        local Fx = px + X[1] * fx - A[1] * fz
        local Fz = pz + X[3] * fx - A[3] * fz
        local p0 = prev[k + 1]
        local skip = false
        if fq[4] == 0 then
            -- a ski clear of the snow presses nothing, but where it is goes on being followed
            prev[k + 1] = { Fx, Fz, A[1] / al, A[3] / al }
            skip = true
        end
        local dx, dz, th = 0.0, 0.0, 0.0
        if not skip and p0 then
            dx = Fx - p0[1]
            dz = Fz - p0[2]
            local d2 = dx * dx + dz * dz
            if d2 < 9e-6 and vT == 0 then
                skip = true
            elseif d2 > 9 or d2 < 9e-6 then
                dx, dz = 0.0, 0.0      -- (a ski put down is pressed in where it stands)
            else
                th = clamp(asin(clamp(rx * p0[3] + rz * p0[4], -1, 1)), -0.3, 0.3)
            end
        end
        if not skip then
            prev[k + 1] = { Fx, Fz, A[1] / al, A[3] / al }
            local dl = hypot(dx, dz)
            local ldr = dl > 1e-4 and (dx * rx + dz * rz) / dl * kv or 0
            skd = max(skd, min(1, abs(ldr) / 0.45))
            local mar = (max(0.022 + 0.07 * pw, 0.085) + 0.17 * min(1, abs(ldr) / 0.45)) * 1.05 + 0.13 + abs(th)
                + T.deep * (0.9 * T.D + 0.04)
            local o = newRecord(Fx, Fz)
            cpu[o + 5] = A[1]; cpu[o + 6] = A[3]; cpu[o + 7] = dx; cpu[o + 8] = dz
            cpu[o + 9] = se; cpu[o + 10] = ot[4] == 1 and (ot[1] - fx) or 99; cpu[o + 11] = T.D; cpu[o + 12] = lift
            cpu[o + 13] = th; cpu[o + 14] = ot[4] == 1 and ot[2] or 99; cpu[o + 15] = (firm + soft) * 0.6; cpu[o + 16] = bermK
            cpu[o + 17] = T.deep; cpu[o + 18] = ldr; cpu[o + 19] = pw; cpu[o + 20] = mar
        end
    end
    -- riding in the snow: the furrow the two skis and the legs plough behind the boots (kind 2)
    if T.deep > 0.25 and (ft[1][4] == 1 or ft[2][4] == 1) then
        local mx, mz = 0.5 * (ft[1][1] + ft[2][1]), 0.5 * (ft[1][3] + ft[2][3])
        local Fx, Fz = px + X[1] * mx - A[1] * mz, pz + X[3] * mx - A[3] * mz
        local W = 0.55 * T.D + 0.03
        local hwF = 0.5 * abs(ft[1][1] - ft[2][1]) + hw + 0.6 * W + 0.04
        local lipW = 0.45 * T.D + 0.10
        local dx, dz = 0.0, 0.0
        if fPrev then
            dx, dz = Fx - fPrev[1], Fz - fPrev[2]
            if dx * dx + dz * dz > 9 then dx, dz = 0.0, 0.0 end
        end
        if not fPrev or dx * dx + dz * dz > 1e-6 or vT > 0 then
            fPrev = { Fx, Fz }
            local o = newRecord(Fx, Fz)
            cpu[o + 5] = A[1]; cpu[o + 6] = A[3]; cpu[o + 7] = dx; cpu[o + 8] = dz
            cpu[o + 10] = 99; cpu[o + 11] = T.D; cpu[o + 12] = hwF; cpu[o + 14] = 99; cpu[o + 16] = 2
            cpu[o + 17] = T.deep; cpu[o + 19] = pw; cpu[o + 20] = hwF + lipW + 0.04 - hw
            stats_.furrows = stats_.furrows + 1
        end
    else
        fPrev = nil
    end
    -- a pole planted leaves a hole: the tip's, with the basket's ring pressed round it (kind 1, one per plant)
    for k = 0, 1 do
        -- (JS `planted || 0`: a NaN counts as 0 too, where this VM would let `NaN >= 0.99` through)
        local pl = 0
        if J then pl = MU.orNum(J[k == 1 and "plantedR" or "plantedL"], 0) end
        local tp = Wk and (k == 1 and Wk.tipR or Wk.tipL) or nil
        if pl >= 0.99 and not (plPrev[k + 1] >= 0.99) and tp and hypot(tp[1] - px, tp[3] - pz) < REACH then
            local o = newRecord(tp[1], tp[3])
            cpu[o + 5] = A[1]; cpu[o + 6] = A[3]; cpu[o + 14] = 99; cpu[o + 16] = 1; cpu[o + 20] = 0.04
            stats_.poles = stats_.poles + 1
        end
        plPrev[k + 1] = pl
    end
    skidK = skidK + (skd - skidK) * (1 - exp(-mv / 0.25))
    autoDeposits(S, px, pz, rx, rz, A[1] / al, A[3] / al, 1 / 60)
    if vT > 0 then vT = vT - 1 end
    stats_.stepMs = (clock() - t0) * 1000
end

-- ---------------------------------------------------------------- snow raised round the skier, the terrain's frame

--- How far the snow's visible surface stands above the ground the physics knows at world x, z (m).
function T.lift(x, z)
    if not T.enabled then return 0 end
    local k = T.deep
    return T.D * smooth(lerp(2.15, 7.5, k), lerp(1.0, 3.0, k), hypot(x - cx, z - cz))
end
local LU = { 0.0, 0.0, 0.0, 0.0 }
function T.liftU()
    LU[1], LU[2], LU[3], LU[4] = cx, cz, T.enabled and T.D or 0, T.deep
    return LU
end

local function z4() return { 0.0, 0.0, 0.0, 0.0 } end
local U = { on = false, D = 0.0, pc = { 0.0, 0.0 }, tk = { 0.0, -1.0, 1.0, -1.0 }, tb = z4(), sa0 = z4(), sa1 = z4(),
    sa2 = z4(), sb0 = z4(), sb1 = z4(), sb2 = z4(), la0 = z4(), la1 = z4(), lb0 = z4(), lb1 = z4(), deep = 0.0 }
T.U = U

-- figure space -> render space (world.root: 1-based column-major)
local function tp(m, p)
    local x, y, z = p[1], p[2], p[3]
    local w = m[4] * x + m[8] * y + m[12] * z + m[16]
    return (m[1] * x + m[5] * y + m[9] * z + m[13]) / w, (m[2] * x + m[6] * y + m[10] * z + m[14]) / w,
        (m[3] * x + m[7] * y + m[11] * z + m[15]) / w
end
local function td(m, x, y, z)
    return m[1] * x + m[5] * y + m[9] * z, m[2] * x + m[6] * y + m[10] * z, m[3] * x + m[7] * y + m[11] * z
end

-- the skis and legs as they are drawn this frame (render space), into U
local function figureFrame()
    local W = skierWorld()
    local R = W and W.root or nil
    local J = W and W.J or nil
    local P = G.pose or {}
    for k = 0, 1 do
        local C = k == 1 and U.sb0 or U.sa0
        local Aa = k == 1 and U.sb1 or U.sa1
        local B = k == 1 and U.sb2 or U.sa2
        local K0 = k == 1 and U.lb0 or U.la0
        local K1 = k == 1 and U.lb1 or U.la1
        B[4] = 0; K0[4] = 0
        if R and J then
            local bd = T.ski == BOARD and J.boardC
            if bd and k == 1 then
                local kn, hp = J.kneeR, J.hipR
                if kn and hp then
                    K0[1], K0[2], K0[3] = tp(R, kn); K0[4] = 0.058
                    K1[1], K1[2], K1[3] = tp(R, hp); K1[4] = 0.075
                end
            else
                local f = bd and J.boardC or (k == 1 and J.footR or J.footL)
                if f then
                    -- (the ski's frame in model space: rolled onto its edge, pitched if a foot is lifted; -z is where it points)
                    local e = P.edge or 0
                    local pt
                    if bd then pt = -0.5 * ((P.tipL or 0) + (P.tipR or 0))
                    else pt = -(((k == 1 and P.pitchR or P.pitchL) or 0) + ((k == 1 and P.tipR or P.tipL) or 0)) end
                    local cr, sr, cp, sp = cos(e), sin(e), cos(pt), sin(pt)
                    C[1], C[2], C[3] = tp(R, f); C[4] = T.ski.hw
                    Aa[1], Aa[2], Aa[3] = td(R, -sp * sr, -sp * cr, -cp); Aa[4] = T.ski.tail
                    B[1], B[2], B[3] = td(R, cr, -sr, 0); B[4] = T.ski.tip + 0.03
                    local kn, hp = k == 1 and J.kneeR or J.kneeL, k == 1 and J.hipR or J.hipL
                    if kn and hp then
                        K0[1], K0[2], K0[3] = tp(R, kn); K0[4] = 0.058
                        K1[1], K1[2], K1[3] = tp(R, hp); K1[4] = 0.075
                    end
                end
            end
        end
    end
end

--- What the terrain needs this frame (the original's T.frame): pc absolute, the trail box (tk, tb, relative to the
--- skier), the skis and legs in render space.
function T.frame()
    U.on = T.enabled
    U.D = T.D
    U.deep = T.deep
    local pb = 0.6 + 0.6 * T.deep
    U.pc[1] = cx - pb * pdx
    U.pc[2] = cz - pb * pdz
    -- the trail as a box, along the line from its far end to the skier and across it
    local n = #trail
    local i0 = n
    local ax, az, a0, a1, b0, b1 = pdx, pdz, 0.0, 0.0, 0.0, 0.0
    local r2 = LF.keep * LF.keep
    local m = 1.8
    while i0 > 0 do
        local dx, dz = trail[i0 - 1] - cx, trail[i0] - cz
        if dx * dx + dz * dz > r2 then break end
        i0 = i0 - 2
    end
    if i0 < n then
        local dx, dz = cx - trail[i0 + 1], cz - trail[i0 + 2]
        local l = hypot(dx, dz)
        if l > 1 then ax, az = dx / l, dz / l end
    end
    for i = i0 + 1, n, 2 do
        local dx, dz = trail[i] - cx, trail[i + 1] - cz
        local a, b = dx * ax + dz * az, dz * ax - dx * az
        if a < a0 then a0 = a end
        if a > a1 then a1 = a end
        if b < b0 then b0 = b end
        if b > b1 then b1 = b end
    end
    U.tk[1], U.tk[2], U.tk[3], U.tk[4] = ax, az, a0 - m, a1 + m
    U.tb[1], U.tb[2] = b0 - m, b1 + m
    U.tb[3] = lerp(T.ski.tip + 0.03, -0.12, smooth(0.4, 0.8, T.deep))   -- snow open ahead of the boot over a ski
    U.tb[4] = T.deep
    figureFrame()
    return U
end

-- ---------------------------------------------------------------- GPU

local gpuOk = false
---@type Texture2D
local texNear
---@type Texture2D
local texLit
---@type Texture2D
local texFar
---@type Texture2D
local texScratch
---@type Texture2D
local texDetail
---@type ComputeDispatch
local kStamp
---@type ComputeDispatch
local kCopy
---@type ComputeDispatch
local kWipe
---@type ComputeDispatch
local kMip
---@type ComputeDispatch
local kBake
local recBuf = VectorBuffer()
local nDispatch = 0
local bound = {}       -- terrain materials the maps are bound to

local function makeMap()
    local t = Texture2D:new()
    t:SetNumLevels(0)
    t:SetComputeWrite(true)
    t:SetSRGB(false)
    t:SetFilterMode(FILTER_TRILINEAR)
    t:SetAddressMode(COORD_U, ADDRESS_WRAP)
    t:SetAddressMode(COORD_V, ADDRESS_WRAP)
    if not t:SetSize(T.N, T.N, Graphics:GetRGBAFloat16Format()) then return nil end
    return t
end

local function kernel(name)
    local k = ComputeDispatch:new()
    if not k:SetShader("Shaders/BLGL/" .. name .. ".shader") then
        print("[Tracks] ERROR " .. name .. ": " .. k:GetLastError())
        return nil
    end
    return k
end

local function dispatch(k, w, h, what)
    nDispatch = nDispatch + 1
    if not k:DispatchThreads(w, h) then print("[Tracks] " .. what .. ": " .. k:GetLastError()) end
end

local function v4(t) return Vector4(t[1], t[2], t[3], t[4]) end

-- every texel of every level of a map set to one value
local function clearAll(tex, value)
    local n = T.N
    kWipe:SetShaderParameter("u_w", Vector4(0, 0, 1, 0))
    kWipe:SetShaderParameter("u_c", v4(value))
    for l = 0, tex:GetLevels() - 1 do
        kWipe:SetImage("dst", tex, l)
        dispatch(kWipe, max(n >> l, 1), max(n >> l, 1), "clear")
    end
end

-- the original's wipe: outside keep metres from the skier (keep 0: everything) to the clear value
local function wipe(tex, L, keep, value)
    kWipe:SetImage("dst", tex, 0)
    kWipe:SetShaderParameter("u_w", Vector4(fract(cx / L.span), fract(cz / L.span), L.span, keep))
    kWipe:SetShaderParameter("u_c", v4(value))
    dispatch(kWipe, T.N, T.N, "wipe")
end

-- the mips of a map over a box of level 0 (x0 0..N-1, size w x h; nil: all)
local function mips(tex, box)
    local n = T.N
    local x0, z0, w, h = 0, 0, n, n
    if box then x0, z0, w, h = box[1], box[2], box[3], box[4] end
    for l = 1, tex:GetLevels() - 1 do
        local nl = max(n >> l, 1)
        local bx0, bz0 = x0 >> l, z0 >> l
        local bw = min(((x0 + w - 1) >> l) - bx0 + 1, nl)
        local bh = min(((z0 + h - 1) >> l) - bz0 + 1, nl)
        kMip:SetImage("src", tex, l - 1)
        kMip:SetImage("dst", tex, l)
        kMip:SetShaderParameter("u_box", Vector4(bx0, bz0, bw, bh))
        dispatch(kMip, bw, bh, "mip")
    end
end

-- an entry for a dispatch: ski record r (from 0) or a deposit d (table) -> 20 floats into recBuf
local function writeRecord(r)
    local o = r * FL
    for j = 1, FL do recBuf:WriteFloat(cpu[o + j]) end
end
local function writeDeposit(d)
    local e0, e1 = depExt(d)
    recBuf:WriteFloat(fract(d.x / LN.span)); recBuf:WriteFloat(fract(d.z / LN.span))
    recBuf:WriteFloat(fract(d.x / LF.span)); recBuf:WriteFloat(fract(d.z / LF.span))
    recBuf:WriteFloat(d.ax); recBuf:WriteFloat(d.az); recBuf:WriteFloat(0); recBuf:WriteFloat(0)
    recBuf:WriteFloat(d.k); recBuf:WriteFloat(d.s); recBuf:WriteFloat(d.sd); recBuf:WriteFloat(1)
    for _ = 1, 4 do recBuf:WriteFloat(0) end
    recBuf:WriteFloat(e0); recBuf:WriteFloat(e1); recBuf:WriteFloat(0); recBuf:WriteFloat(0)
end

-- the world box (metres) a quad covers: centre x, z, axis ax, az (not normalised), stretch dx, dz, margins, sun reach
local function quadBox(bx, x, z, ax, az, dx, dz, mU, mV, reach)
    local al = max(hypot(ax, az), 1e-3)
    local rtx, rtz = -az / al, ax / al
    local dlx, dly = dx * rtx + dz * rtz, (dx * ax + dz * az) / (al * al)
    local snx, sny = (su[1] * rtx + su[2] * rtz) * reach, (su[1] * ax + su[2] * az) / (al * al) * reach
    local sk = T.ski
    local u0 = -sk.hw - max(dlx, 0) - mU - max(snx, 0)
    local u1 = sk.hw - min(dlx, 0) + mU - min(snx, 0)
    local v0 = -sk.tail - max(dly, 0) - mV - max(sny, 0)
    local v1 = sk.tip - min(dly, 0) + mV - min(sny, 0)
    for _, u in ipairs({ u0, u1 }) do
        for _, vv in ipairs({ v0, v1 }) do
            local wx, wz = x + rtx * u + ax * vv, z + rtz * u + az * vv
            if wx < bx[1] then bx[1] = wx end
            if wx > bx[2] then bx[2] = wx end
            if wz < bx[3] then bx[3] = wz end
            if wz > bx[4] then bx[4] = wz end
        end
    end
end

-- the box a ski record's stamp (both passes) or bake quad covers
local function recordBox(bx, r, bake)
    local o = r * FL
    local x, z = wpos[r * 2 + 1], wpos[r * 2 + 2]
    local ax, az, dx, dz = cpu[o + 5], cpu[o + 6], cpu[o + 7], cpu[o + 8]
    local th, kind, mar = cpu[o + 13], cpu[o + 16], cpu[o + 20]
    if bake then
        quadBox(bx, x, z, ax, az, dx, dz, mar + 0.11, 0.25, 0.70)
    elseif kind > 0.5 and kind < 1.5 then
        quadBox(bx, x, z, ax, az, dx, dz, 0.09 - T.ski.hw, -0.68, 0)
    elseif kind > 1.5 then
        quadBox(bx, x, z, ax, az, dx, dz, mar, -0.05, 0)
    else
        quadBox(bx, x, z, ax, az, dx, dz, max(mar, 0.03 + abs(th)), 0.14 + 0.1 * abs(th), 0)
    end
end
local function depositBox(bx, d, bake)
    local e0, e1 = depExt(d)
    if bake then quadBox(bx, d.x, d.z, d.ax, d.az, 0, 0, e0 + 0.11, e1 + 0.25, 0.70)
    else quadBox(bx, d.x, d.z, d.ax, d.az, 0, 0, e0, e1, 0) end
end

-- a world box -> texel box on map L: { x0 (0..N-1), z0, w, h } (wrapped start, size <= N)
local function texelBox(bx, L)
    local n = T.N
    local fx, fz = fract(cx / L.span), fract(cz / L.span)
    local tx0 = floor((fx + (bx[1] - cx) / L.span) * n) - 1
    local tx1 = floor((fx + (bx[2] - cx) / L.span) * n) + 1
    local tz0 = floor((fz + (bx[3] - cz) / L.span) * n) - 1
    local tz1 = floor((fz + (bx[4] - cz) / L.span) * n) + 1
    return { tx0 % n, tz0 % n, min(tx1 - tx0 + 1, n), min(tz1 - tz0 + 1, n) }
end
local function newBox() return { 1e18, -1e18, 1e18, -1e18 } end
local function unionTexel(a, b)
    if not a then return b end
    -- (in level-0 texels, unwrapped round a's start)
    local n = T.N
    local function span1(a0, aw, b0, bw)
        local bs = b0
        if bs - a0 > n // 2 then bs = bs - n elseif a0 - bs > n // 2 then bs = bs + n end
        local s = min(a0, bs)
        local e = max(a0 + aw, bs + bw)
        return s % n, min(e - s, n)
    end
    local x0, w = span1(a[1], a[3], b[1], b[3])
    local z0, h = span1(a[2], a[4], b[2], b[4])
    return { x0, z0, w, h }
end

local function setCommon(k, L)
    k:SetShaderParameter("u_p", Vector4(1 / L.span, L.span / T.N, 0, L.k))
    k:SetShaderParameter("u_s", Vector4(su[1], su[2], su[3], 0))
    k:SetShaderParameter("u_ski", Vector4(T.ski.hw, T.ski.tail, T.ski.tip, T.N))
end

-- one stamp dispatch over a list of entries (ski records first, deposits after), with the passes asked for
local function stampChunk(L, tex, recs, deps, walls, cuts)
    local bx = newBox()
    recBuf:Seek(0)
    for _, r in ipairs(recs) do writeRecord(r); recordBox(bx, r, false) end
    for _, d in ipairs(deps) do writeDeposit(d); depositBox(bx, d, false) end
    if bx[1] > bx[2] then return nil end
    local tb = texelBox(bx, L)
    kStamp:SetImage("src", tex, 0)
    kStamp:SetImage("dst", texScratch, 0)
    setCommon(kStamp, L)
    kStamp:SetShaderParameter("u_e", v4(L.enc))
    kStamp:SetShaderParameter("u_box", Vector4(tb[1], tb[2], tb[3], tb[4]))
    kStamp:SetShaderParameter("u_cnt", Vector4(#recs, #deps, walls and 1 or 0, cuts and 1 or 0))
    kStamp:SetShaderParameter("u_rec", recBuf)
    dispatch(kStamp, tb[3], tb[4], "stamp")
    kCopy:SetImage("src", texScratch, 0)
    kCopy:SetImage("dst", tex, 0)
    kCopy:SetShaderParameter("u_box", Vector4(tb[1], tb[2], tb[3], tb[4]))
    dispatch(kCopy, tb[3], tb[4], "copy")
    return tb
end

-- the records [i0, count) and the deposits into map L, in the original's order: walls of all, cuts of all, deposits
local function stampAll(L, tex, i0, deps)
    local recs = {}
    for r = i0, count - 1 do recs[#recs + 1] = r end
    stats_.records = stats_.records + #recs + #deps
    local dirty = nil
    if #recs + #deps <= MAXR then
        if #recs + #deps > 0 then dirty = stampChunk(L, tex, recs, deps, true, true) end
        return dirty
    end
    local function chunks(list)
        local out, cur = {}, {}
        for _, x in ipairs(list) do
            cur[#cur + 1] = x
            if #cur == MAXR then out[#out + 1] = cur; cur = {} end
        end
        if #cur > 0 then out[#out + 1] = cur end
        return out
    end
    local rc, dc = chunks(recs), chunks(deps)
    for pass = 1, 2 do
        for _, c in ipairs(rc) do
            local b = stampChunk(L, tex, c, {}, pass == 1, pass == 2)
            if b then dirty = unionTexel(dirty, b) end
        end
    end
    for _, c in ipairs(dc) do
        local b = stampChunk(L, tex, {}, c, false, false)
        if b then dirty = unionTexel(dirty, b) end
    end
    return dirty
end

-- the near map's light over the bake quads of the records [i0, count) and the deposits
local function bakeAll(i0, deps)
    local list = {}
    for r = i0, count - 1 do list[#list + 1] = r end
    for _, d in ipairs(deps) do list[#list + 1] = d end
    local dirty = nil
    local i = 1
    while i <= #list do
        local recs, ds = {}, {}
        local j = i
        while j <= #list and #recs + #ds < MAXR do
            local x = list[j]
            if type(x) == "number" then recs[#recs + 1] = x else ds[#ds + 1] = x end
            j = j + 1
        end
        i = j
        local bx = newBox()
        recBuf:Seek(0)
        for _, r in ipairs(recs) do writeRecord(r); recordBox(bx, r, true) end
        for _, d in ipairs(ds) do writeDeposit(d); depositBox(bx, d, true) end
        local tb = texelBox(bx, LN)
        kBake:SetTexture("tT", texNear)
        kBake:SetImage("dst", texLit, 0)
        setCommon(kBake, LN)
        kBake:SetShaderParameter("u_box", Vector4(tb[1], tb[2], tb[3], tb[4]))
        kBake:SetShaderParameter("u_cnt", Vector4(#recs, #ds, 0, 0))
        kBake:SetShaderParameter("u_rec", recBuf)
        dispatch(kBake, tb[3], tb[4], "bake")
        dirty = unionTexel(dirty, tb)
    end
    return dirty
end

-- the deposits a map has not had yet (all those within its reach when it starts afresh)
local function depList(L, fresh)
    local out = {}
    local i0 = fresh and 1 or max(#dep - (depN - L.dsent), 0) + 1
    local r2 = (L.keep + 3) * (L.keep + 3)
    for i = i0, #dep do
        local d = dep[i]
        if #out < MAXD and (d.x - cx) ^ 2 + (d.z - cz) ^ 2 <= r2 then out[#out + 1] = d end
    end
    return out
end

-- the blurred levels of a map after it was pressed (17_tracks.js mip): a lower Quality level ('tmip' 2,
-- T.mipEvery) makes them every other frame, the press itself still every frame; a fresh map gets them at once. What
-- is owed is kept per map as the union of the boxes (true = the whole map) and made by flushMips.
local owed = {}          -- tex -> { x0, z0, w, h } | true
local function mipsK(tex, box, now)
    local o = owed[tex]
    if o then
        if o == true or not box then box = nil
        else
            local x0, z0 = min(o[1], box[1]), min(o[2], box[2])
            local x1, z1 = max(o[1] + o[3], box[1] + box[3]), max(o[2] + o[4], box[2] + box[4])
            box = { x0, z0, x1 - x0, z1 - z0 }
        end
    end
    local k = T.mipEvery or 1
    if now or k <= 1 or frame % k == 0 then
        owed[tex] = nil
        mips(tex, box)
    else
        owed[tex] = box or true
    end
end
local function flushMips()
    local k = T.mipEvery or 1
    if k > 1 and frame % k ~= 0 then return end
    for tex, o in pairs(owed) do
        owed[tex] = nil
        mips(tex, o ~= true and o or nil)
    end
end

-- bring one map up to date: press in the steps it has not seen, now and then wipe what the skier left for good
local function press(L, tex)
    local moved = hypot(cx - L.wx, cz - L.wz)
    local fresh = L.fresh or moved > L.span - 2 * L.keep - 0.5
    local wp = fresh or moved > L.every
    local i0 = max(L.sent - base, 0)
    if fresh then
        local r2 = (L.keep + 1) * (L.keep + 1)
        i0 = count
        while i0 > 0 do
            local dx, dz = wpos[i0 * 2 - 1] - cx, wpos[i0 * 2] - cz
            if dx * dx + dz * dz > r2 then break end
            i0 = i0 - 1
        end
    end
    local n = count - i0
    L.sent = base + count
    L.fresh = false
    local nd = fresh and #dep or (depN - L.dsent)
    if n == 0 and not wp and nd == 0 then return false end
    if wp then L.wx, L.wz = cx, cz end
    local deps = nd > 0 and depList(L, fresh) or {}
    L.dsent = depN
    -- (T.benchRepeat > 1: the same GPU work done that many times, to measure its cost)
    for _ = 1, T.benchRepeat do
        if fresh then wipe(tex, L, 0, L.clear) end
        local dirty = stampAll(L, tex, i0, deps)
        -- TODO(port): the wipe and its mips go over the whole 1024^2 map (most of the ~0.1 ms GPU); only the crescent
        -- left behind since the last wipe needs it. (Quality 'tmip': mipsK makes the levels every T.mipEvery frames)
        if wp then wipe(tex, L, L.keep, L.clear) end
        if wp then mipsK(tex, nil, fresh) elseif dirty then mipsK(tex, dirty, fresh) end
        if L.k == 0 then
            -- the light of the near map, worked out again round the new stamps only
            if fresh then wipe(texLit, L, 0, LIT0) end
            local ld = nil
            if n > 0 or #deps > 0 then ld = bakeAll(i0, deps) end
            if wp then wipe(texLit, L, L.keep, LIT0) end
            if wp then mipsK(texLit, nil, fresh) elseif ld then mipsK(texLit, ld, fresh) end
        end
    end
    return true
end

-- the maps on every terrain material (the terrain may be made before or after the tracks)
local function bindTerrain()
    local ok, Terrain = pcall(require, "terrain.Terrain")
    if not ok or not Terrain or not Terrain.materials then return end
    Terrain.tracks = T
    for _, m in pairs(Terrain.materials()) do
        if m and not bound[m] then
            m:SetSurfaceTexture("tTrk", texNear)
            m:SetSurfaceTexture("tTrkL", texLit)
            m:SetSurfaceTexture("tTrkF", texFar)
            bound[m] = true
        end
    end
end

local SKI_NAMES = { "sa0", "sa1", "sa2", "sb0", "sb1", "sb2", "la0", "la1", "lb0", "lb1" }
-- (uniform names and one persistent Variant each, refilled in place: no Lua garbage a frame)
local SKI_UNI, SKI_VAR = {}, {}
for i, nme in ipairs(SKI_NAMES) do SKI_UNI[i], SKI_VAR[i] = "u_" .. nme, Variant() end
local skiV4 = Vector4()

-- this frame's skis and legs (the figure is solved by now) on the terrain materials: Terrain.update ran before the
-- figure, so what it set came from the figure of the frame before
local function pushFigure()
    figureFrame()
    local vals = SKI_VAR
    for i, nme in ipairs(SKI_NAMES) do
        local a = U[nme]
        skiV4.x, skiV4.y, skiV4.z, skiV4.w = a[1], a[2], a[3], a[4]
        vals[i]:Set(skiV4)
    end
    for m, _ in pairs(bound) do
        for i = 1, #SKI_UNI do m:SetShaderParameter(SKI_UNI[i], vals[i]) end
    end
end

--- Once, after the scene exists. Returns false when compute is unavailable (the CPU side - lift, deep, frame -
--- still works; the terrain then gets no maps).
---@param scene Scene|nil
---@return boolean
function T.init(scene)
    G.tracks = T
    local okT, Terrain = pcall(require, "terrain.Terrain")
    if okT and Terrain then Terrain.tracks = T end
    if gpuOk then return true end
    if not graphics or not graphics:GetComputeShaderSupport() then
        print("[Tracks] ERROR: compute shaders are not supported on this device (no track maps)")
        return false
    end
    texNear, texLit, texFar = makeMap(), makeMap(), makeMap()
    texScratch = Texture2D:new()
    texScratch:SetNumLevels(1)
    texScratch:SetComputeWrite(true)
    texScratch:SetSRGB(false)
    texScratch:SetFilterMode(FILTER_NEAREST)
    if not texNear or not texLit or not texFar or not texScratch:SetSize(T.N, T.N, Graphics:GetRGBAFloat16Format()) then
        print("[Tracks] ERROR: map allocation failed")
        return false
    end
    texDetail = cache:GetResource("Texture2D", "Textures/Terrain/Detail.png")
    kStamp, kCopy, kWipe, kMip, kBake = kernel("TrackStampCS"), kernel("TrackCopyCS"), kernel("TrackWipeCS"),
        kernel("TrackMipCS"), kernel("TrackBakeCS")
    if not (kStamp and kCopy and kWipe and kMip and kBake and texDetail) then
        print("[Tracks] ERROR: kernels or Textures/Terrain/Detail.png missing")
        return false
    end
    kStamp:SetTexture("tDetail", texDetail)
    recBuf:Resize(MAXR * 5 * 16)
    clearAll(texNear, LN.clear)
    clearAll(texLit, LIT0)
    clearAll(texFar, LF.clear)
    gpuOk = true
    T.near, T.light, T.far = texNear, texLit, texFar
    bindTerrain()
    return true
end

--- Every rendered frame, after the figure is solved: press, wipe and bake the maps (the original's T.pre), and this
--- frame's skis and legs to the terrain.
function T.pre()
    local t0 = clock()
    nDispatch = 0
    stats_.records = 0
    frame = frame + 1
    depLand()
    if gpuOk then
        bindTerrain()
        -- (the light is baked for the one bearing the sun keeps all day)
        local az = Clock.az or -0.2
        if saz ~= az then
            saz = az
            su[1], su[2] = sin(az), -cos(az)
            LN.fresh = true
        end
        -- ... and for the sun's height above the lie of the slope the skier is on
        local nx, ny, nz = Course.normal(cx, cz)
        local elev = Clock.elev or (Clock.sunElev and Clock.sunElev()) or 0.2
        su[3] = max(tan(elev) + (nx * su[1] + nz * su[2]) / max(ny, 0.2), 0.03)
        if T.enabled then
            press(LN, texNear)
            if LF.fresh or (frame & 3) == 0 then press(LF, texFar) end
        end
        if next(owed) then flushMips() end
        pushFigure()
    end
    stats_.dispatches = nDispatch
    stats_.preMs = (clock() - t0) * 1000
end

--- Nothing to do: the maps are addressed by absolute world position.
function T.onOriginShift() end

function T.stats() return stats_ end
function T.ready() return gpuOk end

return T
