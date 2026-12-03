-- How much this device is asked to draw, and the governor that holds the frame rate.
-- Port of Cold Smoke src/00c_quality.js (levels, first guess, learned level) and of 99_main.js fit / govern / govAct /
-- App.applyQuality (Variants 'qtier' b and 'govjs' b: the defaults players get).
--
-- Three levels. 高 (0) is the game as designed and the level of every computer and every strong phone. A weaker phone
-- starts lower, and any device that cannot hold its frame rate steps down by itself: first fewer of the small things
-- that fly about (light load), then the picture drawn a little smaller (render scale, down to the level's floor), then
-- a level down. After a long calm minute it may step back up, once a visit. What a level changes is chosen to be hard
-- to see (docs/port/05-render-post-particles.md 2.9 / 3.7, docs/port/verify-quality.md).
--
-- Use (scripts/main.lua, lines marked "-- QUALITY"):
--   Quality.decide()        in Start(), right after the scene exists and before the modules are built (phone pools)
--   Quality.start()         at the end of Start(): the level into every module, the render scale
--   Quality.frame(raw)      first thing in HandleUpdate (raw = the unclamped TimeStep): the governor
--   Quality.frameEnd()      last thing in HandleUpdate: how long this frame's Lua took (govjs b)
-- Read by others:
--   Quality.k(name)         the level's number for name (x the light-load share for grain / wind / dust / glitter)
--   Quality.select(pick)    'auto' | 0 | 1 | 2 from 设置 (ui/App.lua keeps the pick in ui/Store 'quality')
--   Quality.tier / pick / L / lite / scale / why
--   Quality.on(fn)          fn(tier, from) on every change of level ('pick' | 'gov')
-- Command line (tests): -quality=0|1|2 forces a level, -gov=0 turns the governor off, -rscale=<0.3..1> holds a render
-- scale (governor off).

local Q = {}

Q.LEVELS = {
    [0] = { name = "高", maxDpr = 2, maxPx = 3.4e6, floor = 0.75, shadow = 2048, blur = true, dust = 1, glitter = 1,
        far = 460, bloom = 6, grain = 1, wind = 1, shLv = 2, patch = 0, tsh = 0, tmip = 1 },
    [1] = { name = "均衡", maxDpr = 1.25, maxPx = 1.2e6, floor = 0.75, shadow = 1536, blur = true, dust = 0.75,
        glitter = 0.7, far = 460, bloom = 6, grain = 0.75, wind = 1, shLv = 2, patch = 1, tsh = 0, tmip = 2 },
    [2] = { name = "流畅", maxDpr = 1, maxPx = 0.7e6, floor = 0.6, shadow = 1024, blur = false, dust = 0.5,
        glitter = 0.45, far = 380, bloom = 5, grain = 0.5, wind = 0.5, shLv = 1, patch = 1, tsh = 1, tmip = 2 },
}
-- light load, the governor's first move inside a level (Q.lite 0..2)
local LITE = { [0] = 1, 0.8, 0.62 }
local LITEK = { grain = true, wind = true, dust = true, glitter = true }
local PL_MAX_DPR = 2          -- the original's platform cap (COLD_SMOKE.maxDpr || 2)
local KEY_PICK, KEY_AUTO = "quality", "qualityAuto"   -- ui/Store keys (the original's cs.q.pick / cs.q.auto)

Q.pick = "auto"
Q.tier = 0
Q.guess = 0
Q.gpu = ""
Q.why = ""
Q.L = Q.LEVELS[0]
Q.lite = 0
Q.downs, Q.ups = 0, 0
Q.scale = 1.0                 -- the original's Render.scale (0.6..1), the governor's render scale
Q.phone = false
Q.renderW, Q.renderH = 0, 0   -- the size the scene is drawn at (physical pixels), after fit()
Q.forced = nil
local subs = {}

local function opt(name)
    local m = package.loaded[name]
    if m ~= nil then return type(m) == "table" and m or nil end
    local ok, r = pcall(require, name)
    if ok and type(r) == "table" then return r end
    return nil
end
local function clamp(x, a, b) return x < a and a or (x > b and b or x) end
local function validTier(v) return v == 0 or v == 1 or v == 2 end

local function store() return opt("ui.Store") end
local function storeGet(k)
    local S = store()
    if not S then return nil end
    local ok, v = pcall(S.get, k, nil)
    return ok and v or nil
end
local function storePut(k, v)
    local S = store()
    if not S then return end
    pcall(S.set, k, v)
    pcall(S.flush, true)
end

--- The level's number for name, times the light-load share for the small things that fly about.
---@param name string
---@return number
function Q.k(name)
    local v = Q.L[name]
    if type(v) ~= "number" then return v and 1 or 0 end
    if LITEK[name] then return v * LITE[Q.lite] end
    return v
end

--- The governor's lowest render scale for this level (流畅 0.7 since Variants 'qtier' b).
---@return number
function Q.floor()
    if Q.tier == 2 then return 0.7 end
    return Q.LEVELS[Q.tier].floor
end

---@param n integer
---@return boolean changed
function Q.setLite(n)
    n = clamp(math.floor(n), 0, 2)
    if n == Q.lite then return false end
    Q.lite = n
    return true
end

-- ---------------------------------------------------------------- first guess (00c_quality.js classify / decide)

--- The original's sorting of a GPU name into a first level. Only phones are guessed down.
---@param name string
---@param phone boolean
---@return integer tier, string why
function Q.classify(name, phone)
    if not phone then return 0, "computer" end
    local s = string.lower(name or "")
    local n = tonumber(s:match("adreno[^0-9]*(%d%d%d)"))
    if n then
        if n >= 800 or (n >= 725 and n < 800) or (n >= 650 and n < 700) then return 0, "adreno " .. n end
        if n >= 616 then return 1, "adreno " .. n end
        return 2, "adreno " .. n
    end
    if s:find("immortalis") or s:match("mali%-g7[1-9]0") or s:match("mali%-g9%d%d") then return 0, "mali high" end
    for _, m in ipairs({ "78", "77", "68", "610", "615", "620", "625" }) do
        if s:find("mali-g" .. m, 1, true) then return 1, "mali mid" end
    end
    if s:find("mali") or s:find("powervr") or s:find("img ") or s:find("ge8") or s:find("bxm") then
        return 2, "mali/powervr low"
    end
    if s:match("xclipse 9%d%d") then return 0, "xclipse" end
    if s:find("maleoon") or s:find("xclipse") then return 1, "mid" end
    if s:find("apple") then return 0, "apple" end
    return 1, "unknown phone"
end

local function argValue(name)
    if not GetArguments then return nil end
    local pre = "-" .. name .. "="
    for _, a in ipairs(GetArguments()) do
        if a:sub(1, #pre) == pre then return a:sub(#pre + 1) end
    end
    return nil
end

local function memGiB()
    local ok, b = pcall(GetTotalMemory)
    if not ok or not b or b <= 0 then return nil end
    return b / (1024 * 1024 * 1024)
end

local decided = false
local Gov       -- (below)

--- Before anything is built: the pick, the level an automatic device settled at, or the first guess. Also the
--- phone-only pool sizes that must be set before their modules are built (fx/Wind, fx/Grains).
---@return integer tier
function Q.decide()
    decided = true
    local plat = GetPlatform and GetPlatform() or ""
    local phone = plat == "Android" or plat == "iOS" or plat == "HarmonyOS"
    Q.phone = phone
    -- (no GPU name reaches Lua here: an iPhone / iPad GPU is Apple's own, any other phone is 'unknown phone')
    -- TODO(port): an Android GPU name (bgfx caps vendor / device id) would let classify() guess Adreno / Mali tiers
    Q.gpu = (plat == "iOS") and "apple" or ""
    local g, why = Q.classify(Q.gpu, phone)
    local mem = memGiB()
    local cpus = GetNumLogicalCPUs and GetNumLogicalCPUs() or 8
    -- (navigator.deviceMemory is a power of two rounded down: <= 3 there is under 4 GiB here)
    if phone and ((mem and mem < 4) or (cpus and cpus > 0 and cpus <= 4)) then
        g = math.max(g, 1)
        why = why .. ", small memory/cpu"
    end
    Q.guess = g
    local p = storeGet(KEY_PICK)
    Q.pick = validTier(p) and math.floor(p) or "auto"
    local a = storeGet(KEY_AUTO)
    local learned = validTier(a) and math.floor(a) or nil
    local f = tonumber(argValue("quality") or "")
    Q.forced = (f and validTier(f)) and math.floor(f) or nil
    if Q.forced then
        Q.tier, Q.why = Q.forced, "command line"
    elseif Q.pick ~= "auto" then
        Q.tier, Q.why = Q.pick, "picked"
    elseif learned then
        Q.tier, Q.why = learned, "remembered"
    else
        Q.tier, Q.why = g, why
    end
    Q.L = Q.LEVELS[Q.tier]
    Gov.on = argValue("gov") ~= "0"
    local rs = tonumber(argValue("rscale") or "")
    if rs then
        Q.scale = clamp(rs, 0.3, 1)
        Gov.on = false
    end
    -- the pools a phone (or a small memory) gets smaller, before their modules are built
    if phone then
        local W = opt("fx.Wind")
        if W then W.phone = true end
    end
    if phone or (mem and mem < 4) then
        local Gr = opt("fx.Grains")
        if Gr then Gr.NC = 20480 end
    end
    -- the engine's shadow map before the first frame (the original's Render.shadowRes on first apply)
    if renderer then renderer.shadowMapSize = Q.L.shadow end
    print(string.format("[Quality] level %d (%s), pick %s, platform %s, phone %s, memory %s GiB, cpus %s", Q.tier,
        Q.why, tostring(Q.pick), plat, tostring(phone), mem and string.format("%.1f", mem) or "?", tostring(cpus)))
    return Q.tier
end

function Q.auto() return Q.pick == "auto" and not Q.forced end

-- ---------------------------------------------------------------- the render scale (99_main.js fit)

local lastW, lastH, lastDpr, lastShort = -1, -1, -1, -1

--- The size the main scene is drawn at: min(dpr, maxDpr) x scale CSS pixels, capped at the level's maxPx. The engine
--- draws viewport 0 at that short side and stretches it to the window; the UI stays at full resolution.
function Q.fit()
    if not (graphics and renderer) then return end
    local w, h = graphics:GetWidth(), graphics:GetHeight()
    if w <= 0 or h <= 0 then return end
    local dpr = (graphics.GetDPR and graphics:GetDPR()) or 1
    if not dpr or dpr <= 0 then dpr = 1 end
    lastW, lastH, lastDpr = w, h, dpr
    local cw, ch = w / dpr, h / dpr
    local k = math.min(dpr, PL_MAX_DPR, Q.L.maxDpr) * Q.scale
    local px = cw * ch * k * k
    if px > Q.L.maxPx then k = k * math.sqrt(Q.L.maxPx / px) end
    local short = math.min(w, h)
    local want = math.max(64, math.floor(math.min(cw, ch) * k + 0.5))
    local px0 = (want >= short) and 0 or want      -- (0: native, the engine never supersamples)
    if px0 ~= lastShort then
        renderer:SetMaxRenderShortSide(px0)
        lastShort = px0
    end
    if px0 > 0 then
        local s = px0 / short
        Q.renderW, Q.renderH = math.max(1, math.floor(w * s + 0.5)), math.max(1, math.floor(h * s + 0.5))
    else
        Q.renderW, Q.renderH = w, h
    end
end

-- ---------------------------------------------------------------- the level into the modules (App.applyQuality)

local function tierName(t) return (t == 0 and "high") or (t == 1 and "balanced") or "smooth" end

--- Push the current level (and light load) into every module that owns one of its knobs.
function Q.apply()
    local L = Q.L
    local Air = opt("fx.Air")
    if Air and Air.setQuality then Air.setQuality(Q.k("dust")) end
    local Wind = opt("fx.Wind")
    if Wind and Wind.setQuality then Wind.setQuality(Q.k("wind")) end
    local Spray = package.loaded["fx.Spray"]
    if type(Spray) == "table" and Spray.quality then
        Spray.quality.grain = Q.k("grain")
        Spray.quality.glitter = Q.k("glitter")
    end
    local PostFx = package.loaded["fx.PostFx"]
    if type(PostFx) == "table" and PostFx.setQuality then PostFx.setQuality(L.blur and tierName(Q.tier) or "smooth") end
    local Forest = package.loaded["trees.Forest"]
    if type(Forest) == "table" then Forest.far = L.far end
    local SnowLook = package.loaded["terrain.SnowLook"]
    if type(SnowLook) == "table" then
        SnowLook.tsh = Q.k("tsh")
        SnowLook.tier = Q.tier
    end
    local Tracks = package.loaded["terrain.Tracks"]
    if type(Tracks) == "table" then Tracks.mipEvery = math.floor(Q.k("tmip")) end
    -- TODO(port): 'bloom' 6 / 6 / 5 is not mapped: the engine's UE bloom has fixed levels (zeroing the widest tint
    -- would only change the look, not the cost), so every level keeps six
    -- shadows: the engine's map and the game's own sun depth map (render/SunDepth.lua, when there is one)
    if renderer and renderer.shadowMapSize ~= L.shadow then renderer.shadowMapSize = L.shadow end
    local SunDepth = package.loaded["render.SunDepth"]
    if type(SunDepth) == "table" and SunDepth.setSize then pcall(SunDepth.setSize, L.shadow) end
    Q.fit()
    Q.applyScale()
end

--- What follows the render scale and the window: the half-density patch under 600 drawn rows (04_terrain.js), the
--- spray's one-noise rim on a small touch screen or a picture drawn under 0.75 (10_spray.js P.grainy).
function Q.applyScale()
    local Terrain = package.loaded["terrain.Terrain"]
    if type(Terrain) == "table" and Terrain.setQuality then
        Terrain.setQuality(math.floor(Q.k("shLv")), Q.k("patch") > 0 or (Q.renderH > 0 and Q.renderH < 600))
    end
    local Spray = package.loaded["fx.Spray"]
    if type(Spray) == "table" and Spray.quality then
        local touchSmall = false
        if Q.phone and graphics then
            local dpr = graphics:GetDPR() or 1
            touchSmall = math.min(graphics:GetWidth(), graphics:GetHeight()) / math.max(dpr, 1e-3) < 600
        end
        Spray.grainy = not touchSmall and not (Q.scale < 0.75)
    end
end

---@param t integer
---@param from string 'pick' | 'gov'
---@return boolean changed
local function set(t, from)
    t = clamp(math.floor(t), 0, 2)
    if t == Q.tier then return false end
    Q.tier = t
    Q.L = Q.LEVELS[t]
    for _, f in ipairs(subs) do
        local ok, err = pcall(f, t, from)
        if not ok then print("[Quality] listener: " .. tostring(err)) end
    end
    return true
end

--- The governor: this device cannot hold its frame rate even drawn smaller (+1), or has had room to spare (-1).
---@param d integer
---@return boolean
function Q.step(d)
    if not Q.auto() then return false end
    if not set(Q.tier + (d > 0 and 1 or -1), "gov") then return false end
    if d > 0 then Q.downs = Q.downs + 1 else Q.ups = Q.ups + 1 end
    storePut(KEY_AUTO, Q.tier)
    return true
end

--- 设置: 'auto' | 0 | 1 | 2. Returns the pick in force.
---@param next any
---@return any
function Q.select(next)
    if next ~= "auto" and not validTier(next) then return Q.pick end
    if validTier(next) then next = math.floor(next) end
    if Q.pick == next and decided then return Q.pick end
    Q.pick = next
    local t
    if next ~= "auto" then
        t = next
    else
        local a = storeGet(KEY_AUTO)
        t = validTier(a) and math.floor(a) or Q.guess
    end
    if Q.forced then t = Q.forced end
    -- (a pick starts the governor over: full size, no light load, as 99_main.js Quality.on(... 'pick'))
    Q.scale = Gov.held or 1.0
    Gov.reset()
    Q.lite = 0
    set(t, "pick")
    Q.apply()
    return Q.pick
end

function Q.cycle()
    local order = { "auto", 0, 1, 2 }
    local i = 1
    for k, v in ipairs(order) do if v == Q.pick then i = k end end
    return Q.select(order[i % #order + 1])
end

function Q.label()
    if Q.pick == "auto" then return "画质 自动" end
    return "画质 " .. Q.LEVELS[Q.pick].name
end

---@param fn fun(tier: integer, from: string)
function Q.on(fn) subs[#subs + 1] = fn end

-- ---------------------------------------------------------------- the governor (99_main.js govern / govAct)

Gov = { on = true, probe = nil, fixed = false, acc = 0.0, n = 0, slow = 0, fast = 0, last = 0.0, now = 0.0,
    calm = 0, js = 0.0, ownT = 0.0, ownN = 0, own = 0, warm = 0.0, held = nil, t0 = 0, stepS = 0.0,
    log = {} }
Q.gov = Gov

function Gov.reset()
    Gov.slow, Gov.fast, Gov.calm = 0, 0, 0
    Gov.fixed, Gov.probe = false, nil
    Q.downs = 0
end

-- wall-clock milliseconds (Time::GetSystemTime is static: called on the class)
local sysMs = function() return math.floor(os.clock() * 1000) end
if Time and Time.GetSystemTime and pcall(Time.GetSystemTime, Time) then
    sysMs = function() return Time:GetSystemTime() end
end

local function note(what, w)
    local s = string.format("[Quality] %.1f s: %s (frame %.1f ms, level %d, lite %d, scale %.2f, short side %d)",
        Gov.now, what, (w or 0) * 1000, Q.tier, Q.lite, Q.scale, lastShort)
    print(s)
    local lg = Gov.log
    lg[#lg + 1] = s
    if #lg > 40 then table.remove(lg, 1) end
end

-- what the governor does once two seconds running were slow (Variants 'qtier' b): light load, then the picture a
-- little smaller (each step checked: not 5 % quicker within a second -> taken back and held), then a level down; and
-- back the other way after room to spare
local function govAct(w, verySlow, fast, now)
    if Gov.probe and now - Gov.probe.t > 0.9 then
        local p = Gov.probe
        Gov.probe = nil
        if w > p.w * 0.95 and Gov.slow > 0 then
            Gov.fixed = true
            Q.scale = p.from
            Q.fit(); Q.applyScale()
            Gov.slow = 2
            note("smaller picture did not help: back", w)
        end
    end
    local floor = Q.floor()
    if Gov.slow >= 2 then
        Gov.slow, Gov.fast, Gov.calm = 0, 0, 0
        Gov.last = now
        if Q.auto() and Q.setLite(Q.lite + 1) then
            Q.apply()
            note("light load", w)
            return
        end
        if Q.scale > floor and not Gov.fixed then
            Gov.probe = { t = now, w = w, from = Q.scale }
            Q.scale = math.max(floor, Q.scale * (verySlow and 0.8 or 0.9))
            Q.downs = Q.downs + 1
            Q.fit(); Q.applyScale()
            note("smaller picture", w)
            return
        end
        if Q.step(1) then
            Q.scale = 1.0
            Q.downs = 0
            Gov.fixed, Gov.probe = false, nil
            Q.setLite(0)
            Q.apply()
            note("level down", w)
        end
        return
    end
    if Gov.fast >= 12 and now - Gov.last > 20 then
        if Q.scale < 1 and Q.downs < 5 then
            Q.scale = math.min(1, Q.scale * 1.08)
            Gov.fast = 0
            Gov.last = now
            Q.fit(); Q.applyScale()
            note("larger picture", w)
            return
        end
        if Q.lite > 0 and Q.setLite(Q.lite - 1) then
            Gov.fast = 0
            Gov.last = now
            Q.apply()
            note("light load eased", w)
            return
        end
    end
    if fast and Q.scale >= 1 and Q.lite == 0 then Gov.calm = Gov.calm + 1 else Gov.calm = 0 end
    if Gov.calm >= 60 and Q.ups < 1 and Q.tier > 0 and now - Gov.last > 60 and Q.step(-1) then
        Gov.calm, Gov.fast = 0, 0
        Gov.fixed = false
        Gov.last = now
        Q.apply()
        note("level up", w)
    end
end

--- Every frame, first thing (raw: the engine's unclamped frame time, s). Window changes refit the render scale.
---@param raw number
function Q.frame(raw)
    Gov.t0 = sysMs()
    if graphics then
        local w, h = graphics:GetWidth(), graphics:GetHeight()
        if w ~= lastW or h ~= lastH or graphics:GetDPR() ~= lastDpr then
            Q.fit(); Q.applyScale()
        end
    end
    local js = Gov.js
    Gov.js = Gov.stepS
    if not Gov.on or raw > 1 or raw <= 0 then return end
    -- (a photo being framed: the world stands still and the governor waits, as the original's photoFrame)
    local Photo = package.loaded["modes.Photo"]
    if type(Photo) == "table" and Photo.on then return end
    Gov.now = Gov.now + raw
    -- the first seconds are still compiling and warming up
    Gov.warm = Gov.warm + raw
    if Gov.warm < 3 then return end
    -- a frame that waited on Lua's own work (more than half the wait, and most of a 60th of a second) says nothing
    -- about the GPU, and a smaller picture would not help it: left out of the average (Variants 'govjs' b)
    if js > math.max(0.5 * raw, 0.0135) then
        Gov.ownT = Gov.ownT + raw
        Gov.ownN = Gov.ownN + 1
    end
    Gov.acc = Gov.acc + raw
    Gov.n = Gov.n + 1
    if Gov.acc < 1 then return end
    local n = Gov.n - Gov.ownN
    local own = Gov.ownN > n
    local avg = n > 0 and (Gov.acc - Gov.ownT) / n or 0
    Gov.acc, Gov.ownT, Gov.n, Gov.ownN = 0.0, 0.0, 0, 0
    Gov.own = own and Gov.own + 1 or 0
    Gov.avg = avg
    if own then
        Gov.slow, Gov.fast, Gov.calm = 0, 0, 0
        return
    end
    if avg > 1 / 50 then
        Gov.slow = Gov.slow + 1; Gov.fast = 0
    elseif avg < 1 / 57 then
        Gov.fast = Gov.fast + 1; Gov.slow = 0
    else
        Gov.slow, Gov.fast = 0, 0
    end
    govAct(avg, avg > 1 / 36, avg < 1 / 57, Gov.now)
end

--- Every frame, last thing: how long this frame's Lua work took (read by the next frame's governor).
function Q.frameEnd()
    Gov.stepS = (sysMs() - Gov.t0) / 1000
end

--- At the end of Start(): the level into every module (they exist now), the render scale.
function Q.start()
    if not decided then Q.decide() end
    if Q.scale ~= 1.0 then Gov.held = Q.scale end
    Q.apply()
end

return Q
