local lu = require('luaunit')
local state = require('state')

TestState = {}

function TestState:test_equal_states_no_diff()
    local a = {on=true, bri=255, cct=127}
    local b = {on=true, bri=255, cct=127}
    lu.assertEquals(state.diff(a, b), {})
end

function TestState:test_bri_changed()
    local a = {on=true, bri=100, cct=127}
    local b = {on=true, bri=200, cct=127}
    lu.assertEquals(state.diff(a, b), {bri=200})
end

function TestState:test_cct_changed()
    local a = {on=true, bri=100, cct=50}
    local b = {on=true, bri=100, cct=200}
    lu.assertEquals(state.diff(a, b), {cct=200})
end

function TestState:test_on_toggle()
    local a = {on=false, bri=0, cct=127}
    local b = {on=true, bri=255, cct=127}
    local d = state.diff(a, b)
    lu.assertEquals(d.on, true)
    lu.assertEquals(d.bri, 255)
end

function TestState:test_nil_previous_all_fields_are_new()
    local b = {on=true, bri=255, cct=127}
    local d = state.diff(nil, b)
    lu.assertEquals(d.on, true)
    lu.assertEquals(d.bri, 255)
    lu.assertEquals(d.cct, 127)
end

function TestState:test_extract_segment_from_wled_state()
    local wled = {
        on=true, bri=200,
        seg={
            {id=0, on=true, bri=255, cct=50},
            {id=1, on=false, bri=255, cct=127},
        },
    }
    local s = state.extract_segment(wled, 0)
    lu.assertEquals(s.on, true)
    lu.assertEquals(s.bri, 255)
    lu.assertEquals(s.cct, 50)
end

function TestState:test_extract_segment_missing_returns_nil()
    local wled = {on=true, bri=200, seg={{id=0, on=true, bri=255, cct=50}}}
    lu.assertNil(state.extract_segment(wled, 99))
end

function TestState:test_brightness_is_segment_value_not_scaled_by_master()
    -- The driver writes seg.bri, so it must read seg.bri back (master 128 must not halve it).
    local wled = {on=true, bri=128, seg={{id=0, on=true, bri=200, cct=50}}}
    local s = state.extract_segment(wled, 0)
    lu.assertEquals(s.bri, 200)
end

function TestState:test_off_master_overrides_segment_on()
    local wled = {on=false, bri=200, seg={{id=0, on=true, bri=255, cct=50}}}
    local s = state.extract_segment(wled, 0)
    lu.assertEquals(s.on, false)
end
