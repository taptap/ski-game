-- The marks of a jump: tall orange feather flags on the course's markers (and a pair 40 m up the hill, so the approach
-- is a lane), a drift trodden round each pole, a storm lantern at its foot that is lit one by one as the sun goes down,
-- and the glare of its flame. Port of Cold Smoke src/14b_gates.js (Variants 'flag' b, 'jumps' b), docs/port/03 §2.5 /
-- §3.6. Original frame, double precision; engine side one node per flag / lantern / drift / glare with instance
-- uniforms (assets/Shaders/BLGL/Trees/Gate*.shader, meshes baked by tools/bake/bake_gates.js).
-- API (for main.lua): Gates.init(scene) after SkyRenderer.init; Gates.update(camX, camZ, dt) each frame after the
-- camera is final, before Globals.push; Gates.onOriginShift(); Gates.reset() on a new mountain.
-- The blue dye on the takeoff / landing: sheets cut from the terrain's 0.5 m grid (14b_gates.js sheet / stroke /
-- DYE_FS), built as small jobs one a frame while the jump is far. TODO(port): the lamplight pools on the snow
-- (POOL_FS, the same sheets round each lantern) are not ported yet; by night only the glare and the flag's own glow.

local MU = require("core.MathUtil")
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local Globals = require("render.Globals")
local Clock = require("core.Clock")
local Textures = require("render.Textures")   -- full mip chains (the original genMips these textures)

local floor, abs, sqrt, exp, min, max, cos, sin, atan = math.floor, math.abs, math.sqrt, math.exp, math.min, math.max, math.cos, math.sin, math.atan
local smooth, clamp, lerp = MU.smooth, MU.clamp, MU.lerp
local TAU = math.pi * 2

local Gt = { enabled = true, far = 520, band = 80, back = 260, pre = 40, vLand = 21, lanterns = 1, dye = 1, wind = { 1.2, 0.4 },
    stats = { gates = 0, flags = 0, lit = 0, ms = 0.0 } }
local LOX, LOZ, LSINK, LFY = 0.11, 0.62, 0.085, 0.186
local MAXG = 12

local scene_, root_ = nil, nil
local mats = {}
local models = {}
local G = nil
local gates, nGates = {}, 0
local seen = 0
local segsRef = nil

local function lantOn(sd, e) return 1 - smooth(-0.002, 0.002, e - 0.03 - (sd - 0.5) * 0.06) end
Gt.lantOn = lantOn

