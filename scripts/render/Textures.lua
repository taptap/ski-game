-- File textures with a full mip chain (the original's gfx.genMips).
--
-- Loaded through the resource cache (`cache:GetResource("Texture2D", ...)`) a PNG / JPG gets ONE mip level on this
-- engine: the engine's default texture parameters (EngineRes/Textures/Default.xml) say `<mipmap enable="false"/>`.
-- A sidecar `<name>.xml` with `<mipmap enable="true"/>` would only help on Windows (the element and the load-time
-- mip generation are `_WIN32`-only in Texture.cpp / Texture2D.cpp), so the chain is built here for every platform:
-- Image from the cache -> new Texture2D, SetNumLevels(0), SetData(image) (CPU box filter, Image:GetNextLevel, the
-- same as gl.generateMipmap). Every textureLod(t, uv, k > 0) and every minified texture() then reads the right
-- footprint instead of full-resolution texels (sparkle / aliasing at distance, wrong blur widths).
--
--   Textures.mipmapped(name [, opts]) -> Texture2D|nil
--     name          resource name, e.g. "Textures/Sky/Detail.png"
--     opts.clamp    clamp U / V (default: wrap)
--     opts.srgb     sample as sRGB (default false: linear data, as the cache path loads them)
--   Cached per (name, address mode): every caller gets the same texture object.

local M = {}
local made = {}

---@class MipmappedOpts
---@field clamp boolean|nil
---@field srgb boolean|nil

--- A texture with all its mip levels from an image resource.
---@param name string
---@param opts MipmappedOpts|nil
---@return Texture2D|nil
function M.mipmapped(name, opts)
    local clamp = opts and opts.clamp or false
    local srgb = opts and opts.srgb or false
    local key = name .. (clamp and "|clamp" or "|wrap") .. (srgb and "|srgb" or "")
    local t = made[key]
    if t then return t end
    local img = cache:GetResource("Image", name)
    if not img then
        print("[Textures] ERROR: missing " .. name)
        return nil
    end
    t = Texture2D:new()
    t:SetNumLevels(0)
    t:SetSRGB(srgb)
    t:SetFilterMode(FILTER_TRILINEAR)
    local mode = clamp and ADDRESS_CLAMP or ADDRESS_WRAP
    t:SetAddressMode(COORD_U, mode)
    t:SetAddressMode(COORD_V, mode)
    if not t:SetData(img, true) then
        print("[Textures] ERROR: upload failed " .. name)
        return nil
    end
    made[key] = t
    return t
end

return M
