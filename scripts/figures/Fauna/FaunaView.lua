-- The animals in the scene: the baked models (tools/bake/bake_fauna.js -> Models/Figures/Fauna/*.mdl) as AnimatedModels
-- whose bone nodes are written every frame from the simulation (figures/Fauna/Fauna.lua, Fauna.actors()):
--   animal node  = S * R * S, minus the floating origin   (R: model -> world, absolute original frame, scale included)
--   bone node i  = S * F[i] * S                             (bone nodes are children of the identity root bone)
-- with S = diag(1, 1, -1) taking the original's right-handed frame to the engine's left-handed one; engine bone index
-- = original + 1, so bone node i takes F[i] (= original bone i - 1). The stag's antlers are a StaticModel on the head
-- bone node (DeerAntlers.mdl is in the head's own frame); the hind has none.
--
-- Drawing as the original: one draw per animal (no instancing, no LOD); Deer.shader / Fauna.shader (FaunaCommon:
-- the original's lighting on render/Globals.lua + SceneAtmo); the fade in / out is a per-drawable instance uniform
-- (u_fauna.x) dithered in the shader; an animal casts its shadow only while it is more than half there.
--
-- Pool: one animal of each kind is made at init (two deer: the stag and a hind), more only if ever asked for; an unused
-- one is hidden, never destroyed.
--
-- Interface (figures/Fauna/Fauna.lua calls it; main.lua need not):
--   FaunaView.init(scene)                 after SkyRenderer.init (materials go through SkyRenderer.bindMaterial)
--   FaunaView.update(actors, ox, oy, oz)  every frame after Fauna's simulation; o = the floating origin (original frame)
--   FaunaView.materials                   the kinds' materials

-- (scratch for per-frame shader parameters: Set(Instance)ShaderParameter copies it; no Variant, no Lua garbage)
local SV4 = Vector4()
local function sv4(a, b, c, d)
    SV4.x, SV4.y, SV4.z, SV4.w = a, b, c, d
    return SV4
end
local M = {}

local Globals = require("render.Globals")

local SR = nil
do
    local ok, mod = pcall(require, "sky.SkyRenderer")
    if ok and type(mod) == "table" then SR = mod end
end

local DIR = "Models/Figures/Fauna/"
local DEER_SHADER = "Shaders/BLGL/Figures/Deer.shader"
local FAUNA_SHADER = "Shaders/BLGL/Figures/Fauna.shader"
local DETAIL = "Textures/Sky/Detail.png"
local KINDS = { "deer", "hare", "fox", "ibex", "eagle" }
local MODEL = { deer = "Deer.mdl", hare = "Hare.mdl", fox = "Fox.mdl", ibex = "Ibex.mdl", eagle = "Eagle.mdl" }
local POOL0 = { deer = 2, hare = 1, fox = 1, ibex = 1, eagle = 1 }

---@type Scene
local scene_
local mats_ = {}           -- kind -> Material
local pool_ = {}           -- kind -> { inst, ... }
M.materials = {}
M.ready = false

local function bindShared(m)
    if SR and SR.bindMaterial then SR.bindMaterial(m) else Globals.register(m) end
    M.materials[#M.materials + 1] = m
end

local function readJson(path)
    local f = cache:GetFile(path)
    if not f then return nil end
    local ok, r = pcall(cjson.decode, f:ReadString())
    return ok and r or nil
end

local function V4(t, w) return Vector4(t[1] or 0, t[2] or 0, t[3] or 0, w or t[4] or 0) end

local function material(kind, info)
    local m = Material:new()
    local shader = kind == "deer" and DEER_SHADER or FAUNA_SHADER
    if not m:SetSurfaceShader(shader) then error("FaunaView: cannot load " .. shader) end
    local detail = SR and SR.detailTexture and SR.detailTexture() or cache:GetResource("Texture2D", DETAIL)
    if detail then
        detail:SetAddressMode(COORD_U, ADDRESS_WRAP)
        detail:SetAddressMode(COORD_V, ADDRESS_WRAP)
        m:SetSurfaceTexture("detail_map", detail)
    end
    if kind ~= "deer" and info then
        -- the original's per-kind uniforms q = K.tex, e0 = K.eye, e1 = K.eyeCol, e2 = K.pupil (08c_fauna.js L807)
        m:SetShaderParameter("u_tex", Variant(V4(info.tex)))
        m:SetShaderParameter("u_eye0", Variant(V4(info.eye)))
        m:SetShaderParameter("u_eye1", Variant(V4(info.eyeCol, 0)))
        m:SetShaderParameter("u_eye2", sv4(info.pupil[1], info.pupil[2], 0, 0))
    end
    bindShared(m)
    return m
end

local function newInstance(kind)
    local node = scene_:CreateChild("Fauna_" .. kind)
    local am = node:CreateComponent("AnimatedModel") --[[@as AnimatedModel]]
    am.model = cache:GetResource("Model", DIR .. MODEL[kind])
    am:SetMaterial(mats_[kind])
    am.castShadows = true
    local inst = { kind = kind, node = node, model = am, bones = {}, actor = nil, used = false, fx = -1, sh = nil }
    local skel = am.skeleton
    for i = 1, skel.numBones - 1 do inst.bones[i] = skel:GetBone(i).node end
    if kind == "deer" then
        local head = skel:GetBone("head")
        if head and head.node then
            local an = head.node:CreateChild("Antlers")
            local sm = an:CreateComponent("StaticModel") --[[@as StaticModel]]
            sm.model = cache:GetResource("Model", DIR .. "DeerAntlers.mdl")
            sm:SetMaterial(mats_.deer)
            sm.castShadows = true
            sm:SetInstanceShaderParameter("u_fauna", sv4(1, 0.6, 0, 1))
            inst.antlerNode, inst.antlers = an, sm
        end
    end
    node:SetDeepEnabled(false)
    local p = pool_[kind]
    p[#p + 1] = inst
    return inst
end

--- Make the materials and the first animals of each kind under `scene`.
---@param scene Scene
function M.init(scene)
    scene_ = scene
    local data = readJson("Data/Figures/fauna.json")
    local kinds = data and data.kinds or {}
    for _, kind in ipairs(KINDS) do
        mats_[kind] = material(kind, kinds[kind])
        pool_[kind] = {}
        for _ = 1, POOL0[kind] do newInstance(kind) end
    end
    M.ready = true
end

-- Write S * m * S (m: 1-based column-major 4x4, original frame) into a node's transform, the translation less (ox, oy,
-- oz) (the floating origin; 0 for the bones, which are in model space). One Matrix3x4 (rows; columns = the axes),
-- decomposed by the engine: a fifth of the userdata of building Vector3s and a Quaternion per bone.
local function setNode(node, m, ox, oy, oz)
    node:SetTransform(Matrix3x4(
        m[1], m[5], -m[9], m[13] - ox,
        m[2], m[6], -m[10], m[14] - oy,
        -m[3], -m[7], m[11], -(m[15] - oz)))
end

local function bind(inst, a)
    inst.actor = a
    inst.used = true
    inst.fx = -1
    inst.sh = nil
    inst.node:SetDeepEnabled(true)
    if inst.antlerNode then inst.antlerNode:SetEnabled(a.antlers == 1) end
end

local function write(inst, a, ox, oy, oz)
    setNode(inst.node, a.R, ox, oy, oz)
    local F, bones = a.F, inst.bones
    for i = 1, #bones do
        local m = F[i]
        if m then setNode(bones[i], m, 0, 0, 0) end
    end
    local fade = a.fade or 1
    local snow, powder = a.snow or 0, a.powder or 0
    -- (instance uniforms only when they change: a fade runs 0.55 s, snow / powder are set once)
    local key = fade + 2 * snow + 4 * powder
    if key ~= inst.fx then
        inst.fx = key
        inst.model:SetInstanceShaderParameter("u_fauna", sv4(fade, snow, powder, 0))
        if inst.antlers then inst.antlers:SetInstanceShaderParameter("u_fauna", sv4(fade, snow, 0, 1)) end
    end
    -- the original draws an animal into the sun's map only while it is more than half there (fade > 0.5)
    local sh = a.shadow ~= false and fade > 0.5
    if sh ~= inst.sh then
        inst.sh = sh
        inst.model.castShadows = sh
        if inst.antlers then inst.antlers.castShadows = sh end
    end
end

--- Place every animal of this frame. actors: Fauna.actors(); (ox, oy, oz): the floating origin, original frame.
---@param actors table[]
---@param ox number
---@param oy number
---@param oz number
function M.update(actors, ox, oy, oz)
    if not M.ready then return end
    ox, oy, oz = ox or 0, oy or 0, oz or 0
    for _, kind in ipairs(KINDS) do
        for _, inst in ipairs(pool_[kind]) do inst.used = false end
    end
    -- animals already shown keep their model
    for _, a in ipairs(actors) do
        local p = pool_[a.kind]
        if p then
            for _, inst in ipairs(p) do
                if inst.actor == a then inst.used = true; break end
            end
        end
    end
    for _, a in ipairs(actors) do
        local p = pool_[a.kind]
        if p then
            local mine = nil
            for _, inst in ipairs(p) do
                if inst.actor == a then mine = inst; break end
            end
            if not mine then
                for _, inst in ipairs(p) do
                    if not inst.used then mine = inst; break end
                end
                mine = mine or newInstance(a.kind)
                bind(mine, a)
            end
            write(mine, a, ox, oy, oz)
        end
    end
    -- the rest are hidden
    for _, kind in ipairs(KINDS) do
        for _, inst in ipairs(pool_[kind]) do
            if not inst.used and inst.actor then
                inst.actor = nil
                inst.node:SetDeepEnabled(false)
            end
        end
    end
end

return M
