-- Loads src/driver.lua against a fake Control4 runtime and checks what it sends
-- to WLED and to the light proxy.
local lu = require('luaunit')

local function read_fixture(name)
    local f = assert(io.open('tests/fixtures/' .. name, 'r'))
    local data = f:read('*a')
    f:close()
    return data
end

-- Fake runtime: every call is recorded; HTTP answers come from `responses` by path.
local function load_driver(props, responses)
    local rec = { posts = {}, proxy = {}, props = {}, prop_lists = {} }
    Properties = props
    PersistGetValue = function() return nil end
    PersistSetValue = function() end
    C4 = {
        DebugLog = function() end,
        UpdateProperty = function(_, name, v) rec.props[name] = v; Properties[name] = v end,
        UpdatePropertyList = function(_, name, list, value)
            rec.prop_lists[name] = list
            Properties[name] = value
        end,
        SetTimer = function() return {} end,
        KillTimer = function() end,
        SendToProxy = function(_, binding, cmd, params, kind)
            table.insert(rec.proxy, { binding = binding, cmd = cmd, params = params, kind = kind })
        end,
        urlGet = function(_, url, cb)
            local path = url:match('^http://[^/]+(/.*)$')
            local body = responses[path]
            if body then cb(1, body, 200, {}, nil) else cb(1, '', 0, {}, 'timeout') end
        end,
        urlPost = function(_, url, body, headers, cb)
            table.insert(rec.posts, body)
            cb(1, '{"success":true}', 200, {}, nil)
        end,
    }
    dofile('src/driver.lua')
    return rec
end

local function proxy_msgs(rec, cmd)
    local out = {}
    for _, m in ipairs(rec.proxy) do if m.cmd == cmd then table.insert(out, m) end end
    return out
end

local function base_props(seg)
    return {
        ['Controller IP Address'] = '10.0.0.5',
        ['Segment'] = seg or '0',
        ['Segment Type Override'] = 'Auto',
        ['Debug Logging'] = 'Off',
    }
end

local function responses()
    return {
        ['/json/info'] = read_fixture('info.json'),
        ['/json/state'] = read_fixture('state.json'),
        ['/presets.json'] = read_fixture('presets.json'),
    }
end

TestDriver = {}

function TestDriver:tearDown()
    C4, Properties, PersistGetValue, PersistSetValue = nil, nil, nil, nil
end

