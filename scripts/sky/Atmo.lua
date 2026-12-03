-- The CPU mirror of the clear-sky atmosphere: the sun's colour at the ground, the light scattered toward the eye along a
-- view ray, and the sky's irradiance on an upward-facing surface. Port of Cold Smoke's src/02_shaderlib.js `Atmo`
-- (L268-L310), the JS twin of the GPU `SL.atmo` that bakes the sky LUT. Same constants and step counts as the JS
-- (transmit 24 steps, scatter 16 x 5 steps, irradiance 24 cosine-weighted directions), written as scalar Lua: every
-- function takes and returns plain numbers (no vector tables), so it allocates nothing.
--
-- Frame: original coordinates (y up). Directions are unit vectors. `alt` is the observer's height above sea level (m);
-- the ground sphere sits at RE - 2500.
--
--   Atmo.transmit(alt, dx, dy, dz)                -> r, g, b   transmittance from height alt toward d (0 if d hits the ground)
--   Atmo.scatter(dx, dy, dz, sx, sy, sz, alt)     -> r, g, b   in-scattered light along d with the sun toward s (per unit sun)
--   Atmo.irradiance(sx, sy, sz, alt)              -> r, g, b   cosine-weighted upper-hemisphere irradiance (x pi)

local MU = require("core.MathUtil")

local exp, sqrt, cos, sin, abs = math.exp, math.sqrt, math.cos, math.sin, math.abs
-- (the radius of a sample point, sqrt(x*x + y*y + z*z) inline below: the original's v3.len is V8's Math.hypot
-- (MU.jshypot, 0.2 us a call here); the plain sqrt (0.04 us) differs from it in the last bit at most, ~1e-16 relative,
-- and the point lies ~6.4e6 m from the centre: heights and colours agree with the original to ~1e-13. computeLight
-- spends most of its time in these loops.)
local smooth = MU.smooth
local PI = math.pi

local A = {}

local RE, RA = 6360e3, 6460e3
local RG = RE - 2500                                   -- the ground sphere (the observer stands 3200 m above sea level)
local bR0, bR1, bR2 = 5.802e-6, 13.558e-6, 33.1e-6     -- Rayleigh scattering
local bM = 3.996e-6 * 1.6                              -- Mie scattering
local bMe = 4.44e-6 * 1.6                              -- Mie extinction
local bO0, bO1, bO2 = 0.650e-6, 1.881e-6, 0.085e-6     -- ozone absorption
A.RE, A.RA, A.RG = RE, RA, RG

-- ray (origin o, unit direction d) against the sphere of radius r about the planet's centre: near and far distances,
-- or -1, -1 when it misses
local function rs(ox, oy, oz, dx, dy, dz, r)
    local b = ox * dx + oy * dy + oz * dz
    local c = (ox * ox + oy * oy + oz * oz) - r * r
    local h = b * b - c
    if h < 0 then return -1, -1 end
    local s = sqrt(h)
    return -b - s, -b + s
end

-- density of the three media at height h: Rayleigh (scale height 8 km), Mie (1.2 km), ozone (a tent 25 +- 15 km)
local function dens(h)
    local o = 1 - abs(h - 25000) / 15000
    if o < 0 then o = 0 end
    return exp(-h / 8000), exp(-h / 1200), o
end

-- Henyey-Greenstein phase function (the JS `hgf`)
local function hgf(c, g)
    local q = 1 + g * g - 2 * g * c
    if q < 1e-4 then q = 1e-4 end
    return (1 - g * g) / (12.566 * q ^ 1.5)
end

--- Transmittance of the air from height `alt` toward unit direction d (all three colours); 0 when d hits the ground.
---@return number, number, number
function A.transmit(alt, dx, dy, dz)
    local ox, oy, oz = 0, RE + alt, 0
    local _, ta1 = rs(ox, oy, oz, dx, dy, dz, RA)
    local tg0 = rs(ox, oy, oz, dx, dy, dz, RG)
    if tg0 > 0 then return 0, 0, 0 end
    local M = 24
    local dl = ta1 / M
    local od0, od1, od2 = 0.0, 0.0, 0.0
    for j = 0, M - 1 do
        local s = (j + 0.5) * dl
        local px, py, pz = ox + dx * s, oy + dy * s, oz + dz * s
        local d0, d1, d2 = dens(sqrt(px * px + py * py + pz * pz) - RE)
        od0 = od0 + d0 * dl; od1 = od1 + d1 * dl; od2 = od2 + d2 * dl
    end
    return exp(-(bR0 * od0 + bMe * od1 + bO0 * od2)),
        exp(-(bR1 * od0 + bMe * od1 + bO1 * od2)),
        exp(-(bR2 * od0 + bMe * od1 + bO2 * od2))
end

