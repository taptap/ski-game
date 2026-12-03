-- How the rings of the ring challenge look: the engine side of Cold Smoke src/92_rings.js L397-L453 (the draws of
-- RG.drawScene / RG.drawLight). Each frame modes/Rings.lua leaves its draw list (RG.drawList, far first); this
-- puts it on screen with three SurfaceShaders in assets/Shaders/BLGL/Modes/:
--   RingDust.shader   the grains of a ring (9600 x size along it + 800 x size drifting off; twice that for the
--                     finish), the column over a flame still to open, the splash when passed
--   RingFlame.shader  a flame (glow, heart, 56 tongues) before the ring opens
--   RingLight.shader  the ring's / flame's light on the snow round it (a grid laid over the snow under it)
-- One shared quad mesh per shader (POSITION = quad index, corner); each ring drawn takes a slot: a node + StaticModel
-- with its own Geometry over the shared buffers (its own draw range = its grain count) and its instance uniforms.
-- Render order: after the scene's other transparent things (the original moved the rings to the end of the
-- transparent pass every frame, so clouds and far lights never cover a near ring).
--
-- TODO(port): the grains' own shadow in the sun's shadow map (DUST_SH_VS: a dappled band moving with them) is not
-- drawn; the light falls on the snow only, not on the skier riding through or a tree beside the ring.

local Course = require("core.Course")

local floor, min, max, sqrt = math.floor, math.min, math.max, math.sqrt
local function round(x) return floor(x + 0.5) end

local function opt(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == "table" then return m end
    return nil
end

local Fx = {}

local MAXG = 26000        -- grains of the largest ring (the finish: 2 x (9600 + 800) x sqrt(7 / 4.5))
local NFL = 58            -- quads of a flame (glow, heart, 56 tongues)
local GN = 15             -- light grid: GN x GN vertices
local NDUST, NFLAME, NLIGHT = 8, 8, 12
local LIFT = 0.12         -- the light grid rides this far over the snow

local root_ = nil
local mats = {}
local dust, flame, light = {}, {}, {}
local gridIB = nil

-- a quad mesh of n quads: POSITION = (quad index, corner x, corner y), 4 vertices per quad
local function quadBuffers(n)
    local vb = VertexBuffer:new()
    vb:SetSize(n * 4, { VertexElement(TYPE_VECTOR3, SEM_POSITION) }, false)
    local d = VectorBuffer()
    for i = 0, n - 1 do
        d:WriteFloat(i); d:WriteFloat(-1); d:WriteFloat(-1)
        d:WriteFloat(i); d:WriteFloat(1); d:WriteFloat(-1)
        d:WriteFloat(i); d:WriteFloat(-1); d:WriteFloat(1)
        d:WriteFloat(i); d:WriteFloat(1); d:WriteFloat(1)
    end
    vb:SetData(d)
    local large = n * 4 > 65535
    local ib = IndexBuffer:new()
    ib:SetSize(n * 6, large, false)
    local q = VectorBuffer()
    for i = 0, n - 1 do
        local b = i * 4
        for _, k in ipairs({ 0, 1, 2, 1, 3, 2 }) do
            if large then q:WriteUInt(b + k) else q:WriteUShort(b + k) end
        end
    end
    ib:SetData(q)
    return vb, ib
end

local function slotModel(vb, ib, count, bb)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, 0, count * 6, false)
    local m = Model:new()
    m.numGeometries = 1
    m:SetGeometry(0, 0, geom)
    m.boundingBox = bb
    return m, geom
end

local function newSlot(model, geom, material, parts)
    local n = root_:CreateChild("Ring")
    local sm = n:CreateComponent("StaticModel")
    sm.model = model
    sm.material = material
    sm.castShadows = false
    n:SetEnabled(false)
    return { node = n, sm = sm, geom = geom, model = model, parts = parts, on = false, count = -1 }
end

local function mat(shader, order)
    local m = Material:new()
    if not m:SetSurfaceShader(shader) then error("RingFx: " .. shader .. " failed") end
    m:SetRenderOrder(order)
    local SR = opt("sky.SkyRenderer")
    if SR and SR.bindMaterial then SR.bindMaterial(m) else require("render.Globals").register(m) end
    return m
