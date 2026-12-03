-- The few things kept on this device between plays, in place of the original's localStorage keys
-- (coldsmoke.lang, cs.v.ride, cs.q.pick, coldsmoke.skied): one JSON file in the game's own save folder
-- (engine-docs/recipes/file-storage.md; File paths are relative to the per-project, per-user save directory).
--
--   Store.get(key, default)        a setting ('lang', 'ride', 'quality') or a record ('skied')
--   Store.set(key, value)          kept in memory at once; written to disk within 10 s (or at once with Store.flush)
--   Store.flush(force)             write now if anything changed (force: even within the 10 s throttle)
-- Sound on/off is not kept, as in the original.

local Store = {}

local FILE = "coldsmoke.json"
local data = nil          -- the table as read (nil until first use)
local dirty, lastWrite = false, -1e9

local function now()
    return time and time:GetElapsedTime() or os.clock()
end

local function load()
    if data then return data end
    data = {}
    local ok = pcall(function()
        if not (fileSystem and fileSystem:FileExists(FILE)) then return end
        local f = File(FILE, FILE_READ)
        if f and f:IsOpen() then
            local okd, t = pcall(cjson.decode, f:ReadString())
            f:Close()
            if okd and type(t) == "table" then data = t end
        end
    end)
    if not ok then data = {} end
    return data
end

--- Read a kept value.
---@param key string
---@param default any
---@return any
function Store.get(key, default)
    local v = load()[key]
    if v == nil then return default end
    return v
end

--- Keep a value (written to disk by the next flush; at most every 10 s unless forced).
---@param key string
---@param value any
function Store.set(key, value)
    local d = load()
    d[key] = value
    dirty = true
    Store.flush(false)
end

--- Write the file if anything changed. force = true ignores the 10 s throttle (leaving, a setting picked).
---@param force boolean|nil
function Store.flush(force)
    if not dirty or not data then return end
    local t = now()
    if not force and t - lastWrite < 10 then return end
    lastWrite = t
    local ok, err = pcall(function()
        local f = File(FILE, FILE_WRITE)
        if f and f:IsOpen() then
            f:WriteString(cjson.encode(data))
            f:Close()
            dirty = false
        end
    end)
    if not ok then print("[ui.Store] write failed: " .. tostring(err)) end
end

return Store
