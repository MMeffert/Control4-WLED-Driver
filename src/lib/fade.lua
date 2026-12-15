-- fade.lua -- pure helper that splits a long brightness fade into steps WLED can perform.
-- No side effects. Unit-testable outside the Control4 runtime.
--
-- WLED keeps a transition time as a 16-bit millisecond count, so one write can fade for at most
-- 65.5 s (wled_api caps the value it sends). A longer fade from Control4 programming is sent as a
-- series of writes, each fading to the next point on a straight line from the start level to the
-- target over at most STEP_MS.

local M = {}

M.MAX_SINGLE_MS = 65500   -- longest fade one WLED write can do (655 x 100 ms)
M.STEP_MS       = 60000   -- length of each step when a fade has to be split

local function iround(x)
    return math.floor(x + 0.5)
end

--- Plan a brightness fade.
--- start_bri: current WLED bri (0-255; 0 = off). target_bri: 0-255 (0 = off). total_ms: fade length.
--- Returns a list of steps { at_ms, on, bri, transition_ms }: send each step at at_ms after the
--- first. `bri` is nil when the step only turns the segment off.
function M.plan(start_bri, target_bri, total_ms)
    total_ms = math.max(0, math.floor(tonumber(total_ms) or 0))
    start_bri = math.max(0, math.min(255, iround(tonumber(start_bri) or 0)))
    target_bri = math.max(0, math.min(255, iround(tonumber(target_bri) or 0)))

    local function final_step(at_ms, ms)
        if target_bri <= 0 then
            return { at_ms = at_ms, on = false, transition_ms = ms }
        end
        return { at_ms = at_ms, on = true, bri = target_bri, transition_ms = ms }
    end

    if total_ms <= M.MAX_SINGLE_MS then
        return { final_step(0, total_ms) }
    end

    local n = math.ceil(total_ms / M.STEP_MS)
    local step_ms = math.floor(total_ms / n)
    local steps = {}
    for i = 1, n - 1 do
        local bri = iround(start_bri + (target_bri - start_bri) * i / n)
        -- Stay on while fading toward off; the last step turns it off.
        if bri < 1 then bri = 1 end
        table.insert(steps, { at_ms = (i - 1) * step_ms, on = true, bri = bri, transition_ms = step_ms })
    end
    -- The last step takes whatever is left so the whole fade lasts exactly total_ms.
    table.insert(steps, final_step((n - 1) * step_ms, total_ms - (n - 1) * step_ms))
    return steps
end

return M
