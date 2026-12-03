-- What the animals hand to the rest of the game, shared by Deer.lua and Scheduler.lua. This table is also the public
-- face of the animals (figures/Fauna/Fauna.lua adds its functions to it), so `Fauna.onSound = fn` sets the hook here.
--   onSound(ev)              ev = { type = 'hoof', d = metres, side = -1 | 1, k = loudness } (the original Sound.event)
--   onKick(t, pos, vel, k)   a kick of snow (the original Spray.kick): t game time, pos / vel {x, y, z} original frame
--   riders                   the original Post.riders: two slots { x, y, z, r } (absolute original coordinates; r = 0:
--                            unused) for the motion blur's "keep this sharp" spheres; cleared every frame
--   sunElev                  optional override of the sun's elevation (rad) for tests; otherwise sky.SkyLight's state

local IO = {
    riders = { { 0.0, 0.0, 0.0, 0.0 }, { 0.0, 0.0, 0.0, 0.0 } },   -- TODO(port): no reader until the motion blur port
    onSound = nil,
    onKick = nil,                                                 -- set by fx/Spray.lua Spray.init (Spray.kick)
    sunElev = nil,
}

function IO.sound(ev)
    local f = IO.onSound
    if f then f(ev) end
end

function IO.kick(t, pos, vel, k)
    local f = IO.onKick
    if f then f(t, pos, vel, k) end
end

--- The sun's elevation if anything knows it (nil: no sky, which the original takes as day)
function IO.sunElevation()
    if IO.sunElev ~= nil then return IO.sunElev end
    local SL = package.loaded["sky.SkyLight"]
    if type(SL) == "table" and type(SL.state) == "table" then return SL.state.sunElev end
    return nil
end

return IO
