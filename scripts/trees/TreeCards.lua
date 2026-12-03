-- The far forest as cards: one static mesh per super-chunk (2 x 2 of the forest's 36 m chunks), 10 corners per tree,
-- built in time slices as the lens comes near and dropped behind it. Which tree shows as a card, how much (the
-- hand-over band with the meshes) and how big (grown in over the last 60 m before `far`) is decided per vertex in
-- assets/Shaders/BLGL/Trees/TreeCard.shader from the uniforms set here each frame, the same rule as the original's
-- T.update pass 1 (14_trees.js:878-910), so nothing is rebuilt per frame.
-- Per tree, baked at build time (the sun's bearing is fixed for the game, 03 §2.1): the forest density toward the sun
-- 9 m and 24 m out (the original read it from the terrain's level-3 map) and the slope of the ground at the foot.

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local Globals = require("render.Globals")
local MU = require("core.MathUtil")
local TD = require("trees.TreeData")
local Textures = require("render.Textures")   -- full mip chains (the original genMips these textures)

local floor, sqrt = math.floor, math.sqrt

local C = { SCH = 2, BUILD_MS = 2.0, shadowReach = 200.0, stats = { built = 0, live = 0, queue = 0, ms = 0.0, trees = 0, casting = 0 } }
local SCH = C.SCH

local F = nil           -- trees.Forest
local root_ = nil
---@type Material
local mat_ = nil
local supers = {}       -- key -> { sx, sz, node, state = 'build'|'ready', part, data, d }
local queue = {}
local Lh = { 0.98, -0.198 }       -- toward the sun on the map (original frame), refreshed from u_sunDir

---@param scene Scene
---@param forest table
---@param bind fun(m: Material)
function C.init(scene, forest, bind)
    F = forest
    root_ = scene:CreateChild("TreeCards")
    mat_ = Material:new()
    if not mat_:SetSurfaceShader("Shaders/BLGL/Trees/TreeCard.shader") then error("TreeCards: TreeCard.shader failed") end
    mat_:SetSurfaceTexture("tA", Textures.mipmapped("Textures/Trees/AtlasA.png", { clamp = true }))
    mat_:SetSurfaceTexture("tB", Textures.mipmapped("Textures/Trees/AtlasB.png", { clamp = true }))
    bind(mat_)
    C.material = mat_
end

local ELEMENTS = nil
local function elements()
    if not ELEMENTS then
        ELEMENTS = {
            -- (the engine's canonical element order: position, normal, colour, uv, uv2, tangent)
            VertexElement(TYPE_VECTOR3, SEM_POSITION), VertexElement(TYPE_VECTOR3, SEM_NORMAL),
            VertexElement(TYPE_UBYTE4_NORM, SEM_COLOR), VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 0),
            VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 1), VertexElement(TYPE_VECTOR4, SEM_TANGENT),
        }
    end
    return ELEMENTS
end

local REC = 15

-- A super-chunk is built by a coroutine (buildJob) that yields whenever the frame's build budget is spent: it checks
-- after every tree cell, every gathered tree and every tree written into the buffers (each well under 0.2 ms), so no
-- frame pays for a whole chunk at once (a dense chunk used to cost 4-20 ms in one frame). The result is the same.
local clock = os.clock
local yield = coroutine.yield
local deadline = 0.0          -- os.clock() past which a build job yields (set before each resume)
local function pause()
    if clock() > deadline then yield() end
end

-- per-tree card data of one forest chunk, appended to S.data (the density toward the sun and the slope cost ~0.1 ms
-- a tree: 4 heights + 2 densities; the original read both from the terrain's level-3 clip map on the GPU)
local function gatherChunk(S, cx, cz)
    local height, density = Course.height, Course.treeDensity
    local c = F.chunkSliced(cx, cz, pause)
    local NF = F.NF
    local d = S.data
    local lx, lz = S.lx, S.lz
    for o = 0, #c - 1, NF do
        local x, y, z, h = c[o + 1], c[o + 2], c[o + 3], c[o + 4]
        local v = c[o + 7]
        local den = (density(x + lx * 9, z + lz * 9) + density(x + lx * 24, z + lz * 24)) * 0.5
        local gx = (height(x + 2, z, 4) - height(x - 2, z, 4)) * 0.25
        local gz = (height(x, z + 2, 4) - height(x, z - 2, 4)) * 0.25
        local n = #d
        d[n + 1], d[n + 2], d[n + 3], d[n + 4] = x, y, z, h / 10
        d[n + 5], d[n + 6], d[n + 7], d[n + 8] = c[o + 5], c[o + 6], c[o + 9], c[o + 10]
        d[n + 9], d[n + 10], d[n + 11], d[n + 12] = c[o + 11] * TD.kinds[v + 1].HWV, c[o + 12], v, c[o + 8]
        d[n + 13], d[n + 14], d[n + 15] = 8.5 * den, gx, gz
        pause()
    end
end

-- The index buffer every super-chunk shares (a super-chunk holds at most 16 x 16 tree cells, one tree each): the
-- indices of tree t do not depend on the super-chunk, so one buffer, drawn up to 24 * trees, serves them all.
local IB_TREES = (SCH * 8) * (SCH * 8)
---@type IndexBuffer|nil
local sharedIB_ = nil
local function writeIndices(ibuf, nt, big)
    for t = 0, nt - 1 do
        local b = t * 10
        for j = 0, 3 do
            local a = b + j * 2
            if big then
                ibuf:WriteUInt(a); ibuf:WriteUInt(a + 1); ibuf:WriteUInt(a + 2); ibuf:WriteUInt(a + 1); ibuf:WriteUInt(a + 3); ibuf:WriteUInt(a + 2)
            else
                ibuf:WriteUShort(a); ibuf:WriteUShort(a + 1); ibuf:WriteUShort(a + 2); ibuf:WriteUShort(a + 1); ibuf:WriteUShort(a + 3); ibuf:WriteUShort(a + 2)
            end
        end
    end
end
---@param nt integer
---@return IndexBuffer
local function indexBuffer(nt)
    if nt <= IB_TREES then
        if not sharedIB_ then
            local ib = IndexBuffer:new()
            ib:SetSize(IB_TREES * 24, false)
            local ibuf = VectorBuffer()
            writeIndices(ibuf, IB_TREES, false)
            ib:SetData(ibuf)
            sharedIB_ = ib
        end
        return sharedIB_
    end
    local big = nt * 10 > 65535
    local ib = IndexBuffer:new()
    ib:SetSize(nt * 24, big)
    local ibuf = VectorBuffer()
    writeIndices(ibuf, nt, big)
    ib:SetData(ibuf)
    return ib
end

-- one tree's vertex (60 bytes: position, normal, colour, uv, uv2, tangent) differs between its 10 corners only in uv.x
-- (the corner): the head (position, normal, colour) and the tail (uv2, tangent) are written once into these and
-- copied per corner. Vector3 / Vector2 are native values (no garbage) and write 2-3 floats per call; the bytes are those
-- of the float-by-float writes (the same float rounding, colour bytes gx gz lb 0 little-endian).
local HEAD, TAIL = VectorBuffer(), VectorBuffer()

function C.place(S)
    if not S.node then return end
    local ox, oy, oz = CameraOut.origin()
    local x0, z0 = S.sx * SCH * F.CS, S.sz * SCH * F.CS
    S.node.position = Vector3(x0 - ox, -oy, -(z0 - oz))
end

local function finish(S)
    local d = S.data
    local nt = #d // REC
    S.trees = nt
    if nt == 0 then
        S.state = "ready"
        S.data = nil
        return
    end
    local x0, z0 = S.sx * SCH * F.CS, S.sz * SCH * F.CS
    local buf = VectorBuffer()
    local ymin, ymax = 1e9, -1e9
    local clamp = MU.clamp
    local head, tail = HEAD, TAIL
    for t = 0, nt - 1 do
        local o = t * REC
        local x, y, z, s = d[o + 1] - x0, d[o + 2], d[o + 3] - z0, d[o + 4]
        local cs, sn, lx, lz, hw, load, v, seed, den = d[o + 5], d[o + 6], d[o + 7], d[o + 8], d[o + 9], d[o + 10], d[o + 11], d[o + 12], d[o + 13]
        local gx = floor(clamp(d[o + 14] * 0.25 + 0.5, 0, 1) * 255 + 0.5)
        local gz = floor(clamp(d[o + 15] * 0.25 + 0.5, 0, 1) * 255 + 0.5)
        local lb = floor(clamp(load / 1.2, 0, 1) * 255 + 0.5)
        if y < ymin then ymin = y end
        if y + 11 * s > ymax then ymax = y + 11 * s end
        head:Clear()
        head:WriteVector3(Vector3(x, y, z)); head:WriteVector3(Vector3(s, cs, sn))
        head:WriteUInt(gx + gz * 256 + lb * 65536)
        tail:Clear()
        tail:WriteVector2(Vector2(seed, den)); tail:WriteVector2(Vector2(lx, lz)); tail:WriteVector2(Vector2(hw, load))
        for k = 0, 9 do
            buf:Write(head); buf:WriteVector2(Vector2(k, v)); buf:Write(tail)
        end
        pause()
    end
    S.state = "ready"
    S.data = nil
    local vb = VertexBuffer:new()
    vb:SetSize(nt * 10, elements(), false)
    vb:SetData(buf)
    local ni = nt * 24
    local ib = indexBuffer(nt)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, 0, ni, false)
    local model = Model:new()
    model.numGeometries = 1
    model:SetGeometry(0, 0, geom)
    -- engine object space (x as is, z negated): room for the widest card, the tallest tree, its lean
    local span = SCH * F.CS
    model.boundingBox = BoundingBox(Vector3(-5, ymin - 2, -(span + 5)), Vector3(span + 5, ymax + 4, 5))
    local node = root_:CreateChild("Cards")
    local sm = node:CreateComponent("StaticModel")
    sm.model = model
    sm.material = mat_
    sm.castShadows = false       -- (set per frame in C.update: only near enough to throw into the shadow map)
    S.cast = false
    S.model, S.node, S.sm, S.vb, S.ib, S.geom = model, node, sm, vb, ib, geom
    C.place(S)
end

local function key(sx, sz) return (sx + 32768) * 65536 + (sz + 32768) end

-- the whole build of a super-chunk: its four forest chunks gathered, then its buffers (yields at pause())
local function buildJob(S)
    for p = 0, SCH * SCH - 1 do
        gatherChunk(S, S.sx * SCH + p % SCH, S.sz * SCH + p // SCH)
        S.part = p + 1
    end
    finish(S)
end

-- the build order: a super-chunk already begun first (it is finished before another is started), then the nearest
local function before(a, b)
    local ja, jb = a.co ~= nil, b.co ~= nil
    if ja ~= jb then return ja end
    return a.d < b.d
end

local stamp = 0

--- Keep the super-chunks within reach built, drop those far out of it; then the per-frame uniforms.
---@param px number lens (original frame)
---@param py number
---@param pz number
---@param budgetMs number|nil build time this frame (nil: C.BUILD_MS; math.huge: everything now)
function C.update(px, py, pz, budgetMs)
    local t0 = clock()
    local V = F.view
    local R = V.R
    local span = SCH * F.CS
    local reach = R + span * 0.75
    do
        local sx, _, sz = Globals.get("u_sunDir")
        local l = sqrt(sx * sx + sz * sz)
        if l > 1e-3 then Lh[1], Lh[2] = sx / l, -sz / l end
    end
    local csx, csz = floor(px / span), floor(pz / span)
    local n = math.ceil(reach / span) + 1
    -- (S.want == stamp: wanted this frame; no table a frame)
    stamp = stamp + 1
    for dz = -n, n do
        for dx = -n, n do
            local sx, sz = csx + dx, csz + dz
            local mx, mz = (sx + 0.5) * span - px, (sz + 0.5) * span - pz
            local md = sqrt(mx * mx + mz * mz)
            if md < reach + span * 0.71 then
                local k = key(sx, sz)
                local S = supers[k]
                if not S then
                    S = { sx = sx, sz = sz, state = "build", part = 0, data = {}, d = md, lx = Lh[1], lz = Lh[2] }
                    supers[k] = S
                    queue[#queue + 1] = S
                end
                S.d = md
                S.want = stamp
            end
        end
    end
    local live, casting = 0, 0
    -- Only the super-chunks near enough for their shadow to fall inside the engine's shadow range cast: every caster
    -- widens the cascades' shadow cameras, and the far forest's boxes alone wrecked the near cascades (a false
    -- shadow over the whole second cascade, verify-trees.md). The original's cards cast into a 62 m map only.
    local castR = C.shadowReach + span * 0.71
    for k, S in pairs(supers) do
        local want = S.want == stamp
        if not want then
            local mx, mz = (S.sx + 0.5) * span - px, (S.sz + 0.5) * span - pz
            S.d = sqrt(mx * mx + mz * mz)
        end
        if not want and S.d > reach + span * 1.5 then
            if S.node then S.node:Remove() end
            S.dead = true
            S.co = nil
            supers[k] = nil
        else
            live = live + 1
            local cast = S.d < castR
            if S.sm and cast ~= S.cast then S.sm.castShadows = cast; S.cast = cast end
            if cast then casting = casting + 1 end
        end
    end
    C.stats.casting = casting
    local budget = (budgetMs or C.BUILD_MS) / 1000
    deadline = t0 + budget
    local i = 1
    while i <= #queue do if queue[i].dead or queue[i].state ~= "build" then table.remove(queue, i) else i = i + 1 end end
    table.sort(queue, before)
    while #queue > 0 and clock() < deadline do
        local S = queue[1]
        if not S.co then S.co = coroutine.create(buildJob) end
        local ok, err = coroutine.resume(S.co, S)
        if not ok then
            print("[TreeCards] ERROR: build of super-chunk " .. S.sx .. "," .. S.sz .. ": " .. tostring(err))
            S.state = "ready"
            S.data = nil
        end
        if S.state ~= "build" then
            S.co = nil
            table.remove(queue, 1)
            C.stats.built = C.stats.built + 1
            C.stats.trees = C.stats.trees + (S.trees or 0)
        end
    end
    C.stats.live, C.stats.queue, C.stats.ms = live, #queue, (clock() - t0) * 1000
    -- the per-frame rule (TreeCard.shader)
    mat_:SetShaderParameter("u_cw", sv4(V.fx, V.fz, V.thx, V.mrgM))
    mat_:SetShaderParameter("u_cr", sv4(V.RM, V.r1c, V.w1z, V.R))
    local ox, oy, oz = CameraOut.origin()
    mat_:SetShaderParameter("u_cp", sv4(px - ox, py - oy, pz - oz, 1))
end

--- Drop every super-chunk (a new mountain).
function C.reset()
    for _, S in pairs(supers) do if S.node then S.node:Remove() end; S.dead = true end
    supers = {}
    queue = {}
end

--- Super-chunks still waiting to be built.
function C.pending() return #queue end

function C.onOriginShift()
    if not F then return end
    for _, S in pairs(supers) do C.place(S) end
end

return C
