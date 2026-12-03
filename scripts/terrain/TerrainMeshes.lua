-- The terrain's meshes (04_terrain.js:148-179): one shared grid of 129 x 129 vertices that carry only their grid
-- index (i, j) in UV (the vertex stage places them from the clipmap), the index lists of the full grid (level 0) and
-- of the four rings with a 64 x 64 hole for levels 1..7 (one per parity of the finer level's window, the hole
-- 12 cells further toward +z because of the window bias), each cut into 32 x 32-quad tiles; and the fine patch under
-- the skier (PATCH.m = 6 m square, PATCH.sub quads to a cell).
--
-- Triangles: the original's two to a quad, with the same diagonal from (i+1, j) to (i, j+1) (Gates' dye sheets and
-- the patch rely on it). The index order is reversed against the original's because negating z for the engine
-- mirrors the winding (docs/port/00-plan.md 2.1); the diagonal is unchanged.

local TM = {}

local G = 128
TM.G = G
TM.PATCH = { m = 6, sub = 20 }

local function makeVB(n)
    local vb = VertexBuffer:new()
    vb:SetSize(n * n, { VertexElement(TYPE_VECTOR3, SEM_POSITION), VertexElement(TYPE_VECTOR2, SEM_TEXCOORD, 0) })
    local d = VectorBuffer()
    for j = 0, n - 1 do
        for i = 0, n - 1 do
            d:WriteFloat(i); d:WriteFloat(0.0); d:WriteFloat(j)
            d:WriteFloat(i); d:WriteFloat(j)
        end
    end
    vb:SetData(d)
    return vb
end

--- Build the shared buffers once. Returns the table:
---   vb, ib                        grid vertex / index buffers
---   tiles[variant][t] = {start, count, tx, tz}   variant "full" or "ox,oz"; tx, tz tile index 0..3; count 0 = empty
---   patch = {vb, ib, count, step}, patchHalf = the same at PATCH.sub / 2
function TM.build()
    if TM.vb then return TM end
    TM.vb = makeVB(G + 1)
    local d = VectorBuffer()
    local cursor = 0
    local tiles = {}
    local function mk(name, hx0, hx1, hz0, hz1)
        local list = {}
        for z = 0, G - 1, 32 do
            for x = 0, G - 1, 32 do
                local first = cursor
                for j = z, z + 31 do
                    for i = x, x + 31 do
                        if not (i >= hx0 and i < hx1 and j >= hz0 and j < hz1) then
                            local a = j * (G + 1) + i
                            -- original (a, a+G+1, a+1), (a+1, a+G+1, a+G+2), reversed
                            d:WriteUShort(a); d:WriteUShort(a + 1); d:WriteUShort(a + G + 1)
                            d:WriteUShort(a + 1); d:WriteUShort(a + G + 2); d:WriteUShort(a + G + 1)
                            cursor = cursor + 6
                        end
                    end
                end
                list[#list + 1] = { start = first, count = cursor - first, tx = x // 32, tz = z // 32 }
            end
        end
        tiles[name] = list
    end
    mk("full", 0, 0, 0, 0)
    for ox = 0, 1 do
        for oz = 0, 1 do mk(ox .. "," .. oz, 32 + ox, 96 + ox, 32 + 12 + oz, 96 + 12 + oz) end
    end
    local ib = IndexBuffer:new()
    ib:SetSize(cursor, false)
    ib:SetData(d)
    TM.ib = ib
    TM.tiles = tiles

    -- the fine patch, indices in 8 x 8 blocks (vertex cache on this wide grid); and the same at half the density, for
    -- a lower Quality level or a picture under 600 rows (04_terrain.js mkPatch / patchHalf, Quality 'patch')
    local function mkPatch(sub)
        local q = TM.PATCH.m * 2 * sub
        local n = q + 1
        local pvb = makeVB(n)
        local pd = VectorBuffer()
        local cnt = 0
        for y = 0, q - 1, 8 do
            for x = 0, q - 1, 8 do
                for j = y, math.min(q, y + 8) - 1 do
                    for i = x, math.min(q, x + 8) - 1 do
                        local a = j * n + i
                        pd:WriteUShort(a); pd:WriteUShort(a + 1); pd:WriteUShort(a + n)
                        pd:WriteUShort(a + 1); pd:WriteUShort(a + n + 1); pd:WriteUShort(a + n)
                        cnt = cnt + 6
                    end
                end
            end
        end
        local pib = IndexBuffer:new()
        pib:SetSize(cnt, false)
        pib:SetData(pd)
        return { vb = pvb, ib = pib, count = cnt, step = 1 / sub }
    end
    TM.patch = mkPatch(TM.PATCH.sub)
    TM.patchHalf = mkPatch(TM.PATCH.sub // 2)
    return TM
end

--- A model of one geometry over the shared buffers, with the unit bounding box (the node's scale and position give
--- the real box; the vertex stage ignores the node transform).
---@return Model, Geometry
function TM.model(vb, ib, start, count)
    local geom = Geometry:new()
    geom:SetVertexBuffer(0, vb)
    geom:SetIndexBuffer(ib)
    geom:SetDrawRange(TRIANGLE_LIST, start, count, false)
    local model = Model:new()
    model.numGeometries = 1
    model:SetGeometry(0, 0, geom)
    model.boundingBox = BoundingBox(Vector3(-1, -1, -1), Vector3(1, 1, 1))
    return model, geom
end

return TM
