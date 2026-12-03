-- SprayMesh: static quad meshes for stateless GPU particles (one quad per record).
-- POSITION = (record index, corner x, corner y) with corners -1/+1; the shaders compute the real position from the
-- record texture and write POSITION themselves. Draw ranges select the live records (LiveRing spans); a ring that
-- wraps needs two ranges, so every model has two geometries over the same buffers.

local M = {}

--- @return VertexBuffer vb, IndexBuffer ib
function M.buffers(n)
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
        if large then
            q:WriteUInt(b); q:WriteUInt(b + 1); q:WriteUInt(b + 2); q:WriteUInt(b + 1); q:WriteUInt(b + 3); q:WriteUInt(b + 2)
        else
            q:WriteUShort(b); q:WriteUShort(b + 1); q:WriteUShort(b + 2)
            q:WriteUShort(b + 1); q:WriteUShort(b + 3); q:WriteUShort(b + 2)
        end
    end
    ib:SetData(q)
    return vb, ib
end

--- A model of n record quads plus one spare quad (index n, never a live record: the shaders cull it) that stands in
--- for an empty draw range. Two geometries (two draw ranges), never culled (huge bounding box).
--- @return table mesh { model = Model, g0 = Geometry, g1 = Geometry, n = n }
function M.model(n)
    local vb, ib = M.buffers(n + 1)
    local m = Model:new()
    m.numGeometries = 2
    local gs = {}
    for k = 0, 1 do
        local g = Geometry:new()
        g:SetVertexBuffer(0, vb)
        g:SetIndexBuffer(ib)
        g:SetDrawRange(TRIANGLE_LIST, n * 6, 6, false)
        m:SetGeometry(k, 0, g)
        gs[k + 1] = g
    end
    m.boundingBox = BoundingBox(-1e5, 1e5)
    return { model = m, g0 = gs[1], g1 = gs[2], n = n }
end

--- Set the two draw ranges from a list of spans { {first, count}, ... } (at most two).
function M.setSpans(mesh, spans)
    local s0, s1, n = spans[1], spans[2], mesh.n
    if s0 then mesh.g0:SetDrawRange(TRIANGLE_LIST, s0[1] * 6, s0[2] * 6, false)
    else mesh.g0:SetDrawRange(TRIANGLE_LIST, n * 6, 6, false) end
    if s1 then mesh.g1:SetDrawRange(TRIANGLE_LIST, s1[1] * 6, s1[2] * 6, false)
    else mesh.g1:SetDrawRange(TRIANGLE_LIST, n * 6, 6, false) end
end

return M
