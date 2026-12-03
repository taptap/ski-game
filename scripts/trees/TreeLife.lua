-- The trees' life: a brushed tree shudders, a bough lets its load go and springs back, the snow in the air.
-- Port of Cold Smoke src/14_trees.js live / puff / letGo / facing / boughPoint / ground / dustStep / T.sift and the
-- treeDust pipeline (rendered here by assets/Shaders/BLGL/Trees/TreeDust.shader from a dynamic vertex buffer).
-- Original frame, double precision, the original's own RNG(7717) stream.
-- The load that slides off a bough is handed in the original to the thrown snow (Spray.puff / grain, Grains.clumps,
-- `bomb`); those belong to the spray port: TreeLife.spray (a table with puff / grain / clumps / onEmit, same arguments
-- as the original) is called when present; fx/Spray.lua sets it in Spray.init (fx/SprayTrees.lua adapter).

local MU = require("core.MathUtil")
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local Globals = require("render.Globals")
local TD = require("trees.TreeData")
local Textures = require("render.Textures")   -- full mip chains (the original genMips these textures)

local floor, abs, sqrt, exp, min, max = math.floor, math.abs, math.sqrt, math.exp, math.min, math.max
local cos, sin, atan = math.cos, math.sin, math.atan
local smooth, clamp, lerp = MU.smooth, MU.clamp, MU.lerp
local TAU = math.pi * 2

local L = { spray = nil, stats = { parts = 0, sheds = 0, bombs = 0 } }

local F = nil           -- trees.Forest
local G = nil           -- core.Game
local rnd = MU.RNG(7717)
local NP, DF = 1280, 12
local dust = {}         -- flat: DF numbers per speck
local nDust = 0
local shake, shed, dumped = {}, {}, {}
local shedN, dumpedN = 0, 0
local shedT, shedAt = 2.5, nil
local tick = 0
local events = {}

-- the five sorts of snow in the air: drag (1/s), fall (m/s2), spread (m/s), how solid, how it glints
local SORT = { { 3.0, 1.4, 0.13, 0.40, 0 }, { 1.5, 9.8, 0, 1.0, 1 }, { 0.75, 9.8, 0, 1.0, 0.25 }, { 3.0, 1.0, 0, 0.3, 2.2 }, { 1.2, 9.8, 0.10, 0.35, 0 } }
local SHED, BRUSH, NEAR = { 0.14, 0.44, 0.66, 0.76 }, { 0.40, 0.74, 0.78, 0.92 }, { 0.55, 0.70, 0.70, 1.0 }

local function kindOf(c, o) return TD.kinds[c[o + 7] + 1] end

-- a point on a bough of a standing tree, in the world: r out along it, w across (and the way out along the bough)
local _bp = { 0, 0, 0, 0, 0 }
local function boughPoint(c, o, b, r, w)
    local g, s = c[o + 11], c[o + 4] / 10
    local mx = (b.ax + r * b.ca - w * b.sa) * g
    local mz = (b.az + r * b.sa + w * b.ca) * g
    local my = b.y0 + b.rise * r - b.k2 * r * r + 0.06
    local q = MU.sat(my / 10)
    local cs, sn = c[o + 5], c[o + 6]
    _bp[1] = c[o + 1] + (mx * cs + mz * sn + c[o + 9] * q * q * 10) * s
    _bp[2] = c[o + 2] + (my - 0.10) * s
    _bp[3] = c[o + 3] + (mz * cs - mx * sn + c[o + 10] * q * q * 10) * s
    _bp[4] = b.ca * cs + b.sa * sn
    _bp[5] = b.sa * cs - b.ca * sn
    return _bp
end

local _gr, grKey = { 0, 0 }, nil
local function ground(c, o)
    local x, z = c[o + 1], c[o + 3]
    local key = x * 8191 + z
    if key ~= grKey then
        grKey = key
        _gr[1] = (Course.height(x + 1.5, z, 0.5) - Course.height(x - 1.5, z, 0.5)) / 3
        _gr[2] = (Course.height(x, z + 1.5, 0.5) - Course.height(x, z - 1.5, 0.5)) / 3
    end
    return _gr
end

