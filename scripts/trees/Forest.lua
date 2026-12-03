-- The forest: which trees stand round the camera and at which level of detail. Port of Cold Smoke src/14_trees.js
-- Trees (placement: describe / chunk; selection: T.update pass 0, the mesh ranges r0c / r1c and their hand-over
-- bands, the instance record `put`). Everything in the original frame and double precision; the engine sees the
-- result as one StaticModel per mesh tree and level (node pools per kind and level, instance uniforms i0..i3, see
-- assets/Shaders/BLGL/Trees/TreeMesh.shader) and the cards (scripts/trees/TreeCards.lua, which reads chunk()).
-- Variant defaults only: tvar c (mixed wood), rtree b (wind-flagged ridge spruce), tpass b (every tree stays).
--
-- Differences from the original, on purpose:
--   * every mesh tree keeps a coarse node that casts the shadow (the original drew every mesh tree's coarse mesh into
--     its shadow map); where the tree is fine only, that node's colour pass is cut away entirely by its LOD band
--     (lo = 1), so the fine node needs no shadow of its own;
--   * no instance buffers: per-tree instance uniforms, written only when they change.

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local MU = require("core.MathUtil")
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local TD = require("trees.TreeData")
local Textures = require("render.Textures")   -- full mip chains (the original genMips these textures)

local floor, abs, sqrt, min, max = math.floor, math.abs, math.sqrt, math.min, math.max
local cos, sin, atan, tan = math.cos, math.sin, math.atan, math.tan
local smooth, clamp, damp = MU.smooth, MU.clamp, MU.damp
local hash2U, hash2, vnoise2 = MU.hash2U, MU.hash2, MU.vnoise2
local TAU = math.pi * 2

local F = {
    NV = 10, r0 = 14, w0 = 3.5, max0 = 8, r1 = 48, w1 = 8, max1 = 72, far = 460,
    life = 1,
    stats = { near = 0, l0 = 0, l1 = 0, cand = 0, chunks = 0, nodes = 0, setCalls = 0 },
}
local CH = 8
local TREE_CELL = Course.TREE_CELL
local CS = CH * TREE_CELL           -- 36 m
F.CH, F.CS = CH, CS
local NF = 12                       -- x y z h cos sin kind seed leanX leanZ girth load
F.NF = NF

-- ---------------------------------------------------------------- placement (14_trees.js:532-587)

