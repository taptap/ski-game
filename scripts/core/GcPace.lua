-- The Lua collector paced by the frame, so no frame pays a whole collection.
--
-- The engine runs the game's Lua state in generational mode (LuaScript.cpp: LUA_GCGEN unless the project's
-- engine.json turns on lua.idle_gc). Its major collections are stop-the-world: with this game's live heap (30-60 MB)
-- and ~200 KB of garbage a frame, every few seconds one frame paid 10-36 ms (docs/port/verify-fixes.md, "Left /
-- found"; docs/port/verify-quality.md part B). Here the state is switched to the incremental collector with the
-- automatic steps held back (collectgarbage("stop")), and the cycle is advanced at the end of each frame, a little
-- at a time: each frame's share is in proportion to what the frame allocated (pay as you go, x KEEP_AHEAD so the
-- cycle finishes well before the heap doubles), with a time budget, and a new cycle starts once the heap has grown
-- by PAUSE since the last one ended. Only the collector's atomic step (re-marking, weak tables) is indivisible.
--
-- Use (scripts/main.lua, lines marked "-- GC"):
--   GcPace.init()       once in Start(). It then runs itself at the end of every frame (its own EndFrame receiver,
--                       after the update, the UI and the render have made the frame's garbage), so an early return
--                       in HandleUpdate (a photo being framed, a pause) can never leave the stopped collector idle.
--   GcPace.frame()      the same step by hand (benches that drive it themselves: GcPace.init({ manual = true }))
-- Command line (tests): -gc=gen keeps the engine's generational mode, -gc=inc Lua's own incremental pacing.
-- GcPace.stats: { cycles, stepMs (last frame), maxStepMs, heapKB, phase }

local GcPace = {}

GcPace.PAUSE = 1.6          -- a new cycle once the heap is this many times what the last cycle left
GcPace.KEEP_AHEAD = 3.0     -- collector work a frame, in KB of "step" (at STEPMUL), per KB the frame allocated
GcPace.MIN_KB = 64          -- at least this much work a frame while a cycle runs (frames that allocate little)
GcPace.STEPMUL = 50          -- Lua's stepmul for the paced mode (KEEP_AHEAD x STEPMUL = 150 % of Lua's default pace)
GcPace.BUDGET_MS = 1.5      -- stop a frame's stepping after this long (the cycle then finishes in later frames)
GcPace.HARD_X = 3.0         -- the heap past this many times the last cycle's result: no budget (catch up)
GcPace.SLICE_KB = 1         -- one collectgarbage("step", n): small enough that the budget check can stop a frame's work

GcPace.mode = "pace"
GcPace.stats = { cycles = 0, stepMs = 0.0, maxStepMs = 0.0, heapKB = 0.0, running = false, base = 0.0 }

local count, step = function() return collectgarbage("count") end, function(kb) return collectgarbage("step", kb) end
local clock = os.clock
local lastKB = 0.0
local baseKB = 0.0        -- the heap when the last cycle ended
local running = false
local started = false
local logSlices = false   -- (-gclog: print every slice of 2 ms or more)
---@type Node
local eventNode_          -- (module-level: the receiver must not be collected)

local function argGc()
    if not GetArguments then return nil end
    for _, a in ipairs(GetArguments()) do
        local v = a:match("^%-gc=(%a+)$")
        if v then return v end
    end
    return nil
end

--- Switch the collector over (once, in Start()). opts.manual: do not subscribe; the caller calls GcPace.frame().
---@param opts table|nil
function GcPace.init(opts)
    local m = argGc() or "pace"
    for _, a in ipairs(GetArguments and GetArguments() or {}) do
        if a == "-gclog" then logSlices = true end
    end
    GcPace.mode = m
    if m == "gen" then
        collectgarbage("generational")
    elseif m == "inc" then
        collectgarbage("incremental")
        collectgarbage("restart")
    else
        GcPace.mode = "pace"
        -- (incremental; STEPMUL sets how much one KB of "step" does: 50 keeps a 1 KB slice under ~1 ms even where it
        -- frees thousands of objects; the automatic steps are off)
        collectgarbage("incremental", 200, GcPace.STEPMUL, 13)
        collectgarbage("stop")
        -- finish whatever is half done, so the first measured cycle starts clean
        collectgarbage("collect")
        collectgarbage("stop")
        baseKB = count()
        lastKB = baseKB
        running = false
    end
    started = true
    if GcPace.mode == "pace" and not (opts and opts.manual) and not eventNode_ then
        eventNode_ = Node()
        local receiver = eventNode_:CreateScriptObject("LuaScriptObject")
        receiver:SubscribeToEvent("EndFrame", function() GcPace.frame() end)
    end
    print(string.format("[GcPace] mode %s, heap %.0f KB", GcPace.mode, count()))
end

--- Once a frame, last: advance the cycle by this frame's share.
function GcPace.frame()
    if not started or GcPace.mode ~= "pace" then return end
    local st = GcPace.stats
    local kb = count()
    local alloc = kb - lastKB
    if alloc < 0 then alloc = 0 end
    if not running and kb >= baseKB * GcPace.PAUSE then running = true end
    local ms = 0.0
    if running then
        local work = math.max(GcPace.MIN_KB, alloc * GcPace.KEEP_AHEAD)
        local hard = kb > baseKB * GcPace.HARD_X
        local t0 = clock()
        -- in slices of SLICE_KB of work, so the budget can stop it part way
        local slice = GcPace.SLICE_KB
        while work > 0 do
            work = work - slice
            local s0, k0 = logSlices and clock(), logSlices and count()
            local ended = step(slice)
            if logSlices then
                local sm = (clock() - s0) * 1000
                if sm >= 2 then
                    print(string.format("[GcPace] slice %.0f ms, heap %+.0f KB%s", sm, count() - k0,
                        ended and " (cycle end)" or ""))
                end
            end
            if ended then
                -- a cycle ended (collectgarbage("step") returns true at the end of a cycle)
                running = false
                baseKB = count()
                st.cycles = st.cycles + 1
                break
            end
            if not hard and (clock() - t0) * 1000 >= GcPace.BUDGET_MS then break end
        end
        ms = (clock() - t0) * 1000
    end
    lastKB = count()
    st.stepMs = ms
    if ms > st.maxStepMs then st.maxStepMs = ms end
    st.heapKB = lastKB
    st.running = running
    st.base = baseKB
end

return GcPace
