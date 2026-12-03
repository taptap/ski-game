-- The skier in the scene: the baked Skier.mdl as an AnimatedModel whose 28 bone nodes are written every frame from
-- figures/SkierPose.lua (SkierPose.world), as assets/Data/Figures/skier_bones.json describes:
--   figure node  = S * world.root * S      (figure -> render space; render = world - floating origin)
--   bone node i  = S * world.N[i] * S      (bone nodes are children of the identity root bone: local = model space)
-- with S = diag(1, 1, -1) taking the original's right-handed frame to the engine's left-handed one.
--
-- The hard parts ride on their bones as the original builds them (08_skier.js K.build L1063-1086, every part 100% on
-- one bone): the swept skis on footL / footR, the poles on poleL / poleR (their frame is the fist's, y up the shaft),
-- the bindings on the feet; meshes baked in the bone's own frame (tools/bake/bake_skier_look.js, bake_skier.js), so
-- each is a StaticModel child of the bone node with an identity transform.
-- On the snowboard (the 'ride' setting, G.boardOn(); 08_skier.js K.build with rideV 'S') the skis, poles and ski
-- bindings are hidden and the board (Models/Figures/Board.mdl, the original's mesh in the board's own space, drawn as
-- a ski: id 9) rides on the LEFT foot bone through a child node placed by the original's K.boardPart().at
-- (BoardDefs.PART_AT), with the snowboard bindings (BoardBinding.mdl) on both feet. The switch follows G.boardOn()
-- every frame, so the settings chip (G.setRide) swaps the gear at once.
--
-- Materials: Shaders/BLGL/Figures/Skier.shader (the body: SKIER_FS's Tripo branch, cloth flutter) and SkierParts.shader
-- (skis id 9, poles 10, bindings 11), both on render/Globals.lua (sun, sky, fog, lamp, time) and SceneAtmo's sky LUT.
--
-- Interface:
--   SkierView.init(scene)          build the figure (once)
--   SkierView.update(world)        every frame after SkierPose.update: bones, cloth wind, night
--   SkierView.setVisible(on)       hide / show everything (first-person view)
--   SkierView.setRide(board)       skis or the board now (update() follows G.boardOn() by itself)
--   SkierView.setNight(n)          Sky.night 0..1 (used when sky/SkyLight.lua is not loaded; otherwise read from it)
--   SkierView.setLensCut(a, b)     first person: fade the figure out between a and b metres from the lens (nil = off)
--   SkierView.setFirstPerson(gone, parts, all)   first person: bones / skis and poles / everything out of the colour pass
--   SkierView.materials            the figure's materials (for SkyRenderer.bindMaterial if it loads after init)

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local M = {}

local sqrt = math.sqrt
local Globals = require("render.Globals")
local G = require("core.Game")
local BDF = require("figures.BoardDefs")
local Textures = require("render.Textures")

---@type Node
local node_
---@type AnimatedModel
local model_
local bones_ = {}            -- engine bone index 1..28 -> Node
---@type Material
local bodyMat_
---@type Material[]
local partMats_ = {}
M.materials = {}
local night_ = 0.0
---@type Node[]
local skiParts_ = {}         -- skis, poles, ski bindings
---@type Node[]
local boardParts_ = {}       -- the board's placement node, the snowboard bindings
local board_ = nil           -- the gear shown: true board, false skis, nil not yet applied
local lensA_, lensB_ = 0.0, 0.0
local fpGone_, fpParts_, fpAll_ = nil, false, false     -- first person (setFirstPerson)

-- the original's Tex.detail (the sky group's bake; pixel-identical to 04_terrain.js noiseData, checked)
local DETAIL = "Textures/Sky/Detail.png"

-- the sky renderer (SceneAtmo's LUT, Tex.detail); optional so the figure also runs without the sky port
local SR = nil
do
    local ok, mod = pcall(require, "sky.SkyRenderer")
    if ok and type(mod) == "table" then SR = mod end
end

-- every self-written material goes to Globals; the sky renderer also binds its LUT (SceneAtmo.shaderinc; it keeps the
-- material pending until its own init has made the LUT)
local function bindShared(m)
    if SR and SR.bindMaterial then
        SR.bindMaterial(m)
    else
        Globals.register(m)          -- (no sky module: sky_lut unbound, the sky reflection reads black)
    end
    M.materials[#M.materials + 1] = m
end

local function surfaceMaterial(shader)
    local m = Material:new()
    if not m:SetSurfaceShader(shader) then error("SkierView: cannot load " .. shader) end
    return m
end

-- the Tripo maps with a full mip chain (render/Textures.lua; the cache path gives one level). The original uploads them
-- without mips (08k_tripo.js), which shimmers once the figure is small on screen; the mips only change minified reads.
local TRIPO = {
    albedo_map = "Textures/Figures/skier_albedo.jpg",
    normal_map = "Textures/Figures/skier_normal.jpg",
    orm_map = "Textures/Figures/skier_orm.jpg",
}

--- The figure's file textures by sampler name (for dev/render/TestTexMips.lua).
---@return table<string, Texture2D>
function M.textures()
    local out = {}
    for k, name in pairs(TRIPO) do out[k] = Textures.mipmapped(name) end
    return out
end

local function bodyMaterial()
    local m = surfaceMaterial("Shaders/BLGL/Figures/Skier.shader")
    for k, name in pairs(TRIPO) do
        local t = Textures.mipmapped(name)
        if t then m:SetSurfaceTexture(k, t) end
    end
    local detail = SR and SR.detailTexture and SR.detailTexture() or cache:GetResource("Texture2D", DETAIL)
    if detail then
        detail:SetAddressMode(COORD_U, ADDRESS_WRAP)
        detail:SetAddressMode(COORD_V, ADDRESS_WRAP)
        m:SetSurfaceTexture("detail_map", detail)
    end
    bindShared(m)
    return m
end

local function partMaterial(id)
    local m = surfaceMaterial("Shaders/BLGL/Figures/SkierParts.shader")
    m:SetShaderParameter("u_part", sv4(id, 0.0, 0.0, 0.0))
    bindShared(m)
    return m
end

local function attach(boneNode, name, modelPath, mat)
    local sm = boneNode:CreateChild(name):CreateComponent("StaticModel") --[[@as StaticModel]]
    sm.model = cache:GetResource("Model", modelPath)
    sm:SetMaterial(mat)
    sm.castShadows = true
    return sm
end

local setNode      -- (below)

--- Show the board (true) or the skis and poles (false).
---@param board boolean
function M.setRide(board)
    board = board and true or false
    board_ = board
    -- SetDeepEnabled: some parts hang under placement nodes (BoardPlace -> Board), and SetEnabled would leave the
    -- children drawn
    for _, n in ipairs(skiParts_) do n:SetDeepEnabled(not board) end
    for _, n in ipairs(boardParts_) do n:SetDeepEnabled(board) end
end

--- Create the figure under `scene`.
---@param scene Scene
function M.init(scene)
    node_ = scene:CreateChild("Skier")
    model_ = node_:CreateComponent("AnimatedModel") --[[@as AnimatedModel]]
    model_.model = cache:GetResource("Model", "Models/Figures/Skier.mdl")
    bodyMat_ = bodyMaterial()
    model_:SetMaterial(bodyMat_)
    model_.castShadows = true
    -- skinned bounds follow the bone nodes; never cull the player
    model_.updateInvisible = true

    local skel = model_.skeleton
    for i = 1, skel.numBones - 1 do
        local bone = skel:GetBone(i)
        bones_[i] = bone.node
    end
    partMats_.ski = partMaterial(9)
    partMats_.pole = partMaterial(10)
    partMats_.binding = partMaterial(11)
    local function bn(name) local b = skel:GetBone(name); return b and b.node end
    for _, foot in ipairs({ "footL", "footR" }) do
        local n = bn(foot)
        if n then
            skiParts_[#skiParts_ + 1] = attach(n, "Ski", "Models/Figures/Ski.mdl", partMats_.ski).node
            skiParts_[#skiParts_ + 1] = attach(n, "Binding", "Models/Figures/SkiBinding.mdl", partMats_.binding).node
            boardParts_[#boardParts_ + 1] = attach(n, "BoardBinding", "Models/Figures/BoardBinding.mdl", partMats_.binding).node
        end
    end
    for _, pole in ipairs({ "poleL", "poleR" }) do
        local n = bn(pole)
        if n then skiParts_[#skiParts_ + 1] = attach(n, "Pole", "Models/Figures/Pole.mdl", partMats_.pole).node end
    end
    -- the board: its own space placed in the left foot's frame (the original's K.boardPart().at), painted as a ski
    local fl = bn("footL")
    if fl then
        local place = fl:CreateChild("BoardPlace")
        setNode(place, BDF.PART_AT)
        attach(place, "Board", "Models/Figures/Board.mdl", partMats_.ski)
        boardParts_[#boardParts_ + 1] = place
    end
    M.setRide(G.boardOn ~= nil and G.boardOn() or false)
end

-- Write S * m * S (m: 1-based column-major 4x4 in the original frame) into a node's local transform.
function setNode(node, m)
    local xx, xy, xz = m[1], m[2], -m[3]
    local yx, yy, yz = m[5], m[6], -m[7]
    local zx, zy, zz = -m[9], -m[10], m[11]
    local sx = sqrt(xx * xx + xy * xy + xz * xz)
    local sy = sqrt(yx * yx + yy * yy + yz * yz)
    local sz = sqrt(zx * zx + zy * zy + zz * zz)
    node:SetTransform(
        Vector3(m[13], m[14], -m[15]),
        Quaternion(Vector3(xx / sx, xy / sx, xz / sx), Vector3(yx / sy, yy / sy, yz / sy), Vector3(zx / sz, zy / sz, zz / sz)),
        Vector3(sx, sy, sz))
end

local function smooth(a, b, x)
    local t = (x - a) / (b - a)
    t = t < 0 and 0 or (t > 1 and 1 or t)
    return t * t * (3 - 2 * t)
end

-- the per-frame material numbers: the night (08_skier.js K.draw L1450: nite.x = smooth(0.35, 1, Sky.night)) and the
-- first-person lens cut
local function pushLook()
    local SL = package.loaded["sky.SkyLight"]
    local night = night_
    if type(SL) == "table" and SL.state and SL.state.night then night = SL.state.night end
    local nx = smooth(0.35, 1.0, night)
    local v = Variant(Vector4(nx, lensA_, lensB_, 0.0))
    bodyMat_:SetShaderParameter("u_skier", v)
    -- (first person: u_skier.w = 1 leaves the part out of the colour pass; its shadow stays)
    local vp = (fpParts_ or fpAll_) and Variant(Vector4(nx, lensA_, lensB_, 1.0)) or v
    partMats_.ski:SetShaderParameter("u_skier", vp)
    partMats_.pole:SetShaderParameter("u_skier", vp)
    partMats_.binding:SetShaderParameter("u_skier", fpAll_ and vp or v)
    local g = fpGone_
    bodyMat_:SetShaderParameter("u_skierGone", Variant(Vector4(g and g[1] or 0.0, g and g[2] or 0.0, g and 1.0 or 0.0, fpAll_ and 1.0 or 0.0)))
end
--- Push the material numbers now (update() does it every frame; the photo mode, which does not run update(), after
--- changing the first-person state)
function M.pushLook() if bodyMat_ then pushLook() end end

--- Write the figure for this frame from SkierPose.world.
---@param world table SkierPose.world
function M.update(world)
    if not node_ or not world or not world.root then return end
    local brd = G.boardOn ~= nil and G.boardOn() or false
    if brd ~= board_ then M.setRide(brd) end
    setNode(node_, world.root)
    local N = world.N
    for i = 1, #bones_ do
        local m = N[i]
        if m then setNode(bones_[i], m) end
    end
    -- the wind of the run on the cloth (08_skier.js cw: world direction + amplitude, M.w)
    local cw = world.clothWind
    if cw then bodyMat_:SetShaderParameter("u_clothWind", sv4(cw[1], cw[2], -cw[3], cw[4])) end
    pushLook()
end

--- Show or hide the whole figure (first-person view hides it).
function M.setVisible(on)
    if node_ then
        node_:SetDeepEnabled(on)
        -- (deep-enabling shows every part again: the gear not ridden is hidden again)
        if on and board_ ~= nil then M.setRide(board_) end
    end
end

--- Sky.night (0 day .. 1 night) when the sky module is not loaded.
function M.setNight(n) night_ = n or 0.0 end

--- First person (07d_fpv.js K.lensCut): what of the figure is nearer the lens than `a`..`b` metres fades out through a
--- screen-door pattern; nil switches it off.
function M.setLensCut(a, b)
    if a and b and b > 0 then lensA_, lensB_ = a, b else lensA_, lensB_ = 0.0, 0.0 end
end

--- First person (07d_fpv.js L815-822, L840-848): while the first-person kit (figures/Fpv.lua) stands in for the
--- figure's arms, skis and poles, the figure's COLOUR pass leaves them out; its shadow stays whole (the shadow pass
--- ignores discard), as the original's hook on the colour draw only.
---   gone   nil, or { lo, hi }: engine bone-index bit masks (bits 0..15, 16..28) of the bones whose vertices are left out
---          (more than half their weight on them; the original collapses those bones into the shoulders / skull / neck)
---   parts  leave out the skis and poles (the board, drawn with the skis' material, is never passed this)
---   all    leave out the whole figure, bindings included (the view of the ski tips)
---@param gone integer[]|nil
---@param parts boolean
---@param all boolean
function M.setFirstPerson(gone, parts, all)
    fpGone_ = gone
    fpParts_ = parts and true or false
    fpAll_ = all and true or false
end

return M