local _at, _at2 = {}, {}
--- One tree's record into out[o + 1 .. o + 12] (the original's describe; kind < 0: the kind follows from the place).
local function describe(out, o, x, z, h, rot, hint, seed, kind)
    local q = hash2U(floor(x * 8), floor(z * 8)) & 0xffff
    local r1, r2, r3, r4 = hash2(q, 71), hash2(q, 72), hash2(q, 73), hash2(q, 74)
    local ca = Course.at(-z, _at)
    local ridge = ca.ridge or 0
    local off = abs(x - ca.cx) - ca.hw
    local v = kind
    if v < 0 then
        v = hint < 2 and 0 or hint < 3 and 1 or 2
        if h < 7.6 then v = 4 elseif h > 15.2 and r1 < 0.8 then v = 3 elseif r2 < 0.04 and off > 9 then v = 6 elseif r2 < 0.10 then v = 5 end
        -- up on the ridge: wind-flagged, the flags standing out across the run (rtree b)
        if ridge > 0.45 and r4 < smooth(0.45, 0.8, ridge) * 0.92 then
            local cx0 = ca.cx
            local g = (Course.at(-z + 6, _at2).cx - cx0) / 6
            local l = MU.jshypot(1, g)
            v = 7
            rot = atan(-g / l, 1 / l) + 0.25 * (r3 - 0.5)
        end
        -- tvar c, the mixed wood: larches and stone pines in stands of their own, never on the ridge
        if v ~= 7 and v ~= 6 then
            local r5 = hash2(q, 75)
            local nl, np = vnoise2(x / 85, z / 85, 61), vnoise2(x / 120, z / 120, 67)
            if r5 < smooth(-0.15, 0.35, nl) * 0.75 then v = 8
            elseif v ~= 3 and hash2(q, 76) < smooth(-0.05, 0.4, np) * 0.7 * (1 - ridge) then v = 9 end
        end
    end
    local la = v == 7 and 0.32 or r3 * TAU
    local lk = 0.012 + 0.05 * r4 * r4 + 0.03 * ridge
    out[o + 1] = x; out[o + 2] = Course.height(x, z, 0.5); out[o + 3] = z; out[o + 4] = h
    out[o + 5] = cos(rot); out[o + 6] = sin(rot); out[o + 7] = v; out[o + 8] = seed
    out[o + 9] = cos(la) * lk; out[o + 10] = sin(la) * lk - 0.012; out[o + 11] = 0.9 + 0.22 * r1
    out[o + 12] = clamp(0.84 + 0.17 * vnoise2(x / 70, z / 70, 31) + 0.2 * (r2 - 0.5) + 0.3 * ridge, 0.62, 1.15)
    -- tvar b / c: no two alike (stand colour in the seed, girth, how much snow)
    local r6, r7 = hash2(q, 77), hash2(q, 78)
    out[o + 8] = clamp(0.5 + 0.48 * vnoise2(x / 110, z / 110, 53) + 0.3 * (r7 - 0.5), 0.002, 0.998)
    out[o + 11] = 0.64 + 0.78 * r1
    out[o + 12] = clamp(0.62 + 0.60 * vnoise2(x / 55, z / 55, 31) + 0.65 * (r6 - 0.5) + 0.3 * ridge, 0.05, 1.15)
    if v == 8 then out[o + 12] = 0.3 + 0.2 * r6 end
end
F.describe = describe

local chunks, chunkOrder, chunkHead, chunkN = {}, {}, 1, 0
local chunkGen = 0          -- bumped by F.reset: a sliced build begun before it does not store its result
local _tc = {}

