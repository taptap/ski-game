-- The sky's data textures with the mip chain the original gives them (gfx.genMips: Tex.detail, the nebula's texture
-- A). Loaded through the resource cache, PNG textures on this engine come with a single level
-- (scripts/dev/sky/TestMips.lua), which leaves every textureLod(..., lod > 0) of the sky reading full-detail texels:
-- the nebula's eddy fields (lod 4), the cirrus and overcast footprints, the moon's halo.
--   SkyTextures.mipmapped(name) -> Texture2D|nil   linear data (no sRGB), full mip chain (box filter, as
--                                                   Image:GetNextLevel), trilinear, wrap; cached by name
-- Now a thin alias of render/Textures.lua (shared with the vista and the figures).

local Textures = require("render.Textures")

local M = {}

--- A texture with all its mip levels from a PNG resource (linear data, wrap).
---@param name string resource name, e.g. "Textures/Sky/Detail.png"
---@return Texture2D|nil
function M.mipmapped(name)
    return Textures.mipmapped(name)
end

return M
