-- First person: the skier's own arms, gloves, poles and skis, made to be seen from the eyes. Port of Cold Smoke's
-- src/07d_fpv.js. While the lens is in the helmet (camera/Views.lua: fpc) the figure's arms are a hand's breadth from
-- the lens, so they are swapped for these (Models/Figures/FpvArms.mdl, FpvSkis.mdl, Shaders/BLGL/Figures/Fpv.shader),
-- posed every frame by figures/fpv/FpvPose.lua from the figure's own pose. The figure's colour pass leaves out what
-- these stand in for (SkierView.setFirstPerson / setLensCut); its shadow stays whole, so the shadow on the snow is still
-- the figure's.
--
-- Interface:
--   Fpv.init(scene)        once, after SkierView.init (the material needs SkyRenderer / Globals)
--   Fpv.update(dt, t)      every frame after SkierPose / SkierView / Fauna (game dt, game time App.t): poses the kit,
--                          uploads its bones and numbers, the snow off the ski tips, the motion blur's riders
-- Hooks on the Game table (read by camera/Views.lua): G.fpvTick(dt, fpc, tk), G.fpvArmsOn().
-- Coordinates: the original frame in Lua; the engine boundary is S = diag(1, 1, -1) on the bone matrices.

local G = require("core.Game")
local MU = require("core.MathUtil")
local CO = require("camera.CameraOut")
local Globals = require("render.Globals")
local FP = require("figures.fpv.FpvPose")

local sin, abs, min, max, floor, fmod = math.sin, math.abs, math.min, math.max, math.floor, math.fmod
local sat, lerp, smooth = MU.sat, MU.lerp, MU.smooth
local hypot = MU.jshypot

local Fpv = {}
local F, PH, SD = FP.F, FP.phys, FP.sides
Fpv.F = F
Fpv.pose = FP

local function opt(name)
    local m = package.loaded[name]
    if type(m) == "table" then return m end
    local ok, r = pcall(require, name)
    if ok and type(r) == "table" then return r end
    return nil
end

---@type Node
local node_
---@type Node
local armsNode_
---@type Node
local skisNode_
---@type Material
local mat_
local bonesBuf_ = VectorBuffer()
local shown_ = false

-- the figure's bones left out of its colour pass (engine bone index = the original's + 1; bits 0..15 in lo, 16..28 in
-- hi): GONE_C (07d_fpv.js L832: arms, hands, poles, elbows, head and neck) and GONE_B on the board (L829: no poles; the
-- chest, shoulders and neck as well)
local function mask(list)
    local lo, hi = 0, 0
    for _, i in ipairs(list) do
        local e = i + 1
        if e < 16 then lo = lo + (1 << e) else hi = hi + (1 << (e - 16)) end
    end
    return { lo, hi }
end
local B0 = require("figures.SkierDefs").B
local GONE_C = mask({ B0.uarmL, B0.farmL, B0.handL, B0.uarmR, B0.farmR, B0.handR, B0.poleL, B0.poleR, B0.elbowL, B0.elbowR, B0.head, B0.neck })
local GONE_B = mask({ B0.uarmL, B0.farmL, B0.handL, B0.uarmR, B0.farmR, B0.handR, B0.elbowL, B0.elbowR, B0.head, B0.chest, B0.shL, B0.shR, B0.neck })
Fpv.GONE_C, Fpv.GONE_B = GONE_C, GONE_B

local function board() return G.boardOn ~= nil and G.boardOn() or false end

-- ---------------------------------------------------------------- the model
local DETAIL = "Textures/Sky/Detail.png"

