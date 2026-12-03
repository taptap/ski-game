-- The words on screen in Chinese or in English. Port of Cold Smoke's src/00a_i18n.js: the interface is written in
-- Chinese and English is a dictionary laid over it, looked up by the Chinese text itself (ui/Strings_en.lua, generated
-- 1:1 from the original's EN table). A string missing from it shows in Chinese.
--
--   I18N.t(zh)        the text as shown now (English when there is an entry, else the Chinese itself; a key with
--                     spaces round it is trimmed, looked up, and put back in place, as the original)
--   I18N.say(k)       the small toast's key: its upper-case English variant ('say:<k>') when there is one
--   I18N.en()         English is on
--   I18N.set(lang)    'zh' | 'en': switched at once (no restart), kept on this device, subscribers told
--   I18N.on(fn)       fn(lang) after every switch
-- Which language: the player's own pick kept on this device, else the system's language (zh* -> Chinese, everything
-- else English), as the original's browser rule.

local Store = require("ui.Store")
local EN = require("ui.Strings_en")

local I18N = { lang = "zh", EN = EN }
local subs = {}

-- port-only entries (texts the original builds inline or that the port adds); the generated table stays untouched
-- (the wordmark 雪迹 is deliberately absent: it stays Chinese in both languages, as in the original)
local EXTRA = {
    ["GEAR · 滑具"] = "GEAR",          -- (the original added the gear section after its dictionary: it showed Chinese)
}
for k, v in pairs(EXTRA) do if EN[k] == nil then EN[k] = v end end

local function norm(v)
    if v == "zh" or v == "en" then return v end
    return nil
end

local function systemLang()
    local s = ""
    pcall(function() if localization then s = localization:GetSystemLanguage() or "" end end)
    s = string.lower(tostring(s))
    if s:sub(1, 2) == "zh" or s:find("chinese", 1, true) then return "zh" end
    if s == "" then return "zh" end          -- (unknown: the interface's own language)
    return "en"
end

I18N.lang = norm(Store.get("lang")) or systemLang()

function I18N.en() return I18N.lang == "en" end

local function plainReplace(s, from, to)
    local a, b = string.find(s, from, 1, true)
    if not a then return s end
    return s:sub(1, a - 1) .. to .. s:sub(b + 1)
end

--- The text as shown in the current language.
---@param s string|nil
---@return string
function I18N.t(s)
    if s == nil then return "" end
    if I18N.lang ~= "en" then return s end
    local e = EN[s]
    if e ~= nil then return e end
    local tk = s:match("^%s*(.-)%s*$")
    if tk ~= s and EN[tk] ~= nil then return plainReplace(s, tk, EN[tk]) end
    return s
end

--- The key of a small toast ('视角', '山' ...): English upper case where the dictionary has a 'say:' entry.
---@param k string
---@return string
function I18N.say(k)
    if I18N.lang == "en" then return EN["say:" .. k] or I18N.t(k) end
    return k
end

--- Switch the language now; kept on this device; every subscriber rewrites its words.
---@param lang string
function I18N.set(lang)
    lang = norm(lang)
    if not lang or lang == I18N.lang then return end
    I18N.lang = lang
    Store.set("lang", lang)
    Store.flush(true)
    for _, f in ipairs(subs) do
        local ok, err = pcall(f, lang)
        if not ok then print("[ui.I18N] subscriber failed: " .. tostring(err)) end
    end
end

--- Be told of every language switch.
---@param fn fun(lang: string)
function I18N.on(fn) subs[#subs + 1] = fn end

return I18N