-- n specks let go along a bough. W: shares of the sorts; late: over how long they let go (s)
local function puff(c, o, b, n, W, late)
    local s = sqrt(c[o + 4] / 10)
    local Gr = ground(c, o)
    for _ = 1, n do
        if nDust >= NP then return end
        local f = 0.25 + 0.75 * rnd()
        local p = boughPoint(c, o, b, b.L * f, (rnd() - 0.5) * b.W * 1.1)
        local q = nDust * DF
        nDust = nDust + 1
        local e = rnd()
        local k = e < W[1] and 0 or e < W[2] and 1 or e < W[3] and 2 or e < W[4] and 3 or 4
        local out = 0.15 + 0.6 * rnd()
        local hang = k == 0 or k == 3
        dust[q + 1], dust[q + 2], dust[q + 3] = p[1], p[2], p[3]
        dust[q + 4] = p[4] * out + (rnd() - 0.5) * 0.6
        dust[q + 5] = hang and (0.3 - 1.2 * rnd()) or (-0.3 - 0.9 * rnd())
        dust[q + 6] = p[5] * out + (rnd() - 0.5) * 0.6
        dust[q + 7] = -late * ((1 - f) * 0.55 + 0.45 * rnd()) - 1e-4
        dust[q + 8] = k == 0 and (2.2 + 2.0 * rnd()) or k == 3 and (1.6 + 2.4 * rnd()) or (1.2 + 1.0 * rnd())
        local sz
        if k == 0 then sz = 0.14 + 0.12 * rnd() elseif k == 1 then sz = 0.012 + 0.016 * rnd() elseif k == 2 then sz = 0.025 + 0.035 * rnd()
        elseif k == 3 then sz = 0.011 else sz = 0.09 + 0.09 * rnd() end
        dust[q + 9] = sz * s
        dust[q + 10] = rnd()
        dust[q + 11] = k
        dust[q + 12] = c[o + 2] + Gr[1] * (p[1] + dust[q + 4] * 0.5 - c[o + 1]) + Gr[2] * (p[3] + dust[q + 6] * 0.5 - c[o + 3])
    end
end

