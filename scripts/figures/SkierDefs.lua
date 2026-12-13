-- The skier figure's constants, ported from Cold Smoke's src/08_skier.js (L8-37 colours and lengths, L29 bones,
-- L124-155 pose defaults and the double-pole stroke, L663-686 seat / head / pack shapes, L1300 cloth / hem).
-- Only the defaults players see: body 'c' (the Tripo mesh), so the body proportions are PROPB for the skis as well as
-- the board (propV() gives 'b' whenever body is 'c'); cloth 'b'.
-- Coordinates are the original's model space: origin on the snow between the skis, +y the snow normal, -z where the
-- skis point, +x the skier's right.

local D = {}

-- ---------------------------------------------------------------- colours (SKIER_LOOK, linear RGB)
D.LOOK = {
    jacket = { alb = { 0.95, 0.255, 0.026 }, sheen = 0.5, cloth = 1, specS = 0.05, specP = 28, gloss = 0 },
    sleeveFore = { alb = { 0.018, 0.030, 0.055 } },
    sleeveBand = { alb = { 0.86, 0.87, 0.85 } },
    glove = { alb = { 0.018, 0.018, 0.020 }, sheen = 0.2, cloth = 0, specS = 0.08, specP = 30, gloss = 0 },
    gloveLeather = { alb = { 0.021, 0.019, 0.018 }, sheen = 0.12, specS = 0.26, specP = 46 },
    gloveBack = { alb = { 0.022, 0.023, 0.027 }, sheen = 0.45, specS = 0.04, specP = 24 },
    gloveBand = { alb = { 0.075, 0.078, 0.085 } },
    gloveTab = { alb = { 0.62, 0.63, 0.62 } },
    pole = { alb = { 0.015, 0.015, 0.015 }, sheen = 0, cloth = 0, specS = 0.6, specP = 80, gloss = 0.08 },
    poleGrip = { alb = { 0.95, 0.255, 0.026 } },
    poleBasket = { alb = { 0.05, 0.055, 0.065 } },
    ski = { alb = { 0.93, 0.78, 0.035 } },
    skiTip = { alb = { 0.42, 0.80, 0.04 } },
    skiMark = { alb = { 0.018, 0.020, 0.026 } },
}

-- ---------------------------------------------------------------- bones (no hierarchy: each is a model-space frame)
-- 0-based indices as the original; Lua arrays of bones are indexed [i + 1].
D.NB = 28
D.B = {
    pelvis = 0, spine = 1, chest = 2, head = 3, uarmL = 4, farmL = 5, handL = 6, uarmR = 7, farmR = 8, handR = 9,
    thighL = 10, shinL = 11, footL = 12, thighR = 13, shinR = 14, footR = 15, poleL = 16, poleR = 17, kneeL = 18,
    kneeR = 19, elbowL = 20, elbowR = 21, seatL = 22, seatR = 23, shL = 24, shR = 25, neck = 26, tail = 27,
}
D.BONE_NAMES = {}
for k, v in pairs(D.B) do D.BONE_NAMES[v + 1] = k end
-- the bones solve() writes a frame for (the rest are helpers made in skinMats)
D.PRIMARY = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 26 }

-- ---------------------------------------------------------------- lengths (m): a 1.76 m adult in ski boots on bindings
D.LEN0 = { thigh = 0.43, shin = 0.43, uarm = 0.30, farm = 0.26, grip = 0.075, hipW = 0.09, hipD = 0.05, shW = 0.185, shD = 0.05,
    ankle = 0.16, spine = 0.25, chest = 0.25, neck = 0.085, head = 0.065, pole = 1.14, basket = 1.05 }
-- (身体比例 b: legs 3.5 cm shorter, boots 1.5 cm lower, trunk 2 cm longer, shoulders 2 cm lower)
D.PROPB = { thigh = 0.415, shin = 0.41, ankle = 0.145, spine = 0.27, shD = 0.07 }
-- The body (-skier=classic | anime launch option, default anime; figures/SkierView.lua draws it). The anime body
-- (tools/bake/bake_skier_fbx.js) has her own arms and shoulders, measured off her mesh: stretched to the classic
-- lengths her short puffy sleeves came out long and thick, and the classic shoulder sat 2.8 cm higher under the neck
-- than hers, which shrugged them. Her legs and trunk keep PROPB. The bind pose is solve(P0) with these lengths
-- (SkierPose), baked into her model from assets/Data/Figures/anime_bind.json (scripts/dev/DumpBind.lua).
D.BODIES = { classic = true, anime = true }
D.BODY = "anime"
for _, a in ipairs(GetArguments and GetArguments() or {}) do
    local name = a:match("^%-skier=(.+)$")
    if name then
        if D.BODIES[name] then D.BODY = name else print("[skier] unknown -skier=" .. name .. ", using " .. D.BODY) end
    end
end
D.PROP_ANIME = { uarm = 0.209, farm = 0.168, grip = 0.096, shW = 0.148, shD = 0.089 }
D.LEN = {}
for k, v in pairs(D.LEN0) do D.LEN[k] = v end
for k, v in pairs(D.PROPB) do D.LEN[k] = v end
if D.BODY == "anime" then
    for k, v in pairs(D.PROP_ANIME) do D.LEN[k] = v end
end
D.PROP = "b"

-- ---------------------------------------------------------------- the pose's defaults (P0) and the stateless sec (SEC0)
D.CHG_H, D.LND_H = 0.20, 0.12
D.P0 = { lean = 0, edge = 0, crouch = 0.21, tuck = 0, air = 0, sep = 0, headYaw = 0, lead = 0, stance = 0.31, fore = 0, fa = 0,
    armL = { 0, 0, 0 }, armR = { 0, 0, 0 }, swing = 0, liftL = 0, liftR = 0, pitchL = 0, pitchR = 0, plantL = 0, plantR = 0, dp = 0,
    dpn = 0, chg = 0, sepQ = 0, hdQ = 0, grabL = 0, grabR = 0 }
