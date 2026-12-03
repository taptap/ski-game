-- The animals of the mountain (Cold Smoke src/08b_deer.js + src/08c_fauna.js), the simulation side: who comes past and
-- when, and how each moves. Pure Lua in the original's coordinates (right-handed, downhill = -z); nothing here touches
-- the engine. FaunaView (scripts/figures/Fauna/FaunaView.lua) draws what Fauna.actors() returns.
--
-- Interface (main.lua):
--   Fauna.init(scene)        once, after SkyRenderer.init: the models (FaunaView). Headless tests skip it.
--   Fauna.update(dt, t)      every frame, after the skier figure (the original's tick runs Deer.update after
--                            Skier.update), with the GAME dt and game time App.t. Reads core.Game (G.s.p / v / speed / r,
--                            G.runT, G.mode), core.Course, and sky.SkyLight's state.sunElev (no eagle by night).
--   Fauna.clear()            a new mountain or a new run: everyone gone, the wait begins again (the original F.reset).
--                            (Not strictly needed: a new Course.setSeed or G.runT going back is noticed by update.)
--   Fauna.spawn(id)          send that kind ('deer' | 'hare' | 'fox' | 'ibex' | 'eagle', or nil = any) past now.
--   Fauna.enabled            false: whoever is here leaves, nobody new comes.
--   Fauna.actors()           the animals to draw this frame (see below).
--   Fauna.onSound            fn(ev), ev = { type = 'hoof', d, side, k } (pass ev to audio/Audio.lua Audio.event).
--   Fauna.onKick             fn(t, pos, vel, k): a kick of snow (the original Spray.kick); pos / vel original frame.
--   Fauna.riders             { {x, y, z, r}, {x, y, z, r} } "keep sharp" spheres for the motion blur (r = 0: unused).
--   Fauna.kinds              { { id, name } } in the original's order.
--   Fauna.pose(i, id, o)     tests: stand animal i of kind id somewhere in a given pose (the original Fauna.pose).
--   Fauna.poseDeer(i, o)     tests: the same for a deer (the original Deer.pose).
--   Fauna.seed(n), Fauna.seedDeer(n)   tests: restart the random streams.
-- Floating origin: nothing to do here (everything is in absolute coordinates; FaunaView subtracts the origin).
--
-- Each actor (a table whose identity is stable while the animal lives):
--   kind     'deer' | 'hare' | 'fox' | 'ibex' | 'eagle'
--   R        model -> world, 1-based column-major 4x4, ABSOLUTE original coordinates, scale included
--   F        F[i + 1] = model-space frame of original bone i (1-based column-major 4x4); skin = R * F * inverse(bind)
--   fade     0..1 how much of it is there (the dithered fade in / out; deer always 1)
--   shadow   bool; the original casts a shadow only while fade > 0.5
--   snow     snow on its back 0..1;  powder: snow on its face 0..1;  antlers (deer): 1 the stag, 0 the hind
--   scale, pos, yaw, fwd, J (joints), st (state), gone

local IO = require("figures.Fauna.IO")
local Deer = require("figures.Fauna.Deer")
local F = require("figures.Fauna.Scheduler")

local Fauna = IO
Fauna.kinds = F.kinds
Fauna.Deer, Fauna.F = Deer, F

-- the engine side (figures/Fauna/FaunaView.lua), loaded by Fauna.init only: the simulation stays pure for headless tests
local View = nil
local CO = nil       -- camera/CameraOut.lua: the floating origin (required by init; UrhoX's require leaves package.loaded empty)

--- Make the animals' models and materials under `scene` (once; after SkyRenderer.init). Without it Fauna.update only
--- simulates (tests).
---@param scene Scene
function Fauna.init(scene)
    local ok, mod = pcall(require, "camera.CameraOut")
    CO = ok and type(mod) == "table" and mod or nil
    View = require("figures.Fauna.FaunaView")
    View.init(scene)
end

local function origin()
    if CO and CO.origin then return CO.origin() end
    return 0.0, 0.0, 0.0
end

--- One frame of every animal. dt: game time step (slow motion included), t: game time (App.t). After Fauna.init it
--- also places the models (floating origin read from camera/CameraOut.lua, updated earlier in the frame).
function Fauna.update(dt, t)
    -- (the original Deer.update: the blur spheres are cleared, the herd runs, then the other kinds and the scheduler)
    local r = IO.riders
    r[1][4] = 0; r[2][4] = 0
    Deer.herdStep(dt, t)
    F.update(dt, t)
    if View then View.update(Fauna.actors(), origin()) end
end

--- Re-place the models now (tests that pose animals between frames; Fauna.update does it every frame).
function Fauna.draw()
    if View then View.update(Fauna.actors(), origin()) end
end

--- Floating-origin shifts need nothing: the simulation is absolute and the models are written from it every frame
--- with the current origin. (Kept so main.lua can treat every world module alike.)
function Fauna.onOriginShift(_, _, _) end

function Fauna.clear() F.reset() end

function Fauna.spawn(id) return F.spawn(id) end

-- Fauna.enabled reads and writes both switches (the original Deer.enabled switches every kind off, Fauna.enabled too)
setmetatable(Fauna, {
    __index = function(_, k) if k == "enabled" then return F.enabled and Deer.enabled end end,
    __newindex = function(t, k, v)
        if k == "enabled" then F.enabled = v and true or false; Deer.enabled = F.enabled else rawset(t, k, v) end
    end,
})

local list = {}
--- The animals to draw this frame (a list reused every call: do not keep it).
function Fauna.actors()
    local n = 0
    for _, a in ipairs(Deer.herd) do if not a.gone and a.R then n = n + 1; list[n] = a end end
    for _, a in ipairs(F.live) do if not a.gone and a.R then n = n + 1; list[n] = a end end
    for i = n + 1, #list do list[i] = nil end
    return list
end

--- The meeting now on (nil: none): { id, t, leave, actors }; Fauna.count[id] meetings so far; Fauna.nextT the run time
--- the next is due.
function Fauna.event() return F.ev end
function Fauna.count() return F.count end
function Fauna.nextT() return F.next end

function Fauna.pose(i, id, o) return F.pose(i, id, o) end
function Fauna.poseDeer(i, o) return Deer.pose(i, o) end
Fauna.posDeer = Fauna.poseDeer
function Fauna.seed(n) F.seed(n) end
function Fauna.seedDeer(n) Deer.seed(n) end

return Fauna
