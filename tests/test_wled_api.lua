local lu = require('luaunit')
local api = require('wled_api')

TestWLEDApi = {}

local function read_fixture(name)
    local f = assert(io.open('tests/fixtures/' .. name, 'r'))
    local data = f:read('*a')
    f:close()
    return data
end

function TestWLEDApi:test_build_on_payload_with_brightness_and_transition()
    local p = api.build_write({segment_id=0, on=true, bri=255, transition_ms=500})
    lu.assertTrue(p:find('"id":0') ~= nil)
    lu.assertTrue(p:find('"on":true') ~= nil)
    lu.assertTrue(p:find('"bri":255') ~= nil)
    lu.assertTrue(p:find('"tt":5') ~= nil)
end

function TestWLEDApi:test_on_write_also_turns_master_power_on()
    local p = api.build_write({segment_id=0, on=true, bri=100})
    local obj = require('dkjson').decode(p)
    lu.assertEquals(obj.on, true)
    lu.assertEquals(obj.seg[1].on, true)
end

function TestWLEDApi:test_off_and_level_only_writes_leave_master_power_alone()
    lu.assertNil(require('dkjson').decode(api.build_write({segment_id=0, on=false})).on)
    lu.assertNil(require('dkjson').decode(api.build_write({segment_id=0, bri=50})).on)
end

function TestWLEDApi:test_build_cct_payload()
    local p = api.build_write({segment_id=1, cct=127, transition_ms=0})
    lu.assertTrue(p:find('"id":1') ~= nil)
    lu.assertTrue(p:find('"cct":127') ~= nil)
    lu.assertTrue(p:find('"tt":0') ~= nil)
end

function TestWLEDApi:test_build_off_payload()
    local p = api.build_write({segment_id=0, on=false, transition_ms=1000})
    lu.assertTrue(p:find('"on":false') ~= nil)
    lu.assertTrue(p:find('"tt":10') ~= nil)
end

function TestWLEDApi:test_transition_is_one_off_and_capped()
    -- tt (this write only), never transition (would change WLED's default for presets and the app).
    local p = api.build_write({segment_id=0, on=true, bri=10, transition_ms=30000})
    lu.assertStrContains(p, '"tt":300')
    lu.assertNil(p:find('"transition"'))
    -- WLED stores the time as 16-bit ms: 10 minutes (6000 units) would wrap to about 10 s.
    p = api.build_write({segment_id=0, on=true, bri=10, transition_ms=600000})
    lu.assertStrContains(p, '"tt":655')
    p = api.build_write({segment_id=0, on=true, bri=10, transition_ms=65599})
    lu.assertStrContains(p, '"tt":655')
    p = api.build_write({segment_id=0, on=true, bri=10})
    lu.assertNil(p:find('"tt"'))
end

function TestWLEDApi:test_build_preset_payload()
    local p = api.build_preset(3)
    lu.assertTrue(p:find('"ps":3') ~= nil)
end

function TestWLEDApi:test_parse_state_extracts_segments()
    local raw = read_fixture('state.json')
    local parsed = api.parse_state(raw)
    lu.assertEquals(parsed.on, true)
    lu.assertEquals(parsed.bri, 200)
    lu.assertEquals(#parsed.seg, 3)
    lu.assertEquals(parsed.seg[1].id, 0)
end

function TestWLEDApi:test_parse_info_extracts_version_and_capabilities()
    local raw = read_fixture('info.json')
    local parsed = api.parse_info(raw)
    lu.assertEquals(parsed.version, '0.15.4')
    lu.assertEquals(parsed.seglc[1], 6)
    lu.assertEquals(parsed.seglc[3], 2)
end

function TestWLEDApi:test_parse_presets_filters_empty()
    local raw = read_fixture('presets.json')
    local list = api.parse_presets(raw)
    lu.assertEquals(#list, 3)
    lu.assertEquals(list[1].id, 1)
    lu.assertEquals(list[1].name, 'Warm')
    lu.assertEquals(list[3].id, 3)
    lu.assertEquals(list[3].name, 'Workout')
end

function TestWLEDApi:test_parse_presets_sorted_by_id()
    local raw = '{"3":{"n":"C"},"1":{"n":"A"},"2":{"n":"B"}}'
    local list = api.parse_presets(raw)
    lu.assertEquals(list[1].id, 1)
    lu.assertEquals(list[2].id, 2)
    lu.assertEquals(list[3].id, 3)
end

function TestWLEDApi:test_parse_invalid_json_returns_nil()
    lu.assertNil(api.parse_state('not-json'))
    lu.assertNil(api.parse_info(''))
    lu.assertNil(api.parse_presets(nil))
end

function TestWLEDApi:test_parse_preset_id_from_dropdown_label()
    -- Control4 passes the chosen dropdown label, not just the ID.
    lu.assertEquals(api.parse_preset_id('3: Evening'), 3)
    lu.assertEquals(api.parse_preset_id('12: Mirror: warm'), 12)
    lu.assertEquals(api.parse_preset_id(' 7: Leading space'), 7)
end

function TestWLEDApi:test_parse_preset_id_bare_number()
    lu.assertEquals(api.parse_preset_id('3'), 3)
    lu.assertEquals(api.parse_preset_id(3), 3)
end

function TestWLEDApi:test_parse_preset_id_rejects_unusable()
    lu.assertNil(api.parse_preset_id(nil))
    lu.assertNil(api.parse_preset_id(''))
    lu.assertNil(api.parse_preset_id('Evening'))
    lu.assertNil(api.parse_preset_id('0: Off'))
    lu.assertNil(api.parse_preset_id(0))
    lu.assertNil(api.parse_preset_id(2.5))
    lu.assertNil(api.parse_preset_id({}))
end