---@param scene Scene
function Gt.init(scene)
    scene_ = scene
    local ok, g = pcall(require, "core.Game")
    G = ok and g or nil
    local okS, SR = pcall(require, "sky.SkyRenderer")
    local function bind(m) if okS and SR.bindMaterial then SR.bindMaterial(m) else Globals.register(m) end end
    local detail = Textures.mipmapped("Textures/Sky/Detail.png")
    local function mat(shader, order)
        local m = Material:new()
        if not m:SetSurfaceShader(shader) then error("Gates: " .. shader .. " failed") end
        if order then m:SetRenderOrder(order) end
        bind(m)
        return m
    end
    mats.flag = mat("Shaders/BLGL/Trees/GateFlag.shader")
    mats.flag:SetSurfaceTexture("tDetail", detail)
    mats.lantern = mat("Shaders/BLGL/Trees/GateLantern.shader")
    mats.lantern:SetSurfaceTexture("tDetail", detail)
    mats.drift = mat("Shaders/BLGL/Trees/GateDrift.shader", 130)
    mats.drift:SetSurfaceTexture("tDetail", detail)
    mats.glare = mat("Shaders/BLGL/Trees/GateGlare.shader", 150)
    mats.dye = mat("Shaders/BLGL/Trees/GateDye.shader", 125)
    mats.dye:SetSurfaceTexture("tDetail", detail)
    models.flag = cache:GetResource("Model", "Models/Trees/GateFlag.mdl")
    models.lantern = cache:GetResource("Model", "Models/Trees/GateLantern.mdl")
    models.drift = cache:GetResource("Model", "Models/Trees/GateDrift.mdl")
    -- the glare: a quad whose corners the shader places in clip space
    do
        local vb = VertexBuffer:new()
        vb:SetSize(4, { VertexElement(TYPE_VECTOR3, SEM_POSITION) }, false)
        local d = VectorBuffer()
        for _ = 1, 4 do d:WriteFloat(0); d:WriteFloat(0); d:WriteFloat(0) end
        vb:SetData(d)
        local ib = IndexBuffer:new()
        ib:SetSize(6, false)
        local q = VectorBuffer()
        for _, i in ipairs({ 0, 1, 2, 1, 3, 2 }) do q:WriteUShort(i) end
        ib:SetData(q)
        local geom = Geometry:new()
        geom:SetVertexBuffer(0, vb)
        geom:SetIndexBuffer(ib)
        geom:SetDrawRange(TRIANGLE_LIST, 0, 6, false)
        local m = Model:new()
        m.numGeometries = 1
        m:SetGeometry(0, 0, geom)
        m.boundingBox = BoundingBox(Vector3(-2, -2, -2), Vector3(2, 2, 2))
        models.glare = m
        Gt._glareParts = { vb, ib, geom }
    end
    root_ = scene:CreateChild("Gates")
    -- (where a jump has its flags, the two saplings that used to mark it are not drawn: 14_trees.js:897)
    local okL, TL = pcall(require, "trees.TreeLife")
    if okL and TL then TL.gatesOn = true end
    Gt.materials = { mats.flag, mats.lantern, mats.drift, mats.glare, mats.dye }
    segsRef = Course.segs
end

local function dropGate(g)
    for _, f in ipairs(g.flags) do
        for _, k in ipairs({ "nFlag", "nLant", "nDrift", "nGlare" }) do if f[k] then f[k]:Remove(); f[k] = nil end end
    end
    if g.nDye then g.nDye:Remove(); g.nDye = nil end
    gates[g.key] = nil
    nGates = nGates - 1
end

--- A new mountain: nothing carried over.
function Gt.reset()
    for _, g in pairs(gates) do dropGate(g) end
    gates, nGates = {}, 0
    segsRef = Course.segs
end

local function newNode(model, material, cast)
    local n = root_:CreateChild("Gate")
    local sm = n:CreateComponent("StaticModel")
    sm.model = model
    sm.material = material
    sm.castShadows = cast
    return n, sm
end

-- a sheet lying in the drawn snow: the cells of the terrain's finest grid (0.5 m) inside a rectangle of the map (kept
-- where `keep` says so), split along the same diagonal as the terrain. vert(x, y, z, nx, ny, nz) appends a vertex.
local DV, DI = 2000, 10800
local function sheet(x0, x1, z0, z1, V, I, nV, vert, keep)
    local c = 0.5
    local gx0, gz0 = floor(x0 / c), floor(z0 / c)
    local w, h = math.ceil(x1 / c) - gx0 + 1, math.ceil(z1 / c) - gz0 + 1
    local v0 = nV[1]
    if w < 2 or h < 2 or v0 + w * h > DV then return end
    local H = {}
    local W2 = w + 2
    for j = -1, h do for i = -1, w do H[(j + 1) * W2 + i + 2] = Course.height((gx0 + i) * c, (gz0 + j) * c, c) end end
    local function at(i, j) return H[(j + 1) * W2 + i + 2] end
    for j = 0, h - 1 do
        for i = 0, w - 1 do
            local sx, sz = (at(i + 1, j) - at(i - 1, j)) / (2 * c), (at(i, j + 1) - at(i, j - 1)) / (2 * c)
            local l = MU.jshypot(sx, 1, sz)
            vert((gx0 + i) * c, at(i, j), (gz0 + j) * c, -sx / l, 1 / l, -sz / l)
        end
    end
    nV[1] = v0 + w * h
    for j = 0, h - 2 do
        for i = 0, w - 2 do
            if not keep or keep((gx0 + i + 0.5) * c, (gz0 + j + 0.5) * c) then
                local a = v0 + j * w + i
                local n = #I
                I[n + 1], I[n + 2], I[n + 3], I[n + 4], I[n + 5], I[n + 6] = a, a + w, a + 1, a + 1, a + w, a + w + 1
            end
        end
    end
