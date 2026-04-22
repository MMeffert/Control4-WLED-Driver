-- capability.lua -- pure Lua helpers for CCT mapping, brightness math, WLED bit decoding.
-- No side effects. Unit-testable outside the Control4 runtime.

local M = {}

local KELVIN_MIN = 2700
local KELVIN_MAX = 6500
local KELVIN_SPAN = KELVIN_MAX - KELVIN_MIN  -- 3800

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function iround(x)
    return math.floor(x + 0.5)
end

function M.kelvin_to_wled(kelvin)
    kelvin = clamp(kelvin, KELVIN_MIN, KELVIN_MAX)
    return iround((kelvin - KELVIN_MIN) * 255 / KELVIN_SPAN)
end

function M.wled_to_kelvin(cct_value)
    cct_value = clamp(cct_value, 0, 255)
    return iround(KELVIN_MIN + cct_value * KELVIN_SPAN / 255)
end

function M.pct_to_wled_bri(pct)
    pct = clamp(pct, 0, 100)
    return iround(pct * 255 / 100)
end

function M.wled_bri_to_pct(wled_bri)
    wled_bri = clamp(wled_bri, 0, 255)
    return iround(wled_bri * 100 / 255)
end

-- SEG_CAPABILITY_RGB = 0x01, W = 0x02, CCT = 0x04
function M.decode_seglc(lc)
    if type(lc) ~= 'number' then return nil end
    if math.floor(lc / 4) % 2 == 1 then return 'CCT' end
    if math.floor(lc / 2) % 2 == 1 then return 'Brightness' end
    return nil
end

return M
