-- The red-rock massifs of 丹崖谷: 30-40 m sandstone spires, stepped cliff walls and twin towers with their talus
-- boulders, standing along both sides of the run, and a staggered outer ridge behind them. Port of Cold Smoke
-- src/14c_cliffs.js (docs/port/03 §2.6 / §3.7, docs/port/verify-cliffs.md). Only on the 'redrock' mountain; the
-- other two have none (no other source file places them). No collision in the original either.
--
-- Meshes: the six massifs of C.init (fixed seeds, so the same on every course) baked by tools/bake/bake_cliffs.js
-- into Models/Cliffs/Massif{0..5}.mdl, engine frame, pivot (bounds cx, minY, cz) at the node origin;
-- bounds in terrain/CliffData.lua. Placement: the original's gather() (STEP 30 m along s from the camera's s, both
-- sides, the outer ridge on alternate indices), same hashes and Course queries; one StaticModel per instance whose
-- node carries the original's makeMat (turn, uniform scale, foot) -> engine instancing batches the same massif.
-- Shading: assets/Shaders/BLGL/Cliffs.shader. Shadows: every instance casts (engine cascades and render/SunDepth.lua
-- take drawables with castShadows; shadow pass without culling, as the original's).
--
-- API (for main.lua): Cliffs.init(scene) after SkyRenderer.init; Cliffs.update(camX, camZ) every frame after the
-- camera is final (any time before the frame is drawn); Cliffs.onOriginShift(); Cliffs.reset() on a new mountain.
-- Pure: Cliffs.gather(camS, ahead, behind [, out]) -> the original's instance list (for tests).

local MU = require("core.MathUtil")
local Course = require("core.Course")
local CameraOut = require("camera.CameraOut")
local Globals = require("render.Globals")
local Textures = require("render.Textures")
local DATA = require("terrain.CliffData")

local floor, ceil, pi = math.floor, math.ceil, math.pi
local imul = MU.imul
local M32 = 0xFFFFFFFF

local Cl = {
    enabled = true,
    ahead = 340, behind = 45,      -- the original's draw window (C.draw: gather(R, 340, 45))
    shAhead = 115, shBehind = 30,  -- its shadow window (C.drawShadow: gather(R, 115, 30)); see castAll
    -- true: every drawn instance casts and the engine's cascades (to 200 m) pick the casters they need, so no shadow
    -- pops in at 115 m (the original's single map ended at 62 m, inside its caster window); false: the original's window
    castAll = true,
    stats = { count = 0, nodes = 0, made = 0, ms = 0.0 },
}

local STEP = 30
local LEFT_POOL = { 0, 2, 4, 5 }    -- multi-fin spires and twin monoliths
local RIGHT_POOL = { 1, 3, 2, 0 }   -- the stepped cliff walls and accent spires

-- ---------------------------------------------------------------- the original's placement (14c_cliffs.js L456-517)

-- hash1 (L9-13): 32-bit integer finaliser, argument taken as JS ToInt32
local function hash1(n)
    local x = imul((n & M32) ~ 0x9e3779b1, 0x85ebca6b)
    x = imul(x ~ (x >> 13), 0xc2b2ae35)
    return ((x ~ (x >> 16)) & M32) / 4294967296
end
Cl.hash1 = hash1

local cTmp = {}

-- one instance: massif index mi (0-based), foot (original frame, absolute; already sunk), turn, scale
local function push(out, n, mi, x, y, z, yaw, sc)
    n = n + 1
    local e = out[n]
    if not e then e = {}; out[n] = e end
    e.mi, e.x, e.y, e.z, e.yaw, e.sc = mi, x, y, z, yaw, sc
    return n
end

--- The original's gather for a camera at s = camS (instances of indices idx0..idx1 only when given).
---@param camS number
---@param ahead number
---@param behind number
---@param out table|nil
---@param idx0 integer|nil first 30 m index (default: from the window)
---@param idx1 integer|nil last index
---@return table list, integer count
function Cl.gather(camS, ahead, behind, out, idx0, idx1)
    out = out or {}
    local n = 0
    if Course.style ~= "redrock" then return out, 0 end
    local i0 = idx0 or floor((camS - behind) / STEP)
    local i1 = idx1 or ceil((camS + ahead) / STEP)
    local cs = math.tointeger(Course.seed) or floor(Course.seed)
    for idx = i0, i1 do
        local sBase = idx * STEP
        if sBase >= -20 then
            for side = -1, 1, 2 do
                local seed = ((idx * 73856093) & M32) ~ (side > 0 and 19349663 or 83492791) ~ (cs & M32)
                local r0, r1, r2, r3, r4 = hash1(seed), hash1(seed + 1), hash1(seed + 2), hash1(seed + 3), hash1(seed + 4)
                if not (side < 0 and r0 < 0.24) then
                    local s = sBase + (r1 - 0.5) * 12
                    Course.at(s, cTmp)
                    local pool = side < 0 and LEFT_POOL or RIGHT_POOL
                    local mi = pool[floor(r3 * #pool) % #pool + 1]
                    local b = DATA[mi + 1]
                    -- true 1:1 scale, only a subtle natural variation
                    local sc = side < 0 and (0.80 + r4 * 0.36) or (0.92 + r4 * 0.36)
                    local halfW = (b.w * 0.5) * sc
                    local wx = cTmp.cx + side * (cTmp.hw + halfW * 0.72 + (side < 0 and 2.8 or 2.0) + r2 * 6.5)
                    local wz = -s
                    local wy = Course.height(wx, wz, 2)
                    local sink = halfW * 0.32 + 1.5
                    n = push(out, n, mi, wx, wy - sink, wz, r3 * pi * 2, sc)
                    -- a staggered outer massif behind, for the layered skyline
                    if (idx & 1) == (side > 0 and 1 or 0) then
                        local mi2 = pool[(floor(r2 * #pool) + 1) % #pool + 1]
                        local b2 = DATA[mi2 + 1]
                        local sc2 = 1.12 + r0 * 0.35
                        local halfW2 = (b2.w * 0.5) * sc2
                        local wx2 = cTmp.cx + side * (cTmp.hw + halfW * 1.18 + halfW2 * 0.58 + 10 + r4 * 12)
                        local wz2 = -(s + 14)
                        local wy2 = Course.height(wx2, wz2, 4)
                        local sink2 = halfW2 * 0.36 + 2.5
                        n = push(out, n, mi2, wx2, wy2 - sink2, wz2, (r2 + 0.37) * pi * 2, sc2)
                    end
                end
            end
        end
    end
    return out, n
end

--- The original's makeMat (L431-439) for an instance: column-major 4x4, original frame, translation relative to o.
function Cl.matrix(e, ox, oy, oz)
    local b = DATA[e.mi + 1]
    local cy, syw = math.cos(e.yaw), math.sin(e.yaw)
    local sx = e.sc
    local a00, a02 = cy * sx, syw * sx
    local a20, a22 = -syw * sx, cy * sx
    local tx = e.x - ox - (a00 * b.cx + a02 * b.cz)
    local ty = e.y - oy
    local tz = e.z - oz - (a20 * b.cx + a22 * b.cz)
    return { a00, 0, a20, 0, 0, sx, 0, 0, a02, 0, a22, 0, tx, ty, tz, 1 }
end

-- ---------------------------------------------------------------- engine side

---@class CliffSlot
---@field node Node
---@field sm StaticModel
---@field mi integer
---@field e table
---@field cast boolean|nil

---@type Node|nil
local root_ = nil
---@type Material|nil
local mat_ = nil
---@type table<number, Model>
local models_ = {}
---@type table<number, CliffSlot[]>
local pool_ = {}      -- [mi] = free slots
---@type table<number, CliffSlot[]>
local live_ = {}      -- [idx] = the slots of that index
local seedRef, segsRef = nil, nil
local list_ = {}

---@param scene Scene
function Cl.init(scene)
    root_ = scene:CreateChild("Cliffs")
    local m = Material:new()
    if not m:SetSurfaceShader("Shaders/BLGL/Cliffs.shader") then error("Cliffs: Shaders/BLGL/Cliffs.shader failed") end
    -- (the original's shadow pass draws both faces: cull 'none')
    m.shadowCullMode = CULL_NONE
    local okS, SR = pcall(require, "sky.SkyRenderer")
    if okS and SR.bindMaterial then SR.bindMaterial(m) else Globals.register(m) end
    local det = (okS and SR.detailTexture and SR.detailTexture()) or Textures.mipmapped("Textures/Sky/Detail.png")
    m:SetSurfaceTexture("tDetail", det)
    m:SetSurfaceTexture("tSnowF", Textures.mipmapped("Textures/Terrain/SnowFine.png"))
    mat_ = m
    Cl.materials = { m }
    for i = 0, #DATA - 1 do
        models_[i] = cache:GetResource("Model", "Models/Cliffs/Massif" .. i .. ".mdl")
        pool_[i] = {}
    end
end

---@param slots CliffSlot[]
local function release(slots)
    for _, sl in ipairs(slots) do
        sl.node:SetEnabled(false)
        local p = pool_[sl.mi]
        p[#p + 1] = sl
    end
end

--- A new mountain (or a course laid out again): everything placed is dropped.
function Cl.reset()
    for idx, slots in pairs(live_) do release(slots); live_[idx] = nil end
    seedRef, segsRef = Course.seed, Course.segs
end

---@param sl CliffSlot
local function place(sl)
    local e = sl.e
    local ox, oy, oz = CameraOut.origin()
    local nd = sl.node
    nd.position = Vector3(e.x - ox, e.y - oy, -(e.z - oz))
    -- S * R_y(yaw) * S = a turn by -yaw about the engine's up axis
    nd.rotation = Quaternion(-e.yaw * (180 / pi), Vector3.UP)
    nd:SetScale(e.sc)
end

---@return CliffSlot
local function getSlot(mi)
    local p = pool_[mi]
    local sl = p[#p]
    if sl then
        p[#p] = nil
        sl.node:SetEnabled(true)
        return sl
    end
    local nd = root_:CreateChild("Massif")
    local sm = nd:CreateComponent("StaticModel") --[[@as StaticModel]]
    sm.model = models_[mi]
    sm.material = mat_
    sm.castShadows = true
    Cl.stats.made = Cl.stats.made + 1
    return { node = nd, sm = sm, mi = mi, e = {}, cast = true }
end

--- Every frame: the instances of the indices in the draw window round the camera (original frame, absolute).
---@param camX number
---@param camZ number
function Cl.update(camX, camZ)
    if not root_ then return end
    local t0 = os.clock()
    if Course.seed ~= seedRef or Course.segs ~= segsRef then Cl.reset() end
    local on = Cl.enabled and Course.style == "redrock"
    local camS = -camZ
    local i0 = floor((camS - Cl.behind) / STEP)
    local i1 = ceil((camS + Cl.ahead) / STEP)
    if not on then i0, i1 = 1, 0 end
    for idx, slots in pairs(live_) do
        if idx < i0 or idx > i1 then release(slots); live_[idx] = nil end
    end
    local count, nn = 0, 0
    local s0, s1 = floor((camS - Cl.shBehind) / STEP), ceil((camS + Cl.shAhead) / STEP)
    for idx = i0, i1 do
        local slots = live_[idx]
        if not slots then
            slots = {}
            local _, n = Cl.gather(camS, 0, 0, list_, idx, idx)
            for k = 1, n do
                local e = list_[k]
                local sl = getSlot(e.mi)
                local d = sl.e
                d.mi, d.x, d.y, d.z, d.yaw, d.sc = e.mi, e.x, e.y, e.z, e.yaw, e.sc
                place(sl)
                slots[#slots + 1] = sl
            end
            live_[idx] = slots
        end
        local cast = Cl.castAll or (idx >= s0 and idx <= s1)
        for _, sl in ipairs(slots) do
            if sl.cast ~= cast then sl.sm.castShadows = cast; sl.cast = cast end
        end
        count = count + #slots
    end
    for _, p in pairs(pool_) do nn = nn + #p end
    Cl.stats.count, Cl.stats.nodes, Cl.stats.ms = count, count + nn, (os.clock() - t0) * 1000
end

--- The floating origin moved: put every live massif back at its place.
function Cl.onOriginShift()
    for _, slots in pairs(live_) do
        for _, sl in ipairs(slots) do place(sl) end
    end
end

return Cl
