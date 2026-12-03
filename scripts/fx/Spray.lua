-- Spray: thrown snow, the curtain off the ski edges and the grains inside it (port of Cold Smoke src/10_spray.js).
--
-- Two populations, both stateless on the GPU (a launch record each; the shaders integrate drag + gravity in closed form):
--   puffs  - soft volumes. Their optical depth is accumulated (order-independent) from the sun into a 512^2 map and from
--            the camera into a half-resolution buffer; one full-screen pass lights that buffer as a participating medium.
--   grains - single crystals and crumbs: shutter-streaked capsules, lens blur, a glint now and then.
--
-- Published for the other modules (post / lens / terrain):
--   Spray.textures() -> { acc = Texture2D, sunTau = Texture2D, accSize = {w, h} }   (see docs/port/verify-fx.md, Spray)
--     acc:    half-res RGBA16F, x = tau, y = tau*w*vis, z = tau*w*zf, w = tau*w (the original Spray.accTex / Post.occTex);
--             zf = near-face depth - u_dof.x, in [-4.5, 8]; clamp reads to +-30000. Sun occlusion = exp(-0.9 * tau).
--     sunTau: 512^2 RGBA16F (tau, tau*z, tau*z^2, tau) seen from the sun (the original Spray.sunTex).
--   Spray.bindSunTau(material) -> gives a material the sun map ("spray_sun"), the window u_sprayT (Globals) and the
--     sun-space rows u_spraySunX/Y/Z every frame, for SL.sprayTau (assets/Shaders/BLGL/Spray/SpraySunTau.shaderinc).
--
-- Frame order (what main.lua calls; see docs/port/verify-fx.md, Spray, "Spray integration"):
--   Spray.init(scene, camera, G)          once, after Globals / CameraOut / Terrain / Tracks / Trees / Fauna / the
--                                         figure exist (binds the terrain's sprayTau, sets the neighbours' hooks)
--   G.onStep chained by Spray.init        every physics sub-step: Spray.onStep(S, H, t)
--   Spray.events(G.events, dt)            once a frame, before G.clearEvents: board hands, land / pole / brush / crash
--   Spray.frame(gameT, dt)                once a frame after the events, before PostFx.update and Globals.push
--   Spray.reset()                         new mountain / back to the top (Spray.clear in the original)
--
-- Coordinates: Lua and the shaders keep the original frame (right-handed, downhill -z); only clip positions are
-- converted (engine = (x, y, -z)). Records are relative to each ring's anchor (fx/SprayRing.lua).

local MU = require("core.MathUtil")
local Globals = require("render.Globals")
local SprayRing = require("fx.SprayRing")
local SprayMesh = require("fx.SprayMesh")
local SprayPasses = require("fx.SprayPasses")

local floor, abs, sqrt, exp, min, max = math.floor, math.abs, math.sqrt, math.exp, math.min, math.max
local lerp, smooth, damp, sat = MU.lerp, MU.smooth, MU.damp, MU.sat

local P = {
    NP = 12288, NG = 16384, gain = 1, reach = 1.0, clots = 0.22, lens = 1.3, bump = 1.0, tear = 1.0, speck = 1.0,
    keyhole = 1.0, nearBlur = 0.75, shutter = true, streakMax = 0.06, crumb = 1.0, grainShutter = 4.0, face = 0,
    grainy = true, shadows = true, enabled = true, moonMix = 0, night = nil, nt = 0,
    stats = { puffs = 0, grains = 0, plume = 0, live = 0, liveG = 0, uploadMs = 0, emitMs = 0 },
    fogMul = 1, plume = 1,
    -- how dark the thrown snow is from the sun's side (its shadow on the slope and the shaded face of the curtain)
    shadowK = 2,
    -- the floating origin's shadow box (90_render.js: shadowRange 62 m, 2048 texels) and the spray map window
    shadowRange = 62, shadowRes = 2048, sprayRange = 40, sprayRes = 512,
}
P.rnd = MU.RNG(977)
local gRnd = MU.RNG(4243)   -- only which grains a lower Quality level leaves out

