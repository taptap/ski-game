-- The skier's headlamp: where it sits and where it looks. Port of Cold Smoke's 99_main.js L188-198 (App.state.lampPos /
-- lampDir, App.lookYaw, App.lampTilt 0.07). The lamp sits on the forehead and looks where the skier is looking: down
-- the mountain along the line being skied (the head stays quiet while the skis swing under it), a little below the lie
-- of the slope, so its pool falls a few lengths ahead.
--
-- Its light is not an engine light: as in the original, every material that can be lit by it evaluates
-- SceneAtmo.shaderinc lampLight() (a warm spot in a wide faint flood, 1 / (r^2 + 30) fall-off, no shadows) from the
-- shared globals u_lamp / u_lampDir. sky/SkyRenderer.lua writes those slots from the state this module fills
-- (strength = state.lamp (nil = 1) * SkyLight lampK * 37, i.e. on from dusk). The figure itself takes the lamp's spill
-- on its hands, grips and ski fronts in Skier.shader / SkierParts.shader (SKIER_FS L2045-2048).
--
-- Use (main.lua, every frame after SkierPose.update and before SkyRenderer.update):
--   Headlamp.update(SkierPose.world, G.root, G.s.speed, G.s.v, dt, CameraOut.state)
-- dt is the game frame time (the original damps App.lookYaw with the game's dt).

local MU = require("core.MathUtil")

local sin, cos, atan, sqrt = math.sin, math.cos, math.atan, math.sqrt

local H = {
    tilt = 0.07,          -- App.lampTilt: how far below the lie of the slope it looks (rad)
    lookYaw = nil,        -- App.lookYaw: the smoothed heading it looks along (nil until the first frame)
}

--- Reset the smoothed heading (a new run, a teleport).
function H.reset() H.lookYaw = nil end

--- Place the lamp for this frame. Writes state.lampPos (absolute world, original frame) and state.lampDir (unit).
---@param world table SkierPose.world
---@param root table G.root {pos, fwd, nrm}
---@param speed number G.s.speed (m/s)
---@param v number[] G.s.v, the velocity (original frame)
---@param dt number game frame time (s)
---@param state table CameraOut.state (the original's App.state)
function H.update(world, root, speed, v, dt, state)
    local hb, J = world and world.hb, world and world.J
    if not (hb and J and root) then return end
    local X, Y, Z = world.X, world.Y, world.Z
    -- J.head - 0.11 hb.Z + 0.04 hb.Y in the figure's frame, then into the world about the root
    local hx = J.head[1] - 0.11 * hb.Z[1] + 0.04 * hb.Y[1]
    local hy = J.head[2] - 0.11 * hb.Z[2] + 0.04 * hb.Y[2]
    local hz = J.head[3] - 0.11 * hb.Z[3] + 0.04 * hb.Y[3]
    local p = state.lampPos or {}
    p[1] = root.pos[1] + X[1] * hx + Y[1] * hy + Z[1] * hz
    p[2] = root.pos[2] + X[2] * hx + Y[2] * hy + Z[2] * hz
    p[3] = root.pos[3] + X[3] * hx + Y[3] * hy + Z[3] * hz
    state.lampPos = p
    local vy = (speed or 0) > 1.5 and v and atan(v[1], -v[3]) or 0
    H.lookYaw = MU.damp(H.lookYaw == nil and vy or H.lookYaw, vy * 0.85, 4.5, dt)
    local n = root.nrm
    local h1, h2, h3 = sin(H.lookYaw), 0.0, -cos(H.lookYaw)
    local hn = h1 * n[1] + h2 * n[2] + h3 * n[3]
    local d1, d2, d3 = h1 - n[1] * hn, h2 - n[2] * hn, h3 - n[3] * hn
    local dl = sqrt(d1 * d1 + d2 * d2 + d3 * d3)
    if dl > 0 then d1, d2, d3 = d1 / dl, d2 / dl, d3 / dl end
    local ca, sa = cos(H.tilt), sin(H.tilt)
    local e1, e2, e3 = d1 * ca - n[1] * sa, d2 * ca - n[2] * sa, d3 * ca - n[3] * sa
    local el = sqrt(e1 * e1 + e2 * e2 + e3 * e3)
    local d = state.lampDir or {}
    d[1], d[2], d[3] = e1 / el, e2 / el, e3 / el
    state.lampDir = d
end

return H