end

-- the jump's dye sheet as an engine model (positions relative to the anchor, original frame)
local function dyeModel(g)
    local V, I = g.DVt, g.DIt
    local nv = #V // 11
    if nv == 0 or #I == 0 then return end
    local vb = VertexBuffer:new()
    vb:SetSize(nv, { VertexElement(TYPE_VECTOR3, SEM_POSITION), VertexElement(TYPE_VECTOR3, SEM_NORMAL),
        VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 0), VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 1) }, false)
    local d = VectorBuffer()
    local lo, hi = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
    for k = 0, nv - 1 do
        local o = k * 11
        local x, y, z = V[o + 1], V[o + 2], V[o + 3]
        d:WriteFloat(x); d:WriteFloat(y); d:WriteFloat(z)
        d:WriteFloat(V[o + 4]); d:WriteFloat(V[o + 5]); d:WriteFloat(V[o + 6])
        d:WriteFloat(V[o + 7]); d:WriteFloat(V[o + 8])
        d:WriteFloat(V[o + 9]); d:WriteFloat(V[o + 10])
        lo[1], lo[2], lo[3] = min(lo[1], x), min(lo[2], y), min(lo[3], -z)
        hi[1], hi[2], hi[3] = max(hi[1], x), max(hi[2], y), max(hi[3], -z)
    end
    vb:SetData(d)
    local ib = IndexBuffer:new()
    local ni = min(#I, DI)
    ib:SetSize(ni, false)
    local q = VectorBuffer()
    for k = 1, ni do q:WriteUShort(I[k]) end
    ib:SetData(q)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, 0, ni, false)
    local m = Model:new()
    m.numGeometries = 1
    m:SetGeometry(0, 0, geom)
    m.boundingBox = BoundingBox(Vector3(lo[1] - 1, lo[2] - 1, lo[3] - 1), Vector3(hi[1] + 1, hi[2] + 2, hi[3] + 1))
    local node, sm = nil, nil
    node = root_:CreateChild("GateDye")
    sm = node:CreateComponent("StaticModel")
    sm.model = m
    sm.material = mats.dye
    sm.castShadows = false
    g.nDye, g.smDye, g.dyeParts = node, sm, { vb, ib, geom, m }
    g.DVt, g.DIt = nil, nil
    g.placed = nil
end