function TestDriver:test_activate_preset_with_dropdown_label_fires_preset()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    local list = GetCommandParamList('Activate Preset', 'PresetID')
    lu.assertEquals(list[1], '1: Warm')
    lu.assertEquals(list[3], '3: Workout')
    rec.posts = {}
    ExecuteCommand('Activate Preset', { PresetID = '3: Workout' })
    lu.assertEquals(#rec.posts, 1)
    lu.assertStrContains(rec.posts[1], '"ps":3')
end

function TestDriver:test_cct_segment_advertises_color_temperature()
    local rec = load_driver(base_props('0'), responses())  -- seglc 6 = CCT
    OnDriverInit()
    OnDriverLateInit()
    local caps = proxy_msgs(rec, 'DYNAMIC_CAPABILITIES_CHANGED')
    lu.assertEquals(#caps, 1)
    lu.assertEquals(caps[1].binding, 5001)
    lu.assertEquals(caps[1].kind, 'NOTIFY')
    lu.assertTrue(caps[1].params.supports_color_correlated_temperature)
    lu.assertFalse(caps[1].params.supports_color)
    -- First poll reports the current color temperature as xy, mode 1 (color temperature).
    local color = proxy_msgs(rec, 'LIGHT_COLOR_CHANGED')
    lu.assertEquals(#color, 1)
    lu.assertEquals(color[1].params.LIGHT_COLOR_CURRENT_COLOR_MODE, 1)
    lu.assertNotNil(color[1].params.LIGHT_COLOR_CURRENT_X)
end

function TestDriver:test_brightness_segment_hides_color_temperature()
    local rec = load_driver(base_props('2: Task'), responses())  -- seglc 2 = brightness only
    OnDriverInit()
    OnDriverLateInit()
    local caps = proxy_msgs(rec, 'DYNAMIC_CAPABILITIES_CHANGED')
    lu.assertEquals(#caps, 1)
    lu.assertFalse(caps[1].params.supports_color_correlated_temperature)
    lu.assertFalse(caps[1].params.supports_color)
    lu.assertEquals(#proxy_msgs(rec, 'LIGHT_COLOR_CHANGED'), 0)
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_COLOR_TARGET', { LIGHT_COLOR_TARGET_X = '0.46', LIGHT_COLOR_TARGET_Y = '0.41' })
    lu.assertEquals(#rec.posts, 0)
end

function TestDriver:test_override_switches_controls()
    local props = base_props('0')
    local rec = load_driver(props, responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.proxy = {}
    Properties['Segment Type Override'] = 'Brightness'
    OnPropertyChanged('Segment Type Override')
    local caps = proxy_msgs(rec, 'DYNAMIC_CAPABILITIES_CHANGED')
    lu.assertEquals(#caps, 1)
    lu.assertFalse(caps[1].params.supports_color_correlated_temperature)
end

function TestDriver:test_initial_brightness_report()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    local lvl = proxy_msgs(rec, 'LIGHT_BRIGHTNESS_CHANGED')
    lu.assertEquals(#lvl, 1)
    -- The segment's own bri (255) is reported, not scaled by WLED's master (200).
    lu.assertEquals(lvl[1].params.LIGHT_BRIGHTNESS_CURRENT, 100)
end

function TestDriver:test_off_segment_reports_zero()
    local rec = load_driver(base_props('1'), responses())  -- segment 1 is off
    OnDriverInit()
    OnDriverLateInit()
    local lvl = proxy_msgs(rec, 'LIGHT_BRIGHTNESS_CHANGED')
    lu.assertEquals(lvl[1].params.LIGHT_BRIGHTNESS_CURRENT, 0)
end

function TestDriver:test_set_color_target_writes_cct()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    local cap = require('capability')
    local x, y = cap.kelvin_to_xy(6500)
    ReceivedFromProxy(5001, 'SET_COLOR_TARGET', {
        LIGHT_COLOR_TARGET_X = tostring(x), LIGHT_COLOR_TARGET_Y = tostring(y),
        LIGHT_COLOR_TARGET_MODE = '1', LIGHT_COLOR_TARGET_RATE = '500',
    })
    lu.assertEquals(#rec.posts, 1)
    local w = rec.posts[1]
    local cct = tonumber(w:match('"cct":(%d+)'))
    lu.assertTrue(cct >= 250, 'expected near-max cct for 6500 K, got ' .. tostring(cct))
    lu.assertStrContains(w, '"transition":5')
end

function TestDriver:test_set_brightness_target_writes_level()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LIGHT_BRIGHTNESS_TARGET = '50', RATE = '1000' })
    lu.assertStrContains(rec.posts[1], '"bri":128')
    lu.assertStrContains(rec.posts[1], '"on":true')
    lu.assertStrContains(rec.posts[1], '"transition":10')
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LIGHT_BRIGHTNESS_TARGET = '0' })
    lu.assertStrContains(rec.posts[1], '"on":false')
end

function TestDriver:test_nothing_sent_to_proxy_before_late_init()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    lu.assertEquals(#rec.proxy, 0)
end

function TestDriver:test_segment_kept_across_restart()
    local rec = load_driver(base_props('2'), responses())
    OnDriverInit()
    OnDriverLateInit()
    lu.assertEquals(Properties['Segment'], '2: (unnamed)')
    lu.assertEquals(rec.prop_lists['Segment'], '0: (unnamed),1: (unnamed),2: (unnamed)')
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LIGHT_BRIGHTNESS_TARGET = '40' })
    lu.assertStrContains(rec.posts[1], '"id":2')
end

function TestDriver:test_segment_change_updates_controls()
    local rec = load_driver(base_props('0'), responses())  -- segment 0 is CCT
    OnDriverInit()
    OnDriverLateInit()
    rec.proxy = {}
    Properties['Segment'] = '2: (unnamed)'                -- segment 2 is brightness only
    OnPropertyChanged('Segment')
    local caps = proxy_msgs(rec, 'DYNAMIC_CAPABILITIES_CHANGED')
    lu.assertEquals(#caps, 1)
    lu.assertFalse(caps[1].params.supports_color_correlated_temperature)
    lu.assertEquals(#proxy_msgs(rec, 'LIGHT_BRIGHTNESS_CHANGED'), 1)  -- full re-sync for the new segment
end

function TestDriver:test_preset_list_kept_when_refresh_fails()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    r['/presets.json'] = nil
    populate_preset_list()
    lu.assertEquals(#GetCommandParamList('Activate Preset', 'PresetID'), 3)
    lu.assertEquals(#GetCommandParamList('Other', 'X'), 0)
end

function TestDriver:test_segment_names_kept_when_wled_unreachable()
    local r = responses()
    local rec = load_driver(base_props('2'), r)
    OnDriverInit()
    OnDriverLateInit()
    lu.assertEquals(Properties['Segment'], '2: (unnamed)')
    r['/json/state'] = nil
    populate_segment_list()
    lu.assertEquals(Properties['Segment'], '2: (unnamed)')
end

function TestDriver:test_first_install_unreachable_offers_numbers()
    local rec = load_driver(base_props('0'), {})
    OnDriverInit()
    OnDriverLateInit()
    lu.assertEquals(Properties['Segment'], '0')
    lu.assertStrContains(rec.prop_lists['Segment'], '15')
end