end

---@param scene Scene
---@param RG table modes/Rings.lua
function Fx.init(scene, RG)
    root_ = scene:CreateChild("Rings")
    mats.dust = mat("Shaders/BLGL/Modes/RingDust.shader", 210)
    mats.flame = mat("Shaders/BLGL/Modes/RingFlame.shader", 205)
    mats.light = mat("Shaders/BLGL/Modes/RingLight.shader", 110)
    local t0 = os.clock()
    local dvb, dib = quadBuffers(MAXG)
    local fvb, fib = quadBuffers(NFL)
    for i = 1, NDUST do
        local m, g = slotModel(dvb, dib, MAXG, BoundingBox(Vector3(-16, -12, -16), Vector3(16, 48, 16)))
        dust[i] = newSlot(m, g, mats.dust, { dvb, dib })
    end
    for i = 1, NFLAME do
        local m, g = slotModel(fvb, fib, NFL, BoundingBox(Vector3(-12, -6, -12), Vector3(12, 12, 12)))
        flame[i] = newSlot(m, g, mats.flame, { fvb, fib })
    end
    -- the light grids: own vertex buffer each (laid over the snow under the ring), one shared index list
    gridIB = IndexBuffer:new()
    gridIB:SetSize((GN - 1) * (GN - 1) * 6, false, false)
    local q = VectorBuffer()
    for j = 0, GN - 2 do
        for i = 0, GN - 2 do
            local a = j * GN + i
            for _, k in ipairs({ a, a + 1, a + GN, a + 1, a + GN + 1, a + GN }) do q:WriteUShort(k) end
        end
    end
    gridIB:SetData(q)
    for i = 1, NLIGHT do
        local vb = VertexBuffer:new()
        vb:SetSize(GN * GN, { VertexElement(TYPE_VECTOR3, SEM_POSITION) }, true)
        local m, g = slotModel(vb, gridIB, (GN - 1) * (GN - 1), BoundingBox(Vector3(-14, -12, -14), Vector3(14, 12, 14)))
        local s = newSlot(m, g, mats.light, { vb })
        s.vb = vb
        light[i] = s
    end
    Fx.materials = { mats.dust, mats.flame, mats.light }
    Fx.buildMs = (os.clock() - t0) * 1000
    print(string.format("[RingFx] buffers built in %.0f ms", Fx.buildMs))
end

local function V4(a, b, c, d) return Variant(Vector4(a, b, c, d)) end

-- the grid of a light slot, laid over the snow round (x, y, z) (original world), reach R
local function layGrid(s, key, x, y, z, R)
    if s.key == key then return end
    s.key = key
    local d = VectorBuffer()
    for j = 0, GN - 1 do
        for i = 0, GN - 1 do
            local dx = (i / (GN - 1) * 2 - 1) * R
            local dz = (j / (GN - 1) * 2 - 1) * R
            local h = Course.height(x + dx, z + dz, 0.5)
            d:WriteFloat(dx); d:WriteFloat(h + LIFT - y); d:WriteFloat(-dz)
        end
    end
    s.vb:SetData(d)
end

local function place(s, ox, oy, oz, x, y, z)
    s.node.position = Vector3(x - ox, y - oy, -(z - oz))
end

local function enable(s, on)
    if s.on ~= on then s.on = on; s.node:SetEnabled(on) end
end

