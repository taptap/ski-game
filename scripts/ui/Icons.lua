-- The original's inline SVG icons (template.html, 19_ui.js CLK_ICON / VIEW_ICON / layoutB), as path data for
-- ui/Widgets.lua drawIcon. vb = viewBox, sw = the stroke width the original's CSS gives that group.

local I = {}

local function icon(vb, sw, parts) return { vb = vb, sw = sw, parts = parts } end
local V20, V16, V30 = { 0, 0, 20, 20 }, { 0, 0, 16, 16 }, { 0, 0, 30, 22 }

-- the corner capsule (#bar svg: stroke-width 1.45)
I.menu = icon(V20, 1.45, { "M4 6h12M4 10h12M4 14h12" })
I.soundOn = icon(V20, 1.45, { "M3 7.6h2.6L9.4 4.4v11.2L5.6 12.4H3z", "M12.4 7.4a3.6 3.6 0 0 1 0 5.2M14.6 5.2a6.6 6.6 0 0 1 0 9.6" })
I.soundOff = icon(V20, 1.45, { "M3 7.6h2.6L9.4 4.4v11.2L5.6 12.4H3z", "M12.6 7.6l4.4 4.8M17 7.6l-4.4 4.8" })
I.fsOut = icon(V20, 1.45, { "M3.5 7.5v-4h4M12.5 3.5h4v4M16.5 12.5v4h-4M7.5 16.5h-4v-4" })
I.fsIn = icon(V20, 1.45, { "M7.5 3.5v4h-4M16.5 7.5h-4v-4M12.5 16.5v-4h4M3.5 12.5h4v4" })

-- the title's small buttons (.cta .more svg: stroke-width 1.5)
I.mountain = icon(V20, 1.5, { "M2.5 15.5l5-8 3 4.5 2-3 5 6.5z" })
I.daily = icon(V20, 1.5, { "M2.5 15.5l5-8 3 4.5 2-3 5 6.5z", { "circle", 14.5, 4.5, 1.6 } })
I.rank = icon(V20, 1.5, { "M6 3.5h8v4a4 4 0 0 1-8 0z", "M6 5H3.5v1.2A2.8 2.8 0 0 0 6.3 9M14 5h2.5v1.2A2.8 2.8 0 0 1 13.7 9M10 11.5v3M7 16.5h6" })
I.settings = icon(V20, 1.5, { { "circle", 10, 10, 2.6 }, "M10 2.5v2.2M10 15.3v2.2M2.5 10h2.2M15.3 10h2.2M4.7 4.7l1.6 1.6M13.7 13.7l1.6 1.6M4.7 15.3l1.6-1.6M13.7 6.3l1.6-1.6" })
I.camera = icon(V20, 1.5, { { "rect", 2.5, 6, 11, 9, 2 }, "M13.5 9l4-2.2v7.4l-4-2.2" })
I.keys = icon(V20, 1.5, { { "rect", 2.5, 5.5, 15, 9, 2 }, "M5.5 8.5h1M9.5 8.5h1M13.5 8.5h1M6.5 11.5h7" })
I.scene = icon(V20, 1.5, { { "circle", 10, 10, 3.4 }, "M10 2.5v2M10 15.5v2M2.5 10h2M15.5 10h2M4.7 4.7l1.4 1.4M13.9 13.9l1.4 1.4M4.7 15.3l1.4-1.4M13.9 6.1l1.4-1.4" })

-- 返回 (menu nav .back svg: stroke-width 1.8)
I.back = icon(V20, 1.8, { "M12.5 4.5L7 10l5.5 5.5" })

-- the view button over the jump (#vw svg: 1.4)
I.view = icon(V20, 1.4, { { "rect", 2.5, 6, 11, 9, 2 }, "M13.5 9l4-2.2v7.4l-4-2.2" })

-- the clock's weather (#clock svg: 16 px, stroke 1.3)
I.clk = {
    clear = icon(V16, 1.3, { { "circle", 8, 8, 2.4 }, "M8 1.6v1.5M8 12.9v1.5M1.6 8h1.5M12.9 8h1.5M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M3.4 12.6l1.1-1.1M11.5 4.5l1.1-1.1" }),
    light = icon(V16, 1.3, { "M8 1.5v13M2.2 4.6l11.6 6.8M2.2 11.4L13.8 4.6" }),
    heavy = icon(V16, 1.3, { "M8 1.2v13.6M1.6 4.2l12.8 7.6M1.6 11.8L14.4 4.2" }),
    aurora = icon(V16, 1.3, { "M3.2 13.2c1.4-4.2 2.2-6.4 2.4-8.2M8 13.4c.7-5.2 1.3-7.6 1.5-9.4M12.6 13c.9-3.6 1.5-5.4 1.7-7.6" }),
}

-- where the lens stands round the figure (19_ui.js VIEW_ICON; tiles: 30x22, stroke 1.3)
I.views = {
    chase = icon(V30, 1.3, { { "circle", 15, 6.5, 2.4 }, "M15 9v6.5M11 19h8" }),
    fp = icon(V30, 1.3, { "M3 11c4-6 20-6 24 0-4 6-20 6-24 0z", { "circle", 15, 11, 3 } }),
    tips = icon(V30, 1.3, { "M9 21l3-17M21 21l-3-17" }),
    low = icon(V30, 1.3, { "M2 18h26", { "circle", 18, 9, 2 }, "M18 11v5M5 16l4-2" }),
    high = icon(V30, 1.3, { "M15 2v6M12 5l3 3 3-3", { "circle", 15, 15, 2.4 }, "M8 20h14" }),
    left = icon(V30, 1.3, { "M3 11h6M6 8l3 3-3 3", { "circle", 19, 7, 2.2 }, "M19 9v7M15 19h8" }),
    right = icon(V30, 1.3, { "M27 11h-6M24 8l-3 3 3 3", { "circle", 11, 7, 2.2 }, "M11 9v7M7 19h8" }),
    front = icon(V30, 1.3, { { "circle", 15, 7, 2.6 }, "M15 10v6M10 12l5-2 5 2M11 19h8" }),
    far = icon(V30, 1.3, { { "circle", 15, 11, 7 }, "M15 2v4M15 16v4M6 11h4M20 11h4" }),
}

-- the photo mode's arrows (later: the photo port)
I.up = icon(V20, 1.6, { "M5 12.5l5-5 5 5" })
I.down = icon(V20, 1.6, { "M5 7.5l5 5 5-5" })

return I
