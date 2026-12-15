-- fade.lua -- pure helper that splits a long brightness fade into steps WLED can perform.
-- No side effects. Unit-testable outside the Control4 runtime.
--
-- WLED keeps a transition time as a 16-bit millisecond count, so one write can fade for at most
-- 65.5 s (wled_api caps the value it sends). A longer fade from Control4 programming is sent as a
-- series of writes, each fading to the next point on a straight line from the start level to the
-- target over about STEP_MS.
--
-- WLED 0.15 ignores a new fade time while a fade is still running on the segment: the new level
-- is reached when the running fade was due to end. So each step but the last stops fading
-- STEP_GAP_MS before the next step is sent; otherwise a step that reached WLED a little early
-- would jump to its level at once.

local M = {}

M.MAX_SINGLE_MS = 65500   -- longest fade one WLED write can do (655 x 100 ms)
M.STEP_MS       = 60000   -- longest step when a fade has to be split
M.STEP_GAP_MS   = 1000    -- pause between one step's fade and the next step

local function iround(x)
    return math.floor(x + 0.5)
end

local function clamp_bri(v)
    return math.max(0, math.min(255, iround(tonumber(v) or 0)))
end

--- Plan a brightness fade.
--- start_bri: current WLED bri (0-255; 0 = off). target_bri: 0-255 (0 = off). total_ms: fade length.
--- Returns a list of steps { at_ms, on, bri, transition_ms }: send each step at at_ms after the
--- first. `bri` is nil when a short fade only turns the segment off.
function M.plan(start_bri, target_bri, total_ms)
    total_ms = math.max(0, math.floor(tonumber(total_ms) or 0))
    start_bri = clamp_bri(start_bri)
    target_bri = clamp_bri(target_bri)

    if total_ms <= M.MAX_SINGLE_MS or start_bri == target_bri then
        local ms = math.min(total_ms, M.MAX_SINGLE_MS)
        if target_bri <= 0 then
            return { { at_ms = 0, on = false, transition_ms = ms } }
        end
        return { { at_ms = 0, on = true, bri = target_bri, transition_ms = ms } }
    end

    local n = math.ceil(total_ms / M.STEP_MS)
    -- Step i starts at at_ms[i]; start times are whole 100 ms units, WLED's resolution.
    local at = {}
    for i = 1, n do
        at[i] = math.floor(total_ms * (i - 1) / n / 100) * 100
    end
    local steps = {}
    for i = 1, n - 1 do
        -- Aim for the point on the line where this step ends; stay on while fading toward off.
        local bri = iround(start_bri + (target_bri - start_bri) * at[i + 1] / total_ms)
        if bri < 1 then bri = 1 end
        table.insert(steps, { at_ms = at[i], on = true, bri = bri,
                              transition_ms = at[i + 1] - at[i] - M.STEP_GAP_MS })
    end
    local last = { at_ms = at[n], on = target_bri > 0, transition_ms = total_ms - at[n] }
    if target_bri > 0 then
        last.bri = target_bri
    elseif start_bri > 0 then
        -- Turning off keeps the segment's brightness, which WLED restores on the next "on".
        -- Put back the level the fade started from, as a single-write fade to off would leave
        -- it; while the segment fades off the change does not show.
        last.bri = start_bri
    end
    table.insert(steps, last)
    return steps
end

return M
