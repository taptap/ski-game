-- The terrain's data: 8 toroidal clipmap levels around the camera (port of 04_terrain.js:103-562, the CPU half).
--
-- Level l has cells of 0.5 * 2^l m and a 256 x 256 window of them, addressed (g & 255) as the original's textures. The
-- CPU works out, per texel, what only Lua can (Course.height minus the reference plane, tree density, mountain or
-- boulder rock, trunk AO for l <= 2) and hands it to the GPU: ClipScatterCS copies it into the rgba32f atlas `atlasH`
-- (levels side by side, 2048 x 256), then ClipDeriveCS works out what the original's uploadRect did on the CPU
-- (slopes, the 64 m / 192 m hollow-or-rib AO and the 44-step horizon toward the sun) into the rgba16f atlas `atlasNS`
-- (N rows 0..255, S rows 256..511). Both run in the order submitted, before the frame's draws (compute.md).
--
-- Streaming is the original's: a window moves in steps of 2 cells, only the new strips are made, and with Variants
-- 'pslice' b (the default) they wait in a FIFO, max(1, ceil(#queue / 12)) a frame, oldest first; `pend` counts the
-- rows still owed at each edge and nothing reads them. A level that would move more than 4 steps (teleport) is made
-- on the spot. Strips are cut into parts of <= 128 texels (a whole 2 x 256 strip of a coarse level is ~18 ms of Lua).
-- The first fill / a re-seed is in two parts (see "the first fill" below): rebuild + rebuildStep(ms) makes the middle
-- of every level (what the meshes draw), update() then makes the outer rings a few ms a frame.
--
-- Cost (docs/port/verify-terrain.md): 20-45 us of Lua per texel; ~33 000 texels/s at 100 km/h = ~0.8 s of Lua per
-- second of skiing on a desktop.
--
-- CM.GPU (the default): the texels are worked out on the GPU instead (03 §3.1 option D, verify-terrain.md "GPU
-- heights"): ClipGenCS evaluates Course.height / treeDensity / mountain / rockAt / nearTree's trunk AO per texel
-- (lib/CourseGpu.shaderinc, |GPU - Lua| ~1 mm, dev/terrain/TestGpuHeight.lua) from the course data CourseGpu.lua keeps
-- on the GPU (the per-metre chunk fields, lanes, features). Then a strip costs no Lua beyond its dispatch, so strips
-- are made the frame their level moves (no FIFO, nothing owed), the first fill is the course data (~14 ms a 2 km
-- chunk) plus one dispatch per level, and the CPU keeps no heights: the tiles' bounding boxes come from a GPU
-- reduction read back a few frames late (ClipBoundsCS, heightRange) and bil() asks Course.height. CM.GPU = false
-- keeps the Lua texels (the reference path, for A/B screenshots).
--
-- Coordinates are the original frame (x right, z uphill, downhill = -z), absolute (not origin-relative).

local Course = require("core.Course")
local MU = require("core.MathUtil")
local CG = require("terrain.CourseGpu")

local floor, max, min, abs, ceil = math.floor, math.max, math.min, math.abs, math.ceil
local smooth = MU.smooth
local clock = os.clock

local CM = {}

CM.GPU = true            -- texels on the GPU (ClipGenCS); false: in Lua (the reference path)
CM.PREFETCH_MS = 1.0     -- (GPU) per-frame Lua time for copying the next course chunk ahead (one part at least)

local LEVELS, N, BIAS = 8, 256, 24
CM.LEVELS, CM.N, CM.G, CM.BIAS = LEVELS, N, 128, BIAS
local HREF = Course.HREF_SLOPE
CM.HREF = HREF
-- the sun keeps its compass bearing all day (Sky.az = -0.2, 05_sky.js:4): T.setSun
local SUN_AZ = -0.2
CM.SUN_AZ = SUN_AZ
CM.sunX, CM.sunZ = math.sin(SUN_AZ), -math.cos(SUN_AZ)

--- Per-level state (index l + 1). H: heights minus the reference plane (doubles, toroidal index), only kept on the CPU
--- for the meshes' bounding boxes; bmin/bmax: per 8 x 8 block of H (32 x 32 blocks, toroidal).
---@type table[]
local levels = {}
for l = 0, LEVELS - 1 do
    local bmin, bmax = {}, {}
    for i = 1, 32 * 32 do bmin[i] = 0.0; bmax[i] = 0.0 end
    -- (H is made by the Lua texels on first use: the GPU texels keep no heights on the CPU)
    levels[l + 1] = { l = l, cell = 0.5 * (1 << l), H = nil, bmin = bmin, bmax = bmax, cx = 0, cz = 0, valid = false,
        pend = { 0, 0, 0, 0 }, moved = 0, rev = 0 }
end
CM.levels = levels

-- statistics (read by Terrain.stats)
CM.stat = { texels = 0, genMs = 0.0, frameTexels = 0, frameMs = 0.0, dispatches = 0, queue = 0 }

-- ---------------------------------------------------------------- GPU side

---@type Texture2D
local atlasH
---@type Texture2D
local atlasNS
---@type ComputeDispatch
local scatter
---@type ComputeDispatch
local derive
---@type ComputeDispatch
local gen              -- (CM.GPU) ClipGenCS
---@type ComputeDispatch
local boundsK          -- (CM.GPU) ClipBoundsCS
---@type ComputeBuffer
local boundsBuf
local gpuOk = false

local function makeAtlas(w, h, fmt)
    local t = Texture2D:new()
    t:SetNumLevels(1)
    t:SetComputeWrite(true)
    t:SetSRGB(false)
    t:SetFilterMode(FILTER_NEAREST)
    if not t:SetSize(w, h, fmt) then return nil end
    return t
end

--- Create the atlases and the two compute kernels. Returns false (and prints why) when compute is unavailable.
---@return boolean
function CM.initGpu()
    if gpuOk then return true end
    if not graphics or not graphics:GetComputeShaderSupport() then
        print("[Clipmap] ERROR: compute shaders are not supported on this device")
        return false
    end
    atlasH = makeAtlas(N * LEVELS, N, Graphics:GetRGBAFloat32Format())
    -- (rows 512..575, columns 0..127: a copy of the sky LUT, CM.copySky)
    atlasNS = makeAtlas(N * LEVELS, N * 2 + 64, Graphics:GetRGBAFloat16Format())
    if not atlasH or not atlasNS then
        print("[Clipmap] ERROR: atlas allocation failed")
        return false
    end
    scatter = ComputeDispatch:new()
    if not scatter:SetShader("Shaders/BLGL/ClipScatterCS.shader") then
        print("[Clipmap] ERROR ClipScatterCS: " .. scatter:GetLastError())
        return false
    end
    assert(scatter:SetImage("dst", atlasH), scatter:GetLastError())
    derive = ComputeDispatch:new()
    if not derive:SetShader("Shaders/BLGL/ClipDeriveCS.shader") then
        print("[Clipmap] ERROR ClipDeriveCS: " .. derive:GetLastError())
        return false
    end
    assert(derive:SetTexture("clipH", atlasH), derive:GetLastError())
    assert(derive:SetImage("dst", atlasNS), derive:GetLastError())
    if CM.GPU then
        gen = ComputeDispatch:new()
        boundsK = ComputeDispatch:new()
        if not CG.init() or not gen:SetShader("Shaders/BLGL/ClipGenCS.shader")
            or not boundsK:SetShader("Shaders/BLGL/ClipBoundsCS.shader") then
            print("[Clipmap] ERROR GPU texels unavailable, Lua texels instead: " .. gen:GetLastError() .. " "
                .. boundsK:GetLastError())
            CM.GPU = false
        else
            assert(gen:SetImage("dst", atlasH), gen:GetLastError())
            assert(boundsK:SetTexture("clipH", atlasH), boundsK:GetLastError())
            boundsBuf = assert(boundsK:CreateBuffer("bounds", 8 * 16), boundsK:GetLastError())
        end
    end
    gpuOk = true
    return true
end

function CM.atlasH() return atlasH end
function CM.atlasNS() return atlasNS end

---@type ComputeDispatch|nil
local skyCopy = nil
local skyCopyOk = true
--- Copy the sky LUT (sky/SkyRenderer.lua, 128 x 64 RGBA16F) into rows 512..575, columns 0..127 of the NS atlas: the
--- terrain material reads it from there (SKI_SKY_LUT_FETCH), which frees the sampler the sun's map needs. Every frame
--- (8192 texels); the sky bakes later in the frame, so the terrain sees the LUT of the frame before.
---@param lut Texture2D|nil
function CM.copySky(lut)
    if not (gpuOk and lut and skyCopyOk) then return end
    if not skyCopy then
        skyCopy = ComputeDispatch:new()
        if not skyCopy:SetShader("Shaders/BLGL/ClipSkyCS.shader") then
            print("[Clipmap] ERROR ClipSkyCS: " .. skyCopy:GetLastError())
            skyCopyOk = false
            return
        end
        assert(skyCopy:SetImage("dst", atlasNS), skyCopy:GetLastError())
    end
    skyCopy:SetTexture("src", lut)
    if not skyCopy:DispatchThreads(128, 64) then print("[Clipmap] sky copy: " .. skyCopy:GetLastError()) end
end

local function sendScatter(L, gx0, gz0, w, n, vb)
    if not gpuOk then return end
    local buf = scatter:CreateBuffer("src", n, vb)
    if not buf then print("[Clipmap] scatter buffer: " .. scatter:GetLastError()); return end
    scatter:SetShaderParameter("u_rect", Vector4(L.l * N, gx0 & 255, gz0 & 255, w))
    if not scatter:DispatchThreads(n) then print("[Clipmap] scatter: " .. scatter:GetLastError()) end
    CM.stat.dispatches = CM.stat.dispatches + 1
end

local winV, pendV = {}, {}
local function sendDerive(L, gx0, gx1, gz0, gz1)
    if not gpuOk then return end
    local w, h = gx1 - gx0 + 1, gz1 - gz0 + 1
    if w <= 0 or h <= 0 then return end
    for m = 1, LEVELS do
        local Lm = levels[m]
        winV[m] = Vector4(Lm.cx, Lm.cz, Lm.valid and 1 or 0, 0)
        local p = Lm.pend
        pendV[m] = Vector4(p[1], p[2], p[3], p[4])
    end
    derive:SetShaderParameter("u_win", winV)
    derive:SetShaderParameter("u_pend", pendV)
    derive:SetShaderParameter("u_rect", Vector4(L.l, gx0, gz0, w))
    derive:SetShaderParameter("u_sun", Vector4(CM.sunX, CM.sunZ, w * h, 0))
    if not derive:DispatchThreads(w * h) then print("[Clipmap] derive: " .. derive:GetLastError()) end
    CM.stat.dispatches = CM.stat.dispatches + 1
end

-- ---------------------------------------------------------------- GPU texels (CM.GPU)

local BOUND_M = 12          -- cells round each tile that its read-back height range covers (the window moves on)
---@type ComputeReadback|nil
local boundsReq = nil
local boundsSeq, boundsAsked = 0, -1      -- texel rects made so far / when the last read-back was asked for
local boundsGen, boundsReqGen = 0, 0      -- rebuilds (a read-back asked before one is dropped)
local tileB = {}                          -- [l + 1] = { cx, cz, lo[16], hi[16], min, max } from the last read-back

-- one rect of one level on the GPU; the course data must be resident (CourseGpu.ensure)
local function genRectGpu(L, gx0, gx1, gz0, gz1)
    local t0 = clock()
    local w, n = gx1 - gx0 + 1, (gx1 - gx0 + 1) * (gz1 - gz0 + 1)
    gen:SetShaderParameter("u_rect", Vector4(L.l, gx0, gz0, w))
    gen:SetShaderParameter("u_cnt", Vector4(n, 0, 0, 0))
    CG.bind(gen)
    if not gen:DispatchThreads(n) then print("[Clipmap] gen: " .. gen:GetLastError()) end
    local st = CM.stat
    st.dispatches = st.dispatches + 1
    st.texels = st.texels + n
    st.frameTexels = st.frameTexels + n
    local ms = (clock() - t0) * 1000
    st.genMs = st.genMs + ms
    L.statN = L.statN + n
    L.statMs = L.statMs + ms
    L.rev = L.rev + 1
    boundsSeq = boundsSeq + 1
    return n
end

-- the tiles' height ranges: one read-back at a time, asked for when texels were made since the last one
local function requestBounds()
    if boundsReq or boundsAsked == boundsSeq then return end
    local wv = {}
    for m = 1, LEVELS do wv[m] = Vector4(levels[m].cx, levels[m].cz, 0, 0) end
    boundsK:SetShaderParameter("u_win", wv)
    boundsK:SetShaderParameter("u_tile", Vector4(BOUND_M, 0, 0, 0))
    if not boundsK:DispatchThreads(8 * 16) then print("[Clipmap] bounds: " .. boundsK:GetLastError()); return end
    boundsReq = boundsBuf:RequestReadback()
    boundsReqGen = boundsGen
    boundsAsked = boundsSeq
end

local function pollBounds()
    local r = boundsReq
    if not r or not r:IsReady() then return end
    boundsReq = nil
    if r:HasError() then print("[Clipmap] bounds read-back: " .. r:GetError()); return end
    if boundsReqGen ~= boundsGen then return end
    local d = r:GetData()
    for l = 0, LEVELS - 1 do
        local T = tileB[l + 1]
        if not T then T = { lo = {}, hi = {}, cx = 0, cz = 0, min = 0.0, max = 0.0 }; tileB[l + 1] = T end
        local changed = false
        local mn, mx = math.huge, -math.huge
        for t = 1, 16 do
            local v = d:ReadVector4()
            if T.lo[t] ~= v.x or T.hi[t] ~= v.y then changed = true end
            T.lo[t], T.hi[t] = v.x, v.y
            T.cx, T.cz = floor(v.z + 0.5), floor(v.w + 0.5)
            if v.x < mn then mn = v.x end
            if v.y > mx then mx = v.y end
        end
        T.min, T.max = mn, mx
        if changed then levels[l + 1].rev = levels[l + 1].rev + 1 end
    end
end

-- height range of a level's cells [gx0..gx1] x [gz0..gz1] from the read-back tiles (a tile with its margin that holds
-- the rect; else the whole window's range, 20 m wider; else, before the first read-back, a range nothing leaves)
local function heightRangeGpu(L, gx0, gx1, gz0, gz1)
    local T = tileB[L.l + 1]
    if not T then return -1e4, 1e4 end
    local M = BOUND_M
    for t = 0, 15 do
        local bx0 = T.cx + (t % 4) * 32 - 64 - M
        local bz0 = T.cz + (t // 4) * 32 - 64 - M
        if gx0 >= bx0 and gx1 <= bx0 + 32 + 2 * M and gz0 >= bz0 and gz1 <= bz0 + 32 + 2 * M then
            return T.lo[t + 1], T.hi[t + 1]
        end
    end
    return T.min - 20, T.max + 20
end

-- the s range the levels' windows cover once they stand at their targets for (camX, camZ)
local target
local function windowS(camX, camZ)
    local lo, hi = math.huge, -math.huge
    for _, L in ipairs(levels) do
        local _, tz = target(L, camX, camZ)
        local c = L.cell
        lo = min(lo, -(tz + 127) * c)
        hi = max(hi, -(tz - 128) * c)
    end
    return lo, hi
end

-- ---------------------------------------------------------------- CPU texels

local function blockUpdate(L, gx0, gx1, gz0, gz1)
    local H, bmin, bmax = L.H, L.bmin, L.bmax
    local bx0, bx1, bz0, bz1 = gx0 // 8, gx1 // 8, gz0 // 8, gz1 // 8
    if bx1 - bx0 > 31 then bx1 = bx0 + 31 end
    if bz1 - bz0 > 31 then bz1 = bz0 + 31 end
    for bz = bz0, bz1 do
        for bx = bx0, bx1 do
            local lo, hi = math.huge, -math.huge
            for z = bz * 8, bz * 8 + 7 do
                local row = (z & 255) * N + 1
                for x = bx * 8, bx * 8 + 7 do
                    local v = H[row + (x & 255)]
                    if v < lo then lo = v end
                    if v > hi then hi = v end
                end
            end
            local b = (bz & 31) * 32 + (bx & 31) + 1
            bmin[b], bmax[b] = lo, hi
        end
    end
end

local tn = {}
local tb = {}       -- texel values of the rect being made (reused)

--- The four channels of a clip texel of level l at (x, z) worked out in Lua: height minus the reference plane, tree
--- density, mountain or -boulder rock, trunk AO (levels 0..2). The reference of the GPU kernel (ClipGenCS,
--- lib/CourseGpu.shaderinc) and the same arithmetic as genRect's texels.
---@return number, number, number, number
function CM.texelLua(x, z, l)
    local c = 0.5 * (1 << l)
    local h = Course.height(x, z, c) - HREF * z
    local den = Course.treeDensity(x, z)
    local ao = 1.0
    if l <= 2 and den > 0.02 then
        Course.nearTree(x, z, tn)
        if tn.ok then ao = 1 - 0.6 * smooth(tn.r * 2.6, tn.r * 0.5, tn.d) end
    end
    local mw = Course.mountain(x, z)
    local rk = (l <= 3 and mw < 0.002) and Course.rockAt(x, z) or 0
    return h, den, (rk > 0) and -rk or mw, ao
end
--- Make cells [gx0..gx1] x [gz0..gz1] of a level (genHeights + the per-texel CPU channels of uploadRect) and send
--- them to the atlas. Rows that wrap past 255 are fine: the kernel wraps too.
local function genRect(L, gx0, gx1, gz0, gz1)
    if CM.GPU then return genRectGpu(L, gx0, gx1, gz0, gz1) end
    local t0 = clock()
    if not L.H then
        local H = {}
        for i = 1, N * N do H[i] = 0.0 end
        L.H = H
    end
    local c, H, l = L.cell, L.H, L.l
    local height, treeDensity, nearTree, mountain, rockAt = Course.height, Course.treeDensity, Course.nearTree,
        Course.mountain, Course.rockAt
    local doAO, doRock = l <= 2, l <= 3 and rockAt ~= nil
    local vb = VectorBuffer()
    local w, n = gx1 - gx0 + 1, (gx1 - gx0 + 1) * (gz1 - gz0 + 1)
    -- one texel into the buffers tb (h, den, mountain / -rock, ao), k 0-based row-major in the rect
    local function texel(gx, gz, k)
        local x, z = gx * c, gz * c
        local h = height(x, z, c) - HREF * z
        H[(gz & 255) * N + (gx & 255) + 1] = h
        local den = treeDensity(x, z)
        local ao = 1.0
        if doAO and den > 0.02 then
            nearTree(x, z, tn)
            if tn.ok then ao = 1 - 0.6 * smooth(tn.r * 2.6, tn.r * 0.5, tn.d) end
        end
        local mw = mountain(x, z)
        local rk = (doRock and mw < 0.002) and rockAt(x, z) or 0
        tb[4 * k + 1], tb[4 * k + 2], tb[4 * k + 3], tb[4 * k + 4] = h, den, (rk > 0) and -rk or mw, ao
    end
    -- a wide, short strip is walked column by column: the 3 x 3 tree cells nearTree reads (a 64 x 64 cache of 4.5 m
    -- cells, 288 m) are then the same for the rows of a column, where row by row a strip of level 2 (512 m wide)
    -- evicts them before the next row comes back to them
    if w > gz1 - gz0 + 1 then
        for gx = gx0, gx1 do
            for gz = gz0, gz1 do texel(gx, gz, (gz - gz0) * w + (gx - gx0)) end
        end
    else
        local k = 0
        for gz = gz0, gz1 do
            for gx = gx0, gx1 do texel(gx, gz, k); k = k + 1 end
        end
    end
    for i = 1, 4 * n do vb:WriteFloat(tb[i]) end
    sendScatter(L, gx0, gz0, w, n, vb)
    L.rev = L.rev + 1
    blockUpdate(L, gx0, gx1, gz0, gz1)
    local st = CM.stat
    st.texels = st.texels + n
    st.frameTexels = st.frameTexels + n
    local ms = (clock() - t0) * 1000
    st.genMs = st.genMs + ms
    st.frameMs = st.frameMs + ms
    L.statN = L.statN + n
    L.statMs = L.statMs + ms
    return n
end

--- the derived channels of a rect, clipped to the window (uploadRect's clip)
local function uploadRect(L, gx0, gx1, gz0, gz1)
    gx0 = max(gx0, L.cx - 128); gx1 = min(gx1, L.cx + 127)
    gz0 = max(gz0, L.cz - 128); gz1 = min(gz1, L.cz + 127)
    if gx1 < gx0 or gz1 < gz0 then return end
    sendDerive(L, gx0, gx1, gz0, gz1)
end

-- ---------------------------------------------------------------- strips (Variants 'pslice' b)
-- Each level keeps its own FIFO (L.Q) so that the fill strips of the first fill (see rebuild) can sit ahead of a
-- level's later scroll strips. Scroll strips are still taken in the original's global order (oldest first, by seq,
-- max(1, ceil(#queue / 12)) a frame), which keeps the strips of one level and one edge in the order they were queued
-- (pend counts rows from the edge inward) and coarse levels before fine within a frame.

CM.slice = true      -- Variants 'pslice' b
CM.fillLeft = 0      -- fill strips still queued (all levels)
CM.FILL_MS = 3.0     -- per-frame time for fill strips while the outer rings are made
local seq = 0

local function stripJob(L, r, side, n, mg, fill, dr)
    local Q = L.Q
    seq = seq + 1
    Q[#Q + 1] = { r = r, side = side, n = n, mg = mg, fill = fill, dr = dr, seq = seq }
    L.pend[side] = L.pend[side] + n
    if fill then L.nfill = L.nfill + 1; CM.fillLeft = CM.fillLeft + 1 end
end

-- a strip in parts of at most PART texels (a frame's slice stays small: a whole 2 x 256 strip of a coarse level is
-- ~18 ms of Lua); only the last part counts the rows as made (pend) and works out the derived channels of the whole
-- strip. Scroll strips (fill = false) are split too: the original's share-of-the-queue rule then counts parts.
local PART = 128
local function partJob(L, r, side, n, mg, fill)
    local w, h = r[2] - r[1] + 1, r[4] - r[3] + 1
    if w * h <= PART then stripJob(L, r, side, n, mg, fill); return end
    if h >= w then
        local step = max(1, PART // w)
        local z = r[3]
        while z <= r[4] do
            local z1 = min(z + step - 1, r[4])
            local last = z1 == r[4]
            stripJob(L, { r[1], r[2], z, z1 }, side, last and n or 0, mg, fill, last and r or false)
            z = z1 + 1
        end
    else
        local step = max(1, PART // h)
        local x = r[1]
        while x <= r[2] do
            local x1 = min(x + step - 1, r[2])
            local last = x1 == r[2]
            stripJob(L, { x, x1, r[3], r[4] }, side, last and n or 0, mg, fill, last and r or false)
            x = x1 + 1
        end
    end
end
local function fillJob(L, r, side, n, mg) partJob(L, r, side, n, mg, true) end

local rederiveAll

local function runStrip(L, j)
    local r, p, mg = j.r, L.pend, j.mg
    p[j.side] = p[j.side] - j.n
    if j.fill then
        L.nfill = L.nfill - 1
        CM.fillLeft = CM.fillLeft - 1
    end
    local n = 0
    -- (it scrolled out again before its turn: a weaving skier)
    if not (r[2] < L.cx - 128 or r[1] > L.cx + 127 or r[4] < L.cz - 128 or r[3] > L.cz + 127) then
        genRect(L, r[1], r[2], r[3], r[4])
        n = (r[2] - r[1] + 1) * (r[4] - r[3] + 1)
    end
    -- the neighbours to do again reach only as far as what has been made (a fill strip's parts: the last one, for
    -- the whole strip)
    local d = (j.dr == nil) and r or j.dr
    if d and not (d[2] < L.cx - 128 or d[1] > L.cx + 127 or d[4] < L.cz - 128 or d[3] > L.cz + 127) then
        uploadRect(L, max(d[1] - mg, L.cx - 128 + p[1]), min(d[2] + mg, L.cx + 127 - p[2]),
            max(d[3] - mg, L.cz - 128 + p[3]), min(d[4] + mg, L.cz + 127 - p[4]))
    end
    if j.fill and CM.fillLeft == 0 then rederiveAll() end
    return n
end

local function runLevel(L, k)
    local n, Q = 0, L.Q
    while k > 0 and #Q > 0 do
        n = n + runStrip(L, table.remove(Q, 1))
        k = k - 1
    end
    return n
end

local function dropQueue(L)
    for _, M in ipairs(levels) do
        if not L or M == L then
            CM.fillLeft = CM.fillLeft - M.nfill
            M.nfill = 0
            M.Q = {}
            local p = M.pend; p[1], p[2], p[3], p[4] = 0, 0, 0, 0
        end
    end
end

for _, L in ipairs(levels) do L.Q = {}; L.nfill = 0; L.statN = 0; L.statMs = 0.0 end

--- Per-level texels made and Lua milliseconds since the last call (and reset).
---@return string
function CM.levelStats()
    local parts = {}
    for _, L in ipairs(levels) do
        parts[#parts + 1] = string.format("L%d %d/%.1f", L.l, L.statN, L.statMs)
        L.statN, L.statMs = 0, 0.0
    end
    return table.concat(parts, " ")
end

--- strips still queued (all levels)
function CM.queued()
    local n = 0
    for _, L in ipairs(levels) do n = n + #L.Q end
    return n
end

target = function(L, camX, camZ)
    local c = L.cell
    return floor(camX / (2 * c)) * 2, floor((camZ / c - BIAS) / 2) * 2
end
CM.target = target

local function updateLevel(L, camX, camZ, force, later)
    local tx, tz = target(L, camX, camZ)
    if not L.valid or force or abs(tx - L.cx) >= 200 or abs(tz - L.cz) >= 200 then
        dropQueue(L)
        L.cx, L.cz, L.valid = tx, tz, true
        L.moved = L.moved + 1
        L.rev = L.rev + 1
        genRect(L, tx - 128, tx + 127, tz - 128, tz + 127)
        uploadRect(L, tx - 128, tx + 127, tz - 128, tz + 127)
        return N * N
    end
    local dx, dz = tx - L.cx, tz - L.cz
    if dx == 0 and dz == 0 then return 0 end
    L.cx, L.cz = tx, tz
    L.moved = L.moved + 1
    L.rev = L.rev + 1
    local n, rects, mg = 0, {}, (L.l == 6) and 2 or 1
    if dx > 0 then rects[#rects + 1] = { tx + 128 - dx, tx + 127, tz - 128, tz + 127, 2, dx }
    elseif dx < 0 then rects[#rects + 1] = { tx - 128, tx - 129 - dx, tz - 128, tz + 127, 1, -dx } end
    if dz > 0 then rects[#rects + 1] = { tx - 128, tx + 127, tz + 128 - dz, tz + 127, 4, dz }
    elseif dz < 0 then rects[#rects + 1] = { tx - 128, tx + 127, tz - 128, tz - 129 - dz, 3, -dz } end
    if later then
        for _, r in ipairs(rects) do partJob(L, r, r[5], r[6], mg, false) end
        return 0
    end
    for _, r in ipairs(rects) do n = n + genRect(L, r[1], r[2], r[3], r[4]) end
    for _, r in ipairs(rects) do uploadRect(L, r[1] - mg, r[2] + mg, r[3] - mg, r[4] + mg) end
    return n
end


-- ---------------------------------------------------------------- the first fill (and a re-seed)
-- The original fills every level whole at boot (in worker threads, with a second-start cache). In Lua that is
-- ~15 s, so it is done in two parts:
--   A (rebuild / rebuildStep, coarse levels first, each whole before the next): the middle of every level: the
--     129 x 129 cells the meshes draw, the 2 cells their slopes read, and 16 m more each way (the lens is some metres
--     from where the fill was asked for, and moves on). Their window is set at once and the rest of it is owed
--     (pend), so the horizon march reads only what is there. ~1/3 of the work.
--   B (update, CM.FILL_MS a frame): the outer rings as fill strips 2 cells wide, made from the inside out, the four
--     edges in turn, in each level's FIFO ahead of any later scroll strip. Each frame the level whose made margin
--     beyond what it draws is the fewest metres goes first. When the last fill strip is made, every level's derived
--     channels are worked out again (rederiveAll), so the horizon and the hollow measure see the whole windows.
-- The terrain can be shown once A is done.

local job = nil

-- half size of the part-A square of a level, in cells
local function innerOf(L) return min(120, 66 + ceil(16 / L.cell)) end

--- Start making every level again round (camX, camZ), a little at a time (rebuildStep). Until part A is finished
--- the levels are not fit to be seen and update() leaves them alone.
function CM.rebuild(camX, camZ)
    dropQueue()
    for _, L in ipairs(levels) do L.valid = false end
    job = { x = camX, z = camZ, l = LEVELS - 1, row = -1, t0 = clock() }
    CM.fillMs = nil
    CM.ringMs = nil
    -- (GPU) the tiles' height ranges are made again for the new windows
    tileB = {}
    boundsGen = boundsGen + 1
end

-- (GPU) the first fill: the course data round (job.x, job.z), a chunk or so per call within ms (CourseGpu.ensure),
-- then every level whole, coarse first, and its derived channels
local function rebuildStepGpu(ms)
    local lo, hi = windowS(job.x, job.z)
    if not CG.ensure(lo, hi, 0, ms) then return false end
    for l = LEVELS - 1, 0, -1 do
        local L = levels[l + 1]
        L.cx, L.cz = target(L, job.x, job.z)
        L.valid = true
        L.moved = L.moved + 1
        L.rev = L.rev + 1
        local p = L.pend
        p[1], p[2], p[3], p[4] = 0, 0, 0, 0
        genRect(L, L.cx - 128, L.cx + 127, L.cz - 128, L.cz + 127)
        uploadRect(L, L.cx - 128, L.cx + 127, L.cz - 128, L.cz + 127)
    end
    CM.fillMs = (clock() - job.t0) * 1000
    job = nil
    requestBounds()
    return true
end

function CM.rebuilding() return job ~= nil end

--- Drop every level (a new seed): nothing is drawn until the next rebuild has made them again.
function CM.invalidate()
    dropQueue()
    for _, L in ipairs(levels) do L.valid = false end
    job = nil
    tileB = {}
    boundsGen = boundsGen + 1
end

local function queueRing(L)
    local I = innerOf(L)
    local cx, cz = L.cx, L.cz
    local mg = (L.l == 6) and 2 or 1
    local a = I + 1
    while a <= 128 do
        local b = min(a + 1, 128)
        fillJob(L, { cx - I, cx + I, cz - b, cz - a }, 3, b - a + 1, mg)
        fillJob(L, { cx - b, cx - a, cz - 128, cz + 127 }, 1, b - a + 1, mg)
        if a <= 127 then
            local b2 = min(a + 1, 127)
            fillJob(L, { cx + a, cx + b2, cz - 128, cz + 127 }, 2, b2 - a + 1, mg)
            fillJob(L, { cx - I, cx + I, cz + a, cz + b2 }, 4, b2 - a + 1, mg)
        end
        a = a + 2
    end
    -- what part A leaves owed (the strips just queued added it)
    local p = L.pend
    assert(p[1] == 128 - I and p[2] == 127 - I and p[3] == 128 - I and p[4] == 127 - I, "Clipmap ring accounting")
end

--- Carry part A on for about ms milliseconds; true when it is finished (the rings are then queued).
---@param ms number|nil
---@return boolean
function CM.rebuildStep(ms)
    ms = ms or 1e9
    if CM.GPU then
        if job then rebuildStepGpu(ms) end
        return job == nil
    end
    local t0 = clock()
    local B = 16
    while job do
        local L = levels[job.l + 1]
        local I = innerOf(L)
        if job.row < 0 then
            L.cx, L.cz = target(L, job.x, job.z)
            L.valid = true
            L.moved = L.moved + 1
            L.rev = L.rev + 1
            local p = L.pend
            p[1], p[2], p[3], p[4] = 128 - I, 127 - I, 128 - I, 127 - I
            job.row = 0
        end
        local x0, x1 = L.cx - I, L.cx + I
        local za = L.cz - I + job.row
        local zb = min(za + B - 1, L.cz + I)
        genRect(L, x0, x1, za, zb)
        job.row = job.row + B
        if zb >= L.cz + I then
            uploadRect(L, x0, x1, L.cz - I, L.cz + I)
            job.row = -1
            job.l = job.l - 1
            if job.l < 0 then
                CM.fillMs = (clock() - job.t0) * 1000
                job = nil
                CM.ringT0 = clock()
                CM.ringCpuMs = 0.0
                for _, M in ipairs(levels) do
                    local p = M.pend
                    p[1], p[2], p[3], p[4] = 0, 0, 0, 0
                    queueRing(M)
                end
            end
        end
        if (clock() - t0) * 1000 >= ms then break end
    end
    return job == nil
end

--- Fraction of part A done (1 when none is running).
function CM.rebuildProgress()
    if not job then return 1 end
    if CM.GPU then return 0 end
    local all, done = 0, 0
    for _, L in ipairs(levels) do
        local rows = 2 * innerOf(L) + 1
        all = all + rows
        if L.l > job.l then done = done + rows elseif L.l == job.l then done = done + max(job.row, 0) end
    end
    return done / all
end


-- every level's derived channels again, over what is made of its window (coarse first)
rederiveAll = function()
    for l = LEVELS - 1, 0, -1 do
        local L = levels[l + 1]
        local p = L.pend
        uploadRect(L, L.cx - 128 + p[1], L.cx + 127 - p[2], L.cz - 128 + p[3], L.cz + 127 - p[4])
    end
    if CM.ringT0 then
        CM.ringMs = (clock() - CM.ringT0) * 1000
        print(string.format("[Clipmap] outer rings done: %.0f ms after part A (%.0f ms of Lua)", CM.ringMs, CM.ringCpuMs))
        CM.ringT0 = nil
    end
end

-- the made margin beyond what a level draws, in metres, at its worst edge
local function marginM(L)
    local p = L.pend
    return (64 - max(p[1], p[2], p[3], p[4])) * L.cell
end

-- ---------------------------------------------------------------- per frame

--- Follow the camera (original T.update). Returns the number of texels made this call. force: make every level
--- again at once.
---@param camX number
---@param camZ number
---@param force boolean|nil
---@return integer
function CM.update(camX, camZ, force)
    local st = CM.stat
    st.frameTexels, st.frameMs = 0, 0.0
    if job then
        if not force then return 0 end
        job = nil
    end
    if CM.GPU then
        -- every strip at once: the course data for the windows at their targets, then each level's new strips
        local t0 = clock()
        local lo, hi = windowS(camX, camZ)
        CG.ensure(lo, hi, CM.PREFETCH_MS)
        local n = 0
        for l = LEVELS - 1, 0, -1 do n = n + updateLevel(levels[l + 1], camX, camZ, force, false) end
        pollBounds()
        requestBounds()
        st.frameMs = (clock() - t0) * 1000
        st.queue = 0
        return n
    end
    local n, later = 0, CM.slice and not force
    -- a level about to move more than a scroll or two is made on the spot, and so is everything still owed. (While
    -- its outer ring is still being made, a level may move as far as the 16 m margin of part A before that counts:
    -- the lens is a few metres from where the fill was asked for)
    if later then
        for _, L in ipairs(levels) do
            if L.valid then
                local tx, tz = target(L, camX, camZ)
                local lim = L.nfill > 0 and max(4, ceil(16 / L.cell) - 2) or 4
                if abs(tx - L.cx) > lim or abs(tz - L.cz) > lim then later = false; break end
            end
        end
    end
    if not later then
        if force then dropQueue() else for l = LEVELS - 1, 0, -1 do n = n + runLevel(levels[l + 1], #levels[l + 1].Q) end end
    end
    for l = LEVELS - 1, 0, -1 do n = n + updateLevel(levels[l + 1], camX, camZ, force, later) end
    -- scroll strips: the original's share of the queue a frame, oldest first
    local nq = 0
    for _, L in ipairs(levels) do if L.nfill == 0 then nq = nq + #L.Q end end
    if nq > 0 then
        local k = max(1, ceil(nq / 12))
        while k > 0 do
            local best, bs = nil, math.huge
            for _, L in ipairs(levels) do
                local h = L.nfill == 0 and L.Q[1]
                if h and h.seq < bs then best, bs = L, h.seq end
            end
            if not best then break end
            n = n + runLevel(best, 1)
            k = k - 1
        end
    end
    -- fill strips (part B of the first fill), the level with the thinnest margin first
    if CM.fillLeft > 0 then
        local t0 = clock()
        while CM.fillLeft > 0 and (clock() - t0) * 1000 < CM.FILL_MS do
            local best, bm = nil, math.huge
            for _, L in ipairs(levels) do
                if L.nfill > 0 then
                    local m = marginM(L)
                    if m < bm then best, bm = L, m end
                end
            end
            if not best then break end
            n = n + runLevel(best, 1)
        end
        if CM.ringCpuMs then CM.ringCpuMs = CM.ringCpuMs + (clock() - t0) * 1000 end
    end
    st.queue = CM.queued()
    return n
end

--- true when every level can be drawn (part A done).
function CM.ready()
    if job then return false end
    for _, L in ipairs(levels) do if not L.valid then return false end end
    return true
end

--- Height range (minus the reference plane) of the cells [gx0..gx1] x [gz0..gz1] of a level, from the 8 x 8 blocks
--- (conservative).
---@return number, number
function CM.heightRange(L, gx0, gx1, gz0, gz1)
    if CM.GPU then return heightRangeGpu(L, gx0, gx1, gz0, gz1) end
    local bmin, bmax = L.bmin, L.bmax
    local lo, hi = math.huge, -math.huge
    for bz = gz0 // 8, gz1 // 8 do
        local rb = (bz & 31) * 32 + 1
        for bx = gx0 // 8, gx1 // 8 do
            local b = rb + (bx & 31)
            if bmin[b] < lo then lo = bmin[b] end
            if bmax[b] > hi then hi = bmax[b] end
        end
    end
    return lo, hi
end

--- Height (minus the reference plane) of a level at cell (gx, gz), bilinear between cells, clamped to the window
--- (the original's bil()).
function CM.bil(L, x, z)
    -- (GPU: the CPU keeps no heights; the course itself at the level's detail)
    if CM.GPU then return Course.height(x, z, L.cell) - HREF * z end
    local fx, fz = x / L.cell, z / L.cell
    local ix, iz = floor(fx), floor(fz)
    local tx, tz = fx - ix, fz - iz
    local H = L.H
    local x0, x1 = MU.clamp(ix, L.cx - 128, L.cx + 127), MU.clamp(ix + 1, L.cx - 128, L.cx + 127)
    local z0, z1 = MU.clamp(iz, L.cz - 128, L.cz + 127), MU.clamp(iz + 1, L.cz - 128, L.cz + 127)
    local function at(a, b) return H[(b & 255) * N + (a & 255) + 1] end
    local a = at(x0, z0) + (at(x1, z0) - at(x0, z0)) * tx
    local b = at(x0, z1) + (at(x1, z1) - at(x0, z1)) * tx
    return a + (b - a) * tz
end

return CM