-- Variants (05 D4: defaults only): spray 'a' (P.oldK = 1), curtain 'c', nspray 'a'
function P.oldK() return 1 end
--- height (k) and how long the fine part hangs (l), from how soft the snow is (0 packed .. 1 deep powder): curtain 'c'
function P.curtainK(powder)
    local s = smooth(0.25, 0.9, powder)
    return { lerp(0.62, 1.12, s), lerp(0.62, 1.4, s) }
end
--- Quality levels (00c_quality.js Quality.k): set P.quality.grain / glitter from the game's quality tier.
P.quality = { grain = 1, glitter = 1 }

-- Other modules that add to thrown snow (grains, clumps, tracks, wind) hear every emission here, synchronously.
-- e = { kind = 'carve'|'skid'|'powder'|'land'|'sift'|'fall'|'pole', t, p = {x,y,z}, v = {x,y,z}, spread, rate, powder,
--       r = {x, z} right axis, f = {x, z} forward axis }   (world, original frame). A listener that errors is skipped.
P.onEmit = {}
function P.emit(kind, t, p, v, spread, rate, powder, r, f)
    if #P.onEmit == 0 then return end
    local e = { kind = kind, t = t, p = p, v = v, spread = spread, rate = rate, powder = powder, r = r, f = f }
    for i = 1, #P.onEmit do
        local ok, err = pcall(P.onEmit[i], e)
        if not ok then print("[Spray] onEmit listener failed: " .. tostring(err)) end
    end
end

-- ---------------------------------------------------------------- records

---@type table|nil
local puffs, grains = nil, nil
-- JS `x || d` (0, nil -> d)
local function OR(x, d) if x == nil or x == 0 then return d end return x end

--- Launch record of one puff (10_spray.js P.puff). p, v: world (original frame). f: 0 a heavy clot .. 1 smoke.
function P.puff(t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake, vsO, LO, gK)
    local rnd = P.rnd
    local u = rnd()
    local ra = rnd()
    local rb = rnd()
    return P.puffWith(u, ra, rb, t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake, vsO, LO, gK)
end

