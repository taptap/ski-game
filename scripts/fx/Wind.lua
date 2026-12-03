-- Snow the wind carries: smoke off the crests, and drift along the ground. Port of Cold Smoke's src/11b_wind.js
-- (W.update, look, W.fx), drawn by assets/Shaders/BLGL/Air/{WindSmoke,WindGlint,WindGround}.shader.
--   PLUMES - where a ridge stands across the wind, the wind picks the loose snow off the top and streams it out over
--            the lee as thin fibrous smoke, with single crystals flashing in it. A crest is looked for a few times a
--            frame in the view (Course.height across the wind, at a spacing that grows with the distance); each found
--            one becomes a streamer for 10-32 s. Its numbers go to the GPU as a uniform array (the original's 4 x 32
--            rgba32f texture); its wisps leave the crest one after another (stateless, from the game clock).
--   GROUND - drift a hand high snaking across the open slope: long low wisps in a box that rides ahead of the lens.
-- Both follow the game's wind (Weather.windNow) and the same gust fronts as the flags (vnoise1(t * 0.31 - key, 7)).
-- Variants held at their defaults: drift b (KV 1), plume b (white veil).
--
-- API (scripts/main.lua):
--   Wind.init(scene, camera)       once, after Air.init (shared quad mesh, material helper)
--   Wind.update(dt, t)             every frame after SkyRenderer.update (Weather) and before Globals.push (game dt)
--   Wind.onOriginShift()           nothing to do: the streamer data is rewritten relative to the origin every frame
--   Wind.reset()                   drop every streamer (another mountain: Course.seed changes are caught by update)
--   Wind.setQuality(k)             the original's Quality.k('wind') (1 / 1 / 0.5): fewer, thicker wisps per plume
--   Wind.enabled, Wind.stats       { plumes, found, tried, ground, ms }
-- Render orders (alpha pass, docs/port/05 section 3.6): smoke 210, its crystals 211, ground drift 212.

local MU = require("core.MathUtil")
local Air = require("fx.Air")

local optional = function(name)
    local ok, m = pcall(require, name)
    if ok then return m end
    return nil
end
local Course = optional("core.Course")
local Weather = optional("sky.Weather")
local CameraOut = optional("camera.CameraOut")
local Terrain = optional("terrain.Terrain")

local sin, cos, atan, tan, sqrt, floor, max, min, abs = math.sin, math.cos, math.atan, math.tan, math.sqrt,
    math.floor, math.max, math.min, math.abs
local fmod = math.fmod
local smooth, clamp = MU.smooth, MU.clamp

local W = {
    enabled = true, NS = 32, PS = 40, PC = 64, NG = 2000, BOX = 64, tries = 4, far = 2600,
    stats = { plumes = 0, found = 0, tried = 0, ground = 0, ms = 0.0 },
    quality = 1.0, phone = false,
    plume = 0.0, ground = 0.0, ud = 0.0, wx = 1.0, wz = 0.0, ws = 1.0,
}
W.ORDER = { smoke = 210, glint = 211, ground = 212 }

local KV = 1            -- Variants 'drift' b
local PLUME_B = 1       -- Variants 'plume' b
-- (the mean bearing of the wind in 05b_weather.js: the ground's streams are laid out along it)
local A0 = 0.3218
local D0 = { cos(A0), sin(A0) }

local rnd = MU.RNG(4517)
local slots = {}
local nAct = 32
local data = {}
local off = { 0.0, 0.0 }
local dataBuf = VectorBuffer()

local smokeMat_, glintMat_, groundMat_
local smokeGeom_, glintGeom_, groundGeom_

local function hypot2(x, y) return sqrt(x * x + y * y) end
local function jsSign(x) if x > 0 then return 1 elseif x < 0 then return -1 end return 0 end

function W.reset()
    for _, s in ipairs(slots) do s.on = false end
end

--- The crest search's random stream started again (RNG(seed), default the original's 4517): the reference harness
--- (dev/ref/RefScene.lua) lines it up with the original's at the start of a run, so both find the same crests.
---@param seed integer|nil
function W.reseed(seed) rnd = MU.RNG(seed or 4517) end