-- the trees of chunk (cx, cz) into a fresh array; pause (optional) is called after every tree cell, so a time-sliced
-- caller (trees/TreeCards.lua's build coroutine) can yield there
local function buildChunk(cx, cz, pause)
    local c = {}
    local n = 0
    local tc = pause and {} or _tc
    for j = 0, CH - 1 do
        for i = 0, CH - 1 do
            local t = Course.treeInCell(cx * CH + i, cz * CH + j, tc)
            if t.ok then
                describe(c, n, t.x, t.z, t.h, t.rot, t.variant, (t.seed & 0xffff) / 65536, -1)
                n = n + NF
            end
            if pause then pause() end
        end
    end
    return c
end

local function store(key, c)
    chunks[key] = c
    chunkN = chunkN + 1
    chunkOrder[#chunkOrder + 1] = key
    if chunkN > 2400 then       -- (forget the 600 oldest)
        for k = chunkHead, chunkHead + 599 do chunks[chunkOrder[k]] = nil; chunkOrder[k] = nil end
        chunkHead = chunkHead + 600
        chunkN = chunkN - 600
    end
    return c
end

--- The trees of chunk (cx, cz) (8 x 8 tree cells), cached: a flat array of NF numbers per tree.
function F.chunk(cx, cz)
    local key = (cx + 4096) * 2097152 + (cz + 1048576)
    local c = chunks[key]
    if c then return c end
    return store(key, buildChunk(cx, cz, nil))
end

--- F.chunk for a time-sliced caller: pause() is called after every tree cell (it may yield the caller's coroutine).
--- The same array as F.chunk; if a synchronous F.chunk built the chunk meanwhile, that one is returned.
---@param pause fun()
function F.chunkSliced(cx, cz, pause)
    local key = (cx + 4096) * 2097152 + (cz + 1048576)
    local c = chunks[key]
    if c then return c end
    local gen = chunkGen
    c = buildChunk(cx, cz, pause)
    if gen ~= chunkGen then return c end
    return chunks[key] or store(key, c)
end

function F.reset()
    chunks, chunkOrder, chunkHead, chunkN = {}, {}, 1, 0
    chunkGen = chunkGen + 1
end

-- ---------------------------------------------------------------- the engine side: materials and node pools

local scene_ = nil
local mats = {}         -- [v + 1] TreeMesh material of kind v
local models = {}       -- [v + 1][lod + 1]
local pools = {}        -- [v + 1][lod + 1] = { used = { [key] = entry }, free = { entry... } }
F.mats = mats

---@param scene Scene
---@param bind fun(m: Material)
function F.init(scene, bind)
    scene_ = scene
    local detail = Textures.mipmapped("Textures/Sky/Detail.png")
    for v = 0, F.NV - 1 do
        local m = Material:new()
        if not m:SetSurfaceShader("Shaders/BLGL/Trees/TreeMesh.shader") then error("Forest: TreeMesh.shader failed") end
        m:SetSurfaceTexture("tDetail", detail)
        m:SetShaderParameter("u_tp", sv4(0, TD.kinds[v + 1].HWV, v, 1))
        m:SetShaderParameter("u_tk", sv4(0, 0, 0, 0))
        bind(m)
        mats[v + 1] = m
        models[v + 1] = {}
        pools[v + 1] = {}
        for l = 0, 1 do
            models[v + 1][l + 1] = cache:GetResource("Model", "Models/Trees/Tree" .. v .. "_" .. l .. ".mdl")
            pools[v + 1][l + 1] = { used = {}, free = {}, mark = {} }
        end
    end
    F.root = scene:CreateChild("Forest")
end

local function newEntry(v, l)
    local node = F.root:CreateChild("Tree")
    local sm = node:CreateComponent("StaticModel")
    sm.model = models[v + 1][l + 1]
    sm.material = mats[v + 1]
    sm.castShadows = (l == 1)
    F.stats.nodes = F.stats.nodes + 1
    return { node = node, sm = sm, i = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, ox = nil }
end

local setCalls = 0
-- write the instance record of a tree into a node (only the vec4s that changed)
local function writeEntry(e, rec, ox, oy, oz)
    local i = e.i
    local sm = e.sm
    local s = rec[4]
    local x, y, z = rec[1], rec[2], rec[3]
    if i[1] ~= x or i[2] ~= y or i[3] ~= z or i[4] ~= s or e.ox ~= ox or e.oy ~= oy or e.oz ~= oz then
        i[1], i[2], i[3], i[4] = x, y, z, s
        e.ox, e.oy, e.oz = ox, oy, oz
        local ix, iy, iz = x - ox, y - oy - 0.10 * s, z - oz
        e.node.position = Vector3(ix, iy, -iz)
        e.node.scale = Vector3(s, s, s)
        sm:SetInstanceShaderParameter("i0", sv4(ix, iy, iz, s))
        setCalls = setCalls + 1
    end
    for k = 5, 16, 4 do
        local a, b, c, d = rec[k], rec[k + 1], rec[k + 2], rec[k + 3]
        if i[k] ~= a or i[k + 1] ~= b or i[k + 2] ~= c or i[k + 3] ~= d then
            i[k], i[k + 1], i[k + 2], i[k + 3] = a, b, c, d
            sm:SetInstanceShaderParameter(k == 5 and "i1" or k == 9 and "i2" or "i3", sv4(a, b, c, d))
            setCalls = setCalls + 1
        end
    end
end

-- ---------------------------------------------------------------- selection (14_trees.js:850-977, pass 0)

local ring = nil
local function ringTable(R)
    local n = math.ceil(R / CS) + 1
    local a = {}
    for dz = -n, n do for dx = -n, n do a[#a + 1] = { dx, dz, MU.jshypot(dx, dz) } end end
    table.sort(a, function(p, q) return p[3] < q[3] end)
    ring = { far = R }
    for i, e in ipairs(a) do ring[i * 2 - 1] = e[1]; ring[i * 2] = e[2] end
end

-- candidates (mesh trees in the view wedge): the chunk array and offset, distance
local candA, candO, candD, order = {}, {}, {}, {}
local candN = 0
F.cand = { A = candA, O = candO, D = candD }
local r0c, r1c = 0.0, 0.0
local rec = {}
F.view = { fx = 0.0, fz = -1.0, thx = 1.0, mrgM = 7, RM = 48, r1c = 48, w1z = 8, R = 460, zoom = 1, px = 0.0, pz = 0.0 }

-- (the candidate test and the distance order, made once instead of a closure each a frame; q*: this frame's view)
local qpx, qpz, qRM2, qfx, qfz, qmrg, qthx = 0.0, 0.0, 0.0, 0.0, -1.0, 7, 1.0
local function one(c, o)
    local dx, dz = c[o + 1] - qpx, c[o + 3] - qpz
    local d2 = dx * dx + dz * dz
    if d2 >= qRM2 then return end
    local al = dx * qfx + dz * qfz
    local sd = abs(dx * qfz - dz * qfx)
    if al > -qmrg and sd < max(al, 0) * qthx + qmrg and candN < 640 then
        candN = candN + 1
        candA[candN] = c; candO[candN] = o; candD[candN] = sqrt(d2)
    end
end
local function nearer(a, b) return candD[a] < candD[b] end

--- Choose this frame's mesh trees and write them into the node pools.
---@param px number lens x (original frame)
---@param pz number lens z
---@param dt number
---@param extra table|nil list of extra records (saplings): flat arrays of NF numbers each
---@param life table|nil TreeLife: shake(key), shed(key), live(dt) hooks
function F.update(px, pz, dt, extra, life)
    local cam = CameraOut.R.cam
    local aspect = CameraOut.aspect()
    local R = F.far
    if not ring or ring.far ~= R then ringTable(R) end
    dt = (dt > 0 and dt < 0.1) and dt or 0
    local fl = MU.jshypot(cam.fwd[1], cam.fwd[3])
    if fl == 0 then fl = 1 end
    local fx, fz = cam.fwd[1] / fl, cam.fwd[3] / fl
    local thx = tan(cam.fovY / 2) * max(aspect or 0.5, 0.3) * 1.15 + 0.06
    local mrgM = 7
    local zoom = clamp(0.5463 / tan(cam.fovY / 2), 1, 6)
    local zr0, zr1 = F.r0 * zoom, F.r1 * zoom
    local RM = zr1
    local RM2 = RM * RM
    local ox, oy, oz = CameraOut.origin()
    candN = 0
    qpx, qpz, qRM2, qfx, qfz, qmrg, qthx = px, pz, RM2, fx, fz, mrgM, thx
    local ccx, ccz = floor(px / CS), floor(pz / CS)
    local crad = CS * 0.71
    local nch = 0
    for i = 1, #ring, 2 do
        local cx, cz = ccx + ring[i], ccz + ring[i + 1]
        local mx, mz = (cx + 0.5) * CS - px, (cz + 0.5) * CS - pz
        local md = MU.jshypot(mx, mz)
        if md > RM + crad then
            if MU.jshypot(ring[i], ring[i + 1]) * CS > RM + 3 * CS then break end
        else
            local c = F.chunk(cx, cz)
            nch = nch + 1
            for k = 0, #c - 1, NF do one(c, k) end
        end
    end
    if extra then for k = 1, #extra do one(extra[k], 0) end end
    if life then life.live(dt, candA, candO, candD, candN) end
    for i = 1, candN do order[i] = i end
    for i = candN + 1, #order do order[i] = nil end
    table.sort(order, nearer)
    -- the two ranges draw in to the first tree over each budget, smoothly (a hand-over is always across a band)
    local t0 = candN > F.max0 and min(zr0, candD[order[F.max0 + 1]]) or zr0
    local t1 = candN > F.max1 and min(zr1, candD[order[F.max1 + 1]]) or zr1
    r0c = (dt > 0 and r0c > 0) and damp(r0c, t0, 5, dt) or t0
    r1c = (dt > 0 and r1c > 0) and damp(r1c, t1, 5, dt) or t1
    local w0z, w1z = F.w0 * zoom, F.w1 * zoom
    -- pools: mark all unused, then claim
    for v = 1, F.NV do for l = 1, 2 do local p = pools[v][l]; local m = p.mark; for k in pairs(m) do m[k] = nil end end end
    local st = F.stats
    st.l0, st.l1, st.near = 0, 0, 0
    setCalls = 0
    local lifeK = F.life
    for n = 1, candN do
        local i = order[n]
        local c, o, d = candA[i], candO[i], candD[i]
        local f0 = smooth(r0c, r0c - w0z, d)
        local f1 = smooth(r1c, r1c - w1z, d)
        if f1 > 0 then
            local v = c[o + 7]
            local key = c[o + 1] * 8191 + c[o + 3]
            local shake, shedId, shedT = 0, 0, 0
            if life then shake, shedId, shedT = life.state(key) end
            -- the record (14_trees.js put): i0 xyz s | i1 cos sin lo hi | i2 lean girth load | i3 seed shake shed id t
            rec[1], rec[2], rec[3], rec[4] = c[o + 1], c[o + 2], c[o + 3], c[o + 4] / 10
            rec[5], rec[6] = c[o + 5], c[o + 6]
            rec[9], rec[10], rec[11], rec[12] = c[o + 9], c[o + 10], c[o + 11], c[o + 12]
            rec[13], rec[14], rec[15], rec[16] = min(c[o + 8], 0.999), shake * lifeK, shedId, shedT
            for l = 0, 1 do
                -- coarse: always (it casts the shadow); fine: while any of it shows
                if l == 1 or f0 > 0 then
                    local p = pools[v + 1][l + 1]
                    local e = p.used[key]
                    if not e then
                        e = table.remove(p.free)
                        if not e then e = newEntry(v, l) else e.node:SetEnabled(true) end
                        p.used[key] = e
                    end
                    p.mark[key] = true
                    if l == 1 then rec[7], rec[8] = f0, f1 else rec[7], rec[8] = 0, f0 end
                    writeEntry(e, rec, ox, oy, oz)
                    if l == 1 then st.l1 = st.l1 + (f0 < 1 and 1 or 0) else st.l0 = st.l0 + 1 end
                end
            end
            st.near = st.near + 1
        end
    end
    -- release what was not claimed
    for v = 1, F.NV do
        for l = 1, 2 do
            local p = pools[v][l]
            for key, e in pairs(p.used) do
                if not p.mark[key] then
                    p.used[key] = nil
                    e.node:SetEnabled(false)
                    p.free[#p.free + 1] = e
                end
            end
        end
    end
    st.cand, st.chunks, st.setCalls = candN, nch, setCalls
    local V = F.view
    V.fx, V.fz, V.thx, V.mrgM, V.RM, V.r1c, V.w1z, V.R, V.zoom, V.px, V.pz = fx, fz, thx, mrgM, RM, r1c, w1z, R, zoom, px, pz
end

--- Per-frame material uniforms: the gust phase at the render origin and the skier among the boughs.
local TK = Vector4()
function F.setUniforms(gp, kx, kz, on, win)
    TK.x, TK.y, TK.z, TK.w = kx, kz, on, win
    for v = 1, F.NV do
        local m = mats[v]
        m:SetShaderParameter("u_tp", sv4(gp, TD.kinds[v].HWV, v - 1, 1))
        m:SetShaderParameter("u_tk", TK)
    end
end

--- The floating origin moved: every node is re-placed at its next write.
function F.onOriginShift()
    if not pools[1] then return end
    for v = 1, F.NV do for l = 1, 2 do for _, e in pairs(pools[v][l].used) do e.ox = nil end end end
end

return F
