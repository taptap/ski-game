-- The course's data on the GPU, for the compute evaluation of the clip texels (assets/Shaders/lib/CourseGpu.shaderinc,
-- used by ClipGenCS and the test kernel Dev/CourseTestCS). Three buffers, bound by CourseGpu.bind(dispatch):
--   cg_keys   uint[34]   the seed's keyed-noise constants (Course.gpuInternals, order KEY_ORDER)
--   cg_chunk  vec4[]     a ring of 16 chunk slots (slot = ci & 15) of 2049 metres x 5 vec4: the Lua chunk arrays
--                        (Course.lua "chunk cache", 20 float32 fields a metre) copied verbatim, except field 0 which is
--                        stored as baseY + 0.36 s (double -> float32), the height above the reference plane
--   cg_tab    vec4[]     for an s window: segments with their lane lists (Course lanesAt), the feature buckets
--                        (Course.feats, floor(s / 32)) and their features; every s is relative to the base SB
-- The Lua course stays the reference (the physics uses it); nothing here changes its results.
--
-- ensure(sLo, sHi, ms) makes the data for s in [sLo, sHi] resident: missing chunks are made (Course's own chunk
-- builder) and copied whole at once; with ms > 0 the next chunk ahead (and behind) is prefetched in parts of PART
-- metres a call, so a chunk boundary of the coarsest clip level normally costs nothing.

local Course = require("core.Course")

local floor, max, min = math.floor, math.max, math.min
local cos, sin = math.cos, math.sin
local clock = os.clock

local CG = {}

local SLOTS, NV = 16, 5             -- chunk slots, vec4 per metre
local HREF = Course.HREF_SLOPE
local PART = 128                    -- metres a prefetch step copies (~0.6 ms of Lua; 512 m parts took 2-4 ms)
local TAB_MARGIN = 1536             -- metres the tables reach beyond what is asked for
local TAB_LEAD = 512                -- the next tables are begun (in slices) once the window is this close to an edge
local TAB_SLICE_MS = 1.0            -- Lua time a frame for the next tables while prefetching
CG.SLOTS = SLOTS

local KEY_ORDER = { 'KEYU', 'KZU', 'ZLANE', 'Z1_9', 'Z1_41', 'Z1_81', 'Z1_82', 'Z1_83', 'Z1_MOG', 'Z1_ISL',
    'Z2_3', 'Z2_4', 'Z2_5', 'Z2_6', 'Z2_21', 'Z2_22', 'Z2_23', 'Z2_24', 'Z2_26', 'Z2_27', 'Z2_28', 'Z2_29', 'Z2_30',
    'Z2_71', 'Z2_72', 'Z2_73', 'Z2_74', 'Z2_75', 'Z2_76', 'Z2_79', 'G1213', 'G911', 'G577', 'G353' }

local G = nil           -- Course.gpuInternals() of the data on the GPU
local CH, NF, CHN = 2048, 20, 2049
---@type ComputeBuffer
local ring
---@type ComputeDispatch
local upload
---@type ComputeBuffer
local keysBuf
---@type ComputeBuffer
local tabBuf
local tab0, tab1v = Vector4(0, 1, 0, 0), Vector4(0, 0, 1, 0)
local tabLo, tabHi = 1, 0          -- s range the tables cover
local slotCi = {}                  -- [slot] = chunk index fully copied there
local job = nil                    -- prefetch in progress: { ci, c, i }
local tabJob = nil                 -- next tables in progress: { co, lo, hi } (built in slices ahead of need)
local segsRef = nil                -- the Course.segs table the data was made from (setSeed makes a new one)
local ok = false

CG.stat = { chunks = 0, chunkMs = 0.0, tables = 0, tabMs = 0.0, tabVec4 = 0 }

--- Create the chunk ring and the copy kernel. Returns false when compute is unavailable.
---@return boolean
function CG.init()
    if ok then return true end
    upload = ComputeDispatch:new()
    if not upload:SetShader("Shaders/BLGL/CourseUploadCS.shader") then
        print("[CourseGpu] ERROR CourseUploadCS: " .. upload:GetLastError())
        return false
    end
    ring = ComputeBuffer:new()
    if not ring:SetSize("vec4", SLOTS * CHN * NV) then
        print("[CourseGpu] ERROR ring: " .. ring:GetLastError())
        return false
    end
    assert(upload:SetBuffer("dst", ring), upload:GetLastError())
    ok = true
    return true