-- a jump, from its four markers (lip left, lip right, run-in left, run-in right): the lip and the flags
local _pc, _tn = {}, {}
local function plan(Mk)
    local xl = (Mk[1][1] + Mk[2][1]) / 2
    local sl = -Mk[1][2]
    local mo = (Mk[2][1] - Mk[1][1]) / 2
    local ss = -Mk[3][2]
    local du = xl - Course.at(sl, _pc).cx
    local function cx(s) return Course.at(s, _pc).cx + du end
    local function hgt(x, s) return Course.height(x, -s, 0.5) end
    local function wedge(s) local x = cx(s); return hgt(x, s) - 0.5 * (hgt(x - mo, s) + hgt(x + mo, s)) end
    local function brk(s) return wedge(s + 0.5) + wedge(s - 0.5) - 2 * wedge(s) end
    local sc, best = sl, 1e9
    local s = ss + 2
    while s <= sl + 6 do local c = brk(s); if c < best then best = c; sc = s end; s = s + 0.5 end
    s = sc - 0.375
    local e = sc + 0.4
    while s < e do local c = brk(s); if c < best then best = c; sc = s end; s = s + 0.125 end
    local g = { key = "", s = sc, x = cx(sc), mo = mo, flags = {}, fade = 0, lit = 0, seen = 0 }
    local function flag(x, z, row)
        local y = Course.height(x, z, 0.5)
        local nx, ny, nz = Course.normal(x, z, 0.3)
        local sd = MU.hash2(MU.round(x * 16), MU.round(z * 16))
        local lx, lz = x + LOX, z + LOZ
        g.flags[#g.flags + 1] = { x = x, y = y, z = z, row = row, sd = sd, gx = -nx / ny, gz = -nz / ny, b = { 0, 0 }, bv = { 0, 0 }, wash = 0, wy = 0,
            lx = lx, ly = Course.height(lx, lz, 0.5) - LSINK, lz = lz }
    end
    flag(Mk[1][1], Mk[1][2], 2); flag(Mk[2][1], Mk[2][2], 2)
    if Mk.sz ~= "M" then
        flag(Mk[3][1], Mk[3][2], 1); flag(Mk[4][1], Mk[4][2], 1)
        for _, sx in ipairs({ -1, 1 }) do
            local done = false
            for _, li in ipairs({ 0, -2, -4, 2 }) do
                for _, ds in ipairs({ 0, 3.5, -3.5, 7, -7, 10.5, -10.5, 14 }) do
                    local sp = ss - 1 - Gt.pre + ds - (sx > 0 and 0.5 or 0)
                    local c = Course.at(sp, _pc)
                    local x = clamp(c.cx + du + sx * (mo + li), c.cx - c.hw + 1.5, c.cx + c.hw - 1.5)
                    Course.nearTree(x, -sp, _tn)
                    if not (_tn.ok and not _tn.soft and _tn.d < max(3.2, (_tn.r or 0) + 1.3)) then
                        flag(x, -sp, 0)
                        done = true
                        break
                    end
                end
                if done then break end
            end
        end
    end
    -- ---- the dye: a band across the takeoff just short of the lip, the face under it washed paler, one across the
    -- landing, one along the top edge of each wall. Thousands of heights: left as small jobs, one a frame while far.
    do
        local sq = sc - 0.87
        local xq = cx(sq)
        local top = wedge(sq)
        local uf = mo - 1.2
        local u = 1
        while u < mo do
            if 0.5 * (hgt(xq + u, sq) + hgt(xq - u, sq)) - 0.5 * (hgt(xq - mo, sq) + hgt(xq + mo, sq)) < 0.16 * top then uf = u; break end
            u = u + 0.1
        end
        local slope = (hgt(cx(sc - 0.25), sc - 0.25) - hgt(cx(sc - 1.5), sc - 1.5)) / 1.25
        local vs = Gt.vLand / MU.jshypot(1, slope)
        local y0 = hgt(cx(sc), sc)
        local ld = 22
        local tt = 0.15
        while tt < 3.5 do
            local s2 = sc + vs * tt
            if y0 + slope * vs * tt - 4.905 * tt * tt <= hgt(cx(s2), s2) then ld = vs * tt; break end
            tt = tt + 1 / 120
        end
        ld = clamp(ld, 9, 46)
        local an = { MU.round(cx(sc)), MU.round(hgt(cx(sc), sc)), MU.round(-sc) }
        g.an = an
        g.DVt, g.DIt, g.nV = {}, {}, { 0 }
        local function stroke(x0, x1, z0, z1, st, keep)
            sheet(x0, x1, z0, z1, g.DVt, g.DIt, g.nV, function(x, y, z)
                local q = st(x, -z)
                local V = g.DVt
                local n = #V
                V[n + 1], V[n + 2], V[n + 3] = x - an[1], y - an[2], z - an[3]
                V[n + 4], V[n + 5], V[n + 6], V[n + 7] = q[1], q[2], q[3], q[4]
                V[n + 8], V[n + 9], V[n + 10], V[n + 11] = q[5], q[6], q[7], 0
            end, keep)
        end
        local sdG = MU.hash2(MU.round(xl * 8), MU.round(sl * 8))
        local L1 = 2 * (uf + 0.5)
        local sLand = sc + ld
        local xL = cx(sLand)
        local L2 = 2 * (mo - 1.6)
        g.work = {
            function() stroke(xq - L1 / 2 - 0.6, xq + L1 / 2 + 0.6, -sq - 1.25, -sq + 1.6, function(x, s2) return { x - xq, s2 - sq, L1, 1.5, sdG, 0, 1 } end) end,
            function() stroke(xq - L1 / 2 - 0.6, xq + L1 / 2 + 0.6, -sc + 1.2, -sc + 8.2, function(x, s2) return { x - xq, s2 - (sc - 4.6), L1 * 0.94, 5.4, sdG + 0.63, 0, 0.52 } end) end,
            function() stroke(xL - L2 / 2 - 0.6, xL + L2 / 2 + 0.6, -sLand - 1.4, -sLand + 1.4, function(x, s2) return { x - xL, s2 - sLand, L2, 0.95, sdG + 0.37, 0, 0.92 } end) end,
            function()
                for _, sx in ipairs({ -1, 1 }) do
                    local ue = sx * (uf - 1.55)
                    local s0, s1 = max(ss + 3, sc - 9.5), sc - 1.05
                    local sm = (s0 + s1) / 2
                    local xa, xb = min(cx(s0), cx(s1)) + ue, max(cx(s0), cx(s1)) + ue
                    stroke(xa - 1.0, xb + 1.0, -s1 - 0.3, -s0 + 0.3, function(x, s2) return { s2 - sm, (x - cx(s2) - ue) * sx, s1 - s0, 0.32, sdG + 0.11 + 0.2 * sx, 1, 0.9 } end)
                end
            end,
            function() dyeModel(g) end,
        }
    end
    -- the engine side
    for _, f in ipairs(g.flags) do
        f.nFlag, f.smFlag = newNode(models.flag, mats.flag, true)
        f.nLant, f.smLant = newNode(models.lantern, mats.lantern, false)
        f.nDrift, f.smDrift = newNode(models.drift, mats.drift, false)
        f.nGlare, f.smGlare = newNode(models.glare, mats.glare, false)
        f.placed = nil
    end
    return g
