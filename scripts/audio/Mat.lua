-- Mat: the sound's source material, baked from the original code by tools/audio/bake_materials.js (bit for bit the
-- buffers src/18_sound.js material() and the thunder of src/05b_weather.js make at 44.1 kHz, stored as 16-bit WAV
-- scaled by a power of two). See scripts/audio/MaterialInfo.lua for the files and their gains.
--
--   Mat.load()                 load every file once (cheap: WAV, no synthesis)
--   Mat.info[key]              { file, gain, frames, channels, rate, ... }
--   Mat.sound(key)             the Sound as stored (stereo or mono; shared resource)
--   Mat.mono(key, c, looped)   a mono Sound of channel c (0 left, 1 right), made once
--   Mat.buffer(key, c)         channel c as an AudioBuffer at the original level (gain applied), made once
--   Mat.segment(key, c, from, frames)  `frames` samples of channel c from frame `from` (wrapping round the loop)
--   Mat.lfo[c][i]              the original's slow random curve M.lfo (c = 1, 2; i = 0..4095), unit variance
--   Mat.lfoAt(c, x)            channel c at lfo position x (linear interpolation, as a BufferSource plays it)
--   Mat.lfoMono(x)             both channels averaged (what an AudioParam input hears of the stereo curve)

local INFO = require("audio.MaterialInfo")

local floor = math.floor

local Mat = { info = INFO, lfo = { {}, {} }, LFO_N = 4096 }
local sounds, monos, buffers = {}, {}, {}

--- Load the stored Sounds and the lfo curve. Safe to call more than once.
function Mat.load()
    if Mat.loaded then return end
    for key, inf in pairs(INFO) do
        local s = cache:GetResource("Sound", inf.file)
        if not s then error("audio: missing material " .. inf.file) end
        sounds[key] = s
    end
    local g = INFO.lfo.gain
    for c = 0, 1 do
        local b = AudioBuffer:FromSound(sounds.lfo, c)
        local t = Mat.lfo[c + 1]
        for i = 0, Mat.LFO_N - 1 do t[i] = b:GetSample(i) * g end
        b:Release()
    end
    Mat.loaded = true
end

---@param key string
---@return Sound
function Mat.sound(key) return sounds[key] end

--- A mono Sound holding channel c of a material (as stored: multiply by Mat.info[key].gain when playing).
---@param key string
---@param c integer
---@param looped boolean|nil
---@return Sound
function Mat.mono(key, c, looped)
    local id = key .. "/" .. c .. (looped and "L" or "")
    local s = monos[id]
    if not s then
        local src = sounds[key]
        if INFO[key].channels == 1 then
            if looped then src.looped = true end
            s = src
        else
            local b = AudioBuffer:FromSound(src, c)
            s = b:ToSound(nil, looped == true)
            b:Release()
        end
        monos[id] = s
    end
    return s
end

--- Channel c of a material as an AudioBuffer at the original level.
---@param key string
---@param c integer
---@return AudioBuffer
function Mat.buffer(key, c)
    local id = key .. "/" .. c
    local b = buffers[id]
    if not b then
        local ch = INFO[key].channels == 1 and 0 or c
        b = AudioBuffer:FromSound(sounds[key], ch)
        if INFO[key].gain ~= 1 then b:Multiply(INFO[key].gain) end
        buffers[id] = b
    end
    return b
end

--- A piece of a looping material: `frames` samples of channel c from frame `from`, wrapping round its end.
---@param key string
---@param c integer
---@param from integer
---@param frames integer
---@return AudioBuffer
function Mat.segment(key, c, from, frames)
    local src = Mat.buffer(key, c)
    local n, sr = src.frames, src.sampleRate
    from = from % n
    local out = AudioBuffer(sr, frames / sr)
    out:Mix(src, -from / sr, 1)
    if from + frames > n then out:Mix(src, (n - from) / sr, 1) end
    return out
end

--- The lfo curve at a fractional position (lfo samples), looping, linear interpolation.
---@param c integer 1 or 2
---@param x number
---@return number
function Mat.lfoAt(c, x)
    local n = Mat.LFO_N
    x = x % n
    local i = floor(x)
    local f = x - i
    local t = Mat.lfo[c]
    local a = t[i]
    return a + (t[(i + 1) % n] - a) * f
end

--- Both channels of the lfo averaged: an AudioParam input mixes a stereo signal down to mono this way.
---@param x number
---@return number
function Mat.lfoMono(x) return 0.5 * (Mat.lfoAt(1, x) + Mat.lfoAt(2, x)) end

return Mat