function W.setQuality(k) W.quality = k end

---@param scene Scene
---@param camera Camera|nil
function W.init(scene, camera)
    -- handheld devices (11b_wind.js handheldNow): NG 1000, 16 streamers, 2 tries (W.phone: core/Quality.decide)
    if W.phone then W.NG = 1000; nAct = 16; W.tries = 2 else nAct = W.NS end
    for i = 1, W.NS do slots[i] = { on = false } end
    for i = 1, 16 * W.NS do data[i] = 0.0 end
    smokeMat_ = Air.makeMaterial("Shaders/BLGL/Air/WindSmoke.shader", W.ORDER.smoke)
    glintMat_ = Air.makeMaterial("Shaders/BLGL/Air/WindGlint.shader", W.ORDER.glint)
    groundMat_ = Air.makeMaterial("Shaders/BLGL/Air/WindGround.shader", W.ORDER.ground)
    local SkyRenderer = optional("sky.SkyRenderer")
    local detail = SkyRenderer and SkyRenderer.detailTexture and SkyRenderer.detailTexture() or nil
    if not detail then
        local Tx = optional("render.Textures")
        detail = Tx and Tx.mipmapped and Tx.mipmapped("Textures/Sky/Detail.png") or nil
    end
    for _, m in ipairs({ smokeMat_, glintMat_, groundMat_ }) do
        if m and detail then m:SetSurfaceTexture("air_detail", detail) end
    end
    smokeGeom_ = Air.quadGeometry(0)
    glintGeom_ = Air.quadGeometry(0)
    groundGeom_ = Air.quadGeometry(0)
    if smokeMat_ and glintMat_ and groundMat_ then
        W.node = Air.makeNode("AirWind", { smokeGeom_, glintGeom_, groundGeom_ }, { smokeMat_, glintMat_, groundMat_ }, scene)
    else
        print("[Wind] ERROR: a wind shader failed to load; wind-blown snow is off")
        W.enabled = false
    end
end

-- ---------------------------------------------------------------- the crests
-- A point is a crest across the wind if the ground rises to it from upwind and falls away from it downwind, both by a
-- good part of the spacing D it is asked at; it is then walked to the top along the wind.

local function H(x, z, cell) return Course.height(x, z, cell) end

