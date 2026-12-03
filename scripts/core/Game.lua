-- The Game table G: the run's state shared by every part of the skiing (physics, flight, pose, cameras) and the
-- frame step G.update. Port of the frame of Cold Smoke's src/07_game.js `Game` (L182-L237 fields, L1636-L1657
-- update). The parts live in their own files and install themselves on G when required:
--   core/Physics.lua   G.still, G.reset, G.start, G.step         (07_game.js L182-L655)
--   core/Flight.lua    G.updateFlight                            (L661-L1044)
--   core/Pose.lua      G.updatePose                              (L1046-L1401)
--   camera/ChaseCam.lua G.updateCamera; camera/Views.lua G.viewCam (L1403-L1622, 07b_views.js)
-- This file requires none of them (no require cycles): each part does `local G = require("core.Game")`.
--
-- The tables other modules hold on to (G.s, G.pose, G.root, G.flight, G.cam, G.events) are created here, once, so
-- their identity never changes whatever order the parts load in. Coordinates are the original's (x right, y up,
-- downhill = -z); vectors are 1-based arrays {x, y, z}.
--
-- Time: G.update(dt) takes the GAME frame time, already multiplied by G.timeScale (the slow motion) by the main
-- loop, as 99_main.js tick() does. Input.update takes the REAL frame time and must run before G.update.

local Course = require("core.Course")
local Input = require("core.Input")

local ceil, min, max = math.ceil, math.min, math.max

local GRAV = 9.81
local H = 1 / 120         -- the longest physics step (s of game time)
local ROCK_CAP = 0.3      -- what a boulder is to the body while the physics and the flight forecast ask (Course.rockCap)

---@class SkiGame
---@field onStep (fun(S: table, Hs: number))|nil
---@field afterPose (fun(dt: number))|nil
---@field onJumpCharged fun()|nil
---@field forceTrick string|nil
---@field step (fun(dt: number, u: number))|nil
---@field updateFlight (fun(dt: number, n: integer))|nil
---@field updatePose (fun(dt: number))|nil
---@field updateCamera (fun(dt: number))|nil
---@field viewCam (fun(dt: number, cam: table, pos: number[], f: number[]): boolean)|nil
---@field still fun()|nil
---@field reset (fun(s0: number|nil))|nil
---@field start (fun(o: table|nil))|nil
---@field setRide (fun(r: string))|nil
local G = {
    mode = "title",       -- 'title' | 'run' | 'replay' (93_replay.js) ...
    t = 0.0,              -- game time since start (s, slow motion scaled)
    runT = 0.0,           -- game time since the run started (s)
    timeScale = 1.0,      -- the slow motion: game dt = real dt * timeScale (set by Flight)
    shake = 0.0,          -- camera shake asked for (crash, landing)
    fovKick = 0.0,        -- lens kick asked for (heavy landing)
    events = {},          -- physics events of this frame, consumed and cleared by the main loop (see Physics.lua)
    onStep = nil,         -- fun(S, Hs): called after every physics sub-step (replay recorder)
    afterPose = nil,      -- fun(dt): called after updatePose (the replay writes the recorded pose back)
    dist = 0.0,           -- metres down the mountain (-S.p.z)
    drop = 0.0,           -- metres of height lost since the run's start
    topSpeed = 0.0,       -- best speed of the run (m/s)
    y0 = 0.0,             -- height where the skier was put (G.reset)
    hs = H,               -- the sub-step length used this frame
    stepT = 0.0,          -- game time at the end of the last physics sub-step
    nSteps = 0,           -- physics sub-steps taken this frame
    acc = 0.0,            -- time not yet stepped (always spent whole each frame; G.reset clears it)
    slowMo = 1,           -- how much of the slow motion to apply (0: none) (07_game.js L664)
    forceTrick = nil,     -- tests: the id of the trick to do next (L664)
    titleYaw = -0.05,     -- on the title page the lens looks a little to the left of the valley (L285)
    view = "chase",       -- the current viewpoint (07b_views.js owns it)
    ride = "a",           -- the player's 'ride' setting: 'a' skis, 'b' snowboard (Variants 'ride', 08a_board.js)
    -- installed by the parts (nil until then; G.update skips what is missing)
    step = nil, updateFlight = nil, updatePose = nil, updateCamera = nil, viewCam = nil,
    still = nil, reset = nil, start = nil,
}

