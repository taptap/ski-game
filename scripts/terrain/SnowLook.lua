-- The new snow's look switches and the run table (port of 04b_snow.js, Variants 'snowr' b with snr2 / snr4 / snr6 on
-- and 'glint' b: the defaults players see). The terrain shader asks u_sf / u_sg which parts are on and reads the run's
-- lie from a 16-row table (u_ct[16], along z) that this module fills every frame. Tracks read SnowLook.trackK for
-- the berm a ski squeezes up.
--
-- Uniforms (original frame, render space = world minus the floating origin):
--   sf = (fine glints 'glint' b, soft glints snr2, 0, 0)
--   sg = (groomed run snr6, berms snr4, Quality 'tsh', Quality tier)
--   sn = (z of the table's first row, 1 / its spacing (negative: the run goes toward -z), table on, 0)
--   ct[i] = (centre of the run - origin x, half width, powder, ridge)

local Course = require("core.Course")
local MU = require("core.MathUtil")
local isnan = MU.isnan

local S = { N = 16, DZ = 50, BACK = 100 }

-- the parts that are on (all defaults on); quality tier 0 = 高
S.parts = { snr2 = true, snr4 = true, snr6 = true }
S.fineGlints = true
S.tier = 0
S.tsh = 0

S.sf = { 0.0, 0.0, 0.0, 0.0 }
S.sg = { 0.0, 0.0, 0.0, 0.0 }
S.sn = { 0.0, 0.0, 0.0, 0.0 }
S.ct = {}
for i = 1, S.N do S.ct[i] = { 0.0, 40.0, 0.0, 0.0 } end

local row = {}

--- Fill the uniforms for this frame (SnowLook.frame).
---@param ox number floating origin x (original frame)
---@param oz number floating origin z
---@param atZ number camera z (original frame, absolute)
function S.frame(ox, oz, atZ)
    local sf, sg, sn = S.sf, S.sg, S.sn
    sf[1] = S.fineGlints and 1 or 0
    sf[2] = S.parts.snr2 and 1 or 0
    sg[1] = S.parts.snr6 and 1 or 0     -- (the shader leaves it out at 流畅: sg.w < 1.5)
    sg[2] = S.parts.snr4 and 1 or 0
    sg[3] = S.tsh
    sg[4] = S.tier
    sn[3] = sg[1]
    if sg[1] == 0 then return S end
    -- the table: from BACK m behind the camera on down the run (the run goes toward -z)
    local z0 = atZ + S.BACK
    sn[1] = z0 - oz
    sn[2] = -1 / S.DZ
    for i = 1, S.N do
        local c = Course.at(math.max(0, -(z0 - (i - 1) * S.DZ)), row)
        local u = S.ct[i]
        -- (never a NaN into the shader: the row keeps its last values. Exact test, this VM's `x == x` is true for a NaN;
        -- the sum is NaN only if a field is, or for +inf + -inf, so one test in the common case)
        if not (isnan(c.cx + c.hw + c.powder + c.ridge)
            and (isnan(c.cx) or isnan(c.hw) or isnan(c.powder) or isnan(c.ridge))) then
            u[1], u[2], u[3], u[4] = c.cx - ox, c.hw, c.powder, c.ridge
        end
    end
    return S
end

--- How much of a berm a ski squeezes up along its sides (0..1), nil when snr4 is off (SnowLook.trackK).
---@return table|nil
function S.trackK(x, z)
    if not S.parts.snr4 then return nil end
    local c = Course.at(math.max(0, -z), row)
    local off = MU.clamp((math.abs(x - c.cx) - c.hw) / 6, 0, 1)
    local pw = math.max(c.powder, off)
    return { berm = (0.8 - 0.25 * pw) * (1 - 0.5 * c.ridge) }
end

return S