local function look(cam, wx, wz)
    local st = W.stats
    st.tried = st.tried + 1
    local x, z, D
    local s0 = -cam.pos[3]
    local ridge0 = Course.at(s0 + 60).ridge or 0
    if ridge0 > 0.25 and rnd() < 0.5 then
        -- on the ridge run: its lips, either side of the crest (the lee one is the one that smokes)
        local s = s0 + 15 + 220 * rnd()
        local c = Course.at(s)
        if (c.ridge or 0) < 0.25 then return end
        local sg = jsSign(wx)
        if sg == 0 then sg = 1 end
        local side = rnd() < 0.75 and sg or -sg
        x = c.cx + side * (c.hw + 1.5 + 2 * (rnd() - 0.5))
        z = -s
        D = 6
    else
        -- anywhere in the view, out to the far mountains, as many tries near as far (log-scale distance)
        local d = 45 * (W.far / 45) ^ rnd()
        local fl = hypot2(cam.fwd[1], cam.fwd[3])
        if fl == 0 then fl = 1 end
        local yaw = atan(cam.fwd[1] / fl, cam.fwd[3] / fl)
        local RW, RH = 16, 9
        if CameraOut and CameraOut.R then RW, RH = CameraOut.R.W or 16, CameraOut.R.H or 9 end
        local half = atan(tan(cam.fovY / 2) * max(RW / max(RH, 1), 1)) * 1.1
        local a = yaw + (rnd() * 2 - 1) * half
        x = cam.pos[1] + sin(a) * d
        z = cam.pos[3] + cos(a) * d
        D = clamp(d * 0.035, 6, 75)
    end
    local cell = clamp(D / 4, 0.5, 40)
    local h0 = H(x, z, cell)
    local hu = H(x - wx * D, z - wz * D, cell)
    local hd = H(x + wx * D, z + wz * D, cell)
    if h0 - hd < 0.26 * D or h0 - hu < 0.06 * D then return end
    for _, k in ipairs({ 0.5, 0.25 }) do
        local a = H(x + wx * D * k, z + wz * D * k, cell)
        local b = H(x - wx * D * k, z - wz * D * k, cell)
        if a > h0 and a >= b then x = x + wx * D * k; z = z + wz * D * k; h0 = a
        elseif b > h0 then x = x - wx * D * k; z = z - wz * D * k; h0 = b end
    end
    local sharp = (2 * h0 - hu - hd) / D
    -- (one streamer to a stretch of crest: the next one along it is a separate try)
    for _, s in ipairs(slots) do
        if s.on and hypot2(s.x - x, s.z - z) < max(D, s.D) * 1.3 then return end
    end
    local free = nil
    for i = 1, nAct do
        if not slots[i].on then free = slots[i]; break end
    end
    if not free then return end
    st.found = st.found + 1
    local L = clamp(D * 4.5, 22, 340) * (0.75 + 0.5 * rnd())
    -- (the original's Object.assign order: H, Wc, seed, life draw in this order)
    local Hh = L * (0.16 + 0.12 * rnd())
    local Wc = D * (0.9 + 0.6 * rnd())
    local seed = floor(rnd() * 1e6) + 1
    local life = 10 + 22 * rnd()
    free.on, free.x, free.y, free.z, free.D, free.L = true, x, h0 + 0.2, z, D, L
    free.H, free.Wc, free.seed, free.age, free.life = Hh, Wc, seed, 0.0, life
    free.k = clamp(0.45 + sharp * 0.9, 0.5, 1.25)
    free.U, free.fade = 0.0, 0.0
end

-- ---------------------------------------------------------------- per frame

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(m, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    m:SetShaderParameter(name, V4S)
end

--- Every frame (game dt): follow the wind, keep the streamers, look for crests, write their numbers, set the draws.
---@param dt number
---@param t number|nil game time (unused: the shaders read u_time)
---@return integer streamers alive
function W.update(dt, t)
    dt = (dt > 0 and dt < 0.25) and dt or 0
    if not W.node or not Course or not CameraOut then return 0 end
    local t0 = os.clock()
    local st = W.stats
    if not W.enabled then
        Air.setCount(smokeGeom_, 0); Air.setCount(glintGeom_, 0); Air.setCount(groundGeom_, 0)
        st.plumes, st.ground = 0, 0
        return 0
    end
    local cam = CameraOut.R.cam
    local ox, oy, oz = CameraOut.origin()
    if Course.seed ~= W.seed then W.seed = Course.seed; W.reset() end     -- (another mountain)
    local wv = Weather and Weather.windNow or { 1.2, 0, 0.4 }
    local ws = hypot2(wv[1], wv[3])
    if ws == 0 then ws = 1 end
    local wx, wz = wv[1] / ws, wv[3] / ws
    local ks = Weather and Weather.ks or 0
    W.wx, W.wz, W.ws = wx, wz, ws
    -- how hard it blows on the crests: enough aloft on a clear day to smoke the high ridges, a storm smokes them all
    W.plume = KV * (0.8 + 0.7 * smooth(2.5, 9, ws) + 0.35 * ks)
    -- and along the ground: some on the open slopes even in a breeze (a ridge more), much more in a storm; little in
    -- a glade
    local c = Course.at(-cam.pos[3] + 20)
    local open = 1 - 0.85 * (c.glade or 0)
    W.ground = KV * open * (0.32 * (1 + 1.6 * (c.ridge or 0)) + 1.1 * smooth(2.5, 8.5, ws) + 0.25 * ks)
    -- the air near the snow moves on at a little more than the game's breeze
    W.ud = 1.6 + 1.1 * ws
    off[1] = fmod(off[1] + wx * W.ud * dt, 65536)
    off[2] = fmod(off[2] + wz * W.ud * dt, 65536)
    -- streamers: born, live, fade; gone when far behind or far off
    local fx, fz = cam.fwd[1], cam.fwd[3]
    local fl = hypot2(fx, fz)
    if fl == 0 then fl = 1 end
    local n = 0
    for i = 1, W.NS do
        local s = slots[i]
        local q = (i - 1) * 16
        if s.on then
            s.age = s.age + dt
            local dx, dz = s.x - cam.pos[1], s.z - cam.pos[3]
            local d = hypot2(dx, dz)
            if (dx * fx + dz * fz) / fl < -max(40, s.L) or d > W.far * 1.15 or i > nAct then
                s.life = min(s.life, s.age + 1.5)
            end
            if s.age >= s.life or KV == 0 then s.on = false end
        end
        if not s.on then
            data[q + 4] = 0
        else
            n = n + 1
            -- (the speed it leaves the crest at: the wind speeds up over a ridge, more over a big one)
            s.U = (3.5 + 1.3 * ws) * (s.L > 120 and 1.5 or 1)
            s.fade = smooth(0, 2.5, s.age) * smooth(s.life, s.life - 3, s.age)
            data[q + 1] = s.x - ox; data[q + 2] = s.y - oy; data[q + 3] = s.z - oz; data[q + 4] = s.fade * s.k * W.plume
            data[q + 5] = wx; data[q + 6] = wz; data[q + 7] = s.U; data[q + 8] = s.L
            data[q + 9] = (s.x * wx + s.z * wz) * 0.06; data[q + 10] = s.seed; data[q + 11] = s.L / s.U; data[q + 12] = s.H
            data[q + 13] = s.Wc; data[q + 14] = W.plume * smooth(0.2, 1, s.k); data[q + 15] = 0; data[q + 16] = 0
        end
    end
    if KV > 0 and dt > 0 then
        for _ = 1, W.tries do look(cam, wx, wz) end
    end
    st.plumes = n
    -- the draws (the original's W.fx)
    if n > 0 then
        dataBuf:Clear()
        for i = 1, 16 * W.NS do dataBuf:WriteFloat(data[i]) end
        smokeMat_:SetShaderParameter("u_ws", dataBuf)
        glintMat_:SetShaderParameter("u_ws", dataBuf)
        -- (a lower quality: fewer wisps to a plume, each a little thicker)
        local ps = max(8, floor(W.PS * W.quality + 0.5))
        v4(smokeMat_, "u_p", ps, PLUME_B, W.PS / ps, 0)
        v4(glintMat_, "u_p", W.PC, PLUME_B, 0, 0)
        Air.setCount(smokeGeom_, W.NS * ps)
        Air.setCount(glintGeom_, W.NS * W.PC)
        local b = Air.terrainBinding()
        Air.bindTerrain(smokeMat_, b)
        Air.bindTerrain(glintMat_, b)
    else
        Air.setCount(smokeGeom_, 0)
        Air.setCount(glintGeom_, 0)
    end
    local hb = nil
    if Terrain and Terrain.heightBinding and Terrain.ready and Terrain.ready() then
        local ok, r = pcall(Terrain.heightBinding, 1)
        if ok then hb = r end
    end
    if hb and hb.tex and W.ground > 0.01 then
        local omx, omz = fmod(fmod(ox, 65536) + 65536, 65536), fmod(fmod(oz, 65536) + 65536, 65536)
        groundMat_:SetSurfaceTexture("air_h", hb.tex)
        local x = hb.xf
        v4(groundMat_, "u_hx", x[1], x[2], x[3], x[4])
        v4(groundMat_, "u_hc", hb.col, Course.HREF_SLOPE or 0.36, 1, 0)
        v4(groundMat_, "u_g", W.BOX, off[1], off[2], W.ground)
        v4(groundMat_, "u_d", wx, wz, W.ud, (ox * wx + oz * wz) * 0.06)
        v4(groundMat_, "u_o", omx, omz, D0[1], D0[2])
        Air.bindTerrain(groundMat_, Air.terrainBinding())
        Air.setCount(groundGeom_, W.NG)
        st.ground = W.NG
    else
        Air.setCount(groundGeom_, 0)
        st.ground = 0
    end
    st.ms = st.ms * 0.95 + (os.clock() - t0) * 1000 * 0.05
    return n
end

function W.onOriginShift() end

--- The three materials (smoke, crystals, ground drift), for tests.
function W.materials() return smokeMat_, glintMat_, groundMat_ end

W.slots = slots
return W