end

local cur = {}
local function touch(Mk)
    local key = string.format("%.2f,%.2f", Mk[1][1], Mk[1][2])
    local g = gates[key]
    if not g then
        if nGates >= MAXG then return end
        g = plan(Mk)
        g.key = key
        gates[key] = g
        nGates = nGates + 1
    end
    g.seen = seen
end

local V4 = Vector4
local function setV(sm, name, a, b, c, d) sm:SetInstanceShaderParameter(name, Variant(V4(a, b, c, d))) end

---@param camX number
---@param camZ number
---@param dt number game dt
function Gt.update(camX, camZ, dt)
    if not Gt.enabled or not root_ then return end
    local t0 = os.clock()
    if Course.segs ~= segsRef then Gt.reset() end
    local cam = CameraOut.R.cam
    local px, py, pz = camX, cam.pos[2], camZ
    local cs = -pz
    local ox, oy, oz = CameraOut.origin()
    local e = Clock.sunElev()          -- (the original's Sky.sunElev: the true sun, also at night)
    local t = (G and G.t) or Globals.get("u_time")
    seen = seen + 1
    local n = 0
    Course.markers(cs - Gt.back, cs + Gt.far + Gt.pre + 40, function(x, z, _, _, f)
        n = n + 1
        cur[n] = cur[n] or {}
        cur[n][1], cur[n][2] = x, z
        if n == 4 then cur.sz = f and f.sz; touch(cur); n = 0 end
    end)
    for k, g in pairs(gates) do if g.seen ~= seen then dropGate(g) end end
    local W = CameraOut.state and CameraOut.state.wind
    local wxr, wzr = W and W[1] or Gt.wind[1], W and W[3] or Gt.wind[2]
    local wl = MU.jshypot(wxr, wzr)
    if wl == 0 then wl = 1 end
    local wx, wz = wxr / wl, wzr / wl
    local wyaw = atan(wz, wx)
    local v = (G and G.s and G.s.v) or { 0, 0, 0 }
    local sp = MU.jshypot(v[1], v[3])
    local player = (G and G.mode ~= "title" and G.s and G.s.p) or nil
    local nF, lit = 0, 0
    local job = false
    local nf = smooth(0.0, -0.09, e)
    local Tm = package.loaded["terrain.Terrain"]
    local lf = (Tm and Tm.lift) or { 0, 0 }
    for _, g in pairs(gates) do
        local gd = MU.jshypot(g.x - px, -g.s - pz)
        -- its sheets: one small job a frame while too far off to show; all at once once the lens is near
        if g.work and #g.work > 0 then
            if gd < Gt.far * 0.8 + 30 then
                for _, w in ipairs(g.work) do w() end
                g.work = {}
            elseif not job then
                table.remove(g.work, 1)()
                job = true
            end
        end
        local bk = smooth(Gt.back - 10, Gt.back - 70, cs - g.s)
        g.fade = smooth(Gt.far * 0.8, Gt.far * 0.8 - 70, gd) * bk
        if g.smDye then
            local on = g.fade > 0 and Gt.dye > 0
            if on ~= g.onDye then g.nDye:SetEnabled(on); g.onDye = on end
            if on then
                if g.placed ~= ox * 1e7 + oy * 1e3 + oz then
                    g.placed = ox * 1e7 + oy * 1e3 + oz
                    g.nDye.position = Vector3(g.an[1] - ox, g.an[2] - oy, -(g.an[3] - oz))
                end
                setV(g.smDye, "u_off", g.an[1] - ox, g.an[2] - oy, g.an[3] - oz, g.fade * Gt.dye)
                setV(g.smDye, "u_p", nf, 0, lf[1] or 0, lf[2] or 0)
                for i = 1, 4 do
                    local f = g.flags[i]
                    if f then setV(g.smDye, "u_l" .. (i - 1), f.lx - ox, f.ly + LFY - oy, f.lz - oz, lantOn(f.sd, e) * Gt.lanterns)
                    else setV(g.smDye, "u_l" .. (i - 1), 0, -1e4, 0, 0) end
                end
            end
        end
        for _, f in ipairs(g.flags) do
            local gust = 0.5 + 0.5 * MU.vnoise1(t * 0.31 - (f.x * wx + f.z * wz) * 0.06, 7)
            if dt > 0 and player then
                local dx, dz = f.x - player[1], f.z - player[3]
                local d = MU.jshypot(dx, dz)
                local up = player[2] - f.y
                if d < 0.85 and up < 2.4 and up > -1.5 and sp > 1.5 then
                    -- a shoulder takes the pole: it goes over the way the skier is going (and a little outward)
                    local k = 1 - d / 0.85
                    local dd = d > 0 and d or 1
                    local ux, uz = v[1] / sp * 0.9 + dx / dd * 0.45, v[3] / sp * 0.9 + dz / dd * 0.45
                    local ul = MU.jshypot(ux, uz)
                    if ul == 0 then ul = 1 end
                    local a = min(1.2, (0.3 + 1.2 * k) * smooth(1.5, 9, sp))
                    local r = 1 - exp(-dt * 42)
                    f.b[1] = f.b[1] + (ux / ul * a - f.b[1]) * r
                    f.b[2] = f.b[2] + (uz / ul * a - f.b[2]) * r
                    f.bv[1], f.bv[2] = 0, 0
                else
                    -- let go, it whips back upright and shivers to rest
                    local w, z = 10.5, 0.13
                    for i = 1, 2 do
                        f.bv[i] = clamp(f.bv[i] + (-w * w * f.b[i] - 2 * z * w * f.bv[i]) * dt, -14, 14)
                        f.b[i] = f.b[i] + f.bv[i] * dt
                    end
                end
                if d < 3.6 and up < 3 and sp > 4 then
                    f.wash = min(1.5, f.wash + (1 - d / 3.6) * sp * 0.30 * dt)
                    local a = atan(v[3], v[1]) - wyaw
                    f.wy = a - TAU * MU.round(a / TAU)
                end
                f.wash = f.wash * exp(-dt * 0.85)
            end
            local d = MU.jshypot(f.x - px, f.y - py, f.z - pz)
            local scl = smooth(Gt.far, Gt.far - Gt.band, d) * bk
            local kL = lantOn(f.sd, e) * Gt.lanterns
            local yaw = wyaw + 0.30 * MU.vnoise1(t * 0.23 + f.sd * 91, 8) + 0.09 * MU.vnoise1(t * 1.3 + f.sd * 17, 9)
                + 0.5 * f.wash * MU.vnoise1(t * 2.9 + f.sd * 29, 10) + f.wy * 0.85 * smooth(0.03, 0.8, f.wash)
            local lean = 0.030 + 0.050 * gust
            local tr = 0.007 * sin(t * 6.3 + f.sd * 40)
            local fx, fy, fz = f.x - ox, f.y - oy, f.z - oz
            -- the flag
            local on = scl > 0.001
            if on ~= f.onF then f.nFlag:SetEnabled(on); f.onF = on end
            if on then
                if f.placed ~= ox * 1e7 + oy * 1e3 + oz then
                    f.placed = ox * 1e7 + oy * 1e3 + oz
                    local p = Vector3(fx, fy, -fz)
                    f.nFlag.position = p
                    f.nDrift.position = p
                    f.nLant.position = p
                    f.nGlare.position = Vector3(f.lx - ox, f.ly + LFY - oy, -(f.lz - oz))
                    setV(f.smFlag, "i3", f.lx - f.x, f.ly + LFY - f.y, f.lz - f.z, 0)
                end
                setV(f.smFlag, "i0", fx, fy, fz, scl)
                setV(f.smFlag, "i1", cos(yaw), sin(yaw), f.b[1] + wx * lean - wz * tr, f.b[2] + wz * lean + wx * tr)
                setV(f.smFlag, "i2", f.sd, min(2.1, (0.72 + 0.56 * gust) * (1 + 0.8 * f.wash)), kL, f.row)
                nF = nF + 1
            end
            -- what stands at its foot shrinks away 170 -> 120 m; the glare carries the light on its own
            local ps = smooth(170, 120, d)
            local pOn = ps > 0
            if pOn ~= f.onP then f.nLant:SetEnabled(pOn); f.nDrift:SetEnabled(pOn); f.onP = pOn end
            if pOn then
                for _, sm in ipairs({ f.smLant, f.smDrift }) do
                    setV(sm, "j0", fx, fy, fz, ps)
                    setV(sm, "j1", f.gx, f.gz, kL, f.sd)
                    setV(sm, "j2", f.lx - f.x, f.ly - f.y, f.lz - f.z, 0)
                end
            end
            local gOn = kL > 0.002 and on
            if gOn ~= f.onG then f.nGlare:SetEnabled(gOn); f.onG = gOn end
            if gOn then
                setV(f.smGlare, "g0", f.lx - ox, f.ly + LFY - oy, f.lz - oz, kL)
                setV(f.smGlare, "g1", f.sd, scl, 0, 0)
                lit = lit + 1
            end
        end
    end
    Gt.stats.gates, Gt.stats.flags, Gt.stats.lit, Gt.stats.ms = nGates, nF, lit, (os.clock() - t0) * 1000
end

function Gt.onOriginShift()
    for _, g in pairs(gates) do g.placed = nil; for _, f in ipairs(g.flags) do f.placed = nil end end
end

return Gt
