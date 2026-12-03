-- SprayPasses: the off-screen passes of the thrown snow inside the MAIN view (no auxiliary views).
--
-- The original draws the snow cloud twice before the fx pass (90_render.js): from the sun into a 512^2 map (`pre`,
-- before the scene) and from the camera into a half-resolution buffer (`offscreen`, after the scene, reading the
-- scene depth). SurfaceShader materials only get the engine's fixed pass names, so this module
--   1. moves a material's generated pass to a pass of our own name (clone the technique, copy the pass, drop the
--      original), so the main view's alpha / screenread commands never draw it, and
--   2. inserts scene-pass commands for those names into the viewport's render path, writing Lua-owned render targets
--      that are registered as manual resources (View::FindNamedTexture finds them by name):
--        "spraysun" at the start of the path      -> the sun map (puffs write POSITION themselves)
--        "sprayacc" right after "Scene Depth Copy" -> the camera accumulation, with SceneDepthCopy on unit 1
-- This keeps the original order exactly and gives the accumulation this frame's full-resolution scene depth.

local M = {}

local TAG = "Spray"

--- Move the generated pass of a SurfaceShader material to a pass named `newName`.
--- @param material Material material after SetSurfaceShader
--- @param newName string custom pass name ("spraysun", "sprayacc")
--- @return boolean ok, string|nil error
function M.retarget(material, newName)
    local tech = material:GetTechnique(0)
    if not tech then return false, "no technique" end
    local src = nil
    for _, name in ipairs({ "alpha", "screenread", "base" }) do
        if tech:HasPass(name) then src = name; break end
    end
    if not src then return false, "no alpha/screenread/base pass" end
    local clone = tech:Clone(tech.name .. "#" .. newName)
    local from = clone:GetPass(src)
    local to = clone:CreatePass(newName)
    to:SetVertexShader(from:GetVertexShader())
    to:SetPixelShader(from:GetPixelShader())
    to:SetVertexShaderDefines(from:GetVertexShaderDefines())
    to:SetPixelShaderDefines(from:GetPixelShaderDefines())
    to:SetVertexShaderDefineExcludes(from:GetVertexShaderDefineExcludes())
    to:SetPixelShaderDefineExcludes(from:GetPixelShaderDefineExcludes())
    to:SetBlendMode(from:GetBlendMode())
    to:SetCullMode(from:GetCullMode())
    to:SetDepthTestMode(from:GetDepthTestMode())
    to:SetDepthWrite(from:GetDepthWrite())
    to:SetLightingMode(from:GetLightingMode())
    to:SetIsDesktop(from:IsDesktop())
    -- every generated pass goes: the material is drawn only by our command
    for _, name in ipairs(clone:GetPassTypes()) do
        if name ~= newName then clone:RemovePass(name) end
    end
    material:SetTechnique(0, clone)
    return true, src
end

--- A render target texture that render path commands can find by name.
--- Lua cannot name a texture or add a manual resource, so the texture is a cached resource loaded from a 1x1
--- placeholder (assets/Textures/Spray/<name>.png) and then turned into an RGBA16F render target: its resource name
--- stays, and View::FindNamedTexture looks existing cache resources up by that name.
--- @param name string placeholder base name ("SprayAcc", "SpraySun")
--- @return Texture2D tex, string resourceName
function M.target(name, w, h)
    local resName = "Textures/Spray/" .. name .. ".png"
    local tex = cache:GetResource("Texture2D", resName) --[[@as Texture2D]]
    assert(tex, "SprayPasses: missing placeholder " .. resName)
    M.resize(tex, w, h)
    return tex, resName
end

--- (Re)size a target made by M.target.
function M.resize(tex, w, h)
    tex:SetNumLevels(1)
    tex:SetSize(w, h, Graphics:GetRGBAFloat16Format(), TEXTURE_RENDERTARGET)
    tex:SetFilterMode(FILTER_BILINEAR)
    tex:SetAddressMode(COORD_U, ADDRESS_CLAMP)
    tex:SetAddressMode(COORD_V, ADDRESS_CLAMP)
end

local function command(xml)
    local f = XMLFile:new()
    assert(f:FromString(xml), "SprayPasses: bad command xml")
    local c = RenderPathCommand()
    c:Load(f:GetRoot())
    return c
end

local function findTag(rp, tag)
    for i = 0, rp:GetNumCommands() - 1 do
        local c = rp:GetCommand(i)
        if c and c.tag == tag then return i end
    end
    return nil
end

--- Insert (once) the spray commands into a render path.
--- @param rp RenderPath the main viewport's render path (SkiForward.xml)
--- @param sunName string|nil manual texture name of the sun map (nil: no sun pass)
--- @param accName string|nil manual texture name of the camera accumulation (nil: no acc pass)
--- @return boolean ok, string|nil error
function M.install(rp, sunName, accName)
    if rp:IsAdded(TAG) then return true end
    if accName then
        local at = findTag(rp, "Scene Depth Copy")
        if not at then return false, "render path has no 'Scene Depth Copy' command" end
        rp:InsertCommand(at + 1, command(
            '<command type="scenepass" pass="sprayacc" tag="' .. TAG .. '" output="' .. accName .. '">' ..
            '<texture unit="1" name="SceneDepthCopy" /></command>'))
        rp:InsertCommand(at + 1, command(
            '<command type="clear" color="0 0 0 0" tag="' .. TAG .. '" output="' .. accName .. '" />'))
    end
    if sunName then
        -- before the first scene pass (after the main clear): the scene's materials read the map this frame
        local at = 0
        for i = 0, rp:GetNumCommands() - 1 do
            local c = rp:GetCommand(i)
            if c and c.type == CMD_SCENEPASS then at = i; break end
        end
        rp:InsertCommand(at, command(
            '<command type="scenepass" pass="spraysun" tag="' .. TAG .. '" output="' .. sunName .. '" />'))
        rp:InsertCommand(at, command(
            '<command type="clear" color="0 0 0 0" tag="' .. TAG .. '" output="' .. sunName .. '" />'))
    end
    return true
end

M.TAG = TAG
return M