--- Build the kit's two models under `scene` (hidden until the lens is in the helmet).
---@param scene Scene
function Fpv.init(scene)
    if node_ then return end
    node_ = scene:CreateChild("Fpv")
    mat_ = Material:new()
    if not mat_:SetSurfaceShader("Shaders/BLGL/Figures/Fpv.shader") then error("Fpv: cannot load Fpv.shader") end
    local SR = opt("sky.SkyRenderer")
    local detail = SR and SR.detailTexture and SR.detailTexture() or cache:GetResource("Texture2D", DETAIL)
    if detail then
        detail:SetAddressMode(COORD_U, ADDRESS_WRAP)
        detail:SetAddressMode(COORD_V, ADDRESS_WRAP)
        mat_:SetSurfaceTexture("detail_map", detail)
    end
    if SR and SR.bindMaterial then SR.bindMaterial(mat_) else Globals.register(mat_) end
    local function part(name, model)
        local n = node_:CreateChild(name)
        local sm = n:CreateComponent("StaticModel") --[[@as StaticModel]]
        sm.model = cache:GetResource("Model", model)
        sm:SetMaterial(mat_)
        -- (the original draws these in the opaque pass only: the shadow on the snow is the figure's. View mask bit 0
        -- only: the main camera sees it, the aux views (render/SunDepth.lua's shadow-pass view, PostFx) do not; the
        -- shadow variant of Fpv.shader crashes the D3D11 shader compiler, see docs/port/verify-fpv.md)
        sm.castShadows = false
        sm.viewMask = 1
        return n
    end
    armsNode_ = part("Arms", "Models/Figures/FpvArms.mdl")
    skisNode_ = part("Skis", "Models/Figures/FpvSkis.mdl")
    node_:SetDeepEnabled(false)
    shown_ = false
    F.ready = true
end

-- ---------------------------------------------------------------- what the figure leaves out (07d_fpv.js L815-822, L904)
-- (set from the views' tick, before SkierView.update pushes its material numbers this frame)
local function figureState()
    local SV = opt("figures.SkierView")
    if not SV then return end
    local brd = board()
    if SV.setLensCut then
        local lc = F.lensCut
        if lc then SV.setLensCut(lc[1], lc[2]) else SV.setLensCut(nil) end
    end
    if SV.setFirstPerson then
        if F.vis and F.k > 0 then
            -- the view of the ski tips (or the figure turned away under the lens): nothing of the figure in the picture
            if F.hideFig then SV.setFirstPerson(nil, true, true)
            else SV.setFirstPerson(brd and GONE_B or GONE_C, not brd, false) end
        else
            SV.setFirstPerson(nil, false, false)
        end
    end
end

-- ---------------------------------------------------------------- hooks for the views
--- Views' per-frame call (07d_fpv.js F.tick): dt game seconds, fpc how far the lens is into the helmet (0..1), tk how
--- far down to the ski tips (0..1).
function G.fpvTick(dt, fpc, tk)
    if not node_ then return false end
    local vis = FP.tick(dt, fpc, tk, board())
    -- (the thrown snow is made to thin out before it reaches a lens: down among the skis the snow they push up is the
    -- picture, so there it is let much nearer, and spread less; given back as it was found on the way out)
    local Spray = opt("fx.Spray")
    if Spray and Spray.lens ~= nil and Spray.nearBlur ~= nil then
        local on = F.vis and F.tk or 0
        local T = FP.tv()
        if on > 0 then
            if not PH.sp0 then PH.sp0 = { Spray.lens, Spray.nearBlur } end
            Spray.lens = lerp(PH.sp0[1], T.lens, on); Spray.nearBlur = lerp(PH.sp0[2], T.blur, on)
        elseif PH.sp0 then
            Spray.lens = PH.sp0[1]; Spray.nearBlur = PH.sp0[2]; PH.sp0 = nil
        end
    end
    figureState()
    return vis
end

--- Whether the first-person arms are drawn (07d_fpv.js Fpv.carryOn() && Fpv.vis): the views then take the head where
--- the figure was last drawn.
function G.fpvArmsOn() return (F.vis and FP.carryOn()) and true or false end

-- ---------------------------------------------------------------- every frame: pose, bones, numbers
local BW = { {}, {} }          -- the 10 bones in render space (root x bone), original frame: BW[side][1..5]
for k = 1, 2 do for i = 1, 5 do BW[k][i] = FP.newMat() end end
local NODEP = Vector3()
local seed = 7
local function rnd() seed = (seed * 16807) % 2147483647; return seed / 2147483647 end
local RID = { { 0.0, 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0, 0.0 } }

-- (SetShaderParameter copies the Vector4: no Variant, no Lua garbage)
local V4 = Vector4()
local function v4(name, a, b, c, d)
    V4.x, V4.y, V4.z, V4.w = a, b, c, d
    mat_:SetShaderParameter(name, V4)
end

-- a point along a ski bone's own frame (render space): 0.09 m up off its base, z along it
local function tipOf(m, z)
    return m[13] + m[5] * 0.09 + m[9] * z, m[14] + m[6] * 0.09 + m[10] * z, m[15] + m[7] * 0.09 + m[11] * z
end

local function upload(world, dt, t)
    local R = world.root
    local rx0, ry0, rz0 = R[13], R[14], R[15]
    -- the node stands at the figure's root (render space, engine frame); the bones are written relative to it
    NODEP.x, NODEP.y, NODEP.z = rx0, ry0, -rz0
    node_.position = NODEP
    bonesBuf_:Clear()
    for k = 1, 2 do
        for i = 1, 5 do
            local m = FP.m4mulInto(BW[k][i], R, SD[k].M[i])
            -- S * m: the z row negated; the node's position taken off the translation
            bonesBuf_:WriteFloat(m[1]); bonesBuf_:WriteFloat(m[5]); bonesBuf_:WriteFloat(m[9]); bonesBuf_:WriteFloat(m[13] - rx0)
            bonesBuf_:WriteFloat(m[2]); bonesBuf_:WriteFloat(m[6]); bonesBuf_:WriteFloat(m[10]); bonesBuf_:WriteFloat(m[14] - ry0)
            bonesBuf_:WriteFloat(-m[3]); bonesBuf_:WriteFloat(-m[7]); bonesBuf_:WriteFloat(-m[11]); bonesBuf_:WriteFloat(-(m[15] - rz0))
        end
    end
    mat_:SetShaderParameter("u_fpvBones", bonesBuf_)
    local S, ps = G.s, G.pose or {}
    local tt = fmod(t or 0, 512)
    local feel = G.feel
    local ch = feel and feel.chatter or 0
    local sp = S.speed or 0
    local on = S.air and 0 or 1
    v4("u_fpvTw", SD[1].twist, -SD[2].twist, SD[1].open, SD[2].open)
    v4("u_fpvBend", SD[1].bend, SD[2].bend, smooth(7, 28, sp) * (1 - 0.5 * sat(ps.tuck or 0)), tt)
    local amp = (0.0025 * smooth(4, 20, sp) + 0.011 * ch) * on
    local SL = package.loaded["sky.SkyLight"]
    local night = (type(SL) == "table" and SL.state and SL.state.night) or 0
    -- (how much daylight there is: for fluorescent ink, and for how bright snow on a sleeve may be; the body is the new
    -- one (Tripo, 'c'): ski.w = 1)
    v4("u_fpvSki", amp * sin(tt * 61 + 0.7) * (0.6 + 0.4 * sin(tt * 13.7)), amp * sin(tt * 57 + 2.9) * (0.6 + 0.4 * sin(tt * 11.3 + 1)),
        1 - sat(night), 1)
    local pwd = sat(S.powder or 0)
    PH.flow = fmod((PH.flow or 0) + dt * sp * 0.35, 96)
    v4("u_fpvFx", PH.snow, 0.45, on * smooth(3, 12, sp) * lerp(0.6 * pwd, smooth(0.2, 0.6, pwd), F.tk), PH.flow)

    -- what rides with the lens must not be smeared by its speed: the skis' tips out ahead, and whichever hand is
    -- furthest out (the motion blur's riders; filled into free slots after the animals have taken theirs)
    local ax, ay, az = tipOf(BW[1][5], -0.66)
    local bx, by, bz = tipOf(BW[2][5], -0.66)
    -- a little of the snow the tips push through rides up over them and is thrown off: more of it, and finer, the
    -- deeper the snow
    local Spray = opt("fx.Spray")
    if dt > 0 and F.vis and on > 0 and Spray and Spray.grain then
        local pw = sat(S.powder or 0)
        local ox, oy, oz = 0, 0, 0
        if CO.origin then ox, oy, oz = CO.origin() end
        local v, f, n = S.v, G.root.fwd, G.root.nrm
        local rx, ry, rz = f[2] * n[3] - f[3] * n[2], f[3] * n[1] - f[1] * n[3], f[1] * n[2] - f[2] * n[1]
        local T = t or 0
        PH.tipN = min((PH.tipN or 0) + dt * smooth(5, 18, sp) * (5 + 55 * pw * pw), 6)
        while PH.tipN >= 1 do
            PH.tipN = PH.tipN - 1
            local m = (rnd() < 0.5) and BW[1][5] or BW[2][5]
            local px, py, pz = tipOf(m, -0.955 + 0.16 * rnd())
            local sx = (rnd() - 0.5) * 2
            local w = sx * 0.05
            local c = 0.45 + 0.35 * rnd()
            local up = 0.5 + 1.3 * rnd() + 1.2 * pw * rnd()
            local side = sx * (0.5 + 0.9 * rnd())
            Spray.grain(T, px + ox + rx * w, py + oy + ry * w + 0.012, pz + oz + rz * w, v[1] * c + rx * side + n[1] * up,
                v[2] * c + ry * side + n[2] * up, v[3] * c + rz * side + n[3] * up, 0.45 + 0.55 * rnd(), 0.35 + 0.8 * rnd() * (0.6 + pw), 0.55, 0.6)
            if pw > 0.45 and rnd() < 0.22 * pw then
                Spray.puff(T, px + ox, py + oy + 0.02, pz + oz, v[1] * 0.6 + rx * side * 0.6, v[2] * 0.6 + 0.5 + rnd(), v[3] * 0.6 + rz * side * 0.6,
                    0.8 + 0.2 * rnd(), lerp(0.03, 0.06, rnd()), 1.4 * pw, 1, 0.35, 0.5)
            end
        end
        -- the view of the ski tips: the snow the shovels push up and aside, close under the lens (thrown nearly as fast
        -- as the skis go, so that it hangs about them for a moment before it is left behind)
        local BOW = Fpv.BOW
        PH.bowN = min((PH.bowN or 0) + dt * BOW.rate * F.tk * smooth(3, 14, sp) * (BOW.base + (1 - BOW.base) * pw), 10)
        while PH.bowN >= 1 do
            PH.bowN = PH.bowN - 1
            local m = (rnd() < 0.5) and BW[1][5] or BW[2][5]
            local sx = (rnd() < 0.5) and -1 or 1
            local fine = rnd() < 0.35
            local px, py, pz = tipOf(m, lerp(fine and -0.58 or BOW.z[1], BOW.z[2], rnd()))
            local w = sx * (0.050 + 0.035 * rnd())
            local c = (fine and 0.80 or 0.86) + 0.14 * rnd()
            local up = (fine and 0.3 or 0.7) + 1.9 * rnd() * rnd() + 0.6 * pw * rnd()
            local side = sx * (0.3 + 1.7 * rnd())
            Spray.puff(T - dt * rnd(), px + ox + rx * w, py + oy + ry * w - 0.07 + PH.sink, pz + oz + rz * w,
                v[1] * c + rx * side + n[1] * up, v[2] * c + ry * side + n[2] * up, v[3] * c + rz * side + n[3] * up,
                fine and (0.82 + 0.14 * rnd()) or (0.25 + 0.30 * rnd()), fine and lerp(0.030, 0.050, rnd()) or lerp(0.012, 0.030, rnd()),
                (fine and BOW.mist or BOW.dens) * (0.6 + 0.8 * rnd()) * (0.55 + 0.45 * pw), 1, BOW.life, BOW.brake)
        end
        -- ...and now and then some of it reaches the glass (camera/Feel.lua splash): often down among the skis in deep
        -- snow, seldom from the helmet, hardly ever on a packed run
        local Feel = opt("camera.Feel")
        if Feel and Feel.splash then
            PH.wetT = (PH.wetT == nil and 2 or PH.wetT) - dt * smooth(7, 20, sp) * (0.15 + 0.85 * pw) * (0.4 + 0.6 * F.tk)
            if PH.wetT <= 0 then
                PH.wetT = 2.2 + 3.2 * rnd()
                Feel.splash(0.20 + 0.25 * pw + 0.10 * F.tk, (rnd() - 0.5) * 1.2, 1)
            end
        end
    end
    RID[1][1] = (ax + bx) * 0.5; RID[1][2] = (ay + by) * 0.5; RID[1][3] = (az + bz) * 0.5; RID[1][4] = 0.29
    local far = 0.90
    RID[2][4] = 0
    for k = 1, 2 do
        local A = SD[k]
        local x, y, z = A.G[1] * A.sg, A.G[2], A.G[3]
        local g1 = R[1] * x + R[5] * y + R[9] * z + R[13]
        local g2 = R[2] * x + R[6] * y + R[10] * z + R[14]
        local g3 = R[3] * x + R[7] * y + R[11] * z + R[15]
        local d = hypot(g1 - R[13], g2 - R[14] - 0.85, g3 - R[15])
        if d > far then
            far = d
            RID[2][1] = g1; RID[2][2] = g2; RID[2][3] = g3; RID[2][4] = 0.15 * smooth(0.90, 1.0, d)
        end
    end
end
-- (the bow wave's numbers, 07d_fpv.js L839)
Fpv.BOW = { rate = 300, dens = 11, mist = 6, life = 0.40, brake = 5.0, z = { -0.46, -0.76 }, base = 0.30 }

-- the motion blur's "keep sharp" spheres (the original's Post.riders: free slots only; absolute coordinates)
local function riders()
    local IO = package.loaded["figures.Fauna.IO"] or package.loaded["figures.Fauna.Fauna"]
    local slots = IO and IO.riders
    if not slots then return end
    local ox, oy, oz = 0, 0, 0
    if CO.origin then ox, oy, oz = CO.origin() end
    for _, r in ipairs(RID) do
        if r[4] > 0 then
            for _, q in ipairs(slots) do
                if q[4] == 0 then
                    q[1] = r[1] + ox; q[2] = r[2] + oy; q[3] = r[3] + oz; q[4] = r[4]
                    break
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- the photo mode (19d_photo.js L50-56, L74-75, L131-137)
-- The first-person drawing is kept while the photo lens is within FPNEAR m of where it started (the picture stays the
-- one the player saw), the figure whole beyond (a photo taken from inside the head showed its own neck and sleeves).
-- modes/Photo.lua calls these; nothing else runs the kit while the world is held still.
local FPNEAR = 0.6
local photo_ = nil
local function photoApply(vis, hideFig, cut)
    F.vis = vis; F.hideFig = hideFig; F.lensCut = cut
    local show = vis and F.posed and not board()
    if node_ and show ~= shown_ then node_:SetDeepEnabled(show); shown_ = show end
    if show then armsNode_:SetEnabled(F.arms) end
    figureState()
    local SV = opt("figures.SkierView")
    if SV and SV.pushLook then SV.pushLook() end
end
--- The photo lens leaves the game's (pos: where it starts, original frame, absolute). Returns the state to give back.
---@param pos number[]
function Fpv.photoEnter(pos)
    if not node_ then return nil end
    photo_ = { vis = F.vis, hideFig = F.hideFig, cut = F.lensCut, pos = { pos[1], pos[2], pos[3] } }
    Fpv.photoAt(pos)
    return photo_
end
--- Every photo frame: where the photo lens is now.
---@param pos number[]
function Fpv.photoAt(pos)
    local s = photo_
    if not s then return end
    local near = s.vis and hypot(pos[1] - s.pos[1], pos[2] - s.pos[2], pos[3] - s.pos[3]) < FPNEAR
    photoApply(near and s.vis, near and s.hideFig, near and s.cut or nil)
end
--- The photo mode closes: everything as it was.
function Fpv.photoExit()
    local s = photo_
    photo_ = nil
    if s then photoApply(s.vis, s.hideFig, s.cut) end
end

--- Every frame after the figure and the animals (07d_fpv.js: the Skier.update hook L808-814 and F.draw L920-924).
---@param dt number game seconds
---@param t number game time (App.t)
function Fpv.update(dt, t)
    if not node_ then return end
    local SP = opt("figures.SkierPose")
    local world = SP and SP.world
    local show = false
    if F.k > 0 and world and world.J and world.F and world.root then
        local pdt = PH.dt
        FP.pose(world, G.root, pdt)
        PH.dt = 0
        upload(world, pdt, t)
        show = F.vis and F.posed and not board()
    end
    if show ~= shown_ then
        node_:SetDeepEnabled(show)
        shown_ = show
    end
    if show then
        armsNode_:SetEnabled(F.arms)
        riders()
    end
end

return Fpv
