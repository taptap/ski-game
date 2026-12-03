-- Weather: a clear sky (晴), the fine snow of a clear day (小雪) or a heavy snowfall (大雪) under a broken overcast.
-- Port of Cold Smoke's src/05b_weather.js L1-L260 (everything but the sound, W.build, which belongs to the audio port,
-- and the sky shader's overcast()/bolt(), which belong to the sky shader).
--
-- The clouds roll in first and the snowfall thickens after them; the wind rises and gusts; under the cloud the light
-- goes flat and the lens opens for it; now and then a break drifts across the sun; lightning flickers inside the cloud
-- once the snow is heavy. Which weather it is comes from the day's clock (a seeded run of spells, seed 40961); the
-- breaks in the cloud, the wind and the lightning run on game time.
--
-- Frame order (as 99_main.js tick + 90_render.js computeGlobals):
--   Clock.advance(dt); SkyShow.updatePlane(t, dt, cam, fwd); Weather.update(dt, t)
--   local G = SkyLight.frame(t, dt); Weather.globals(G, dt)
--
-- Interface:
--   Weather.levels / level / auto        the three levels; the current target; true = the day's own weather (default)
--   Weather.set(id, now) / setAuto(on)   hold a level (now: there at once) / back to the day's weather
--   Weather.sun(v)                       dev: hold the sun out (v < 0.5) or in (v >= 0.5); nil releases
--   Weather.flash(o)                     a lightning strike now ({az, el, dist, bolt, strokes} all optional)
--   Weather.spellAt(clock) / tune / configure(o)    the auto weather's spells and their settings
--   Weather.shown()                      what the corner says: 'clear' | 'light' | 'heavy' | 'aurora'
--   Weather.on(name, fn) / unlisten      listen: 'thunder' -> fn{ delay (s), dist (m), pan (-0.8..0.8), bolt, az, el }
--   Weather.camFwd                       the camera's forward {x, y, z} (the renderer keeps it current; strikes face it)
--   For others to read: k (0 clear or light .. 1 heavy), dust (0 bare sky .. 1 diamond dust), kc (cloud), ks (snowfall),
--   v (1 = the sun in the cloud), wind (1 .. 1.45), windNow {x, y, z} (m/s, the original's App.state.wind), off {x,y,z}
--   (where the wind has carried the air), cloud {x, z} (the overcast's drift), hush, gust, F (flash light), cityOut,
--   veilU (nil or {a, b, c, d, e} vec4s for the snow veil), share (falling-snow count factor), sky {wa..wg} (sky shader
--   vec4s), sunK (the sun let through), ex (the exposure factor), shafts {lampAir, enabled, gain} (for the Shafts port),
--   P (the heavy-snow parameters, eased: sig, D, sky, wind, gust, flakes), fl (the current strike or nil).
--   Weather.reset()                      back to the load-time state (tests)
--
-- TODO(port): W.build (the storm's wind bed and the thunder rolls, 05b_weather.js L262-L316) belongs to the audio port:
-- it reads W.ks / W.hush every frame and plays a roll on each 'thunder' event (after ev.delay seconds).
-- TODO(port): the original patches Vista.drawLights to dim the city lights by 1 - cityOut; the city light materials
-- take W.cityOut as a uniform instead.

local MU = require("core.MathUtil")
local Clock = require("core.Clock")
local SkyLight = require("sky.SkyLight")
local SkyShow = require("sky.SkyShow")

local sin, cos, atan, asin, exp, abs, max, min, floor = math.sin, math.cos, math.atan, math.asin, math.exp, math.abs,
    math.max, math.min, math.floor
local fmod = math.fmod
local lerp, smooth, smoother, clamp, damp = MU.lerp, MU.smooth, MU.smoother, MU.clamp, MU.damp
local hash1, hash2, vnoise1, hypot = MU.hash1, MU.hash2, MU.vnoise1, MU.jshypot

local Sk = SkyLight.state

local W = {
    levels = { { "clear", "晴" }, { "light", "小雪" }, { "heavy", "大雪" } },
    level = "light", k = 0.0, dust = 1.0, kc = 0.0, ks = 0.0, v = 1.0, hold = nil, wind = 1.0, hush = 0.0, gust = 0.0,
    ramp = 7,                                   -- seconds to a level chosen by hand
    off = { 0.0, 0.0, 0.0 }, cloud = { 0.0, 0.0 }, windNow = { 1.2, 0.0, 0.4 }, F = 0.0, fl = nil, flashes = 0,
    flashAt = -1.0, ex = nil, hole = { 0.6, 0.0, 0.0, 0.0 }, cityK = 1, cityOut = 0.0,
    sunK = nil, share = nil, veilU = nil,
    snow = "a",                                 -- Variants 'snow': a = snow showers under a broken sky (default)
    t = 0.0,                                    -- game time of the last update (the original's App.t)
    camFwd = { 0.0, 0.0, -1.0 },
    auto = true,
}

-- the two kinds of heavy snow. sig/D: how thick the falling snow is and how far off it levels out (m); sky: how thick
-- against the sky; hid/out: spells of the sun in and out (s); thin: the share of breaks that only thin the cloud;
-- flash: seconds between flashes; wind (m/s) and its gusts; flakes: how many
local KIND = {
    a = { sig = 0.0021, D = 900, sky = 1.75, hid = { 12, 34 }, out = { 7, 22 }, thin = 0.3, flash = { 18, 44 }, wind = 4.8, gust = 0.38, flakes = 1.0, seed = 77031 },
    b = { sig = 0.0034, D = 760, sky = 2.3, hid = { 24, 58 }, out = { 5, 11 }, thin = 0.55, flash = { 11, 30 }, wind = 7.5, gust = 0.5, flakes = 1.35, seed = 51137 },
}
W.KIND = KIND
local function kind() return KIND[W.snow] and W.snow or "a" end
W.kind = kind
-- (what moves on screen when the kind is changed is eased there over a second or two)
local NUM = { "sig", "D", "sky", "wind", "gust", "flakes" }
W.P = {}
for k, v in pairs(KIND[kind()]) do W.P[k] = v end

-- ---------------------------------------------------------------- the sun's own story under the overcast
-- Long spells behind the cloud, shorter ones out in a break that drifts across it. Precomputed, read off game time. A
-- break is a hole (radius R, soft edge E) whose centre slides past the sun at w rad/s: its edge takes `tr` seconds to
-- cross the disc, and the sun stands clear in it for `out` seconds.
local E = 0.07
local spans = {}
for _, id in ipairs({ "a", "b" }) do
    local P = KIND[id]
    local r = MU.RNG(P.seed)
    local L = {}
    local t = 3.0
    for _ = 1, 160 do
        local hid = lerp(P.hid[1], P.hid[2], r())
        local out = lerp(P.out[1], P.out[2], r())
        local tr = 3.2 + 2.6 * r()
        local deep = r() < P.thin and 0.45 + 0.3 * r() or 1
        L[#L + 1] = { a = t + hid, out = out, tr = tr, deep = deep, y = (r() - 0.5) * 0.05 }
        t = t + (hid + out + 2 * tr)
    end
    spans[id] = { L = L, T = t }
end
W.spans = spans

-- where the break nearest the sun is: offset along the drift (rad), offset across, radius, how clear it is 0..1
local function holeAt(t)
    if W.hold ~= nil then
        if W.hold < 0.5 then return 0, 0, 0.24, 1 end
        return 0.6, 0, 0.24, 0
    end
    local S = spans[kind()]
    local tt = fmod(fmod(t, S.T) + S.T, S.T)
    local L = S.L
    for i = 1, #L do
        local b = L[i]
        local en = b.a + b.out + 2 * b.tr
        if tt < b.a - 9 then break end
        if not (tt > en + 9) then
            local w = 2 * E / b.tr
            local R = E + w * b.out / 2
            local mid = b.a + b.tr + b.out / 2
            return (tt - mid) * w, b.y, R, b.deep * smooth(b.a - 9, b.a - 5, tt) * smooth(en + 9, en + 5, tt)
        end
    end
    return 0.6, 0, 0, 0
end
-- (the break is a tear stretched along the drift, ST times longer than it is wide; the sky draws it the same way)
local ST = 3
local function sunIn(H) return 1 - H[4] * smooth(H[3] + E, H[3] - E, hypot(H[1], H[2] * ST)) end

-- ---------------------------------------------------------------- 自动: the weather as a function of the day's clock
-- The run opens on 小雪 (two and a half to five minutes of it); after that each spell is drawn from the seed: mostly light
-- or heavy, now and then clear, never the same as the one before it.
W.tune = { seed = 40961, ramp = 30, noRepeat = true, p = { clear = 0.12, light = 0.40, heavy = 0.48 },
    dur = { clear = { 90, 180 }, light = { 150, 300 }, heavy = { 60, 150 } } }
local IDS = { "clear", "light", "heavy" }
-- spells laid end to end from times.day: spells[i] for lo <= i < hi; t0 / t1 the start of lo / the end of hi - 1
local cache = { key = "", spells = {}, lo = 0, hi = 0, t0 = 0.0, t1 = 0.0, n = 0 }

local function probs()
    local p = W.tune.p
    local c, l, h = max(0, p.clear or 0), max(0, p.light or 0), max(0, p.heavy or 0)
    if c + l + h <= 0 then c, l, h = 0.12, 0.40, 0.48 end
    local s = c + l + h
    return { clear = c / s, light = l / s, heavy = h / s }
end
local function span(id, u)
    local d = W.tune.dur[id] or W.tune.dur.light
    local lo = max(8, min(d[1], d[2]))
    local hi = max(lo, d[1], d[2])
    return lo + (hi - lo) * u
end
local function roll(i, avoid)
    local seed = MU.u32(W.tune.seed)
    if i == 0 then return { id = "light", dur = span("light", hash2(19, seed)) } end     -- the opening spell: fine snow
    local u, p = hash2(i * 2 + 3, seed), probs()
    local id = u < p.clear and "clear" or (u < p.clear + p.light and "light" or "heavy")
    if W.tune.noRepeat and avoid and id == avoid then
        local rest = {}
        for _, x in ipairs(IDS) do if x ~= avoid then rest[#rest + 1] = x end end
        local w0, w1 = p[rest[1]], p[rest[2]]
        local s = w0 + w1
        if s == 0 then s = 1 end
        id = hash2(i * 2 + 7, seed) < w0 / s and rest[1] or rest[2]   -- the other two, in proportion
    end
    return { id = id, dur = span(id, hash2(i * 2 + 5, seed)) }
end
local function tuneKey()
    local t, p, d = W.tune, W.tune.p, W.tune.dur
    return table.concat({ tostring(MU.u32(t.seed)), t.noRepeat and "1" or "0", tostring(p.clear), tostring(p.light),
        tostring(p.heavy), d.clear[1] .. "," .. d.clear[2], d.light[1] .. "," .. d.light[2],
        d.heavy[1] .. "," .. d.heavy[2] }, "|")
end
-- (the tune as the key was last built from: the key string is only rebuilt when one of these changed, not every frame)
local tuneSeen = { tune = nil }
local function tuneSame()
    local t = W.tune
    local s = tuneSeen
    if s.tune ~= t then return false end
    local p, d = t.p, t.dur
    return s.seed == t.seed and s.noRepeat == t.noRepeat and s.p == p and s.dur == d and s.pc == p.clear
        and s.pl == p.light and s.ph == p.heavy and s.dc == d.clear and s.dl == d.light and s.dh == d.heavy
        and s.dc1 == d.clear[1] and s.dc2 == d.clear[2] and s.dl1 == d.light[1] and s.dl2 == d.light[2]
        and s.dh1 == d.heavy[1] and s.dh2 == d.heavy[2]
end
local function tuneMark()
    local t = W.tune
    local s = tuneSeen
    local p, d = t.p, t.dur
    s.tune, s.seed, s.noRepeat, s.p, s.dur = t, t.seed, t.noRepeat, p, d
    s.pc, s.pl, s.ph, s.dc, s.dl, s.dh = p.clear, p.light, p.heavy, d.clear, d.light, d.heavy
    s.dc1, s.dc2, s.dl1, s.dl2, s.dh1, s.dh2 = d.clear[1], d.clear[2], d.light[1], d.light[2], d.heavy[1], d.heavy[2]
end
-- the spell at x minutes after times.day: id, its length, what is left of it
local function atRel(x)
    local key = cache.key
    if key == "#" or not tuneSame() then
        key = tuneKey()
        tuneMark()
    end
    if key ~= cache.key then cache = { key = key, spells = {}, lo = 0, hi = 0, t0 = 0.0, t1 = 0.0, n = 0 } end
    local sp = cache.spells
    if cache.n == 0 then
        local s = roll(0, nil)
        sp[0] = s; cache.t1 = s.dur; cache.hi = 1; cache.n = 1
    end
    local guard = 0
    while x >= cache.t1 and guard < 100000 do
        guard = guard + 1
        local s = roll(cache.hi, sp[cache.hi - 1].id)
        sp[cache.hi] = s; cache.t1 = cache.t1 + s.dur; cache.hi = cache.hi + 1; cache.n = cache.n + 1
    end
    while x < cache.t0 and guard < 100000 do
        guard = guard + 1
        local s = roll(cache.lo - 1, sp[cache.lo].id)
        sp[cache.lo - 1] = s; cache.t0 = cache.t0 - s.dur; cache.lo = cache.lo - 1; cache.n = cache.n + 1
    end
    local t = cache.t0
    for i = cache.lo, cache.hi - 1 do
        local s = sp[i]
        if x < t + s.dur then return s.id, s.dur, t + s.dur - x end
        t = t + s.dur
    end
    local s = sp[cache.hi - 1]
    return s.id, s.dur, 0
end

--- The auto weather's spell at clock time t (default: now): { id, dur, left } (minutes).
---@param t number|nil
---@return { id: string, dur: number, left: number }
function W.spellAt(t)
    local id, dur, left = atRel((t or Clock.clock) - Clock.times.day)
    return { id = id, dur = dur, left = left }
end

--- Developer settings of the auto weather (seed, ramp, noRepeat, p, dur); returns the tune.
---@param o table|nil
---@return table
function W.configure(o)
    local t = W.tune
    if not o then return t end
    -- (a NaN is refused as in the original (`x === x`, `!(lo >= 5)`); exact tests: this VM's `x == x` is true for a
    -- NaN and `NaN >= 5` too, docs/port/verify-nan.md)
    local isnan = MU.isnan
    if o.seed ~= nil and not isnan(o.seed) then t.seed = MU.u32(o.seed) end
    if o.ramp ~= nil and not isnan(o.ramp) then t.ramp = clamp(o.ramp, 0.5, 120) end
    if o.noRepeat ~= nil then t.noRepeat = not not o.noRepeat end
    if o.p then for _, k in ipairs(IDS) do if o.p[k] ~= nil and not isnan(o.p[k]) then t.p[k] = clamp(o.p[k], 0, 1) end end end
    if o.dur then
        for _, k in ipairs(IDS) do
            local d = o.dur[k]
            if d then
                local lo, hi = d[1], d[2]
                if not (lo and not isnan(lo) and lo >= 5) then lo = t.dur[k][1] end
                if not (hi and not isnan(hi) and hi >= lo) then hi = max(lo, t.dur[k][2]) end
                t.dur[k] = { lo, hi }
            end
        end
    end
    cache.key = "#"
    if W.auto then W.level = W.spellAt(Clock.clock).id end
    return t
end

local primed = false
local function autoStep()
    if not W.auto then return end
    local id = atRel(Clock.clock - Clock.times.day)
    if not primed then
        primed = true
        if id ~= W.level then
            W.level = id; W.k = id == "heavy" and 1 or 0; W.dust = id == "clear" and 0 or 1
        end
        return
    end
    if id ~= W.level then W.level = id end
end

-- [k, dust] of a level
local function mixOf(id)
    if id == "heavy" then return 1, 1 elseif id == "clear" then return 0, 0 end
    return 0, 1
end

--- kc (cloud) leads, ks (snowfall) follows.
function W.mix()
    W.kc = smoother(0, 0.75, W.k); W.ks = smoother(0.2, 1, W.k)
end

--- Back to the day's own weather (on ~= false) or hold the current one.
---@param on boolean|nil
---@return boolean
function W.setAuto(on)
    W.auto = on ~= false
    if W.auto then W.level = W.spellAt(Clock.clock).id end
    return W.auto
end

--- Hold a level ('clear' | 'light' | 'heavy'); now = true puts it there at once, else it eases there over W.ramp s.
---@param id string
---@param now boolean|nil
---@return string
function W.set(id, now)
    local ok = false
    for _, l in ipairs(W.levels) do if l[1] == id then ok = true end end
    if not ok then return W.level end
    W.level = id; W.auto = false
    if now then W.k, W.dust = mixOf(id); W.ex = nil; W.mix() end
    return W.level
end

--- What the corner should say: the picture, not the spell it is heading for. Aurora only once the snow is not hiding it.
---@return string
function W.shown()
    local id = W.k >= 0.45 and "heavy" or ((W.dust < 0.35 and W.k < 0.25) and "clear" or "light")
    if id ~= "heavy" and (Sk.stars or 0) > 0.45 and SkyShow.show() == "aurora" then id = "aurora" end
    return id
end

--- Dev: hold the sun out of the cloud (v < 0.5) or in it (v >= 0.5); nil goes back to the breaks' own timing.
---@param v number|nil
function W.sun(v)
    W.hold = v
    local h = W.hole
    h[1], h[2], h[3], h[4] = holeAt(W.t)
    W.v = sunIn(h); W.ex = nil
end

-- ---------------------------------------------------------------- events

local listeners = {}
--- Listen to a weather event. 'thunder': fn(ev) with ev = { delay = seconds until it is heard, dist (m),
--- pan (-0.8..0.8, from the camera's heading), bolt (a channel was seen), az, el }.
---@param name string
---@param fn fun(ev: table)
---@return fun(ev: table)
function W.on(name, fn)
    local l = listeners[name]
    if not l then l = {}; listeners[name] = l end
    l[#l + 1] = fn
    return fn
end
--- Stop listening.
---@param name string
---@param fn fun(ev: table)
function W.unlisten(name, fn)
    local l = listeners[name]
    if not l then return end
    for i = #l, 1, -1 do if l[i] == fn then table.remove(l, i) end end
end
local function emit(name, ev)
    local l = listeners[name]
    if not l then return end
    for i = 1, #l do l[i](ev) end
end

-- ---------------------------------------------------------------- lightning
-- Two or three return strokes down the same channel within a third of a second, each a blink of a few hundredths of a
-- second with a short glow after it. In the cloud at az/el, `dist` metres off; with a bolt, its channel is seen.
local FC = { 0.70, 0.82, 1.0 }

local function strike(o)
    o = o or {}
    local r = MU.RNG(9001 + 7919 * W.flashes)
    W.flashes = W.flashes + 1
    local f = W.camFwd
    local yaw = atan(f[1], -f[3])
    local fl = { t0 = W.t, st = {} }
    if o.az ~= nil then fl.az = o.az else fl.az = yaw + (r() - 0.5) * 2.0 end
    if o.el ~= nil then fl.el = o.el else fl.el = 0.12 + 0.28 * r() end
    if o.dist ~= nil and o.dist ~= 0 then fl.dist = o.dist
    else
        local r1 = r()
        local r2 = r()
        fl.dist = 900 + 3600 * r1 * r2
    end
    if o.bolt ~= nil then fl.bolt = not not o.bolt else fl.bolt = r() < 0.42 end
    fl.seed = 1 + floor(r() * 997)
    fl.top = atan(1300, fl.dist) * (0.8 + 0.25 * r())          -- the cloud base, seen at that distance
    local n = o.strokes
    if not n or n == 0 then n = 2 + (r() < 0.55 and 1 or 0) end
    local ts = 0.0
    for i = 0, n - 1 do
        local A = i == 0 and 0.8 + 0.2 * r() or 0.45 + 0.55 * r()
        fl.st[#fl.st + 1] = { ts, A }
        ts = ts + (0.05 + 0.09 * r())
    end
    W.fl = fl
    -- the thunder, from where the flash was, by the time the sound has come that far (the original's rig.thunder)
    emit("thunder", { delay = fl.dist / 343, dist = fl.dist, pan = clamp(sin(fl.az - yaw) * 0.8, -0.8, 0.8),
        bolt = fl.bolt, az = fl.az, el = fl.el })
    return fl
end

--- A strike now (the director's flashes; o = { az, el, dist, bolt, strokes }, all optional).
---@param o table|nil
---@return table
function W.flash(o) return strike(o) end

local function flashLight(t)
    local f = W.fl
    if not f then return 0 end
    local a = t - f.t0
    local F = 0.0
    for i = 1, #f.st do
        local s = f.st[i]
        local u = a - s[1]
        if u >= 0 then F = F + s[2] * (exp(-u / 0.034) + 0.16 * exp(-u / 0.18)) end
    end
    if a > 2 or a < 0 then W.fl = nil end
    return F
end

-- the headlamp's beam in the air, and the sun's shafts through a break (the original rewrites Shafts' own fields;
-- here the Shafts port reads them from W.shafts). Base values are 15_shafts.js's defaults.
-- TODO(port): sky/Shafts.lua must take lampAir / enabled / gain from W.shafts (and keep its defaults in step with *0).
W.shafts = { lampAir0 = 0.012, enabled0 = false, gain0 = 1, lampAir = 0.012, enabled = false, gain = 1 }

local Htmp = { 0.0, 0.0, 0.0, 0.0 }

-- toward tgt at an even pace (1 per rp seconds)
local function stepTo(cur, tgt, dt, rp)
    if cur == tgt then return cur end
    if tgt > cur then return min(tgt, cur + dt / rp) end
    return max(tgt, cur - dt / rp)
end

--- Once a frame, after the clock has moved and before SkyLight.frame.
---@param dt number game frame time (s)
---@param t number game time (s)
function W.update(dt, t)
    W.t = t
    local P, KP = W.P, KIND[kind()]
    local kp = 1 - exp(-dt / 1.5)
    for i = 1, #NUM do
        local n = NUM[i]
        P[n] = P[n] + (KP[n] - P[n]) * kp
    end
    -- toward the chosen weather, at an even pace: the cloud leads, the snowfall follows
    local prev = W._ck
    W._ck = Clock.clock
    autoStep()
    local lapse = (Clock.rate ~= nil and Clock.rate > 1) and Clock.rate or 1     -- a day sped up: its weather too
    local km, dm = mixOf(W.level)
    local rp = max(0.05, W.auto and max(min(1.5, W.tune.ramp), W.tune.ramp / lapse) or W.ramp)
    -- a clock wound by hand shows the weather of that hour at once; a clock that runs by itself eases there
    local jumped = primed and prev ~= nil and abs(W._ck - prev) > max(0.05, dt) * 3 * lapse
    if jumped and W.auto then W.k = km; W.dust = dm
    else W.k = stepTo(W.k, km, dt, rp); W.dust = stepTo(W.dust, dm, dt, rp) end
    W.mix()
    -- the break nearest the sun, carried along smoothly
    local H = Htmp
    H[1], H[2], H[3], H[4] = holeAt(t)
    local kh = 1 - exp(-dt / 0.6)
    local ho = W.hole
    for i = 1, 4 do ho[i] = ho[i] + (H[i] - ho[i]) * kh end
    W.v = sunIn(ho)
    -- the wind: a light breeze on a clear day, a gusting wind in heavy snow (it swings a little with the gusts)
    local g = vnoise1(t * 0.21, 3) * 0.65 + vnoise1(t * 0.57, 4) * 0.35
    local ws = lerp(1, P.wind / 1.265 * (1 + P.gust * g), W.ks)
    local ang = 0.3218 + 0.16 * W.ks * vnoise1(t * 0.13, 5)
    W.gust = g
    local wn = W.windNow
    wn[1], wn[2], wn[3] = 1.265 * ws * cos(ang), 0, 1.265 * ws * sin(ang)
    -- where the wind has carried the air (the falling snow rides it), and the cloud, four times as fast up there
    local off = W.off
    for i = 1, 3 do off[i] = off[i] + wn[i] * dt end
    W.cloud[1] = fmod(W.cloud[1] + wn[1] * dt * 4, 60000); W.cloud[2] = fmod(W.cloud[2] + wn[3] * dt * 4, 60000)
    W.wind = 1 + 0.45 * W.ks; W.hush = 0.65 * W.ks
    -- the far city behind the snowfall: by day a grey shape, by night its lights no more than their glow on the cloud
    -- (the city's light materials multiply by 1 - cityOut)
    W.cityOut = W.kc * lerp(0.45, 0.9, Sk.night or 0)
    -- the headlamp's beam stands out in the falling snow; the sun through a break stands in it as shafts
    do
        local sh = W.shafts
        sh.lampAir = sh.lampAir0 * (1 + 3.0 * W.ks)
        local so = W.ks * (1 - W.v) * (1 - (Sk.night or 0))
        if sh.enabled0 then sh.gain = sh.gain0 * (1 + 2 * so)
        else
            sh.enabled = so > 0.01
            sh.gain = so > 0.01 and sh.gain0 * 1.1 * so or sh.gain0
        end
    end
    -- lightning once the snow is heavy: the first soon after it has come, then every half minute or so
    if W.ks > 0.6 then
        if W.flashAt < 0 then W.flashAt = t + 5 + 7 * hash1(W.flashes * 31 + 7)
        elseif t >= W.flashAt and not W.fl then
            strike()
            W.flashAt = t + lerp(KP.flash[1], KP.flash[2], hash1(W.flashes * 131 + 3))
        end
    else
        W.flashAt = -1
    end
    W.F = flashLight(t)
end

-- ---------------------------------------------------------------- the light (Weather.globals)

local function lum(c) return 0.2126 * c[1] + 0.7152 * c[2] + 0.0722 * c[3] end
local OVT = { 0.95, 1.0, 1.07 }
local COOL = { 0.80, 0.92, 1.14 }

local function vec4(a, b, c, d) return { a or 0.0, b or 0.0, c or 0.0, d or 0.0 } end
W.sky = { wa = vec4(), wb = vec4(), wc = vec4(), wd = vec4(), we = vec4(), wf = vec4(), wg = vec4() }
local veil = { a = vec4(), b = vec4(), c = vec4(), d = vec4(), e = vec4() }
local function set4(v, a, b, c, d) v[1], v[2], v[3], v[4] = a, b, c, d end

local sun, top, ov, amb, twi, gnd, fd = { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 1, 0 }

--- After SkyLight.frame: under the cloud the sun is let through less, the sky's light becomes the overcast's, the bright
--- band low on the sun's bearing goes, the snow's bounce follows, the lens opens a little; a flash is light from the
--- whole sky. Overrides G.sunCol / ambSky / ambGnd / twi / overcast / exposure / cloudP[4] / flare / burst / ghosts
--- and fills W.sky (sky shader), W.veilU (snow veil), W.share, W.sunK.
---@param G SkyGlobals
---@param dt number game frame time (s)
function W.globals(G, dt)
    local kc, ks, v, P = W.kc, W.ks, W.v, W.P
    if kc < 1e-4 and W.F < 1e-4 then
        W.ex = nil; W.veilU = nil; W.sunK = 1
        for _, q in pairs(W.sky) do set4(q, 0, 0, 0, 0) end
        return
    end
    local sc, as, tw, e, sf = Sk.sunCol, Sk.ambSky, Sk.twi, Sk.elev, Sk.sunFar
    local night = Sk.night
    local sunT = lerp(1, lerp(0.85, 0.07, v), kc)
    W.sunK = sunT
    for i = 1, 3 do sun[i] = sc[i] * sunT end
    -- the overcast's own light: what falls on its top, let through and spread out, and greyed as cloud greys it
    local se = max(sin(e), 0.03)
    for i = 1, 3 do top[i] = sf[i] * se * 0.9 + as[i] * 1.1 end
    local tl = lum(top)
    for i = 1, 3 do ov[i] = 0.56 * lerp(top[i], tl, 0.75) * OVT[i] end
    -- a night snowstorm is cold blue-grey; the city's sodium glow adds no more than a trace over the skier
    do
        local l = lum(ov)
        for i = 1, 3 do ov[i] = lerp(ov[i], l * COOL[i], 0.7 * night) end
    end
    local cg = Sk.lights * W.cityK
    ov[1] = ov[1] + 0.0014 * cg; ov[2] = ov[2] + 0.0011 * cg; ov[3] = ov[3] + 0.0009 * cg
    for i = 1, 3 do
        amb[i] = lerp(as[i], ov[i] * 0.5, kc); twi[i] = tw[i] * (1 - 0.85 * kc)
    end
    local s = sin(e)
    local up = max(0, s)
    local gf = up * 0.9 + 0.2 * smooth(-0.05, 0.15, s)
    for i = 1, 3 do gnd[i] = 0.5 * (sun[i] * gf + amb[i] * 0.8) end
    -- the eye opens as the light goes flat (less of it at night), over a second or so
    local L0 = lum(sc) * 0.33 + lum(as) * 1.9 + lum(tw) * 0.5
    local L1 = lum(sun) * 0.33 + lum(amb) * 1.9 + lum(twi) * 0.5
    local tgt = (L0 / max(L1, 1e-6)) ^ lerp(0.78, 0.35, night)
    if W.ex == nil then W.ex = tgt else W.ex = damp(W.ex, tgt, 0.85, (dt ~= nil and dt ~= 0) and dt or 1 / 60) end
    local ex = G.exposure * W.ex
    G.exposure = ex
    -- lightning: the slope takes blue-white light from it, less than the sky shows
    local Ef = W.F * lerp(0.13, 0.20, night) / ex
    -- the lens sees no disc while the sun is in; through the falling snow its flare is weaker
    do
        local sv = (1 - 0.4 * kc) * (1 - kc * smooth(0, 0.6, v))
        G.flare = G.flare * sv; G.burst = G.burst * sv; G.ghosts = G.ghosts * sv
    end
    for i = 1, 3 do
        amb[i] = amb[i] + FC[i] * Ef * 0.5; gnd[i] = gnd[i] + FC[i] * Ef * 0.22
    end
    for i = 1, 3 do
        G.sunCol[i] = sun[i]; G.ambSky[i] = amb[i]; G.ambGnd[i] = gnd[i]; G.twi[i] = twi[i]
    end
    G.discK = 260
    G.overcast = kc                                                  -- twi.w: how overcast (skyLut)
    G.cloudP[4] = lerp(SkyLight.R.cloudCover, 0.46, kc)
    -- for the sky shader (overcast(), bolt()) and the veil of falling snow
    local sd = Sk.sunDir
    local saz = atan(sd[1], -sd[3])
    local sel = asin(clamp(sd[2], -1, 1))
    local H, f = W.hole, W.fl
    if f then
        fd[1], fd[2], fd[3] = sin(f.az) * cos(f.el), sin(f.el), -cos(f.az) * cos(f.el)
    else
        fd[1], fd[2], fd[3] = 0, 1, 0
    end
    local bl = (f and f.bolt) and W.F * 7 / ex or 0
    local den = lerp(0.72, 1, v)
    -- (a sky only partly clouded is lit far better than one under a closed deck)
    local wk = lerp(1.9, 1, smoother(0.2, 0.95, kc))
    local K = W.sky
    set4(K.wa, ov[1] * wk, ov[2] * wk, ov[3] * wk, kc)
    set4(K.wb, saz + H[1] / max(cos(sel), 0.2), sel + H[2], H[3], H[4])
    set4(K.wc, sc[1], sc[2], sc[3], E)
    set4(K.wd, fd[1], fd[2], fd[3], Ef)
    if f then set4(K.we, f.az, f.top, f.seed, bl) else set4(K.we, 0, 0, 0, 0) end
    set4(K.wf, 0.050 * cg * kc, 0.036 * cg * kc, 0.024 * cg * kc, W.cityOut)
    set4(K.wg, W.cloud[1] / 1500, W.cloud[2] / 1500, 1.3 * ks, 0)
    if ks < 0.002 then
        W.veilU = nil
    else
        set4(veil.a, P.sig * ks * den, P.D, P.sky * ks * den, ks)
        set4(veil.b, ov[1] * 1.12 + gnd[1] * 0.08, ov[2] * 1.12 + gnd[2] * 0.08, ov[3] * 1.12 + gnd[3] * 0.08, 0)
        set4(veil.c, 0.030 * cg * ks, 0.021 * cg * ks, 0.014 * cg * ks, 0)
        set4(veil.d, fd[1], fd[2], fd[3], Ef * ks)
        set4(veil.e, fmod(fmod(W.off[1], 1024) + 1024, 1024), 0, fmod(fmod(W.off[3], 1024) + 1024, 1024), fmod(W.t, 1024))
        W.veilU = veil
    end
    W.share = ks * (P.flakes / 1.35) * lerp(0.8, 1, v)               -- (the dust port holds the blizzard's count)
end

--- Back to the state the module loads in (tests, tools): the opening 小雪 not yet primed, the day's own weather, no
--- strike, the default tune. Tables keep their identity; listeners stay subscribed.
function W.reset()
    W.level, W.k, W.dust, W.kc, W.ks, W.v, W.hold = "light", 0.0, 1.0, 0.0, 0.0, 1.0, nil
    W.wind, W.hush, W.gust, W.ramp = 1.0, 0.0, 0.0, 7
    local o, c, wn, h = W.off, W.cloud, W.windNow, W.hole
    o[1], o[2], o[3] = 0.0, 0.0, 0.0
    c[1], c[2] = 0.0, 0.0
    wn[1], wn[2], wn[3] = 1.2, 0.0, 0.4
    h[1], h[2], h[3], h[4] = 0.6, 0.0, 0.0, 0.0
    W.F, W.fl, W.flashes, W.flashAt, W.ex, W.cityK, W.cityOut = 0.0, nil, 0, -1.0, nil, 1, 0.0
    W.sunK, W.share, W.veilU = nil, nil, nil
    W.snow, W.t, W.auto, W._ck = "a", 0.0, true, nil
    W.camFwd = { 0.0, 0.0, -1.0 }
    for k, v in pairs(KIND[kind()]) do W.P[k] = v end
    W.tune = { seed = 40961, ramp = 30, noRepeat = true, p = { clear = 0.12, light = 0.40, heavy = 0.48 },
        dur = { clear = { 90, 180 }, light = { 150, 300 }, heavy = { 60, 150 } } }
    cache.key = "#"
    primed = false
    local sh = W.shafts
    sh.lampAir, sh.enabled, sh.gain = sh.lampAir0, sh.enabled0, sh.gain0
    for _, q in pairs(W.sky) do set4(q, 0, 0, 0, 0) end
end

return W