--- Whether the snowboard is on (the original's Board.on(): the 'ride' setting). The board's own figure and tricks
--- are a later port; until then the physics' board paths (boardStand, the push) follow this switch.
---@return boolean
function G.boardOn() return G.ride == "b" end

-- ---------------------------------------------------------------- the physics state S (07_game.js L228-L236)
-- Fields the original leaves undefined until first written (mogKe, deep, deepU, fa, faPh, faGrip, faKick, mogTh,
-- mogBk, mogB, mogP, mogL, rusT, sbStand, hv, ...) stay nil here too: readers test them the way the original does.
-- G.still() (Physics.lua) fills in the moves' book-keeping.
G.s = {
    p = { 0, 0, 0 }, v = { 0, 0, 0 }, n = { 0, 1, 0 }, t = { 0, 0, -1 }, r = { 1, 0, 0 },
    h = 0.0, e = 0.0, air = false, airT = 0.0, speed = 0.0, lean = 0.0, leanV = 0.0, beta = 0.0, load = GRAV,
    aReac = 0.0, aSkid = 0.0, aCarve = 0.0, tuck = 0.0, tuckT = 0.0, powder = 0.25, landV = 0.0, crash = 0.0, brush = 0.0,
    u = 0.0, contact = true, hdot = 0.0,
    -- for the others to read: the jump's wind-up 0..1, the player's own tuck 0..1, how airborne 0..1 (smooth), the
    -- phase of the double-pole stroke (0 = none), and how far the legs are folded or reached out (m, E_MIN..E_MAX)
    charge = 0.0, tuckIn = 0.0, airK = 0.0, dp = 0.0, leg = 0.0,
}

-- ---------------------------------------------------------------- body, root, flight, lens (created once here)
-- body language: physical state -> pose parameters (Pose.lua fills it; L658)
G.pose = {
    init = false, lean = 0.0, bal = 0.0, edge = 0.0, crouch = 0.2, tuck = 0.0, air = 0.0, sep = 0.0, headYaw = 0.0,
    lead = 0.0, stance = 0.31, fore = 0.0, fa = 0.0, armL = { 0, 0, 0 }, armR = { 0, 0, 0 }, swing = 0.0, liftL = 0.0,
    liftR = 0.0, pitchL = 0.0, pitchR = 0.0, plantL = 0.0, plantR = 0.0, grabL = 0.0, grabR = 0.0, dp = 0.0, tilt = 0.0,
    rollL = 0.0, rollR = 0.0,
}
-- where the figure stands: feet position, travel direction, snow normal (L659)
G.root = { pos = { 0, 0, 0 }, fwd = { 0, 0, -1 }, nrm = { 0, 1, 0 } }
-- the flight forecast and trick state (Flight.lua fills it; L676)
G.flight = { P = { 0, 0, 0 }, a = { 0, -GRAV, 0 }, q = {}, lip = { 0, 0 }, last = "", last2 = "" }
-- the chase camera's state (camera/ChaseCam.lua; L287) and its wide-picture settings (L240)
G.cam = { pos = { 0, 3, 8 }, yaw = 0.0, roll = 0.0, fov = 1.3, anchor = { 0, 0, 0 }, pitch = -0.2, side = 0.0, gy = 0.0, init = false, fwd = { 0, 0, -1 } }
G.camL = { k = 0.52, kf = 0.74, f0 = 0.98, f1 = 1.18, d0 = 4.3, d1 = 3.8, h0 = 1.35, h1 = 1.1, wd = 1.3, wh = 0.25, wf = 0.06 }

G.H = H
G.GRAV = GRAV
G.ROCK_CAP = ROCK_CAP

-- ---------------------------------------------------------------- the frame (07_game.js L1636-L1654)

--- One frame of the skiing. dt: game time (real dt already multiplied by G.timeScale).
--- In a run the frame's time is cut into ns = clamp(ceil(acc / H), 1, 10) equal sub-steps of at most 1/120 s and
--- spent whole: nothing is carried to the next frame (a carried remainder made the flight stutter as the slow
--- motion eased). Then, whatever the mode: the flight forecast (with Course.rockCap = 0.3), the pose, the
--- replay's afterPose and the camera, each only if installed.
---@param dt number
function G.update(dt)
    G.t = G.t + dt
    local n = 0
    local S = G.s
    if G.mode == "run" then
        G.runT = G.runT + dt
        local acc = G.acc + dt
        local ns = min(max(ceil(acc / H - 1e-6), 1), 10)
        local Hs = acc / ns
        G.hs = Hs
        -- (a boulder or a mound of packed snow beside the run is, to the body, only a low swell while the physics
        -- and the flight forecast ask; the skis and legs below still follow the snow as it is drawn)
        Course.rockCap = ROCK_CAP
        local step = G.step
        if acc > 1e-7 and step then
            for _ = 1, ns do
                step(Hs, Input.u)
                acc = acc - Hs
                n = n + 1
                G.stepT = G.t - max(acc, 0)
                if G.onStep then G.onStep(S, Hs) end
            end
        end
        G.acc = 0.0
        G.dist = -S.p[3]
        G.drop = G.y0 - S.p[2]
        if S.speed > G.topSpeed then G.topSpeed = S.speed end
    end
    Course.rockCap = ROCK_CAP
    G.nSteps = n
    if G.updateFlight then G.updateFlight(dt, n) end
    Course.rockCap = 0
    if G.updatePose then G.updatePose(dt) end
    if G.afterPose then G.afterPose(dt) end
    if G.updateCamera then G.updateCamera(dt) end
end

--- Push an event for this frame's consumers (sound, spray, trees, UI). The main loop dispatches G.events and then
--- clears it in place (`for i = #G.events, 1, -1 do G.events[i] = nil end`), as 99_main.js does after tick.
---@param ev table
function G.push(ev)
    local E = G.events
    E[#E + 1] = ev
end

--- Clear this frame's events in place (the table's identity is kept).
function G.clearEvents()
    local E = G.events
    for i = #E, 1, -1 do E[i] = nil end
end

return G
