local lu = require('luaunit')
local fade = require('fade')

TestFade = {}

local function end_ms(steps)
    local last = steps[#steps]
    return last.at_ms + last.transition_ms
end

-- Every step must fit in one WLED write and end before the next step is sent.
local function assert_fits(steps)
    for i, s in ipairs(steps) do
        lu.assertTrue(s.transition_ms >= 0)
        lu.assertTrue(s.transition_ms <= fade.MAX_SINGLE_MS, 'step ' .. i .. ' too long')
        lu.assertEquals(s.at_ms % 100, 0)
        local nxt = steps[i + 1]
        if nxt then
            lu.assertTrue(s.at_ms + s.transition_ms + fade.STEP_GAP_MS <= nxt.at_ms, 'step ' .. i .. ' overlaps')
        end
    end
end

function TestFade:test_short_fade_is_one_write()
    lu.assertEquals(fade.plan(0, 128, 5000), { { at_ms = 0, on = true, bri = 128, transition_ms = 5000 } })
end

function TestFade:test_longest_single_write()
    lu.assertEquals(#fade.plan(255, 0, 65500), 1)
    lu.assertEquals(#fade.plan(255, 0, 65501), 2)
end

function TestFade:test_short_fade_to_off()
    lu.assertEquals(fade.plan(200, 0, 0), { { at_ms = 0, on = false, transition_ms = 0 } })
end

function TestFade:test_no_change_is_one_write()
    -- Ramping an off segment to off must not turn it on along the way.
    lu.assertEquals(fade.plan(0, 0, 600000), { { at_ms = 0, on = false, transition_ms = 65500 } })
    lu.assertEquals(fade.plan(90, 90, 600000), { { at_ms = 0, on = true, bri = 90, transition_ms = 65500 } })
end

function TestFade:test_ten_minute_fade_down_is_ten_steps_on_a_line()
    local steps = fade.plan(255, 0, 600000)
    lu.assertEquals(#steps, 10)
    assert_fits(steps)
    lu.assertEquals(end_ms(steps), 600000)
    for i = 1, 9 do
        lu.assertEquals(steps[i].at_ms, (i - 1) * 60000)
        lu.assertEquals(steps[i].transition_ms, 59000)
        lu.assertTrue(steps[i].on)
    end
    lu.assertEquals(steps[1].bri, 230)   -- 255 - 25.5, rounded
    lu.assertEquals(steps[5].bri, 128)
    lu.assertEquals(steps[9].bri, 26)
    -- The last step turns the segment off and puts back the starting level for the next "on".
    lu.assertEquals(steps[10], { at_ms = 540000, on = false, bri = 255, transition_ms = 60000 })
end

function TestFade:test_fade_up_from_off_ends_at_target()
    local steps = fade.plan(0, 255, 90000)
    lu.assertEquals(steps, {
        { at_ms = 0, on = true, bri = 128, transition_ms = 44000 },
        { at_ms = 45000, on = true, bri = 255, transition_ms = 45000 },
    })
end

function TestFade:test_uneven_length_keeps_exact_total()
    local steps = fade.plan(10, 200, 125001)
    lu.assertEquals(#steps, 3)
    assert_fits(steps)
    lu.assertEquals(end_ms(steps), 125001)
    lu.assertEquals(steps[3].bri, 200)
end

function TestFade:test_day_long_fade_fits_every_step()
    local steps = fade.plan(255, 1, 86400000)
    lu.assertEquals(#steps, 1440)
    assert_fits(steps)
    lu.assertEquals(end_ms(steps), 86400000)
    lu.assertEquals(steps[1440].bri, 1)
end

function TestFade:test_low_fade_toward_off_stays_on_until_the_end()
    local steps = fade.plan(2, 0, 600000)
    for i = 1, 9 do
        lu.assertTrue(steps[i].on)
        lu.assertTrue(steps[i].bri >= 1)
    end
    lu.assertFalse(steps[10].on)
end

function TestFade:test_bad_input_is_treated_as_zero()
    lu.assertEquals(fade.plan(nil, 100, nil), { { at_ms = 0, on = true, bri = 100, transition_ms = 0 } })
    lu.assertEquals(fade.plan(0, 300, -5), { { at_ms = 0, on = true, bri = 255, transition_ms = 0 } })
end