--- Single scattering plus the cheap multiple-scattering term, along unit view direction d from height alt, with the
--- sun toward unit s. Per unit of sun irradiance (the callers multiply by E / pi).
---@return number, number, number
function A.scatter(dx, dy, dz, sx, sy, sz, alt)
    local ox, oy, oz = 0, RE + alt, 0
    local _, ta1 = rs(ox, oy, oz, dx, dy, dz, RA)
    local tg0 = rs(ox, oy, oz, dx, dy, dz, RG)
    local tmax = ta1
    if tg0 > 0 and tg0 < tmax then tmax = tg0 end
    if tmax <= 0 then return 0, 0, 0 end
    local mu = dx * sx + dy * sy + dz * sz
    local pR = 3 / (16 * PI) * (1 + mu * mu)
    local pM = hgf(mu, 0.78) * 0.85 + hgf(mu, 0.35) * 0.15
    local od0, od1, od2 = 0.0, 0.0, 0.0
    local sR0, sR1, sR2 = 0.0, 0.0, 0.0
    local sM0, sM1, sM2 = 0.0, 0.0, 0.0
    local sS0, sS1, sS2 = 0.0, 0.0, 0.0
    local N = 16
    local tPrev = 0.0
    for i = 0, N - 1 do
        local fr = (i + 0.5) / N
        local t = tmax * fr * fr
        local tn = tmax * ((i + 1) / N) ^ 2
        local dt = tn - tPrev
        tPrev = tn
        local px, py, pz = ox + dx * t, oy + dy * t, oz + dz * t
        local d0, d1, d2 = dens(sqrt(px * px + py * py + pz * pz) - RE)
        od0 = od0 + d0 * dt; od1 = od1 + d1 * dt; od2 = od2 + d2 * dt
        local _, tl1 = rs(px, py, pz, sx, sy, sz, RA)
        local tgl0 = rs(px, py, pz, sx, sy, sz, RG)
        local M = 5
        local dl = tl1 / M
        local l0, l1, l2 = 0.0, 0.0, 0.0
        for j = 0, M - 1 do
            local s = (j + 0.5) * dl
            local qx, qy, qz = px + sx * s, py + sy * s, pz + sz * s
            local e0, e1, e2 = dens(sqrt(qx * qx + qy * qy + qz * qz) - RE)
            l0 = l0 + e0 * dl; l1 = l1 + e1 * dl; l2 = l2 + e2 * dl
        end
        local shadow = tgl0 > 0 and 0 or 1
        local mie = bMe * (od1 + l1)
        local a0 = exp(-(bR0 * (od0 + l0) + mie + bO0 * (od2 + l2))) * shadow
        local a1 = exp(-(bR1 * (od0 + l0) + mie + bO1 * (od2 + l2))) * shadow
        local a2 = exp(-(bR2 * (od0 + l0) + mie + bO2 * (od2 + l2))) * shadow
        -- (same operation order as the JS, so the sums agree to the last bit or two)
        sR0 = sR0 + a0 * d0 * dt; sR1 = sR1 + a1 * d0 * dt; sR2 = sR2 + a2 * d0 * dt
        sM0 = sM0 + a0 * d1 * dt; sM1 = sM1 + a1 * d1 * dt; sM2 = sM2 + a2 * d1 * dt
        local r0, m0 = d0 * dt, d1 * dt
        local mie2 = bMe * (od1 + l1 * 0.35)
        sS0 = sS0 + exp(-(bR0 * (od0 + l0 * 0.35) + mie2 + bO0 * (od2 + l2))) * (r0 * bR0 + m0 * bM)
        sS1 = sS1 + exp(-(bR1 * (od0 + l0 * 0.35) + mie2 + bO1 * (od2 + l2))) * (r0 * bR1 + m0 * bM)
        sS2 = sS2 + exp(-(bR2 * (od0 + l0 * 0.35) + mie2 + bO2 * (od2 + l2))) * (r0 * bR2 + m0 * bM)
    end
    local ms = 0.045 * (0.5 + 0.5 * smooth(-0.12, 0.05, sy))
    return sR0 * bR0 * pR + sM0 * bM * pM + sS0 * ms,
        sR1 * bR1 * pR + sM1 * bM * pM + sS1 * ms,
        sR2 * bR2 * pR + sM2 * bM * pM + sS2 * ms
end
local scatter = A.scatter

-- the 24 fixed sample directions of the irradiance integral (golden-angle spiral, cosine-weighted)
local IRR = {}
for i = 0, 23 do
    local u = (i + 0.5) / 24
    local phi = i * 2.399963
    local ct, st = sqrt(1 - u), sqrt(u)
    IRR[#IRR + 1] = { st * cos(phi), ct, st * sin(phi) }
end

--- Cosine-weighted irradiance from the upper hemisphere of sky with the sun toward unit s (x pi, per unit sun).
--- pause (optional) is called after each of the 24 directions (~0.1 ms each): a time-sliced caller yields there.
---@param pause fun()|nil
---@return number, number, number
function A.irradiance(sx, sy, sz, alt, pause)
    local a0, a1, a2 = 0.0, 0.0, 0.0
    for i = 1, #IRR do
        local d = IRR[i]
        local r, g, b = scatter(d[1], d[2], d[3], sx, sy, sz, alt)
        a0 = a0 + r; a1 = a1 + g; a2 = a2 + b
        if pause then pause() end
    end
    local n = #IRR
    return a0 / n * PI, a1 / n * PI, a2 / n * PI
end

return A