-- a bough on the skier's side, between heights u0 and u1 of the crown, that still carries a pillow worth the name
local function facing(c, o, B, u0, u1)
    local P = G and G.s and G.s.p
    if not P then return nil end
    local ux, uz = P[1] - c[o + 1], P[3] - c[o + 3]
    local l = MU.jshypot(ux, uz)
    if l == 0 then l = 1 end
    ux, uz = ux / l, uz / l
    local cs, sn = c[o + 5], c[o + 6]
    local best, bs = nil, -1e9
    for _ = 1, 24 do
        local b = B[floor(rnd() * #B) + 1]
        if not (b.cls > 1 or b.pw > 2 or b.u < u0 or b.u > u1) then
            local sc = (b.ca * cs + b.sa * sn) * ux + (b.sa * cs - b.ca * sn) * uz + 0.3 * rnd()
            if sc > bs then bs = sc; best = b end
        end
    end
    return bs > 0.2 and best or nil
end

-- the load handed to the thrown snow (14_trees.js bomb): only while the spray port is there
local function bomb(c, o, b, power)
    if not L.spray then return end
    L.stats.bombs = L.stats.bombs + 1
    -- the full bomb() (lump, tier bursts, landing ring, hanging dust): fx/SprayTrees.lua, drawing from this RNG
    if L.spray.bomb then L.spray.bomb(c, o, b, power, boughPoint, ground, kindOf(c, o), rnd) end
end

local function setShed(key, id)
    if not shed[key] then shedN = shedN + 1 end
    shed[key] = { id = id, t = 0, seen = tick }
end

local function letGo(c, o, key, low)
    local B = kindOf(c, o).B
    local b = nil
    if shedN >= 96 then return end
    for _ = 1, 14 do
        local e = B[floor(rnd() * #B) + 1]
        if e.cls < 2 and e.pw < 3 and (low and e.u < 0.45 or (not low and e.u > 0.12 and e.u < 0.85)) then b = e; break end
    end
    if not b then return end
    setShed(key, b.id)
    L.stats.sheds = L.stats.sheds + 1
    puff(c, o, b, b.cls > 0 and 100 or 150, SHED, 1)
    bomb(c, o, b, low and 0.8 or 1)
end

-- ---------------------------------------------------------------- the frame

--- (Forest) shake, shed bough id and its time for the tree `key`, and mark a shed bough as still seen
function L.state(key)
    local sh = shed[key]
    if sh then sh.seen = tick end
    return shake[key] or 0, sh and sh.id or 0, sh and min(sh.t / 1.5, 1) or 0
end

function L.event(ev)
    local t = ev.type
    if t == "brush" or t == "crash" or t == "near" or t == "rustle" then events[#events + 1] = ev end
end

--- The saplings that mark a jump while no flags are drawn (Gates off): records as extra trees.
local saplings = {}
function L.extras(camZ)
    if L.gatesOn then return nil end
    local n = 0
    Course.markers(-camZ - 40, -camZ + 460, function(x, z, h, rot)
        n = n + 1
        local r = saplings[n] or {}
        saplings[n] = r
        F.describe(r, 0, x, z, h, rot, 0, 0.37, 4)
    end)
    for i = n + 1, #saplings do saplings[i] = nil end
    return saplings
end

--- (Forest, once a frame, with this frame's mesh candidates) the original's live(dt)
function L.live(dt, candA, candO, candD, candN)
    tick = tick + 1
    for k, a in pairs(shake) do
        local b = a * exp(-dt * 3.0)
        if b < 0.02 then shake[k] = nil else shake[k] = b end
    end
    for _, e in pairs(shed) do e.t = e.t + dt end
    if shedN > 40 then
        for k, e in pairs(shed) do
            if e.seen < tick - 90 then shed[k] = nil; shedN = shedN - 1; if shedN <= 24 then break end end
        end
    end
    if F.life == 0 or dt == 0 then for i = #events, 1, -1 do events[i] = nil end return end
    if dumpedN > 400 then dumped = {}; dumpedN = 0 end
    for _, ev in ipairs(events) do
        for i = 1, candN do
            local c, o = candA[i], candO[i]
            if abs(c[o + 1] - ev.x) <= 0.05 and abs(c[o + 3] - ev.z) <= 0.05 then
                local key = c[o + 1] * 8191 + c[o + 3]
                local B = kindOf(c, o).B
                local hard = ev.type == "crash"
                if ev.type == "rustle" then
                    shake[key] = max(shake[key] or 0, 0.7)
                    local n = 0
                    for _ = 1, 30 do
                        if n >= 4 then break end
                        local b = B[floor(rnd() * #B) + 1]
                        if b.u <= 0.55 then puff(c, o, b, 14, BRUSH, 0.15); n = n + 1 end
                    end
                    local nb = dumped[key] or 0
                    if nb < 5 then
                        local b = facing(c, o, B, 0.08, 0.5)
                        if b then
                            if not dumped[key] then dumpedN = dumpedN + 1 end
                            dumped[key] = nb + 1
                            puff(c, o, b, b.cls > 0 and 40 or 60, SHED, 0.25)
                            bomb(c, o, b, 0.55 + 0.25 * rnd())
                        end
                    end
                elseif ev.type == "near" then
                    local cs, sn = c[o + 5], c[o + 6]
                    local function to(b) return (b.ca * cs + b.sa * sn) * ev.ux + (b.sa * cs - b.ca * sn) * ev.uz end
                    local q0 = nDust
                    shake[key] = max(shake[key] or 0, 0.25 + 0.25 * ev.k)
                    local n = 0
                    for _ = 1, 120 do
                        if n >= 6 then break end
                        local b = B[floor(rnd() * #B) + 1]
                        if b.u > 0.1 and b.u < 0.6 and to(b) > 0.5 then puff(c, o, b, 10, NEAR, 0.1); n = n + 1 end
                    end
                    for q = q0, nDust - 1 do dust[q * DF + 4] = dust[q * DF + 4] + 0.3 * ev.vx; dust[q * DF + 6] = dust[q * DF + 6] + 0.3 * ev.vz end
                    local top = nil
                    for _, b in ipairs(B) do
                        if b.cls < 2 and b.pw < 3 and b.u > 0.15 and b.u < 0.5 and to(b) > (top and to(top) or 0.5) then top = b end
                    end
                    if top and not shed[key] and shedN < 96 then
                        setShed(key, top.id)
                        puff(c, o, top, top.cls > 0 and 100 or 150, SHED, 0.2)
                        bomb(c, o, top, 0.9)
                    end
                else
                    shake[key] = hard and 1.6 or 1.0
                    local n = 0
                    for _ = 1, 40 do
                        if n >= (hard and 16 or 10) then break end
                        local b = B[floor(rnd() * #B) + 1]
                        if b.u <= (hard and 0.9 or 0.6) then puff(c, o, b, 18, BRUSH, 0.2); n = n + 1 end
                    end
                    if not shed[key] then letGo(c, o, key, true) end
                    local nb, m = dumped[key] or 0, hard and 3 or 2
                    for j = 0, m - 1 do
                        if nb + j >= 5 then break end
                        local b = facing(c, o, B, 0.15 + 0.12 * j, 0.75)
                        if not b then break end
                        if not dumped[key] then dumpedN = dumpedN + 1 end
                        dumped[key] = nb + j + 1
                        puff(c, o, b, b.cls > 0 and 50 or 80, SHED, 0.35 + 0.3 * j)
                        bomb(c, o, b, (hard and 0.9 or 0.7) - 0.1 * j)
                    end
                end
                break
            end
        end
    end
    for i = #events, 1, -1 do events[i] = nil end
    -- now and then, somewhere in view, a bough lets its load go by itself
    shedT = shedT - dt
    if shedT <= 0 and candN > 0 then
        shedT = (2.0 + 4.0 * rnd()) * clamp(24 / candN, 1, 6)
        for _ = 1, 8 do
            if shedAt then break end
            local i = floor(rnd() * candN) + 1
            local c, o = candA[i], candO[i]
            local key = c[o + 1] * 8191 + c[o + 3]
            if not (candD[i] < 5 or c[o + 7] == 6 or c[o + 7] == 8 or shed[key]) then letGo(c, o, key, false); break end
        end
        if shedAt then
            for i = 1, candN do
                local c, o = candA[i], candO[i]
                if abs(c[o + 1] - shedAt[1]) < 0.05 and abs(c[o + 3] - shedAt[2]) < 0.05 then letGo(c, o, c[o + 1] * 8191 + c[o + 3], false) end
            end
            shedAt = nil
        end
    end
end

--- test hook: a bough somewhere in view (or of the tree at x, z) lets go at the next step
function L.shedSoon(x, z) shedT = 0; shedAt = x and { x, z } or nil end

-- ---------------------------------------------------------------- the snow in the air (dustStep + its draw)

local scene_, node_, geom_, vb_, ib_, model_
local CAP = NP
---@type Material
local mat_ = nil
local ELEM = nil

function L.init(scene, forest, bind)
    F = forest
    local ok, g = pcall(require, "core.Game")
    G = ok and g or nil
    scene_ = scene
    mat_ = Material:new()
    if not mat_:SetSurfaceShader("Shaders/BLGL/Trees/TreeDust.shader") then print("[TreeLife] TreeDust.shader failed"); mat_ = nil; return end
    mat_:SetSurfaceTexture("tDetail", Textures.mipmapped("Textures/Sky/Detail.png"))
    mat_:SetRenderOrder(140)
    bind(mat_)
    L.material = mat_
    ELEM = { VertexElement(TYPE_VECTOR3, SEM_POSITION), VertexElement(TYPE_VECTOR3, SEM_NORMAL), VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 0) }
    vb_ = VertexBuffer:new()
    vb_:SetSize(CAP * 4, ELEM, true)
    ib_ = IndexBuffer:new()
    ib_:SetSize(CAP * 6, false)
    local ib = VectorBuffer()
    for i = 0, CAP - 1 do
        local a = i * 4
        ib:WriteUShort(a); ib:WriteUShort(a + 1); ib:WriteUShort(a + 2); ib:WriteUShort(a + 1); ib:WriteUShort(a + 3); ib:WriteUShort(a + 2)
    end
    ib_:SetData(ib)
    geom_ = Geometry:new()
    geom_:SetVertexBuffer(0, vb_)
    geom_:SetIndexBuffer(ib_)
    geom_:SetDrawRange(TRIANGLE_LIST, 0, 0, false)
    model_ = Model:new()
    model_.numGeometries = 1
    model_:SetGeometry(0, 0, geom_)
    -- (the specks stay within a few hundred metres of the lens, and the render origin follows the lens)
    model_.boundingBox = BoundingBox(Vector3(-3000, -3000, -3000), Vector3(3000, 3000, 3000))
    node_ = scene:CreateChild("TreeDust")
    local sm = node_:CreateComponent("StaticModel")
    sm.model = model_
    sm.material = mat_
    sm.castShadows = false
    L.sm = sm
end

--- (test hook) n specks of sort k round the original-frame point (x, y, z), spread r, size sz, hanging for life s
function L.testSpecks(x, y, z, n, k, r, sz, life)
    for _ = 1, n do
        if nDust >= NP then return end
        local q = nDust * DF
        nDust = nDust + 1
        dust[q + 1], dust[q + 2], dust[q + 3] = x + (rnd() - 0.5) * r, y + (rnd() - 0.5) * r, z + (rnd() - 0.5) * r
        dust[q + 4], dust[q + 5], dust[q + 6] = 0, 0, 0
        dust[q + 7], dust[q + 8], dust[q + 9], dust[q + 10], dust[q + 11], dust[q + 12] = 0.05, life, sz, rnd(), k, -1e9
    end
end

-- the frame's speck vertices (kept: cleared each frame, no new buffer a frame), and one speck's vertex (32 bytes), which
-- its four corners repeat (the corner is VERTEX_ID % 4): written once with native Vector3 / Vector2 values (2-3 floats a
-- call, the same float rounding as WriteFloat) and copied four times
local BUF, ONE = VectorBuffer(), VectorBuffer()
-- per sort, this frame: the drag factor, the fall and the spread of a step (the same expressions as per speck, made
-- once a frame for the five sorts instead of once per speck)
local SE, SFALL, SSPR = { 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0 }

function L.update(dt)
    local wx, _, wzE = Globals.get("u_wind")
    local wz = -wzE
    local ox, oy, oz = CameraOut.origin()
    local n, m = 0, 0
    local buf = nil
    local one = ONE
    for s = 1, #SORT do
        local S = SORT[s]
        local e = exp(-dt * S[1])
        SE[s], SFALL[s], SSPR[s] = e, S[2] * dt * (0.5 + 0.5 * e), S[3] * dt
    end
    for i = 0, nDust - 1 do
        local q = i * DF
        local age = dust[q + 7] + dt
        local k = dust[q + 11]
        local life = dust[q + 8]
        local keep = age <= life
        if keep and dust[q + 2] < dust[q + 12] then
            -- down. (Where the curtain lands, some of it goes up again as dust.)
            if k ~= 4 or dust[q + 10] > 0.7 then keep = false
            else
                k = 0; dust[q + 11] = 0; age = 1e-4; dust[q + 8] = 1.0 + 1.6 * dust[q + 10]; life = dust[q + 8]
                dust[q + 2] = dust[q + 12] + 0.10; dust[q + 12] = -1e9
                dust[q + 4] = dust[q + 4] * 0.4; dust[q + 6] = dust[q + 6] * 0.4; dust[q + 5] = 0.4 + 1.2 * dust[q + 10]; dust[q + 9] = dust[q + 9] * 1.3
            end
        end
        if keep then
            local S = SORT[k + 1]
            if age > 0 then
                local e = SE[k + 1]
                dust[q + 4] = wx + (dust[q + 4] - wx) * e
                dust[q + 6] = wz + (dust[q + 6] - wz) * e
                dust[q + 5] = dust[q + 5] * e - SFALL[k + 1]
                dust[q + 1] = dust[q + 1] + dust[q + 4] * dt
                dust[q + 2] = dust[q + 2] + dust[q + 5] * dt
                dust[q + 3] = dust[q + 3] + dust[q + 6] * dt
                dust[q + 9] = dust[q + 9] + SSPR[k + 1]
            end
            dust[q + 7] = age
            local d = n * DF
            if d ~= q then for j = 1, DF do dust[d + j] = dust[q + j] end end
            n = n + 1
            if age > 0 and vb_ then
                local u = age / life
                local f = smooth(0, 0.1, u) * (1 - smooth(k == 0 and 0.3 or 0.6, 1, u))
                if not buf then
                    buf = BUF
                    buf:Clear()
                end
                local x, y, z = dust[d + 1] - ox, dust[d + 2] - oy, -(dust[d + 3] - oz)
                local sz, a, sort, gl = dust[d + 9], S[4] * f, k + min(dust[d + 10], 0.999), S[5] * f
                local sm = (k == 1 or k == 2) and min(abs(dust[d + 5]), 12) * 0.008 or 0
                one:Clear()
                one:WriteVector3(Vector3(x, y, z)); one:WriteVector3(Vector3(sz, a, sort)); one:WriteVector2(Vector2(gl, sm))
                buf:Write(one); buf:Write(one); buf:Write(one); buf:Write(one)
                m = m + 1
            end
        end
    end
    nDust = n
    L.stats.parts = m
    if not vb_ then return end
    if m > 0 then
        vb_:SetDataRange(buf, 0, m * 4, true)
        geom_:SetDrawRange(TRIANGLE_LIST, 0, m * 6, false)
        node_:SetEnabled(true)
    else
        node_:SetEnabled(false)
    end
end

--- Snow shaken off a bough onto the skier (on a brush or a crash): handed to the thrown snow (14_trees.js T.sift).
--- p: about head height beside the tree, v: the skier's velocity, power 0.8 brush .. 1.6 crash (original frame).
function L.sift(t, p, v, power)
    -- drawn entirely with the thrown snow (fx/SprayTrees.lua), from this module's RNG as the original
    if L.spray and L.spray.sift then L.spray.sift(t, p, v, power, rnd) end
end

function L.onOriginShift() end

--- A new mountain: nothing carried over.
function L.reset()
    shake, shed, dumped = {}, {}, {}
    shedN, dumpedN, nDust, shedT, shedAt = 0, 0, 0, 2.5, nil
    rnd = MU.RNG(7717)
    for i = #events, 1, -1 do events[i] = nil end
end

return L
