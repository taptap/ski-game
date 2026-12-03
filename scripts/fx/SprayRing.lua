-- SprayRing: a ring of particle launch records on the GPU (the original's Float32Array rings + LiveRing, 00_util.js).
--
-- Each record is K vec4 (K = 3 or 4: the original's a0..a3 attributes). Records are staged on the CPU in emission
-- order as Vector4 rows and scattered once per frame by a compute kernel into an RGBA32F record texture: record i
-- lives at texel ((i % R) * K + k, i / R). Particle materials read it with texelFetch.
-- Upload: the frame's rows go through VectorBuffer:WriteVector4 into one storage buffer (RecordScatterBufCS, ~0.3 us a
-- row); fallback (M.useBuffer = false or no buffer support): uniform vec4[64 / 256 / 1020] arrays
-- (RecordScatter{64,256,}CS, the smallest that holds the rows; ~0.7 us a row, the whole array is converted).
--
-- Floating origin: the original keeps records relative to the render origin and rewrites the whole ring when the origin
-- moves (Spray.shiftOrigin). Here records are kept relative to a ring anchor `A` (original frame) and materials add
-- u_recOff = A - origin (set every frame), so an origin shift costs nothing. A moves to the current origin whenever
-- the ring is empty; a run of several kilometres keeps float32 positions to about a millimetre.
--
-- LiveRing: only the run from the oldest live record to the head is drawn (one or two spans as it wraps), as in the
-- original; a record is dropped once now - t0 >= life (and t0 - now < 60: a stale clock).

local M = {}
M.__index = M

-- kernel variants: array rows -> shader (vec4[1020] = 1020 registers: BGFX allows at most 1023, engine-depth-bug.md)
local VARIANTS = {
    { rows = 64, shader = "Shaders/BLGL/Spray/RecordScatter64CS.shader" },
    { rows = 256, shader = "Shaders/BLGL/Spray/RecordScatter256CS.shader" },
    { rows = 1020, shader = "Shaders/BLGL/Spray/RecordScatterCS.shader" },
}
local ZERO = Vector4(0, 0, 0, 0)

--- @param N integer ring size
--- @param K integer vec4 per record (3 or 4)
--- @return table ring
function M.new(N, K)
    local self = setmetatable({}, M)
    self.N, self.K = N, K
    self.R = 256                                   -- records per texture row
    self.W, self.H = self.R * K, (N + self.R - 1) // self.R
    self.head, self.n = 0, 0                       -- next slot to write, live count (LiveRing.n)
    self.t0, self.life = {}, {}                    -- per slot (index slot + 1): launch time, life (for trim)
    for i = 1, N do self.t0[i] = -1e9; self.life[i] = 0 end
    self.anchor = { 0.0, 0.0, 0.0 }
    self.rows = {}                                 -- staging: the frame's rows (Vector4), K per record
    self.staged = 0                                -- records staged this frame
    self.stageBase = 0                             -- slot of the first staged record
    self.writes = 0                                -- total records written (stats)
    self.later = {}                                -- records launching after `horizon`: { a, b, c, d, life }
    self.last = nil                                -- the waiting record times() completes
    self.horizon = math.huge                       -- last flush's clock + LEAD (no clock yet: nothing waits)
    self.cds = {}                                  -- [variant][chunk] ComputeDispatch
    self.arrays = {}                               -- [variant][chunk] Lua array of exactly `rows` Vector4
    local cd = self:dispatcher(3, 1)
    self.tex = cd:CreateImage2D("dst", self.W, self.H)
    assert(self.tex, "SprayRing: CreateImage2D failed: " .. tostring(cd:GetLastError()))
    self:dispatcher(2, 1)                          -- (compile every variant now, not at the first big frame)
    -- the buffer route (RecordScatterBufCS): rows written into a VectorBuffer, one storage buffer per flush
    if M.useBuffer then
        local bcd = ComputeDispatch:new()
        if bcd:SetShader("Shaders/BLGL/Spray/RecordScatterBufCS.shader") and bcd:SetImage("dst", self.tex, 0) then
            self.bufCd, self.vb = bcd, VectorBuffer()
        else
            print("[SprayRing] buffer route unavailable: " .. tostring(bcd:GetLastError()))
        end
    end
    self:clear()
    return self
end
--- Hand rows over through a storage buffer (RecordScatterBufCS) instead of uniform arrays; false: uniform route.
M.useBuffer = true

function M:dispatcher(v, i)
    local byV = self.cds[v]
    if not byV then byV = {}; self.cds[v] = byV; self.arrays[v] = {} end
    local cd = byV[i]
    if cd then return cd, self.arrays[v][i] end
    cd = ComputeDispatch:new()
    assert(cd:SetShader(VARIANTS[v].shader), "SprayRing: " .. tostring(cd:GetLastError()))
    if self.tex then cd:SetImage("dst", self.tex, 0) end
    local arr = {}
    for j = 1, VARIANTS[v].rows do arr[j] = ZERO end
    byV[i] = cd
    self.arrays[v][i] = arr
    return cd, arr
end

-- Records launched in the future (a clump's burst where it will come down, a tree's load reaching the next tier, the
-- landing ring...) cannot be seen before their launch time: they wait on the CPU (`self.later`) and take a slot when
-- their time is within LEAD of the clock at a flush, so a big landing's upload is spread over the frames in which its
-- parts appear. LEAD > the longest frame step (1/20 s), so a record is always on the GPU at least a frame before its t0.
local LEAD = 0.1

--- Stage one record (rows a, b, c[, d]: Vector4; a.w = launch time) into the next slot, or keep it for later when it
--- launches more than LEAD after the last flush's clock; then call ring:times(t0, life).
--- ring.early = true: always the next slot (the caller spreads its own work over frames: fx/Grains' lazy batches).
function M:rec(a, b, c, d)
    if not self.early and a.w > self.horizon then
        local q = { a, b, c, d, 0.0 }
        self.later[#self.later + 1] = q
        self.last = q
        return
    end
    self.last = nil
    self:slot(a, b, c, d)
end

function M:slot(a, b, c, d)
    local s = self.staged
    if s == 0 then self.stageBase = self.head end
    if s >= self.N then return end                 -- (never: more than a whole ring in one frame)
    local K, rows = self.K, self.rows
    local j = s * K
    rows[j + 1], rows[j + 2], rows[j + 3] = a, b, c
    if K > 3 then rows[j + 4] = d end
    self.staged = s + 1
    self.head = (self.head + 1) % self.N
    if self.n < self.N then self.n = self.n + 1 end
    self.writes = self.writes + 1
end

--- rec(a, b, c, d) and times(t0, life) in one call (the hot path of fx/Grains' crystals).
function M:put(a, b, c, d, t0, life)
    if not self.early and a.w > self.horizon then
        local q = { a, b, c, d, life }
        self.later[#self.later + 1] = q
        self.last = nil
        return
    end
    self.last = nil
    local h = self.head
    self:slot(a, b, c, d)
    self.t0[h + 1], self.life[h + 1] = t0, life
end

--- Launch time and life of the record just staged (for LiveRing.trim).
function M:times(t0, life)
    local q = self.last
    if q then q[5] = life; self.last = nil; return end
    local slot = (self.head - 1) % self.N
    self.t0[slot + 1] = t0
    self.life[slot + 1] = life
end

--- Drop from the old end what has died by `now` (LiveRing.trim).
function M:trim(now)
    local N, t0s, lifes = self.N, self.t0, self.life
    while self.n > 0 do
        local o = (self.head - self.n) % N + 1
        local t0 = t0s[o]
        if now - t0 < lifes[o] and t0 - now < 60 then break end
        self.n = self.n - 1
    end
end

--- The spans to draw: { {first, count}, ... } (zero, one or two).
function M:spans(out)
    out = out or {}
    out[1], out[2] = nil, nil
    local n, N = self.n, self.N
    if n == 0 then return out end
    local s = (self.head - n) % N
    if s + n <= N then out[1] = { s, n } else out[1] = { s, N - s }; out[2] = { 0, n - (N - s) } end
    return out
end

--- Upload the records staged this frame (one dispatch per chunk), first giving a slot to every waiting record that
--- launches within LEAD of `now` (the game clock; nil: all of them). Returns the number uploaded.
function M:flush(now)
    local later = self.later
    if #later > 0 then
        local lim = now and now + LEAD or math.huge
        local k = 0
        for i = 1, #later do
            local q = later[i]
            if q[1].w <= lim then
                self:slot(q[1], q[2], q[3], q[4])
                local slot = (self.head - 1) % self.N
                self.t0[slot + 1], self.life[slot + 1] = q[1].w, q[5]
            else
                k = k + 1
                later[k] = q
            end
            if k < i then later[i] = nil end
        end
    end
    self.horizon = now and now + LEAD or math.huge
    local total = self.staged
    if total == 0 then return 0 end
    local base, K, rows = self.stageBase, self.K, self.rows
    local bcd = self.bufCd
    if bcd then
        local vb = self.vb
        vb:Clear()
        for j = 1, total * K do vb:WriteVector4(rows[j]) end
        if bcd:CreateBuffer("recs", total * K, vb) then
            bcd:SetShaderParameter("u_p", Vector4(base % self.N, total, self.N, K))
            bcd:SetShaderParameter("u_q", Vector4(self.R, 0, 0, 0))
            bcd:DispatchThreads(total)
            for j = 1, total * K do rows[j] = nil end
            self.staged = 0
            return total
        end
        print("[SprayRing] buffer route failed, uniform route from now: " .. tostring(bcd:GetLastError()))
        self.bufCd = nil
    end
    local done, ci = 0, 1
    while done < total do
        local left = (total - done) * K
        local v = 3
        if left <= VARIANTS[1].rows then v = 1 elseif left <= VARIANTS[2].rows then v = 2 end
        local cnt = math.min(VARIANTS[v].rows // K, total - done)
        local cd, arr = self:dispatcher(v, ci)
        local o = done * K
        for j = 1, cnt * K do arr[j] = rows[o + j] end
        cd:SetShaderParameter("recs", arr)
        cd:SetShaderParameter("u_p", Vector4((base + done) % self.N, cnt, self.N, K))
        cd:SetShaderParameter("u_q", Vector4(self.R, 0, 0, 0))
        cd:DispatchThreads(cnt)
        done = done + cnt
        ci = ci + 1
    end
    for j = 1, total * K do rows[j] = nil end
    self.staged = 0
    return total
end

--- Every record dead (texture and CPU side), the anchor at `origin` (original frame, optional).
function M:clear(origin)
    for i = 1, self.N do self.t0[i] = -1e9; self.life[i] = 0 end
    self.staged, self.n = 0, 0
    self.later, self.last = {}, nil
    if origin then self.anchor[1], self.anchor[2], self.anchor[3] = origin[1], origin[2], origin[3] end
    local cd, arr = self:dispatcher(1, 1)
    cd:SetShaderParameter("recs", arr)
    cd:SetShaderParameter("u_p", Vector4(0, self.N, self.N, self.K))
    cd:SetShaderParameter("u_q", Vector4(self.R, 1, 0, 0))
    cd:DispatchThreads(self.N)
end

--- Move the anchor to the origin when nothing is alive or waiting (records then stay small numbers).
function M:reanchor(origin)
    if self.n == 0 and self.staged == 0 and #self.later == 0 then
        self.anchor[1], self.anchor[2], self.anchor[3] = origin[1], origin[2], origin[3]
    end
end

return M