--- The three draws P.puff takes from the spray's RNG, taken now (in the stream's order) for a puff made later with
--- P.puffWith (fx/Grains' clumps thrown into the future: their arcs are worked out frames later).
---@return number, number, number
function P.puffDraw()
    local rnd = P.rnd
    local u = rnd()
    local ra = rnd()
    return u, ra, rnd()
end

--- P.puff with its draws given (u, ra, rb: P.puffDraw): the same record.
function P.puffWith(u, ra, rb, t0, px, py, pz, vx, vy, vz, f, r0, dens, stretch, lifeK, brake, vsO, LO, gK)
    local life = lerp(0.8, 3.3, f) * (0.75 + 0.5 * ra) * OR(lifeK, 1)
    local growth = lerp(0.07, 0.30, f) * (0.7 + 0.6 * rb) * OR(gK, 1)
    P.stats.puffs = P.stats.puffs + 1
    if not puffs then return end
    local a = puffs.anchor
    puffs:put(Vector4(px - a[1], py - a[2], pz - a[3], t0), Vector4(vx, vy, vz, u),
        Vector4(OR(LO, lerp(OR(brake, 1.0), 6.0, (1 - f) ^ 2.5)), OR(vsO, 0.28 + 6.9 * (1 - f) ^ 2.6), life, r0),
        Vector4(growth, dens, f, stretch), t0, life)
end

--- A breath in cold air (10_spray.js P.breath): a little vapour that swells, rises and is gone within a second.
function P.breath(t0, p, v, dens)
    local rnd = P.rnd
    local u = rnd()
    local life = 0.8 + 0.3 * rnd()
    local growth = 0.16 + 0.04 * rnd()
    P.stats.puffs = P.stats.puffs + 1
    if not puffs then return end
    local a = puffs.anchor
    puffs:put(Vector4(p[1] - a[1], p[2] - a[2], p[3] - a[3], t0), Vector4(v[1], v[2], v[3], u),
        Vector4(0.30, -0.25, life, 0.06), Vector4(growth, dens, 0.6, 1), t0, life)
end

--- One crystal or crumb (10_spray.js P.grain). f: 0 a crumb (flies an arc) .. 1 a flake (rides the sheet's air).
function P.grain(t0, px, py, pz, vx, vy, vz, f, power, lifeK, brake)
    local qg = P.quality.grain
    if qg < 1 then
        if gRnd() > qg then return end
        power = power * min(1.6, 1 / sqrt(qg))
    end
    local rnd = P.rnd
    local u = rnd()
    local life = lerp(0.9, 4.2, f) * (0.7 + 0.6 * rnd()) * OR(lifeK, 1)
    P.stats.grains = P.stats.grains + 1
    if not grains then return end
    local a = grains.anchor
    grains:put(Vector4(px - a[1], py - a[2], pz - a[3], t0), Vector4(vx, vy, vz, u),
        Vector4(lerp(OR(brake, 1.2), 8.0, (1 - f) * (1 - f)), 0.45 + 8.5 * (1 - f) ^ 2.2, life, power), nil, t0, life)
end

require("fx.SprayEmit")(P)

-- ---------------------------------------------------------------- rendering

local R = {
    scene = nil, camera = nil, node = nil,
    mats = {},                 -- puffSun, puffAcc, comp, grain
    meshes = {},
    acc = nil, accName = nil, sun = nil, sunName = nil, accW = 0, accH = 0,
    snapP = nil,               -- the shadow grid's carried phase (90_render.js R.snapP)
    sunRows = { { 0, 0, 0, 0 }, { 0, 0, 0, 0 }, { 0, 0, 0, 0 } },
    sprayT = { 1, 0, 0, 0 },
    bound = {},                -- extra materials that read the sun map (terrain)
    sunTmp = { 0.0, 0.0, 0.0 },
    spans = {},
}
P.R = R

local CameraOut, Terrain, Course
local function opt(name) local ok, m = pcall(require, name); return ok and m or nil end

local function newMat(shader, pass, order)
    local m = Material:new()
    assert(m:SetSurfaceShader(shader), "Spray: cannot load " .. shader)
    if pass then
        local ok, err = SprayPasses.retarget(m, pass)
        assert(ok, "Spray: retarget " .. shader .. ": " .. tostring(err))
    end
    if order then m.renderOrder = order end
    Globals.register(m)
    return m
end

local function addModel(name, mesh, mat)
    local n = R.node:CreateChild(name)
    local sm = n:CreateComponent("StaticModel")
    sm.model = mesh.model
    sm:SetMaterial(mat)
    sm.castShadows = false
    return sm
end

local function sizeAcc()
    local w, h = Globals.renderSize()   -- (the scene's drawn size: core/Quality render scale)
    local hw, hh = max(2, w >> 1), max(2, h >> 1)
    if hw ~= R.accW or hh ~= R.accH then
        R.accW, R.accH = hw, hh
        if R.acc then SprayPasses.resize(R.acc, hw, hh) end
    end
end

--- Set up the rings, materials, passes. camera: the main Camera; G: core.Game (for onStep chaining and the pose).
---@param scene Scene
---@param camera Camera
---@param G table core.Game
function P.init(scene, camera, G)
    CameraOut, Terrain, Course = opt("camera.CameraOut"), opt("terrain.Terrain"), opt("core.Course")
    P.game = G
    -- the records live in compute-written textures: no compute (headless validate, old devices), no thrown snow;
    -- every emitter stays callable (P.puff / grain return before staging while the rings are nil)
    -- (the noop renderer of -graphicsheadless reports compute support but cannot create a dispatch: probe one)
    local probe = graphics and graphics:GetComputeShaderSupport() and ComputeDispatch:new() or nil
    if not (probe and probe:SetShader("Shaders/BLGL/Spray/RecordScatter64CS.shader")) then
        print("[Spray] no compute device (" .. tostring(probe and probe:GetLastError()) .. "): no thrown snow")
        return
    end
    P.cam = function() return CameraOut and CameraOut.R.cam or nil end
    R.scene, R.camera = scene, camera
    R.node = scene:CreateChild("Spray")
    puffs = SprayRing.new(P.NP, 4)
    grains = SprayRing.new(P.NG, 3)
    P.rings = { puffs = puffs, grains = grains }
    -- targets: sun map 512^2, camera accumulation at half resolution
    R.sun, R.sunName = SprayPasses.target("SpraySun", P.sprayRes, P.sprayRes)
    local w, h = Globals.renderSize()
    R.accW, R.accH = max(2, w >> 1), max(2, h >> 1)
    R.acc, R.accName = SprayPasses.target("SprayAcc", R.accW, R.accH)
    -- materials
    R.mats.puffSun = newMat("Shaders/BLGL/Spray/SprayPuffSun.shader", "spraysun")
    R.mats.puffAcc = newMat("Shaders/BLGL/Spray/SprayPuffAcc.shader", "sprayacc")
    R.mats.comp = newMat("Shaders/BLGL/Spray/SprayComposite.shader", nil, 220)
    R.mats.grain = newMat("Shaders/BLGL/Spray/SprayGrain.shader", nil, 225)
    for _, k in ipairs({ "puffSun", "puffAcc" }) do R.mats[k]:SetSurfaceTexture("recs", puffs.tex) end
    R.mats.grain:SetSurfaceTexture("recs", grains.tex)
    R.mats.puffAcc:SetSurfaceTexture("spray_sun", R.sun)
    R.mats.grain:SetSurfaceTexture("spray_sun", R.sun)
    R.mats.comp:SetSurfaceTexture("spray_acc", R.acc)
    -- the original's Tex.detail (512^2, mips) and Tex.noise (256^2, G = R shifted by (37, 17)), 04_terrain.js
    local Tex = require("render.Textures")
    local detail = Tex.mipmapped("Textures/Terrain/Detail.png")
    local noise = Tex.mipmapped("Textures/Terrain/Noise.png")
    if detail then R.mats.puffAcc:SetSurfaceTexture("t_detail", detail) end
    if noise then R.mats.comp:SetSurfaceTexture("t_noise", noise) end
    -- meshes: one quad per record + a full-screen quad
    R.meshes.puff = SprayMesh.model(P.NP)
    R.meshes.grain = SprayMesh.model(P.NG)
    R.meshes.full = SprayMesh.model(1)
    SprayMesh.setSpans(R.meshes.full, { { 0, 1 } })
    addModel("PuffSun", R.meshes.puff, R.mats.puffSun)
    addModel("PuffAcc", R.meshes.puff, R.mats.puffAcc)
    addModel("Composite", R.meshes.full, R.mats.comp)
    addModel("Grains", R.meshes.grain, R.mats.grain)
    -- the passes
    local vp = renderer:GetViewport(0)
    local ok, err = SprayPasses.install(vp:GetRenderPath(), R.sunName, R.accName)
    if not ok then print("[Spray] render path: " .. tostring(err)) end
    -- the slope under the cloud: the terrain's shadow term reads the sun map (04_terrain.js exp(-0.9 sprayTau))
    if Terrain and Terrain.materials then
        for _, m in ipairs(Terrain.materials()) do P.bindSunTau(m) end
    end
    -- the crystals and clumps (10b_grains.js), fed by this module's emissions; drawn after the cloud
    if P.withGrains ~= false then
        local ok, Gr = pcall(require, "fx.Grains")
        if ok then Gr.init(scene, P) else print("[Spray] fx.Grains not loaded: " .. tostring(Gr)) end
    end
    P.wire()
    -- every physics sub-step (the original's Game.onStep = (S, H) => Spray.onStep(S, H, App.t - (Game.t - Game.stepT)))
    if G then
        local prev = G.onStep
        G.onStep = function(S, H)
            if prev then prev(S, H) end
            P.onStep(S, H, P.clock() - (G.t - G.stepT))
        end
    end
end

--- The game clock the shaders get (main.lua's App.t). Defaults to the last time given to P.frame.
local clockT = 0.0
function P.clock() return clockT end
--- main.lua can hand its clock over: Spray.setClock(function() return App.t end)
function P.setClock(fn) P.clock = fn end

-- ---------------------------------------------------------------- the neighbours' hooks

--- The modules that call the spray in the original get their hooks (called by P.init; again after a module is
--- loaded later): the figure's breath at ease (08_skier.js Spray.breath -> SkierPose.breath), the animals' hooves
--- (08c_fauna.js Spray.kick -> Fauna.onKick), the trees' falling snow (14_trees.js bomb / T.sift -> TreeLife.spray,
--- fx/SprayTrees.lua, drawn from the trees' RNG) and the brush / crash sift (99_main.js Trees.sift || Spray.sift).
function P.wire()
    local SP = package.loaded["figures.SkierPose"]
    if SP then SP.breath = P.breath end
    local Fauna = package.loaded["figures.Fauna.Fauna"] or package.loaded["figures.Fauna.IO"]
    if Fauna then Fauna.onKick = P.kick end
    local TL = package.loaded["trees.TreeLife"]
    if TL then
        TL.spray = require("fx.SprayTrees").adapter(P)
        P.siftHook = TL.sift
    end
end

-- ---------------------------------------------------------------- events of the frame (99_main.js tick)

--- The frame's G.events (99_main.js tick), once the figure is solved: first the snowboarder's hands trailed on the
--- snow (99_main.js L181-183: J.dragL / dragR > 0.3 throws a little spray at J.gripL / gripR), then every event
--- (P.event). evs: G.events (not cleared here), dt: the game frame time.
function P.events(evs, dt)
    local G = P.game
    if not G then return end
    local S = G.s
    if dt > 0 and S and not S.air and G.boardOn and G.boardOn() then
        local SP = package.loaded["figures.SkierPose"]
        local W = SP and SP.world
        local J, m = W and W.J, W and W.root
        if J and m then
            for k = 1, 2 do
                local d = (k == 1 and J.dragL) or (k == 2 and J.dragR) or 0
                local g = k == 1 and J.gripL or J.gripR
                if d > 0.3 and g then
                    -- Skier.toWorld: the figure's root matrix (column-major, render frame) + the figure's origin
                    local x, y, z = g[1], g[2], g[3]
                    local o = W.origin
                    P.handDrag(P.clock(), dt, { m[1] * x + m[5] * y + m[9] * z + m[13] + o[1],
                        m[2] * x + m[6] * y + m[10] * z + m[14] + o[2], m[3] * x + m[7] * y + m[11] * z + m[15] + o[3] },
                        S.v, d)
                end
            end
        end
    end
    if evs then
        for i = 1, #evs do P.event(evs[i]) end
    end
end

--- One G.events entry (99_main.js L205-L214). Trees.sift (when present) handles 'brush'/'crash' snow off the boughs.
function P.event(ev)
    local G = P.game
    if not G then return end
    local t, S = P.clock(), G.s
    if ev.type == "land" then
        P.slap(t, G.root.pos, S.v, S.n, MU.clamp(ev.v / 5, 0.3, 2.2))
    elseif ev.type == "pole" then
        P.poles(t, G.root, G.pose.stance)
    elseif ev.type == "brush" or ev.type == "crash" then
        local p = G.root.pos
        local dx, dz = ev.x - p[1], ev.z - p[3]
        local l = MU.hypot(dx, dz); if l == 0 then l = 1 end
        local k = min(1, 0.9 / l)
        local sift = P.siftHook or P.sift
        sift(t, { p[1] + dx * k, p[2] + 1.5, p[3] + dz * k }, S.v, ev.type == "crash" and 1.6 or 0.8)
        if ev.type == "crash" then P.fall(t, p, S.n, MU.clamp(ev.v / 5, 0.3, 2.2)) end
    end
end

-- ---------------------------------------------------------------- per frame

-- (scratch for the per-frame parameter helpers: SetShaderParameter copies it; no Variant, no Lua garbage)
local V4S = Vector4()
local function v4(m, name, x, y, z, w)
    V4S.x, V4S.y, V4S.z, V4S.w = x, y, z, w
    m:SetShaderParameter(name, V4S)
end

-- shadow box + spray map window (90_render.js L88-105), original frame, render-relative
local function sunWindow(o, cam, sun, pp)
    local e = { cam.pos[1] - o[1], cam.pos[2] - o[2], cam.pos[3] - o[3] }
    local fh = { cam.fwd[1], 0, cam.fwd[3] }
    local fl = MU.hypot(fh[1], fh[3]); if fl == 0 then fl = 1 end
    fh[1], fh[3] = fh[1] / fl, fh[3] / fl
    local rng = P.shadowRange
    local ctr = { e[1] + fh[1] * rng * 0.62, e[2], e[3] + fh[3] * rng * 0.62 }
    local lz = sun
    local lx = { lz[3], 0, -lz[1] }            -- cross({0,1,0}, lz)
    local ll = MU.hypot(lx[1], lx[2], lx[3]); if ll == 0 then ll = 1 end
    lx[1], lx[2], lx[3] = lx[1] / ll, lx[2] / ll, lx[3] / ll
    local ly = { lz[2] * lx[3] - lz[3] * lx[2], lz[3] * lx[1] - lz[1] * lx[3], lz[1] * lx[2] - lz[2] * lx[1] }
    local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
    local tex = 2 * rng / P.shadowRes
    local cz = dot(ctr, lz)
    local ox, oy = dot(o, lx), dot(o, ly)
    local SP = R.snapP
    if not SP then SP = { lx = lx, ly = ly, x = 0, y = 0 }; R.snapP = SP end
    local a = { ctr[1] + o[1], ctr[2] + o[2], ctr[3] + o[3] }
    SP.x = math.fmod(SP.x + dot(a, { lx[1] - SP.lx[1], lx[2] - SP.lx[2], lx[3] - SP.lx[3] }), tex)
    SP.y = math.fmod(SP.y + dot(a, { ly[1] - SP.ly[1], ly[2] - SP.ly[2], ly[3] - SP.ly[3] }), tex)
    SP.lx, SP.ly = lx, ly
    local cx = MU.round((dot(ctr, lx) + ox - SP.x) / tex) * tex - ox + SP.x
    local cy = MU.round((dot(ctr, ly) + oy - SP.y) / tex) * tex - oy + SP.y
    local eye = { lx[1] * cx + ly[1] * cy + lz[1] * (cz + 600), lx[2] * cx + ly[2] * cy + lz[2] * (cz + 600),
        lx[3] * cx + ly[3] * cy + lz[3] * (cz + 600) }
    -- ortho(-rng, rng, -rng, rng, 1, 1200) * lview: rows of the shadow matrix (svp)
    local rows = R.sunRows
    rows[1][1], rows[1][2], rows[1][3], rows[1][4] = lx[1] / rng, lx[2] / rng, lx[3] / rng, -dot(lx, eye) / rng
    rows[2][1], rows[2][2], rows[2][3], rows[2][4] = ly[1] / rng, ly[2] / rng, ly[3] / rng, -dot(ly, eye) / rng
    rows[3][1], rows[3][2], rows[3][3], rows[3][4] = -lz[1] / 1199, -lz[2] / 1199, -lz[3] / 1199, (dot(lz, eye) - 1) / 1199
    -- the spray map window: a 40 m square of the shadow map's footprint round the skier, snapped to its texels
    local px, py, pz = pp[1] - o[1], pp[2] - o[2], pp[3] - o[3]
    local S, tq = P.shadowRange / P.sprayRange, 2 / P.sprayRes
    local sx = rows[1][1] * px + rows[1][2] * py + rows[1][3] * pz + rows[1][4]
    local sy = rows[2][1] * px + rows[2][2] * py + rows[2][3] * pz + rows[2][4]
    local sz = rows[3][1] * px + rows[3][2] * py + rows[3][3] * pz + rows[3][4]
    R.sprayT[1], R.sprayT[2], R.sprayT[3], R.sprayT[4] = S, MU.round(S * sx / tq) * tq, MU.round(S * sy / tq) * tq, sz
end

local function sunUniforms(m)
    local r = R.sunRows
    v4(m, "u_sprayOn", 1, 0, 0, 0)
    v4(m, "u_spraySunX", r[1][1], r[1][2], r[1][3], r[1][4])
    v4(m, "u_spraySunY", r[2][1], r[2][2], r[2][3], r[2][4])
    v4(m, "u_spraySunZ", r[3][1], r[3][2], r[3][3], r[3][4])
end

--- Give another material (the terrain's) the sun map and its mapping every frame (SL.sprayTau).
function P.bindSunTau(material)
    if not material then return end
    R.bound[#R.bound + 1] = material
    if R.sun then material:SetSurfaceTexture("spray_sun", R.sun) end
end

--- The textures for the post / lens / terrain (see the header).
function P.textures()
    return { acc = R.acc, sunTau = R.sun, accSize = { R.accW, R.accH }, sprayT = R.sprayT, sunRows = R.sunRows }
end

R.common = { lf = { 0.0, 0.0, 0.0, 0.0 } }
R.texOf = {}           -- material -> { h = height texture bound, ns = NS atlas bound }

--- The per-frame uniforms every spray / grain material shares (camera in the original frame, the ring's anchor, the
--- ground and horizon bindings, the sun-space rows). ring nil: camera only (the composite). Valid after P.frame.
function P.applyCommon(m, ring, o)
    local C = R.common
    local cam = C.cam
    if not cam then return end
    v4(m, "u_camPosO", C.ex, C.ey, C.ez, C.t)
    v4(m, "u_camR", cam.right[1], cam.right[2], cam.right[3], C.th)
    v4(m, "u_camU", cam.up[1], cam.up[2], cam.up[3], C.aspect)
    v4(m, "u_camF", cam.fwd[1], cam.fwd[2], cam.fwd[3], cam.near)
    if not ring then return end
    local a = ring.anchor
    v4(m, "u_recOff", a[1] - o[1], a[2] - o[2], a[3] - o[3], 0)
    local hb, sb = C.hb, C.sb
    local ts = R.texOf[m]
    if not ts then ts = {}; R.texOf[m] = ts end
    if hb then
        if ts.h ~= hb.tex then ts.h = hb.tex; m:SetSurfaceTexture("t_height", hb.tex) end
        v4(m, "u_hx", hb.xf[1], hb.xf[2], hb.xf[3], hb.xf[4])
        v4(m, "u_hcol", hb.col or 0, 1, 0, 0)
    else
        v4(m, "u_hcol", 0, 0, 0, 0)
    end
    if sb then
        if ts.ns ~= sb.tex then ts.ns = sb.tex; m:SetSurfaceTexture("spray_ns", sb.tex) end
        v4(m, "u_ns", sb.col, sb.row, 0.36, 1)
        v4(m, "u_nsb", sb.xf[1], sb.xf[2], sb.xf[3], sb.xf[4])
    else
        v4(m, "u_ns", 0, 0, 0.36, 0)
    end
    local lf = C.lf
    v4(m, "u_lf", lf[1], lf[2], lf[3], lf[4])
    sunUniforms(m)
end

local spansTmp = {}
--- Once a frame, after Globals.update and before Globals.push: upload this frame's records, trim the rings, set the
--- per-frame uniforms. gameT: the game clock (App.t), dt: the game frame time.
function P.frame(gameT, dt)
    clockT = gameT
    if not puffs then return end
    local t0 = os.clock()
    local o = { 0.0, 0.0, 0.0 }
    if CameraOut then o[1], o[2], o[3] = CameraOut.origin() end
    local cam = CameraOut and CameraOut.R.cam or { pos = { 0, 2, 0 }, fwd = { 0, 0, -1 }, right = { 1, 0, 0 }, up = { 0, 1, 0 }, fovY = 1, near = 0.25 }
    sizeAcc()
    -- (the grains' work thrown into the future that is due, or fits this frame: it may add puffs, uploaded just below)
    if P.grains and P.grains.pump then P.grains.pump(gameT) end
    puffs:flush(gameT); grains:flush(gameT)   -- (records launching later wait for their time: SprayRing LEAD)
    puffs:trim(gameT); grains:trim(gameT)
    puffs:reanchor(o); grains:reanchor(o)
    P.stats.live, P.stats.liveG = puffs.n, grains.n
    SprayMesh.setSpans(R.meshes.puff, puffs:spans(spansTmp))
    SprayMesh.setSpans(R.meshes.grain, grains:spans(spansTmp))
    -- night: 0 by day, at golden hour and at dusk, 1 once the sun is well under
    local sdx, sdy, sdz = Globals.get("u_sunDir")
    local sun = { sdx, sdy, -sdz }
    -- (the TRUE sun's height, the original's Sky.sunElev: by night u_sunDir and Clock.sunDir() are the moon, which
    -- kept nt at 0 all night and lit the night's spray with the day's formulas, a grey-white plume behind the skis)
    local elev = math.asin(MU.clamp(sdy, -1, 1))
    local Clock = package.loaded["core.Clock"]
    if Clock and Clock.sunElev then elev = Clock.sunElev() end
    P.nt = P.night ~= nil and P.night or smooth(-0.07, -0.16, elev)
    -- (the owner's choice between the two nights is eased, not switched: nspray 'a')
    P.moonMix = dt > 0 and damp(P.moonMix, 0, 6, dt) or 0
    local G = P.game
    local pp = (G and G.root and G.root.pos) or cam.pos
    sunWindow(o, cam, sun, pp)
    Globals.set("u_sprayT", R.sprayT[1], R.sprayT[2], R.sprayT[3], R.sprayT[4])
    local aspect = CameraOut and CameraOut.aspect() or (graphics:GetWidth() / max(1, graphics:GetHeight()))
    local C = R.common
    C.th, C.aspect, C.cam, C.t = math.tan(cam.fovY * 0.5), aspect, cam, gameT
    C.ex, C.ey, C.ez = cam.pos[1] - o[1], cam.pos[2] - o[2], cam.pos[3] - o[3]
    -- the height binding (GROUND_SSL) and the terrain's horizon toward the sun (level 3 of the NS atlas: the spray's
    -- sun visibility, SprayLib sprayShadow)
    C.hb = Terrain and Terrain.heightBinding and Terrain.heightBinding(1) or nil
    C.sb = Terrain and Terrain.sunBinding and Terrain.sunBinding(3) or nil
    C.lf[1], C.lf[2], C.lf[3], C.lf[4] = 0, 0, 0, 0
    local Tr = package.loaded["terrain.Tracks"]
    if Tr and Tr.liftU then local u = Tr.liftU(); C.lf[1], C.lf[2], C.lf[3], C.lf[4] = u[1] - o[1], u[2] - o[3], u[3], u[4] end
    local motion = P.shutter and dt > 0
    local Feel = package.loaded["camera.Feel"]
    local shutter = (Feel and Feel.post and Feel.post.shutter) or (1 / 90)
    local grainy = P.grainy and 1 or 0
    P.applyCommon(R.mats.puffSun, puffs, o)
    P.applyCommon(R.mats.puffAcc, puffs, o)
    P.applyCommon(R.mats.grain, grains, o)
    P.applyCommon(R.mats.comp, nil, o)
    local mats = R.mats
    v4(mats.puffSun, "u_sn", (1 - 0.6 * P.nt) * P.shadowK * (P.shadows and P.enabled and 1 or 0), P.shadowRange, P.NP, 0)
    v4(mats.puffAcc, "u_hx2", P.nearBlur, motion and shutter / max(dt, 1 / 240) or 0, P.streakMax, P.lens)
    v4(mats.puffAcc, "u_fc", P.face, grainy, P.enabled and 1 or 0, P.NP)
    local function wr(x, f) return ((x * f) % 256 + 256) % 256 end
    local Vista = package.loaded["sky.Vista"]
    local az = (Vista and Vista.cityAz) or 0
    v4(mats.comp, "u_p", R.accW, R.accH, P.bump, P.tear)
    v4(mats.comp, "u_q", wr(o[1], 3.1), wr(o[2], 3.1), wr(o[3], 3.1), P.speck)
    v4(mats.comp, "u_r", P.keyhole, P.nt, P.moonMix, P.enabled and 1 or 0)
    v4(mats.comp, "u_c", math.sin(az), -math.cos(az), 0, 0)
    v4(mats.grain, "u_gp", P.crumb, P.grainShutter, P.nt, P.moonMix)
    v4(mats.grain, "u_ge", P.enabled and 1 or 0, P.NG, 0, 0)
    for i = 1, #R.bound do
        local m = R.bound[i]
        sunUniforms(m)
    end
    if P.grains then P.grains.frame(gameT, dt) end
    P.stats.uploadMs = (os.clock() - t0) * 1000
end

--- Every record dead (10_spray.js P.clear): new mountain, back to the top.
function P.reset()
    local o = { 0.0, 0.0, 0.0 }
    if CameraOut then o[1], o[2], o[3] = CameraOut.origin() end
    if puffs then puffs:clear(o); grains:clear(o) end
    if P.grains then P.grains.reset() end
    P.accP, P.accG = 0.0, 0.0
end
P.clear = P.reset

--- Floating origin moved: nothing to do (records are anchored, u_recOff follows the origin every frame).
function P.onOriginShift() end

return P
