-- The few drawings urhox-libs/UI does not have, as custom widgets (NanoVG inside Render; clipping only with
-- nvgIntersectScissor), and the text factory every screen uses.
--
--   W.Icon { icon = Icons.x, size = 16, color = {..}, stroke = 1.3 }   an inline SVG icon of the original (line art,
--                     stroke = currentColor): paths (M L H V C S A Z, relative too), circles and rounded rects
--   W.Grad { dir = "v"|"h", stops = { {pos, {r,g,b,a}}, ... } }   a linear gradient of any number of stops (CSS
--                     linear-gradient; the UI's backgroundGradient has two)
--   W.Radial { cx, cy (0..1), stops }   an elliptical radial gradient (the day card's shade)
--   W.Ring { size, width, track = {..}, color = {..}, disc = {..}, k = 0..1 }   the jump's charge ring (conic fill)
--   W.Text { text, face, px, ls (em), color, shadow, align, ... }   a UI.Label in CSS units (px, em)

local UI = require("urhox-libs/UI")
local S = require("ui.Style")

local W = {}

local sqrt, sin, cos, atan, abs, pi, ceil = math.sqrt, math.sin, math.cos, math.atan, math.abs, math.pi, math.ceil

-- ---------------------------------------------------------------- SVG path -> NanoVG

-- tokens of a path's d attribute: command letters and numbers ("M2.5 15.5l5-8", ".5.5", "1e-3")
local function tokenize(d)
    local t, i, n = {}, 1, #d
    while i <= n do
        local c = d:sub(i, i)
        if c:match("[MmLlHhVvCcSsQqTtAaZz]") then
            t[#t + 1] = c; i = i + 1
        elseif c:match("[%d%.%-%+]") then
            local s, e = d:find("^[%+%-]?%d*%.?%d+[eE][%+%-]?%d+", i)
            if not s then s, e = d:find("^[%+%-]?%d*%.?%d*", i) end
            local num = d:sub(s, e)
            -- ("1.5.5" is 1.5 then .5: the pattern above stops at the second dot)
            t[#t + 1] = tonumber(num) or 0
            i = e + 1
        else
            i = i + 1
        end
    end
    return t
end

-- an SVG endpoint arc as cubic Beziers (SVG 1.1 F.6.5 / F.6.6); out: list of {c1x,c1y,c2x,c2y,x,y}
local function arcToBeziers(x1, y1, rx, ry, phi, fa, fs, x2, y2, out)
    if rx == 0 or ry == 0 then out[#out + 1] = { x1, y1, x2, y2, x2, y2 }; return end
    rx, ry = abs(rx), abs(ry)
    local cp, sp = cos(phi), sin(phi)
    local dx, dy = (x1 - x2) / 2, (y1 - y2) / 2
    local x1p, y1p = cp * dx + sp * dy, -sp * dx + cp * dy
    local lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lam > 1 then local s = sqrt(lam); rx, ry = rx * s, ry * s end
    local num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    local den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    local co = sqrt(math.max(0, num / den))
    if fa == fs then co = -co end
    local cxp, cyp = co * rx * y1p / ry, -co * ry * x1p / rx
    local cx = cp * cxp - sp * cyp + (x1 + x2) / 2
    local cy = sp * cxp + cp * cyp + (y1 + y2) / 2
    local function ang(ux, uy, vx, vy)
        local a = atan(ux * vy - uy * vx, ux * vx + uy * vy)
        return a
    end
    local t1 = ang(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    local dt = ang((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if fs == 0 and dt > 0 then dt = dt - 2 * pi elseif fs ~= 0 and dt < 0 then dt = dt + 2 * pi end
    local segs = ceil(abs(dt) / (pi / 2) - 1e-9)
    if segs < 1 then segs = 1 end
    local d = dt / segs
    local k = 4 / 3 * math.tan(d / 4)
    local function pt(t)
        local ct, st = cos(t), sin(t)
        return cx + rx * ct * cp - ry * st * sp, cy + rx * ct * sp + ry * st * cp,
            -rx * st * cp - ry * ct * sp, -rx * st * sp + ry * ct * cp
    end
    local t = t1
    for _ = 1, segs do
        local ax, ay, adx, ady = pt(t)
        local bx, by, bdx, bdy = pt(t + d)
        out[#out + 1] = { ax + k * adx, ay + k * ady, bx - k * bdx, by - k * bdy, bx, by }
        t = t + d
    end
end

--- Parse a path's d into a list of drawing ops in viewBox units: {"M",x,y} {"L",x,y} {"C",c1x,c1y,c2x,c2y,x,y} {"Z"}
---@param d string
---@return table
function W.parsePath(d)
    local t, ops = tokenize(d), {}
    local i, cmd = 1, nil
    local x, y, sx, sy, lcx, lcy = 0, 0, 0, 0, nil, nil
    local function num() local v = t[i]; i = i + 1; return v end
    while i <= #t do
        if type(t[i]) == "string" then cmd = t[i]; i = i + 1 end
        if cmd == nil then break end
        local rel = cmd == cmd:lower()
        local C = cmd:upper()
        local ox, oy = rel and x or 0, rel and y or 0
        if C == "Z" then
            ops[#ops + 1] = { "Z" }; x, y = sx, sy; lcx = nil
            cmd = nil
        elseif type(t[i]) ~= "number" then
            i = i + 1          -- (a command without its numbers: skip it)
        elseif C == "M" then
            x, y = num() + ox, num() + oy; sx, sy = x, y
            ops[#ops + 1] = { "M", x, y }; lcx = nil
            cmd = rel and "l" or "L"          -- (further pairs after a moveto are linetos)
        elseif C == "L" then
            x, y = num() + ox, num() + oy; ops[#ops + 1] = { "L", x, y }; lcx = nil
        elseif C == "H" then
            x = num() + ox; ops[#ops + 1] = { "L", x, y }; lcx = nil
        elseif C == "V" then
            y = num() + oy; ops[#ops + 1] = { "L", x, y }; lcx = nil
        elseif C == "C" then
            local a, b, c, e, f, g = num() + ox, num() + oy, num() + ox, num() + oy, num() + ox, num() + oy
            ops[#ops + 1] = { "C", a, b, c, e, f, g }; x, y = f, g; lcx, lcy = c, e
        elseif C == "S" then
            local a, b = x, y
            if lcx then a, b = 2 * x - lcx, 2 * y - lcy end
            local c, e, f, g = num() + ox, num() + oy, num() + ox, num() + oy
            ops[#ops + 1] = { "C", a, b, c, e, f, g }; x, y = f, g; lcx, lcy = c, e
        elseif C == "Q" then
            local qx, qy, f, g = num() + ox, num() + oy, num() + ox, num() + oy
            ops[#ops + 1] = { "C", x + 2 / 3 * (qx - x), y + 2 / 3 * (qy - y), f + 2 / 3 * (qx - f), g + 2 / 3 * (qy - g), f, g }
            x, y = f, g; lcx = nil
        elseif C == "A" then
            local rx, ry, rot, fa, fs = num(), num(), num(), num(), num()
            local ex, ey = num() + ox, num() + oy
            local bz = {}
            arcToBeziers(x, y, rx, ry, rot * pi / 180, fa, fs, ex, ey, bz)
            for _, b in ipairs(bz) do ops[#ops + 1] = { "C", b[1], b[2], b[3], b[4], b[5], b[6] } end
            x, y = ex, ey; lcx = nil
        else
            i = i + 1
        end
    end
    return ops
end

-- an icon: { vb = {x, y, w, h}, sw = default stroke width, parts = { "d" | {"circle",cx,cy,r} | {"rect",x,y,w,h,rx} } }
-- parsed once and cached on the icon table
local function compiled(icon)
    if icon._ops then return icon._ops end
    local all = {}
    for _, p in ipairs(icon.parts) do
        if type(p) == "string" then all[#all + 1] = { kind = "path", ops = W.parsePath(p) }
        else all[#all + 1] = { kind = p[1], v = p } end
    end
    icon._ops = all
    return all
end

--- Draw an icon into the box (x, y, w, h), its viewBox fitted and centred, stroked in (r, g, b, a).
---@param nvg any
function W.drawIcon(nvg, icon, x, y, w, h, r, g, b, a, strokeW, fill)
    local vb = icon.vb or { 0, 0, 20, 20 }
    local s = math.min(w / vb[3], h / vb[4])
    local ox, oy = x + (w - vb[3] * s) / 2 - vb[1] * s, y + (h - vb[4] * s) / 2 - vb[2] * s
    nvgLineCap(nvg, NVG_ROUND)
    nvgLineJoin(nvg, NVG_ROUND)
    nvgStrokeWidth(nvg, (strokeW or icon.sw or 1.4) * s)
    nvgStrokeColor(nvg, nvgRGBA(r, g, b, a))
    for _, part in ipairs(compiled(icon)) do
        nvgBeginPath(nvg)
        if part.kind == "path" then
            for _, o in ipairs(part.ops) do
                local k = o[1]
                if k == "M" then nvgMoveTo(nvg, ox + o[2] * s, oy + o[3] * s)
                elseif k == "L" then nvgLineTo(nvg, ox + o[2] * s, oy + o[3] * s)
                elseif k == "C" then nvgBezierTo(nvg, ox + o[2] * s, oy + o[3] * s, ox + o[4] * s, oy + o[5] * s, ox + o[6] * s, oy + o[7] * s)
                elseif k == "Z" then nvgClosePath(nvg) end
            end
        elseif part.kind == "circle" then
            local v = part.v
            nvgCircle(nvg, ox + v[2] * s, oy + v[3] * s, v[4] * s)
        elseif part.kind == "rect" then
            local v = part.v
            nvgRoundedRect(nvg, ox + v[2] * s, oy + v[3] * s, v[4] * s, v[5] * s, (v[6] or 0) * s)
        end
        if fill then
            nvgFillColor(nvg, nvgRGBA(r, g, b, a)); nvgFill(nvg)
        end
        nvgStroke(nvg)
    end
end

-- ---------------------------------------------------------------- Icon widget
---@class CsIcon : Widget
local Icon = UI.Widget:Extend("CsIcon")
W.IconClass = Icon

function Icon:Init(props)
    props = props or {}
    local sz = props.size or 16
    props.width = props.width or sz
    props.height = props.height or sz
    props.pointerEvents = props.pointerEvents or "none"
    props.flexShrink = props.flexShrink or 0
    UI.Widget.Init(self, props)
end

--- Change the drawing (nil: draw nothing).
function Icon:SetIcon(icon) self.props.icon = icon end
--- Change the stroke colour {r, g, b, a}.
function Icon:SetColor(c) self.props.color = c end

function Icon:Render(nvg)
    local p = self.props
    if not p.icon then return end
    local l = self:GetAbsoluteLayout()
    local c = p.color or S.SNOW
    W.drawIcon(nvg, p.icon, l.x, l.y, l.w, l.h, c[1], c[2], c[3], c[4] or 255, p.stroke, p.fill)
end

-- ---------------------------------------------------------------- a bar filled to k (the tach, the loading bar) or a
-- rule drawn down to k (the run card's amber line): { k = 0..1, vertical = bool, color, track }
---@class CsBar : Widget
local Bar = UI.Widget:Extend("CsBar")

function Bar:Init(props)
    props = props or {}
    props.pointerEvents = "none"
    props.k = props.k or 0
    UI.Widget.Init(self, props)
end

function Bar:Render(nvg)
    local p = self.props
    local l = self:GetAbsoluteLayout()
    if p.track then
        local t = p.track
        nvgBeginPath(nvg); nvgRect(nvg, l.x, l.y, l.w, l.h); nvgFillColor(nvg, nvgRGBA(t[1], t[2], t[3], t[4])); nvgFill(nvg)
    end
    local k = math.max(0, math.min(1, p.k or 0))
    if k <= 0 then return end
    local c = p.color or S.SUN
    nvgBeginPath(nvg)
    if p.vertical then nvgRect(nvg, l.x, l.y, l.w, l.h * k) else nvgRect(nvg, l.x, l.y, l.w * k, l.h) end
    nvgFillColor(nvg, nvgRGBA(c[1], c[2], c[3], c[4] or 255))
    nvgFill(nvg)
end

---@param props table
---@return CsBar
function W.Bar(props) return Bar(props) end

-- a small filled triangle pointing up (the split line's "a best today")
W.UP = { vb = { 0, 0, 10, 9 }, sw = 0.01, parts = { "M0 9L5 0L10 9z" } }

--- An icon widget.
---@param props table
---@return CsIcon
function W.Icon(props) return Icon(props) end

-- ---------------------------------------------------------------- multi-stop linear gradient
---@class CsGrad : Widget
local Grad = UI.Widget:Extend("CsGrad")

function Grad:Init(props)
    props = props or {}
    props.pointerEvents = props.pointerEvents or "none"
    UI.Widget.Init(self, props)
end

--- Replace the stops: { {pos 0..1, {r,g,b,a}}, ... } in order.
function Grad:SetStops(stops) self.props.stops = stops end

function Grad:Render(nvg)
    local p = self.props
    local st = p.stops
    if not st or #st < 2 then return end
    local l = self:GetAbsoluteLayout()
    local h = p.dir == "h"
    -- (no antialiasing: the fringes of two abutting translucent bands would overlap into a visible seam)
    nvgSave(nvg)
    nvgShapeAntiAlias(nvg, 0)
    for i = 1, #st - 1 do
        local a, b = st[i], st[i + 1]
        local p0, p1 = a[1], b[1]
        if p1 > p0 then
            local ca, cb = a[2], b[2]
            nvgBeginPath(nvg)
            local x0, y0, x1, y1
            if h then
                x0, x1 = l.x + l.w * p0, l.x + l.w * p1
                nvgRect(nvg, x0, l.y, x1 - x0, l.h)
                nvgFillPaint(nvg, nvgLinearGradient(nvg, x0, 0, x1, 0, nvgRGBA(ca[1], ca[2], ca[3], ca[4]), nvgRGBA(cb[1], cb[2], cb[3], cb[4])))
            else
                y0, y1 = l.y + l.h * p0, l.y + l.h * p1
                nvgRect(nvg, l.x, y0, l.w, y1 - y0)
                nvgFillPaint(nvg, nvgLinearGradient(nvg, 0, y0, 0, y1, nvgRGBA(ca[1], ca[2], ca[3], ca[4]), nvgRGBA(cb[1], cb[2], cb[3], cb[4])))
            end
            nvgFill(nvg)
        end
    end
    nvgRestore(nvg)
end

--- A gradient panel (absolute fill by default).
---@param props table
---@return CsGrad
function W.Grad(props) return Grad(props) end

-- ---------------------------------------------------------------- elliptical radial gradient
---@class CsRadial : Widget
local Radial = UI.Widget:Extend("CsRadial")

function Radial:Init(props)
    props = props or {}
    props.pointerEvents = "none"
    UI.Widget.Init(self, props)
end

function Radial:Render(nvg)
    local p = self.props
    local st = p.stops
    if not st or #st < 2 then return end
    local l = self:GetAbsoluteLayout()
    -- (CSS "ellipse at X Y" with farthest-corner: the radii reach the farthest corner, kept in the box's ratio)
    local cx, cy = l.x + l.w * (p.cx or 0.5), l.y + l.h * (p.cy or 0.5)
    local fx = math.max(cx - l.x, l.x + l.w - cx)
    local fy = math.max(cy - l.y, l.y + l.h - cy)
    local rx, ry = fx * math.sqrt(2), fy * math.sqrt(2)
    -- (not clipped to its box: the last stop is transparent, so the shade fades out wherever the ellipse ends, as
    -- the CSS gradient does; a scissor here showed as a hard edge where the estimated box was short)
    nvgSave(nvg)
    nvgTranslate(nvg, cx, cy)
    nvgScale(nvg, 1, ry / rx)
    for i = #st - 1, 1, -1 do
        local a, b = st[i], st[i + 1]
        local ca, cb = a[2], b[2]
        nvgBeginPath(nvg)
        nvgCircle(nvg, 0, 0, rx * b[1])
        if i > 1 then nvgCircle(nvg, 0, 0, rx * a[1]); nvgPathWinding(nvg, NVG_HOLE) end
        nvgFillPaint(nvg, nvgRadialGradient(nvg, 0, 0, rx * a[1], rx * b[1], nvgRGBA(ca[1], ca[2], ca[3], ca[4]), nvgRGBA(cb[1], cb[2], cb[3], cb[4])))
        nvgFill(nvg)
    end
    nvgRestore(nvg)
end

---@param props table
---@return CsRadial
function W.Radial(props) return Radial(props) end

-- ---------------------------------------------------------------- the charge ring (conic fill on a ring)
---@class CsRing : Widget
local Ring = UI.Widget:Extend("CsRing")

function Ring:Init(props)
    props = props or {}
    props.pointerEvents = "none"
    props.k = props.k or 0
    UI.Widget.Init(self, props)
end

--- How full the ring is (0..1).
function Ring:SetK(k) self.props.k = k end

function Ring:Render(nvg)
    local p = self.props
    local l = self:GetAbsoluteLayout()
    local cx, cy = l.x + l.w / 2, l.y + l.h / 2
    local R = math.min(l.w, l.h) / 2
    if p.disc then
        local d = p.disc
        if p.discShadow then
            nvgBeginPath(nvg)
            nvgRect(nvg, cx - R - 20, cy - R - 18, 2 * R + 40, 2 * R + 44)
            nvgFillPaint(nvg, nvgRadialGradient(nvg, cx, cy + 2, R - 2, R + 14, nvgRGBA(5, 8, 13, p.discShadow), nvgRGBA(5, 8, 13, 0)))
            nvgFill(nvg)
        end
        nvgBeginPath(nvg); nvgCircle(nvg, cx, cy, R); nvgFillColor(nvg, nvgRGBA(d[1], d[2], d[3], d[4])); nvgFill(nvg)
    end
    local inset, wdt = p.inset or 0, p.ringWidth or 2
    local r = R - inset - wdt / 2
    nvgStrokeWidth(nvg, wdt)
    nvgLineCap(nvg, NVG_BUTT)
    if p.track then
        local t = p.track
        nvgBeginPath(nvg); nvgCircle(nvg, cx, cy, r); nvgStrokeColor(nvg, nvgRGBA(t[1], t[2], t[3], t[4])); nvgStroke(nvg)
    end
    local k = math.max(0, math.min(1, p.k or 0))
    if k > 0.001 then
        local c = p.color or S.SUN
        local a0 = -pi / 2
        nvgBeginPath(nvg)
        nvgArc(nvg, cx, cy, r, a0, a0 + 2 * pi * math.min(k, 0.9999), NVG_CW)
        nvgStrokeColor(nvg, nvgRGBA(c[1], c[2], c[3], c[4] or 255))
        nvgStroke(nvg)
    end
end

---@param props table
---@return CsRing
function W.Ring(props) return Ring(props) end

-- ---------------------------------------------------------------- text in CSS units
--- A Label sized in CSS px with letter spacing in em; `trail = true` balances the spacing after the last letter with
--- the same before the first, so wide-spaced words sit centred (the original's text-indent / margin-right: -<ls>em).
---@param o table { text, face, px, ls, color, shadow, align, lh, wrap, maxWidth, trail, id, ... }
---@return Label
function W.Text(o)
    local px = o.px or 13
    local props = {
        text = o.text or "",
        fontFamily = o.face or S.F.ui4,
        fontSize = S.fs(px),
        fontColor = o.color or S.SNOW,
        letterSpacing = S.ls(o.ls or 0, px),
        textAlign = o.align or "left",
        lineHeight = o.lh or 1.25,
        pointerEvents = "none",
        flexShrink = 0,
    }
    if o.shadow ~= false then props.textShadow = o.shadow or S.shade() end
    if o.wrap then props.whiteSpace = "normal"; props.wordBreak = "break-word"; props.flexShrink = 1 end
    -- (the spacing after the last letter, balanced by as much before the first: the original's text-indent; a
    -- negative right margin would make Yoga wrap the label)
    if o.trail then props.paddingLeft = S.ls(o.ls or 0, px) end
    for k, v in pairs(o) do
        if props[k] == nil and k ~= "px" and k ~= "ls" and k ~= "face" and k ~= "color" and k ~= "shadow"
            and k ~= "align" and k ~= "lh" and k ~= "wrap" and k ~= "trail" then
            props[k] = v
        end
    end
    return UI.Label(props)
end

--- Restyle a W.Text label (face / px / ls / color) without rebuilding it.
---@param label Label
---@param o table
function W.restyle(label, o)
    local st = {}
    local px = o.px
    if o.face then st.fontFamily = o.face end
    if px then st.fontSize = S.fs(px) end
    if o.ls and px then st.letterSpacing = S.ls(o.ls, px) end
    if o.color then st.fontColor = o.color end
    if o.trail ~= nil and px then st.paddingLeft = o.trail and S.ls(o.ls or 0, px) or 0 end
    label:SetStyle(st)
end

return W
