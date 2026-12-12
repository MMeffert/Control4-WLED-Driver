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

-- ---------- CIE 1931 xy <-> Kelvin (Light v2 proxy speaks color as xy) ----------
-- Control4 OS 3.3+ provides C4:ColorCCTtoXY / C4:ColorXYtoCCT; driver.lua prefers those.
-- These pure versions are the fallback and keep the mapping unit-testable.

--- Kelvin -> CIE 1931 (x, y) on the Planckian locus (Kim et al. cubic spline, 1667-25000 K).
function M.kelvin_to_xy(kelvin)
    local t = clamp(kelvin, 1667, 25000)
    local x
    if t <= 4000 then
        x = -0.2661239e9 / t^3 - 0.2343589e6 / t^2 + 0.8776956e3 / t + 0.179910
    else
        x = -3.0258469e9 / t^3 + 2.1070379e6 / t^2 + 0.2226347e3 / t + 0.240390
    end
    local y
    if t <= 2222 then
        y = -1.1063814 * x^3 - 1.34811020 * x^2 + 2.18555832 * x - 0.20219683
    elseif t <= 4000 then
        y = -0.9549476 * x^3 - 1.37418593 * x^2 + 2.09137015 * x - 0.16748867
    else
        y = 3.0817580 * x^3 - 5.87338670 * x^2 + 3.75112997 * x - 0.37001483
    end
    return x, y
end

--- CIE 1931 (x, y) -> Kelvin (McCamy's approximation), rounded. Returns nil for unusable input.
function M.xy_to_kelvin(x, y)
    if type(x) ~= 'number' or type(y) ~= 'number' then return nil end
    if x ~= x or y ~= y or y == 0.1858 then return nil end
    local n = (x - 0.3320) / (0.1858 - y)
    return iround(449 * n^3 + 3525 * n^2 + 6823.3 * n + 5520.33)
end

--- Light v2 capabilities for a segment type, for DYNAMIC_CAPABILITIES_CHANGED.
--- Color flags are always sent together, as the proxy docs require.
function M.proxy_capabilities(cap)
    local is_cct = (type(cap) == 'string' and cap:sub(1, 3) == 'CCT')
    local caps = {
        dimmer = true,
        supports_color = false,
        supports_color_correlated_temperature = is_cct,
    }
    if is_cct then
        caps.color_correlated_temperature_min = KELVIN_MIN
        caps.color_correlated_temperature_max = KELVIN_MAX
    end
    return caps
end

return M
