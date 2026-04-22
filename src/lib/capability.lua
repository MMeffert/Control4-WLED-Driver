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

--- Map a Kelvin value in [2700, 6500] to a WLED cct byte in [0, 255]. Clamps and rounds-half-up.
function M.kelvin_to_wled(kelvin)
    kelvin = clamp(kelvin, KELVIN_MIN, KELVIN_MAX)
    return iround((kelvin - KELVIN_MIN) * 255 / KELVIN_SPAN)
end

--- Map a WLED cct byte in [0, 255] back to Kelvin in [2700, 6500]. Clamps and rounds-half-up.
function M.wled_to_kelvin(cct_value)
    cct_value = clamp(cct_value, 0, 255)
    return iround(KELVIN_MIN + cct_value * KELVIN_SPAN / 255)
end

--- Map a brightness percentage [0, 100] to a WLED bri byte [0, 255]. Clamps and rounds-half-up.
function M.pct_to_wled_bri(pct)
    pct = clamp(pct, 0, 100)
    return iround(pct * 255 / 100)
end

--- Map a WLED bri byte [0, 255] to a brightness percentage [0, 100]. Clamps and rounds-half-up.
function M.wled_bri_to_pct(wled_bri)
    wled_bri = clamp(wled_bri, 0, 255)
    return iround(wled_bri * 100 / 255)
end

-- SEG_CAPABILITY_RGB = 0x01, W = 0x02, CCT = 0x04
-- Decode WLED's seglc bitfield to a capability string.
-- v1 returns 'CCT' if CCT bit is set (takes precedence even if W bit also set),
-- 'Brightness' if W bit set (and CCT is not), nil for anything else.
-- Callers use nil to trigger "last-known or permissive default" fallback.
--
-- Input is normalized: non-number / NaN / negative / huge values -> nil;
-- float values are floored so 3.99 and 4.0 don't disagree.
function M.decode_seglc(lc)
    if type(lc) ~= 'number' then return nil end
    if lc ~= lc or lc < 0 or lc >= 2^31 then return nil end  -- NaN/inf/neg guard
    lc = math.floor(lc)
    if math.floor(lc / 4) % 2 == 1 then return 'CCT' end       -- bit 2 (0x04)
    if math.floor(lc / 2) % 2 == 1 then return 'Brightness' end -- bit 1 (0x02)
    return nil
end

return M
