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
    lu.assertTrue(p:find('"transition":5') ~= nil)
end

function TestWLEDApi:test_build_cct_payload()
    local p = api.build_write({segment_id=1, cct=127, transition_ms=0})
    lu.assertTrue(p:find('"id":1') ~= nil)
    lu.assertTrue(p:find('"cct":127') ~= nil)
    lu.assertTrue(p:find('"transition":0') ~= nil)
end

function TestWLEDApi:test_build_off_payload()
    local p = api.build_write({segment_id=0, on=false, transition_ms=1000})
    lu.assertTrue(p:find('"on":false') ~= nil)
    lu.assertTrue(p:find('"transition":10') ~= nil)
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