--- Put this frame's draw list on screen (after Rings.frame).
---@param RG table
function Fx.update(RG)
    if not root_ then return end
    local CO = opt("camera.CameraOut")
    local ox, oy, oz = 0, 0, 0
    if CO and CO.origin then ox, oy, oz = CO.origin() end
    local nd, nf, nl = 0, 0, 0
    local list = RG.active() and RG.drawList or {}
    local off = rawget(_G, "RING_FX_OFF") or ""          -- (dev: "light", "flame", "dust" leave a part out)
    local T = (RG.clock() or 0) % 4096
    for _, d in ipairs(list) do
        local r = d.r
        local cx, cy, cz = d.c[1] - ox, d.c[2] - oy, d.c[3] - oz        -- original render frame
        if d.flameA > 0.01 and nf < NFLAME and not off:find("flame") then
            nf = nf + 1
            local s = flame[nf]
            place(s, ox, oy, oz, d.c[1], d.c[2], d.c[3])
            s.sm:SetInstanceShaderParameter("fa", V4(cx, cy, cz, d.flameSc))
            s.sm:SetInstanceShaderParameter("fb", V4(d.flameA, d.sz, d.tint, 0))
            s.sm:SetInstanceShaderParameter("fc", V4(T, r.id % 4096, d.night, 0))
            enable(s, true)
        end
        local live = d.grown > 0.3 and d.dis < 1 and d.open > 0.01
        if (live or d.bk > 0) and nd < NDUST and not off:find("dust") then
            nd = nd + 1
            local s = dust[nd]
            local k2 = r.fin and 2 or 1
            local e0 = round(9600 * d.sz * k2)
            local e1 = round(800 * d.sz * k2)
            local count, colOnly = e0 + e1, 0
            if not live then count = round(e0 * 0.035); colOnly = 1 end
            count = min(count, MAXG)
            if s.count ~= count then s.count = count; s.geom:SetDrawRange(TRIANGLE_LIST, 0, count * 6, false) end
            place(s, ox, oy, oz, d.c[1], d.c[2], d.c[3])
            local nx = d.nx
            s.sm:SetInstanceShaderParameter("ra", V4(cx, cy, cz, r.r))
            s.sm:SetInstanceShaderParameter("rb", V4(d.open, d.dis, d.A, d.near))
            s.sm:SetInstanceShaderParameter("rc", V4(T, r.id % 4096, d.hitK, d.sz))
            s.sm:SetInstanceShaderParameter("rd", V4(d.night, r.fin and 1 or 0, d.grown, nx and d.fmode or 0))
            s.sm:SetInstanceShaderParameter("re", V4(e0, e1, 0, d.ap or 0))
            if nx then s.sm:SetInstanceShaderParameter("rf", V4(nx[1] - ox, nx[2] - oy, nx[3] - oz, nx[4]))
            else s.sm:SetInstanceShaderParameter("rf", V4(0, 0, 0, 0)) end
            s.sm:SetInstanceShaderParameter("rg", V4(d.fl, d.ab or 0, colOnly, r.yaw or 0))
            enable(s, true)
        end
        -- the light on the snow round it (RG.drawLight)
        local k = d.night * 0.85 + 0.15
        if live and nl < NLIGHT and not off:find("light") then
            local I = 0.16 * k * d.A * d.near * (1 - d.dis) ^ 2
            if I > 0.002 then
                nl = nl + 1
                local s = light[nl]
                local R = r.r + 4.5
                layGrid(s, "r" .. r.id, r.x0 or r.x, r.y0 or r.y, -r.s, R)
                place(s, ox, oy, oz, r.x0 or r.x, r.y0 or r.y, -r.s)
                s.sm:SetInstanceShaderParameter("la", V4(cx, cy, cz, r.r * d.open))
                s.sm:SetInstanceShaderParameter("lb", V4(0.10, 0.95, 0.55, I))
                s.sm:SetInstanceShaderParameter("lc", V4(r.r * d.open + 4.5, 0, 0, 0))
                enable(s, true)
            end
        end
        if d.flameA > 0.01 and nl < NLIGHT and not off:find("light") then
            nl = nl + 1
            local s = light[nl]
            local RL = 5.5 * min(1.6, d.flameSc)
            layGrid(s, "f" .. r.id, r.x0 or r.x, r.y0 or r.y, -r.s, 8.8)
            place(s, ox, oy, oz, r.x0 or r.x, r.y0 or r.y, -r.s)
            s.sm:SetInstanceShaderParameter("la", V4(cx, cy, cz, 0))
            s.sm:SetInstanceShaderParameter("lb", V4(0.15, 1.0, 0.80, 0.30 * k * d.flameA * d.flameSc))
            s.sm:SetInstanceShaderParameter("lc", V4(RL, 0, 0, 0))
            enable(s, true)
        end
    end
    for i = nd + 1, NDUST do enable(dust[i], false) end
    for i = nf + 1, NFLAME do enable(flame[i], false) end
    for i = nl + 1, NLIGHT do enable(light[i], false) end
end


return Fx
