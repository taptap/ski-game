-- Clouds: the fair-weather cumulus hanging in the blue, and the baked keys of the sea of cloud below.
-- Port of Cold Smoke's src/13_clouds.js. Neither ever comes nearer, so each is ray-marched (compute) into a texture as
-- seen from the eye - a "key" - a few rows a frame, one key every K = 1.5 s, and the picture cross-fades between the
-- last two finished keys (what only moves between them - the deck with the wind, the billows rising - is moved in the
-- sampling instead). Keys hold scalars (sun / sky / ground light, coverage or distance), lit with the frame's colours.
--
-- API (stable; the Vista port codes against it):
--   Clouds.seaKeys() -> { A = Texture2D|nil, B = Texture2D|nil, f = number, oA = number, oB = number }
--       The cloud sea's two keys for this frame (the original's Clouds.sea): A fading out, B fading in, f = blend
--       (mix(A, B, f)), oA / oB = how far the wind has carried each key since it was true, in keys (multiply by
--       SEA_WK = wind * K = (42, 13.5) m, original frame). Textures: 2560 x 384 RGBA16F, linear, U repeat, V clamp,
--       no mips; texel = (sun light, sky light, bounce, distance in km). Layout and the original's cloudSea() in
--       assets/Shaders/lib/CloudSeaMap.shaderinc (seaUV). A and B are nil until the first bake (no compute: never).
--       The returned table is reused every frame; read it after Clouds.update (SkyRenderer.update) each frame.
--       Shader-side: set the material's vec4 like the original's M.cs = (f, oA, oB, mode) and rebind the two textures
--       each frame (they rotate between three).
--   Clouds.SEA                    the deck's constants (deck 950, top 376, k 0.75, ta 0.40, tb 0.90, wind {28, 9},
--                                 K 1.5, air 26000), as 05_sky.js SEA
--   Clouds.sunTexture() -> Texture2D|nil   1 x 1 RGBA8, R = G = B = how much of the sun's disc the cumulus let
--                                 through (1 = all); for the post group's sunVis (09_post.js). nil before init.
--   Clouds.sunVis                 the same value on the CPU (read back from the GPU, a frame or two late)
--   Clouds.RENDER_ORDER           the first cumulus patch's material render order (8; the six use 8..13, lowest in the
--                                 sky first). The original draws the city lights before them and every other
--                                 transparent thing after them: Vista mesh / city lights < 8, particles etc. >= 14
--                                 (default 128)
--   Clouds.cityUp                 optional hook set by the Vista port: function(cloud, az) -> g0, g1, g2 (three
--                                 {r, g, b} glows of the town under the cloud's base at bearings az + (j - 1) * w * 0.4,
--                                 left / middle / right: the original's cityUp col, 13_clouds.js L179-L188, BEFORE its
--                                 x Sky.lights x night.glow, which Clouds applies). nil: no town glow on the clouds.
--   Clouds.init(scene)            once, at the end of SkyRenderer.init (it calls it)
--   Clouds.update(t, camPos)      once per frame (game time, camera world position), after the sky light;
--                                 SkyRenderer.update calls it
--   Clouds.bakeNow(which)         bake a whole key at once ('cu', 'sea' or nil = both): timing tests
--   Clouds.stats                  { cuRows, seaRows, dispatches, cpuMs } of the last update (costs)
--
-- Variants: cu c (no small clouds: each cloud's keep = 1 - smooth(0.27, 0.16, w), eased over ~1.2 s), vary a (the
-- sky's arrangement does not change with the mountain). Without compute the module draws nothing (keys stay nil).

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local MU = require("core.MathUtil")
local SkyLight = require("sky.SkyLight")

local sin, cos, atan, floor, abs, max, min, exp = math.sin, math.cos, math.atan, math.floor, math.abs, math.max,
    math.min, math.exp
local fmod = math.fmod
local lerp, smooth, sat, clamp = MU.lerp, MU.smooth, MU.sat, MU.clamp
local hash2, hash3 = MU.hash2, MU.hash3

local M = {
    res = 384, enabled = true, K = 1.5, wind = 0.022, ksun = 1.0, ksky = 1.6, kgnd = 1.2, ktwi = 1.0,
    sigma = 42, kd = 1.1, silver = 1.8, shear = 0.18, evo = 1, life = 1.3, rise = 0.006,
    seaRate = 1, seaSigma = 0.04, seaKd = 1.15, seaSilver = 0.65,
    -- az, el: where it hangs; w: how wide it looks (rad); asp: height of its tile / width; tur: how strongly it
    -- towers; haze: air in front of it
    list = {
        { az = -0.62, el = 0.100, w = 0.40, asp = 0.52, seed = 1, haze = 0.34, tur = 1.00 },
        { az = 0.38, el = 0.125, w = 0.30, asp = 0.66, seed = 2, haze = 0.28, tur = 1.15 },
        { az = -0.04, el = 0.175, w = 0.15, asp = 0.50, seed = 3, haze = 0.18, tur = 0.55 },
        { az = 0.88, el = 0.170, w = 0.24, asp = 0.55, seed = 4, haze = 0.22, tur = 0.90 },
        { az = -1.10, el = 0.160, w = 0.26, asp = 0.50, seed = 5, haze = 0.22, tur = 0.75 },
        { az = 0.10, el = 0.055, w = 0.17, asp = 0.42, seed = 6, haze = 0.50, tur = 0.45 },
    },
    night = { glow = 0.14, moon = 1.7, thin = 0.9 },
    variantCu = "c",
}

M.SEA = { deck = 950, top = 376, k = 0.75, ta = 0.40, tb = 0.90, wind = { 28, 9 }, K = 1.5, air = 26000 }
M.RENDER_ORDER = 8
M.sunVis = 1.0
M.stats = { cuRows = 0, seaRows = 0, dispatches = 0, cpuMs = 0.0 }
---@type function|nil
M.cityUp = nil
-- set by sky/Vista.lua (setMountain): an alpine painting is the vista, the patches are not drawn (13_clouds.js L191)
M.behindPhoto = false

local COLS, ROWS, ZR, ZB, S0, S1, S3 = 3, 2, 0.8, 0.6, 0.85, 1.9, 2.6

local sea = { A = nil, B = nil, f = 0.0, oA = 0.0, oB = 0.0 }

---@type ComputeDispatch|nil
local cuCS_
---@type ComputeDispatch|nil
local seaCS_
---@type ComputeDispatch|nil
local sunCS_
---@type Texture2D|nil
local sunTex_
---@type ComputeBuffer|nil
local sunBuf_
---@type ComputeReadback|nil
local sunReq_
---@type Texture2D|nil
local vol_
local cuTex = {}              -- [0..2] the cumulus key atlases (res * 3 x res * 2)
local seTex = {}              -- [0..2] the cloud sea keys (seW x seH)
local seW, seH = 0, 0
local order = {}              -- cloud indices, lowest in the sky first (drawn first)
local draws = {}              -- per cloud: { node, geom, mat, boundA, boundB }
---@type Node|nil
local root_
---@type table|nil
local Weather_                -- sky/Weather.lua (kc), required on first update

-- the three keys of each: iA the one fading out, iB the one fading in, iC the one being baked; p = how far both the
-- fade and the bake have got
local iA, iB, iC, p, lastT = 0, 0, 1, 0.0, -1e9
local baked = false
local lastU = -1.0
---@type table|nil
local jobC

local function small(c) return smooth(0.27, 0.16, c.w) end
local function fr(x) return x - floor(x) end
local function jsround(x) return floor(x + 0.5) end

-- (Variants 'vary' a: the sky keeps its arrangement on every mountain)
function M.skyOf() return 0.0, 0.0, 0.0 end

local function azAt(c, t)
    local a = c.az + M.skyOf() + M.wind * c.el * t
    return fmod(fmod(a + 1.45, 2.9) + 2.9, 2.9) - 1.45
end

local function rect(i)                -- i 0-based
    local tx, ty = i % COLS, floor(i / COLS)
    return tx / COLS, ty / ROWS, (tx + 1) / COLS, (ty + 1) / ROWS
end

-- The thermals that make a cloud: a broad low mound that stays, and bubbles that push up through it one after another,
-- each in its own stretch of the cloud: it swells and climbs, stands a while as a crisp turret, then loses its supply,
-- leans with the wind and is eaten away (age 0 -> 1). How big and how high the next one will be is drawn afresh each
-- time, while it is nothing: no cloud is twice the same. (13_clouds.js lobes L83-L107)
local function lobes(c, phi)
    local sd, H, ev = c.seed * 97, c.yt - c.yb, phi / M.life
    local L, Mm = {}, {}
    local rg = c.rag or 0
    local r0 = 0.72 * (1 + 0.05 * sin(ev * 0.017 + sd)) * (1 - 0.05 * rg)
    local hm = (0.34 + 0.10 * c.tur) * H * (1 - 0.25 * rg)
    L[1] = { 0.05 * sin(ev * 0.011 + sd * 1.7), c.yb - 0.02, 0, r0 }; Mm[1] = { hm / r0, 0, 0.22, 1 }
    for k = 1, 4 do
        local T = 75 + 55 * hash2(k, sd)
        local u0 = ev / T + hash2(k + 9, sd) + k * 0.23
        local n = floor(u0)
        local u = u0 - n
        local hx, hz, hr, hy = hash3(n, k, sd), hash3(n, k + 20, sd), hash3(n, k + 40, sd), hash3(n, k + 60, sd)
        local grow, age = smooth(0, 0.36, u), smooth(0.40, 0.92, u)
        local w = grow * smooth(1.0, 0.76, u)
        local r = (0.24 + 0.15 * hr) * (0.5 + 0.5 * grow) * (1 - 0.25 * rg)
        local sy = 1.1 + 0.25 * hy
        local x = clamp((k - 2.5) * 0.29 + (hx - 0.5) * 0.24 + 0.10 * age, -0.74 + r, 0.74 - r)
        local top = c.yb + H * (0.50 + 0.42 * hy * (1 - 0.6 * x * x)) * (0.55 + 0.45 * c.tur)
        local cy = lerp(lerp(c.yb + 0.10 * H, max(top - r * sy * 1.25, c.yb + 0.10 * H), grow) - 0.04 * H * age,
            c.yb + H * (0.10 + 0.12 * hz), 0.8 * rg)
        L[#L + 1] = { x * (1 - 0.3 * rg), min(cy, c.yt - r * sy * 1.3 - 0.01), (hz - 0.5) * 0.5, r }
        Mm[#Mm + 1] = { sy * (1 - 0.4 * rg), 0, max(age, 0.6 * rg), w * (1 - 0.5 * rg) }
    end
    -- two crowns that always stand on the mound, drifting slowly (no cycle, so nothing to snap)
    for k = 0, 1 do
        local ph = ev * (0.0031 + 0.0013 * k) + sd * (1.3 + k)
        local sw = 0.5 + 0.5 * sin(ph * 1.7 + 2.1 * k)
        local r = (0.25 + 0.06 * sw) * (1 - 0.35 * rg)
        local sy = 1.05 + 0.15 * sw
        local x = (k ~= 0 and 0.26 or -0.30) + 0.10 * sin(ph)
        local top = c.yb + H * (0.46 + 0.16 * sw) * (0.6 + 0.4 * c.tur) * (1 - 0.5 * rg)
        L[#L + 1] = { x, max(top - r * sy, c.yb + 0.05 * H), 0.12 * cos(ph * 1.3), r }
        Mm[#Mm + 1] = { sy, 0, 0.35 + 0.25 * rg, 1 - 0.5 * rg }
    end
    Mm[1][2] = rg     -- (the base mound's free slot carries the rag to the shader)
    return L, Mm
end
M.lobes = lobes

local function V4(t) return Vector4(t[1], t[2], t[3], t[4]) end

-- everything a key is baked from is fixed when its first row is: the moment it is for, the light, the thermals
-- (13_clouds.js job L109-L121). cu[i] = the 23 vec4 of lib/CloudCumulus.shaderinc for cloud i.
local function job(phi)
    local Ld = SkyLight.G.sunDir
    local L = { Ld[1], Ld[2], Ld[3] }
    local ev, v = phi * M.evo, M.rise
    local s2 = lerp(2.6, 3.4, sat((M.res - 160) / 224))
    local jb = { phi = phi, L = L, s2 = s2, cu = {} }
    for i, c in ipairs(M.list) do
        local az = azAt(c, phi)
        local ca, sa = cos(az), sin(az)
        local s = c.seed
        local Lb, Mb = lobes(c, phi)
        local Ll = { L[1] * ca + L[3] * sa, L[2], L[1] * sa - L[3] * ca }
        local arr = {
            Vector4(c.seed, c.yb, c.tw, c.el),
            Vector4(c.D, ZR, c.asp, c.yt),
            Vector4(Ll[1], Ll[2], Ll[3], M.silver),
            Vector4(M.shear, S0, S1, s2),
            Vector4(0.60, 0.70, M.kd, M.sigma * (1 - 0.55 * (c.rag or 0))),
            -- the billows well up through the cloud (all at one speed: the picture carries that between keys)
            Vector4(fr(s * 0.37), fr(s * 0.61 - phi * v * S0), fr(s * 0.13 + ev * 0.0012), 0),
            Vector4(fr(s * 0.71 + 0.3), fr(s * 0.29 - phi * v * S1), fr(s * 0.53 + ev * 0.0035), 0),
            Vector4(fr(s * 0.17 + 0.6), fr(s * 0.83 - phi * v * s2), fr(s * 0.41 + ev * 0.006), 0),
            Vector4(fr(s * 0.23 + 0.1), fr(s * 0.47 - phi * v * s2 * S3), fr(s * 0.67 + ev * 0.009), s2 * S3),
        }
        for k = 1, 7 do arr[9 + k] = V4(Lb[k]) end
        for k = 1, 7 do arr[16 + k] = V4(Mb[k]) end
        jb.cu[i] = arr
    end
    return jb
end

local stats = M.stats

-- rows f0..f1 (as fractions of the whole) of a key of the cumulus: the tiles one after another
local function bakeCu(ti, jb, f0, f1)
    local cs = cuCS_
    if not cs then return end
    local N, res = #M.list, M.res
    local tot = N * res
    local r0, r1 = jsround(f0 * tot), jsround(f1 * tot)
    if r1 <= r0 then return end
    cs:SetImage("key", cuTex[ti])
    local i = floor(r0 / res)
    while i < N and i * res < r1 do
        local v0 = max(r0 - i * res, 0)
        local v1 = min(r1 - i * res, res)
        if v1 > v0 then
            local tx, ty = i % COLS, floor(i / COLS)
            cs:SetShaderParameter("cu", jb.cu[i + 1])
            cs:SetShaderParameter("cr", Vector4(tx * res, ty * res, v0, res))
            if not cs:DispatchThreads(res, v1 - v0) then print("[Clouds] cumulus bake: " .. cs:GetLastError()) end
            stats.cuRows = stats.cuRows + (v1 - v0)
            stats.dispatches = stats.dispatches + 1
        end
        i = i + 1
    end
end

local function bakeSea(ti, jb, f0, f1)
    local cs = seaCS_
    if not cs then return end
    local r0, r1 = jsround(f0 * seH), jsround(f1 * seH)
    if r1 <= r0 then return end
    cs:SetImage("key", seTex[ti])
    cs:SetShaderParameter("sea_p", Vector4(jb.phi, M.seaSigma, M.seaSilver, M.seaRate))
    cs:SetShaderParameter("sea_l", Vector4(jb.L[1], jb.L[2], jb.L[3], M.seaKd))
    cs:SetShaderParameter("sea_w", Vector4(-M.SEA.wind[1] * jb.phi, -M.SEA.wind[2] * jb.phi, 0, 0))
    cs:SetShaderParameter("sea_r", Vector4(seW, seH, r0, 0))
    if not cs:DispatchThreads(seW, r1 - r0) then print("[Clouds] sea bake: " .. cs:GetLastError()) end
    stats.seaRows = stats.seaRows + (r1 - r0)
    stats.dispatches = stats.dispatches + 1
end

-- ---------------------------------------------------------------- init

local function makeKeys(cs, n, w, h, tag)
    local out = {}
    for i = 0, n - 1 do
        local tex = cs:CreateImage2D("key", w, h)
        if not tex then
            print("[Clouds] ERROR: " .. tag .. " key: " .. tostring(cs:GetLastError()))
            return nil
        end
        tex:SetFilterMode(FILTER_BILINEAR)
        tex:SetAddressMode(COORD_U, ADDRESS_CLAMP)
        tex:SetAddressMode(COORD_V, ADDRESS_CLAMP)
        out[i] = tex
    end
    return out
end

local function quad(node, mat)
    local g = node:CreateComponent("CustomGeometry")
    g:SetNumGeometries(1)
    g:BeginGeometry(0, TRIANGLE_LIST)
    -- the corners are in UV; the positions only make a box round the eye big enough never to be culled
    local P = { Vector3(-5000, -5000, -5000), Vector3(5000, -5000, -5000), Vector3(-5000, 5000, 5000),
        Vector3(5000, 5000, 5000) }
    local C = { Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1) }
    for _, k in ipairs({ 1, 2, 3, 3, 2, 4 }) do
        g:DefineVertex(P[k])
        g:DefineTexCoord(C[k])
    end
    g:Commit()
    g:SetMaterial(mat)
    return g
end

--- Once, at the end of SkyRenderer.init (it binds the sky LUT to the patches through SkyRenderer.bindMaterial).
---@param scene Scene
function M.init(scene)
    for _, c in ipairs(M.list) do
        local tw, ce, sn, e = math.tan(c.w / 2), cos(c.el), sin(c.el), 0.93 * c.asp
        c.tw = tw; c.D = 1 / tw
        -- the base is seen from below, so its far edge is the lowest thing in the tile: it is put as low as that allows
        c.yb = (ZB * sn - e * (1 + ZB * tw * ce)) / (ce + e * tw * sn)
        c.yt = e * (c.D - 0.55) / c.D
    end
    order = {}
    for i = 1, #M.list do order[i] = i end
    table.sort(order, function(a, b) return M.list[a].el < M.list[b].el end)
    seH = M.res; seW = floor(M.res * 20 / 12 + 0.5) * 4

    if not (graphics and graphics:GetComputeShaderSupport()) then
        -- TODO(port): no-compute fallback (04 §3.12 R1) - such devices are out of scope (00-plan §1)
        print("[Clouds] no compute shaders: no cumulus, no cloud-sea keys")
        return
    end
    vol_ = cache:GetResource("Texture2D", "Textures/Sky/CloudVol.png")
    if not vol_ then print("[Clouds] ERROR: Textures/Sky/CloudVol.png missing"); return end
    vol_:SetFilterMode(FILTER_BILINEAR)
    vol_:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    vol_:SetAddressMode(COORD_V, ADDRESS_CLAMP)

    local cs = ComputeDispatch:new()
    if cs:SetShader("Shaders/BLGL/CumulusBakeCS.shader") then
        local keys = makeKeys(cs, 3, M.res * COLS, M.res * ROWS, "cumulus")
        if keys and cs:SetTexture("cloud_vol", vol_) then cuTex = keys; cuCS_ = cs end
    else
        print("[Clouds] ERROR: CumulusBakeCS.shader: " .. tostring(cs:GetLastError()))
    end
    cs = ComputeDispatch:new()
    if cs:SetShader("Shaders/BLGL/CloudSeaBakeCS.shader") then
        local keys = makeKeys(cs, 3, seW, seH, "sea")
        if keys and cs:SetTexture("cloud_vol", vol_) then
            for i = 0, 2 do keys[i]:SetAddressMode(COORD_U, ADDRESS_WRAP) end
            seTex = keys; seaCS_ = cs
        end
    else
        print("[Clouds] ERROR: CloudSeaBakeCS.shader: " .. tostring(cs:GetLastError()))
    end
    cs = ComputeDispatch:new()
    if cs:SetShader("Shaders/BLGL/CloudSunCS.shader") then
        sunTex_ = cs:CreateImage2D("sun", 1, 1)
        sunBuf_ = cs:CreateBuffer("sun_out", 1)
        if sunTex_ and sunBuf_ then sunCS_ = cs else print("[Clouds] ERROR: sun texel: " .. tostring(cs:GetLastError())) end
    else
        print("[Clouds] ERROR: CloudSunCS.shader: " .. tostring(cs:GetLastError()))
    end

    -- the patches: one quad and material per cloud, in their drawing order (render order 8 + rank)
    if cuCS_ then
        local SkyRenderer = require("sky.SkyRenderer")
        root_ = scene:CreateChild("Cumulus")
        for rank, i in ipairs(order) do
            local mat = Material:new()
            if not mat:SetSurfaceShader("Shaders/BLGL/Cumulus.shader") then print("[Clouds] ERROR: Cumulus.shader") end
            mat:SetRenderOrder(M.RENDER_ORDER + rank - 1)
            SkyRenderer.bindMaterial(mat)
            local node = root_:CreateChild("Cloud" .. i)
            local geom = quad(node, mat)
            draws[i] = { node = node, geom = geom, mat = mat, sent = {} }
            node:SetEnabled(false)
        end
    end
end

-- ---------------------------------------------------------------- per frame

local function setKeys(d)
    if d.boundA ~= iA then d.mat:SetSurfaceTexture("key_a", cuTex[iA]); d.boundA = iA end
    if d.boundB ~= iB then d.mat:SetSurfaceTexture("key_b", cuTex[iB]); d.boundB = iB end
end

local function cityGlow(c, az)
    local f = M.cityUp
    if f and SkyLight.state.lights > 0.001 then return f(c, az) end
    return nil, nil, nil
end

local sunA, sunT, sunF = {}, {}, {}
for i = 1, 6 do sunA[i] = Vector4(0, 0, 0, 0); sunT[i] = Vector4(0, 0, 0, 0); sunF[i] = Vector4(0, 0, 0, 0) end

-- a patch's parameter, written only when it changed since this module last wrote it (its only writer): of the nine,
-- the tile, the light constants and the town's glow (zero by day) mostly hold still
local function pv4(d, name, a, b, c, e)
    local sent = d.sent
    local s = sent[name]
    if s then
        if s[1] == a and s[2] == b and s[3] == c and s[4] == e then return end
        s[1], s[2], s[3], s[4] = a, b, c, e
    else
        sent[name] = { a, b, c, e }
    end
    d.mat:SetShaderParameter(name, sv4(a, b, c, e))
end

--- Once per frame, game time (in slow motion the clouds slow with everything else). SkyRenderer.update calls it after
--- the light (SkyLight.G.sunDir is the key light the keys are baked for).
---@param t number game time (s)
---@param camPos Vector3|nil camera world position (engine): the patches' node follows it so they are never culled
function M.update(t, camPos)
    local c0 = os.clock()
    stats.cuRows, stats.seaRows, stats.dispatches = 0, 0, 0
    local S = SkyLight.state
    local ed = lastU < 0 and 1 or 1 - exp(-min(abs(t - lastU), 0.5) / 1.2)
    lastU = t
    for _, c in ipairs(M.list) do
        local s = small(c)
        c.rag = lerp(c.rag or 0, M.variantCu == "b" and s or 0, ed)
        c.keep = lerp(c.keep == nil and 1 or c.keep, M.variantCu == "c" and 1 - s or 1, ed)
    end
    if not (cuCS_ and seaCS_) then return end
    local K = M.K
    if not baked or t < lastT or t - lastT > K * 0.75 then
        -- all at once: at the start, when the clock has jumped
        local jb = job(t)
        bakeCu(0, jb, 0, 1); bakeSea(0, jb, 0, 1)
        iA, iB, iC = 0, 0, 1
        jobC = job(t + K); p = 0; baked = true; lastT = t
    else
        -- as many rows of the next key as time has passed; when it is whole it becomes the one fading in
        local adv = (t - lastT) / K
        lastT = t
        while adv > 1e-9 do
            local p1 = min(1, p + adv)
            bakeCu(iC, jobC, p, p1); bakeSea(iC, jobC, p, p1)
            adv = adv - (p1 - p); p = p1
            if p >= 1 then
                local free = (iA == iB) and (3 - iB - iC) or iA
                iA = iB; iB = iC; iC = free
                ---@diagnostic disable-next-line: need-check-nil
                jobC = job(jobC.phi + K); p = 0
            end
        end
    end
    -- (while there is only one key, just after a bake of everything, it is shown drifting up to its place)
    local oA = (iA == iB) and p - 1 or p
    local oB = p - 1
    sea.A = seTex[iA]; sea.B = seTex[iB]; sea.f = p; sea.oA = oA; sea.oB = oB

    -- the patches and the sun seen through them
    if root_ and camPos then root_.position = camPos end
    -- (in heavy snow the fair-weather cumulus are lost in the overcast that rolls in over them; Weather is looked up on
    -- first use: the engine's require does not fill package.loaded)
    Weather_ = Weather_ or require("sky.Weather")
    local wx = 1 - (Weather_.kc or 0)
    local Ls = SkyLight.G.sunDir
    local sunAz = atan(Ls[1], -Ls[3])
    local ns = 0
    for _, i in ipairs(order) do
        local c = M.list[i]
        local d = draws[i]
        local az = azAt(c, t)
        local fade = smooth(1.45, 1.2, abs(az)) * wx * (c.keep == nil and 1 or c.keep)
        local ru = M.rise * K / (2 * c.asp)
        local x0, y0, x1, y1 = rect(i - 1)
        -- (not drawn in front of an alpine painting: Clouds.draw returns there; the sun texel below still counts them)
        local on = M.enabled and fade >= 0.002 and not M.behindPhoto
        if d then
            d.node:SetEnabled(on)
            if on then
                setKeys(d)
                pv4(d, "cl_a", az, c.el, c.tw, c.asp)
                pv4(d, "cl_t", x0, y0, x1 - x0, y1 - y0)
                pv4(d, "cl_k", M.ksun, M.ksky, M.kgnd, c.haze + (1 - c.haze) * (0.10 + 0.32 * (c.rag or 0)))
                pv4(d, "cl_f", fade, p, ru * oA, ru * oB)
                pv4(d, "cl_s", S.sunFar[1], S.sunFar[2], S.sunFar[3], M.ktwi)
                local g0, g1, g2 = cityGlow(c, az)
                local k = S.lights * M.night.glow
                if g0 and g1 and g2 then
                    pv4(d, "cl_g0", g0[1] * k, g0[2] * k, g0[3] * k, 0)
                    pv4(d, "cl_g1", g1[1] * k, g1[2] * k, g1[3] * k, 0)
                    pv4(d, "cl_g2", g2[1] * k, g2[2] * k, g2[3] * k, 0)
                else
                    pv4(d, "cl_g0", 0, 0, 0, 0)
                    pv4(d, "cl_g1", 0, 0, 0, 0)
                    pv4(d, "cl_g2", 0, 0, 0, 0)
                end
                pv4(d, "cl_n", S.night, M.night.moon, M.night.thin, 0)
            end
        end
        -- is the sun in its tile?
        local da = abs(az - sunAz)
        if M.enabled and wx > 0.003 and fade >= 0.002 and not (da > c.w + 0.05 and da < 6.2 - c.w) and ns < 6 then
            ns = ns + 1
            sunA[ns] = Vector4(az, c.el, c.tw, c.asp)
            sunT[ns] = Vector4(x0, y0, x1 - x0, y1 - y0)
            sunF[ns] = Vector4(fade, p, ru * oA, ru * oB)
        end
    end
    local cs = sunCS_
    if cs then
        cs:SetTexture("key_a", cuTex[iA]); cs:SetTexture("key_b", cuTex[iB])
        cs:SetShaderParameter("sun_a", sunA); cs:SetShaderParameter("sun_t", sunT); cs:SetShaderParameter("sun_f", sunF)
        cs:SetShaderParameter("sun_s", Vector4(Ls[1], Ls[2], Ls[3], ns))
        if not cs:DispatchThreads(1) then print("[Clouds] sun texel: " .. cs:GetLastError()) end
        stats.dispatches = stats.dispatches + 1
        -- the CPU copy: one read-back in flight at a time
        local rq = sunReq_
        if rq and rq:IsReady() then
            if not rq:HasError() then M.sunVis = rq:GetData():ReadVector4().x end
            sunReq_ = nil
        end
        if not sunReq_ and sunBuf_ then sunReq_ = sunBuf_:RequestReadback() end
    end
    stats.cpuMs = (os.clock() - c0) * 1000
end

--- Bake a whole key now into the key being built (timing tests): which = 'cu', 'sea' or nil (both).
---@param which string|nil
function M.bakeNow(which)
    if not (cuCS_ and seaCS_) then return end
    local jb = job(lastT)
    if which ~= "sea" then bakeCu(iC, jb, 0, 1) end
    if which ~= "cu" then bakeSea(iC, jb, 0, 1) end
    p = 0
end

---@return table
function M.seaKeys() return sea end

---@return Texture2D|nil
function M.sunTexture() return sunTex_ end

--- The cumulus key atlases (debug views): the one fading in, and the one being baked.
---@return Texture2D|nil, Texture2D|nil
function M.atlas() return cuTex[iB], cuTex[iC] end

return M