end

--- Forget all course data (a new seed); the next ensure() makes it again.
function CG.reset()
    G = Course.gpuInternals()
    CH, NF = G.CH, G.NF
    CHN = CH + 1
    segsRef = Course.segs
    slotCi = {}
    job = nil
    tabJob = nil
    tabLo, tabHi = 1, 0
    local vb = VectorBuffer()
    for i = 1, #KEY_ORDER do
        local v = G[KEY_ORDER[i]]
        assert(v, "CourseGpu: missing key " .. KEY_ORDER[i])
        vb:WriteUInt(v & 0xffffffff)
    end
    keysBuf = ComputeBuffer:new()
    assert(keysBuf:SetSize("uint", #KEY_ORDER, vb), keysBuf:GetLastError())
end

local function fresh()
    if G == nil or Course.segs ~= segsRef then CG.reset() end
end

-- ---------------------------------------------------------------- chunk ring

-- copy metres [i0, i1] of chunk ci (its Lua array c) into its slot
local function copyPart(ci, c, i0, i1)
    local vb = VectorBuffer()
    local base = ci * CH
    for i = i0, i1 do
        local o = i * NF
        vb:WriteFloat(c[o + 1] + HREF * (base + i))
        for k = o + 2, o + NF do vb:WriteFloat(c[k]) end
    end
    local n = (i1 - i0 + 1) * NV
    local src = upload:CreateBuffer("src", n, vb)
    if not src then print("[CourseGpu] copy buffer: " .. upload:GetLastError()); return end
    upload:SetShaderParameter("u_off", Vector4(((ci % SLOTS) * CHN + i0) * NV, 0, 0, 0))
    if not upload:DispatchThreads(n) then print("[CourseGpu] copy: " .. upload:GetLastError()) end
end

local function copyWhole(ci)
    local t0 = clock()
    slotCi[ci % SLOTS] = nil
    copyPart(ci, G.chunk(ci), 0, CH)
    slotCi[ci % SLOTS] = ci
    local st = CG.stat
    st.chunks = st.chunks + 1
    st.chunkMs = st.chunkMs + (clock() - t0) * 1000
end

-- carry the prefetch of chunk ci on for about ms milliseconds (one part at least)
local function prefetch(ci, ms)
    local t0 = clock()
    if not job or job.ci ~= ci then
        slotCi[ci % SLOTS] = nil
        job = { ci = ci, c = nil, i = 0 }
    end
    -- Course's chunk build is resumable (Course.chunkStep, the same array as chunk()): about ms of it a call until the
    -- chunk is complete, then the copy in parts of PART metres, so no frame pays a whole 2048 m chunk (16-21 ms of Lua
    -- on this desktop, once every 2 km; docs/port/verify-fixes.md section 4)
    if not job.c then
        job.c = G.chunkStep(ci, ms)
        if not job.c or (clock() - t0) * 1000 >= ms then
            CG.stat.chunkMs = CG.stat.chunkMs + (clock() - t0) * 1000
            return
        end
    end
    repeat
        local i1 = min(job.i + PART - 1, CH)
        copyPart(ci, job.c, job.i, i1)
        job.i = i1 + 1
        if job.i > CH then
            slotCi[ci % SLOTS] = ci
            job = nil
            CG.stat.chunks = CG.stat.chunks + 1
        end
    until job == nil or (clock() - t0) * 1000 >= ms
    CG.stat.chunkMs = CG.stat.chunkMs + (clock() - t0) * 1000
end

-- ---------------------------------------------------------------- tables

-- segments, lanes, feature buckets and features for s in [lo, hi]. budget (ms): run inside a coroutine and yield
-- whenever a slice has taken that long (the tables in force are replaced only at the end); nil: all at once
local function buildTables(lo, hi, budget)
    local t0 = clock()
    local ts, nw = t0, 0
    local st = CG.stat
    local function w4(vb, a, b, c, d)
        vb:WriteFloat(a); vb:WriteFloat(b); vb:WriteFloat(c); vb:WriteFloat(d)
        if budget then
            nw = nw + 1
            if nw & 63 == 0 and (clock() - ts) * 1000 >= budget then
                st.tabMs = st.tabMs + (clock() - ts) * 1000      -- (each slice in the frame it ran)
                coroutine.yield()
                ts = clock()
            end
        end
    end
    Course.segAt(max(hi, 0) + 64)            -- lays the course out far enough (features, lanes)
    local segs = Course.segs
    local feats = Course.feats
    local SB = floor(lo / 32) * 32 - 64
    local b0 = SB // 32
    local b1 = floor(hi / 32) + 3
    local k0 = Course.segAt(lo).idx + 1
    local k1 = Course.segAt(max(hi, 0)).idx + 1
    -- segment records and their lane lists (lanesAt: the segment's own lanes, then the previous segment's)
    local segRec, lanes = {}, {}
    for k = k0, k1 do
        local sg = segs[k]
        local all = G.lanesAt(max(sg.s0, 0))
        local first = #lanes
        if all then for _, l in ipairs(all) do lanes[#lanes + 1] = l end end
        segRec[#segRec + 1] = { sg.s0 - SB, first, #lanes - first }
    end
    local nSeg, nLane = #segRec, #lanes
    local nB = b1 - b0 + 1
    local laneOff = nSeg
    local bucketOff = laneOff + 4 * nLane
    local featOff = bucketOff + nB
    local vb = VectorBuffer()
    for _, r in ipairs(segRec) do w4(vb, r[1], r[2], r[3], 0) end
    for _, l in ipairs(lanes) do
        local s0, s1, L1, L2 = l.s0, l.s1, l.L1, l.L2
        w4(vb, s0 - SB, s1 - SB, l.off, l.w)
        w4(vb, s0 + L1 - SB, s1 - L2 - SB, s0 + L1 * 1.5 - SB, s1 - L2 * 1.5 - SB)
        w4(vb, s0 + 0.2 * L1 - SB, s0 + 1.3 * L1 - SB, s1 - 1.3 * L2 - SB, s1 - 0.2 * L2 - SB)
        local phI = floor(l.ph)
        w4(vb, phI, l.ph - phI, (l.kind == 'gully') and 1 or 0, 0)
    end
    -- buckets, then the features of each in order (a feature in several buckets is written once per bucket: the Lua
    -- visits it once per bucket too, e.g. keepClear's four buckets)
    local nF = 0
    for b = b0, b1 do
        local fb = feats[b]
        local n = fb and #fb or 0
        w4(vb, featOff + 4 * nF, n, 0, 0)
        nF = nF + n
    end
    local vn1z, Z83 = G.vn1z, G.Z1_83
    for b = b0, b1 do
        local fb = feats[b]
        if fb then
            for _, f in ipairs(fb) do
                local kind = f.kind
                if kind == 'rock' then
                    w4(vb, 1, f.s - SB, f.u, f.len)
                    w4(vb, f.cs - SB, f.rad, f.h, f.snow and 1 or 0)
                    w4(vb, 0, 0, 0, 0)
                    w4(vb, 0, 0, 0, 0)
                elseif kind == 'drop' then
                    w4(vb, 2, f.s - SB, f.u, f.len)
                    w4(vb, f.lip - SB, f.wid, f.h, f.s - f.lip)
                    w4(vb, f.wid * 0.5 + 1.5 * vn1z(f.lip * 0.31 + 3.1, Z83), f.wid * 0.5 + 1.5 * vn1z(f.lip * 0.31 + 7.7, Z83), 0, 0)
                    local a, c = f.lip * 0.17, f.lip * 0.29
                    local ai, ci = floor(a), floor(c)
                    w4(vb, ai, a - ai, ci, c - ci)
                else
                    local yaw = f.yaw
                    local has = yaw ~= nil and yaw ~= 0
                    w4(vb, 3, f.s - SB, f.u, f.len)
                    w4(vb, f.wid, f.h, has and cos(yaw) or 1, has and sin(yaw) or 0)
                    w4(vb, f.mark and 1 or 0, f.land or 1, has and 1 or 0, 0)
                    w4(vb, 0, 0, 0, 0)
                end
            end
        end
    end
    local total = featOff + 4 * nF
    if total == 0 then w4(vb, 0, 0, 0, 0); total = 1 end
    tabBuf = ComputeBuffer:new()
    assert(tabBuf:SetSize("vec4", total, vb), tabBuf:GetLastError())
    tab0 = Vector4(SB, nSeg, b0, nB)
    tab1v = Vector4(laneOff, bucketOff, 0, 0)
    tabLo, tabHi = lo, hi
    st.tables = st.tables + 1
    st.tabMs = st.tabMs + (clock() - ts) * 1000
    st.tabVec4 = total
end

-- carry the next tables on by one slice (about TAB_SLICE_MS). Returns true when they are in force.
local function runTabJob()
    local tj = tabJob
    local okr, err = coroutine.resume(tj.co)
    if not okr then
        print("[CourseGpu] tables job: " .. tostring(err))
        tabJob = nil
        return false
    end
    if coroutine.status(tj.co) == "dead" then
        tabJob = nil
        return true
    end
    return false
end

local function newTabJob(lo, hi)
    tabJob = { lo = lo, hi = hi, co = coroutine.create(function() buildTables(lo, hi, TAB_SLICE_MS) end) }
end

-- ---------------------------------------------------------------- public

--- Make the course data for s in [sLo, sHi] resident (chunks + tables). ms > 0: also prefetch the neighbouring
--- chunks for about ms milliseconds. stepMs (the first fill, a little a frame): stop making missing chunks once
--- stepMs milliseconds are spent (at least one chunk) and return false. Returns true when [sLo, sHi] is resident.
---@param sLo number
---@param sHi number
---@param ms number|nil
---@param stepMs number|nil
---@return boolean
function CG.ensure(sLo, sHi, ms, stepMs)
    if not ok then return false end
    fresh()
    local t0 = clock()
    local c0, c1 = floor((sLo - 16) / CH), floor((sHi + 16) / CH)
    assert(c1 - c0 + 1 <= SLOTS - 2, "CourseGpu: window wider than the chunk ring")
    for ci = c0, c1 do
        if slotCi[ci % SLOTS] ~= ci then
            if stepMs and (clock() - t0) * 1000 >= stepMs then return false end
            if job and job.ci == ci then prefetch(ci, 1e9) else copyWhole(ci) end
        end
    end
    if sLo - 16 < tabLo or sHi + 16 > tabHi then
        -- needed now: the tables under way if they cover the window (finished at once), else made at once
        if tabJob and tabJob.lo <= sLo - 16 and tabJob.hi >= sHi + 16 then
            while tabJob do runTabJob() end
        else
            tabJob = nil
            buildTables(sLo - TAB_MARGIN, sHi + TAB_MARGIN)
        end
    elseif ms and ms > 0 and (tabJob or sLo - TAB_LEAD < tabLo or sHi + TAB_LEAD > tabHi) then
        -- close to an edge: the next tables a slice a frame, in force when complete (and still covering the window)
        if not tabJob then newTabJob(sLo - TAB_MARGIN, sHi + TAB_MARGIN) end
        if tabJob.lo > sLo - 16 or tabJob.hi < sHi + 16 then
            tabJob = nil
        else
            runTabJob()
        end
    end
    if ms and ms > 0 then
        local want = nil
        if job then want = job.ci
        elseif slotCi[(c1 + 1) % SLOTS] ~= c1 + 1 then want = c1 + 1
        elseif slotCi[(c0 - 1) % SLOTS] ~= c0 - 1 then want = c0 - 1 end
        if want and want >= c0 - 1 and want <= c1 + 1 then prefetch(want, ms)
        elseif want then job = nil end
    end
    return true
end

--- Bind the course data and its uniforms to a dispatch whose shader includes CourseGpu.shaderinc.
---@param d ComputeDispatch
function CG.bind(d)
    d:SetBuffer("cg_keys", keysBuf)
    d:SetBuffer("cg_chunk", ring)
    d:SetBuffer("cg_tab", tabBuf)
    d:SetShaderParameter("cg_tab0", tab0)
    d:SetShaderParameter("cg_tab1", Vector4(tab1v.x, tab1v.y, Course.mogK, Course.rockCap))
    d:SetShaderParameter("cg_tab2", Vector4(Course.isl, 0, 0, 0))
end

--- s range the tables cover, chunks resident (for logs)
function CG.coverage()
    local n = 0
    for _ in pairs(slotCi) do n = n + 1 end
    return tabLo, tabHi, n
end

return CG