-- the order the original copies P0 in (Skier.update: `for (const k in P0) cur[k] = P0[k]`)
D.P0_KEYS = { "lean", "edge", "crouch", "tuck", "air", "sep", "headYaw", "lead", "stance", "fore", "fa", "armL", "armR", "swing",
    "liftL", "liftR", "pitchL", "pitchR", "plantL", "plantR", "dp", "dpn", "chg", "sepQ", "hdQ", "grabL", "grabR" }

--- A fresh stateless sec, as the original's SEC0 (`solve(p)` without a sec): no frame number, no step, nothing kept.
function D.newSec0()
    return { ct = 0, cf = 0, roll = 0, yaw = 0, hand = { 0, 0, 0 }, head = 0, drop = 0, dp = nil, pl = nil, idle = nil }
end

-- ---------------------------------------------------------------- the double-pole stroke (pose.dp = phase)
D.DP = { PLANT = 0.22, REL = 0.62, T = 0.95, V = 3.5, TIPY = -0.04 }
local DPK = { 0, 0.10, 0.22, 0.42, 0.62, 0.72, 0.86, 1 }
local function dpKeys(v)
    local o = {}
    for i = 1, #DPK do o[i] = { DPK[i], v[i] } end
    return o
end
D.DP_C = dpKeys({ 0, -0.10, -0.03, 0.14, 0.25, 0.20, 0.07, 0 })       -- legs: taller in the reach, knees give in the drive
D.DP_H = dpKeys({ 0, -0.07, 0.10, 0.42, 0.60, 0.54, 0.18, 0 })        -- trunk hinges forward at the hips
D.DP_A = dpKeys({ 0, -0.02, 0.03, 0.18, 0.24, 0.18, 0.05, 0 })        -- and the abdomen crunches
D.DP_Z = dpKeys({ 0, -0.02, -0.03, 0.02, 0.06, 0.05, 0.015, 0 })      -- hips: forward over the poles, then back
-- where the hand rides while the tip is held by the snow (right hand; y above the snow)
D.DP_LOCUS = { { 0, { 0.255, 1.055, -0.56 } }, { 0.30, { 0.280, 0.905, -0.40 } }, { 0.58, { 0.300, 0.735, -0.18 } },
    { 0.82, { 0.295, 0.645, 0.02 } }, { 1, { 0.285, 0.615, 0.16 } } }
-- (新求解器: the same path, a centimetre and a half wider past the thigh and hip, with one more point beyond each end,
-- the mirror of the one inside it, so the path is entered and left at the speed it is travelled at)
do
    local add = { 0, 0, 0.008, 0.015, 0.01 }
    local L = {}
    for i, k in ipairs(D.DP_LOCUS) do L[i] = { k[1], { k[2][1] + add[i], k[2][2], k[2][3] } } end
    local n = #L
    local function mir(a, b, t) return { t, { 2 * a[2][1] - b[2][1], 2 * a[2][2] - b[2][2], 2 * a[2][3] - b[2][3] } } end
    local o = { mir(L[1], L[2], -L[2][1]) }
    for i = 1, n do o[#o + 1] = L[i] end
    o[#o + 1] = mir(L[n], L[n - 1], 2 * L[n][1] - L[n - 1][1])
    D.DP_LOCUS2 = o
end

-- ---------------------------------------------------------------- shapes (model space of their bones)
D.SEATC = { 0, -0.085, 0.052 }      -- the middle of the seat, in the pelvis frame (the jacket's tail turns about it)
D.HEMP = { 0, 0.08, 0.05 }          -- the pivot of the back hem's swing, pelvis frame
D.CLOTH_B = { 1, 1, 1 }             -- cloth 'b': crease, sheen, how freely the hem moves (clo.h)
-- the helmet, in its own frame (x right, y up, -z forward): ellipsoids (centre, radii), the face cut (box: centre,
-- half sizes, rounding), the goggles' band (gy, gz, gr, gt, gh, ga), strap height, rim, face, chin
D.HEAD = { shell = { 0, 0.004, 0.014, 0.106, 0.105, 0.133 }, ear = { 0.088, -0.050, 0.020, 0.028, 0.050, 0.054 },
    brim = { 0, 0.032, -0.100, 0.080, 0.009, 0.030 }, cut = { 0, -0.078, -0.125, 0.074, 0.080, 0.085, 0.024 }, gy = -0.020,
    gz = -0.015, gr = 0.114, gt = 0.006, gh = 0.042, ga = 1.2, sh = 0.0145, rim = -0.072, face = { 0, -0.028, -0.004, 0.078, 0.088, 0.096 },
    chin = { 0, -0.075, -0.040 }, chinR = 0.064 }
-- the pack, in the chest's frame: a rounded box, a lid, a front pocket (centre, half sizes or radii, rounding)
D.PACK = { box = { 0, -0.055, 0.180, 0.122, 0.195, 0.062, 0.055 }, lid = { 0, 0.125, 0.170, 0.112, 0.07, 0.068 },
    pocket = { 0, -0.12, 0.250, 0.08, 0.085, 0.018, 0.018 }, k = { 0.035, 0.02 } }
D.GAUNT = { len = 0.072, r0 = 0.054, r1 = 0.049 }

-- ---------------------------------------------------------------- the input smoothing (Skier.update flow)
D.FLOW = { "crouch", "tuck", "air", "grabL", "grabR", "fa", "fore", "sep", "swing", "liftL", "liftR", "pitchL", "pitchR",
    "rollL", "rollR", "lead", "stance", "headYaw", "bal" }

return D
