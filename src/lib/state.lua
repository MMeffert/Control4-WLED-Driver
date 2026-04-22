-- state.lua -- pure helpers for state diff and WLED segment extraction.
-- No side effects. Unit-testable outside the Control4 runtime.

local M = {}

local function iround(x)
    return math.floor(x + 0.5)
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

--- Compute the delta from prev -> next. Returns a table with only changed fields.
--- If prev is nil, every non-nil field in next is "changed".
function M.diff(prev, next)
    local d = {}
    if prev == nil then prev = {} end
    for k, v in pairs(next) do
        if prev[k] ~= v then d[k] = v end
    end
    return d
end

--- Extract a segment's effective state from a full WLED /json/state response.
--- Returns nil if segment id is not present or wled_state lacks a seg list.
--- Effective brightness = round(seg.bri * master.bri / 255), clamped 0-255.
--- Effective on = master.on AND seg.on (both default to true if absent).
function M.extract_segment(wled_state, segment_id)
    if not wled_state or not wled_state.seg then return nil end
    for _, seg in ipairs(wled_state.seg) do
        if seg.id == segment_id then
            local master_bri = wled_state.bri or 255
            local seg_bri = seg.bri or 255
            local effective_bri = iround(seg_bri * master_bri / 255)
            effective_bri = clamp(effective_bri, 0, 255)
            return {
                on  = (wled_state.on ~= false) and (seg.on ~= false),
                bri = effective_bri,
                cct = seg.cct or 127,
            }
        end
    end
    return nil
end

return M
