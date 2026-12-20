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
    local rec = { posts = {}, proxy = {}, props = {}, prop_lists = {}, timers = {} }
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
        -- Like Director: SetTimer returns a timer object stopped with :Cancel().
        SetTimer = function(_, ms, fn, rep)
            local t = { ms = ms, fn = fn, rep = rep, cancelled = false }
            function t:Cancel() self.cancelled = true end
            table.insert(rec.timers, t)
            return t
        end,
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

-- Live one-shot timers of a given length (the fade steps use one-shots; so does the
-- 1 s after-write poll, which is told apart by its length).
local function pending(rec, ms)
    local out = {}
    for _, t in ipairs(rec.timers) do
        if not t.rep and not t.cancelled and not t.fired and t.ms == ms then table.insert(out, t) end
    end
    return out
end

local function fire(t)
    t.fired = true
    t.fn(t)
end

-- Let the 400 ms after the last write answer pass, so readings are trusted again.
local function quiet_period(rec)
    for _, t in ipairs(pending(rec, 400)) do fire(t) end
end

-- Run the start-level reading of a long fade with no known start (one 500 ms try at a time).
local function settle(rec)
    for _ = 1, 30 do
        quiet_period(rec)
        local t = pending(rec, 500)[1]
        if not t then return end
        fire(t)
    end
end

local function tt(body) return tonumber(body:match('"tt":(%d+)')) end
local function bri(body) return tonumber(body:match('"bri":(%d+)')) end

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
    lu.assertStrContains(w, '"tt":5')
end

function TestDriver:test_set_brightness_target_writes_level()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LIGHT_BRIGHTNESS_TARGET = '50', RATE = '1000' })
    lu.assertStrContains(rec.posts[1], '"bri":128')
    lu.assertStrContains(rec.posts[1], '"on":true')
    lu.assertStrContains(rec.posts[1], '"tt":10')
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

function TestDriver:test_ramp_to_level_uses_time_in_ms()
    -- Programming's "Ramp to level" sends TIME in milliseconds; it used to be read as zero.
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '50', TIME = '30000' })
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(tt(rec.posts[1]), 300)
    lu.assertEquals(bri(rec.posts[1]), 128)
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '4000' })
    lu.assertStrContains(rec.posts[1], '"on":false')
    lu.assertEquals(tt(rec.posts[1]), 40)
end

function TestDriver:test_brightness_target_without_supports_target_reads_time()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LEVEL = '20', TIME = '2500' })
    lu.assertEquals(tt(rec.posts[1]), 25)
    lu.assertEquals(bri(rec.posts[1]), 51)
end

function TestDriver:test_long_fade_is_sent_in_steps()
    -- Segment 0 is on at bri 255. A 10-minute fade to off: ten 60 s steps along a line.
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_BRIGHTNESS_TARGET', { LIGHT_BRIGHTNESS_TARGET = '0', RATE = '600000' })
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 230)
    lu.assertEquals(tt(rec.posts[1]), 590)          -- 59 s fade, then the next step at 60 s
    lu.assertStrContains(rec.posts[1], '"on":true')
    for i = 2, 10 do
        local next_step = pending(rec, 60000)
        lu.assertEquals(#next_step, 1, 'step ' .. i)
        fire(next_step[1])
        lu.assertEquals(#rec.posts, i)
    end
    lu.assertEquals(tt(rec.posts[9]), 590)
    lu.assertEquals(bri(rec.posts[5]), 128)
    lu.assertStrContains(rec.posts[10], '"on":false')
    lu.assertEquals(tt(rec.posts[10]), 600)
    lu.assertEquals(bri(rec.posts[10]), 255)        -- next "on" comes back at the starting level
    lu.assertEquals(#pending(rec, 60000), 0)   -- nothing left to send
end

function TestDriver:test_new_command_stops_a_long_fade()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '600000' })
    local step2 = pending(rec, 60000)[1]
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '80' })
    lu.assertEquals(#rec.posts, 1)
    lu.assertTrue(step2.cancelled)
    lu.assertEquals(#pending(rec, 60000), 0)
    -- A preset also stops it.
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '600000' })
    local again = pending(rec, 60000)[1]
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    lu.assertTrue(again.cancelled)
end

function TestDriver:test_long_fade_before_first_reading_is_one_write()
    -- WLED not answered yet: no start level, so one write fading as long as WLED allows.
    local rec = load_driver(base_props('0'), {})
    OnDriverInit()
    OnDriverLateInit()
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(tt(rec.posts[1]), 655)
    lu.assertEquals(bri(rec.posts[1]), 255)
    lu.assertEquals(#pending(rec, 60000), 0)
end

function TestDriver:test_after_write_poll_replaces_the_previous_one()
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '10' })
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '20' })
    lu.assertEquals(#pending(rec, 1000), 1)
end

function TestDriver:test_fade_starts_from_the_level_just_set()
    -- Set 10% then ramp at once, before any poll: the ramp starts at 10%, not the last poll (100%).
    local rec = load_driver(base_props('0'), responses())
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '10' })      -- bri 26
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '20', TIME = '120000' })  -- to bri 51
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 39)   -- halfway from 26 to 51, rounded up
end

function TestDriver:test_change_from_elsewhere_stops_a_long_fade()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '600000' })   -- first step bri 230
    local step2 = pending(rec, 60000)[1]
    -- The after-write reading matches the step: the fade carries on.
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":230,"cct":127}]}'
    quiet_period(rec)
    fire(pending(rec, 1000)[1])
    lu.assertFalse(step2.cancelled)
    -- A preset from another instance (or the WLED app) sets segment 0 to 40: the fade stops.
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":40,"cct":127}]}'
    local poll_tick = rec.timers[1]   -- the repeating 10 s poll
    lu.assertTrue(poll_tick.rep)
    poll_tick.fn(poll_tick)
    lu.assertTrue(step2.cancelled)
end

function TestDriver:test_failed_step_write_does_not_end_a_long_fade()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    C4.urlPost = function(_, url, body, headers, cb) cb(1, '', 0, {}, 'timeout') end
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = 0, TIME = 600000 })
    -- The after-write poll still reads the level from before the failed step.
    fire(pending(rec, 1000)[1])
    lu.assertEquals(#pending(rec, 60000), 1)
end

function TestDriver:test_reading_taken_during_a_write_does_not_stop_a_fade()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '600000' })
    local step2 = pending(rec, 60000)[1]
    -- Hold the next POST answer back, so the write is still in flight when a poll goes out.
    local held
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); held = cb end
    fire(step2)                                    -- step 2 (bri 204) sent, not yet answered
    local poll_tick = rec.timers[1]
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":230,"cct":127}]}'
    poll_tick.fn(poll_tick)                        -- reading still shows step 1
    lu.assertEquals(#pending(rec, 60000), 1)       -- step 3 still scheduled
    held(1, '{"success":true}', 200, {}, nil)
end

function TestDriver:test_on_without_level_keeps_the_level_just_set()
    local rec = load_driver(base_props('0'), responses())   -- last poll: bri 255
    OnDriverInit()
    OnDriverLateInit()
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '10' })      -- bri 26
    ReceivedFromProxy(5001, 'OFF', {})
    ReceivedFromProxy(5001, 'ON', {})                           -- WLED turns back on at 26
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '20', TIME = '120000' })
    lu.assertEquals(bri(rec.posts[1]), 39)
end

function TestDriver:test_failed_write_forgets_the_level()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); cb(1, '', 503, {}, nil) end
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '10' })
    rec.posts = {}
    -- Level unknown after the failed write: the ramp reads it (255) rather than assume 10%.
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '20', TIME = '120000' })   -- to bri 51
    lu.assertEquals(#rec.posts, 0)
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 153)   -- halfway from 255 to 51
    lu.assertEquals(tt(rec.posts[1]), 590)
    lu.assertEquals(#pending(rec, 60000), 1)
end

function TestDriver:test_long_fade_shortened_when_level_cannot_be_read()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); cb(1, '', 503, {}, nil) end
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '10' })
    r['/json/state'] = nil                    -- WLED stops answering
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '20', TIME = '120000' })
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 51)
    lu.assertEquals(tt(rec.posts[1]), 655)
end

function TestDriver:test_level_from_a_poll_is_used_when_the_reading_fails()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '120000' })
    -- The after-preset poll reads bri 200; then WLED stops answering.
    r['/json/state'] = '{"on":true,"bri":255,"seg":[{"id":0,"on":true,"bri":200,"cct":127}]}'
    quiet_period(rec)
    fire(pending(rec, 1000)[1])
    r['/json/state'] = nil
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 100)   -- halfway from 200 to off
    lu.assertEquals(tt(rec.posts[1]), 590)
end

function TestDriver:test_ip_change_forgets_the_old_controller()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    -- Hold the GET answers so the new controller has not been read yet.
    local gets = {}
    C4.urlGet = function(_, url, cb) table.insert(gets, { url = url, cb = cb }) end
    Properties['Controller IP Address'] = '10.0.0.6'
    OnPropertyChanged('Controller IP Address')
    rec.posts = {}
    gets = {}
    -- The old controller was at 100%; that must not be the start of a fade on the new one.
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '120000' })
    settle(rec)
    lu.assertEquals(#rec.posts, 0)            -- the new controller's level is read first
    lu.assertEquals(#gets, 1)
    lu.assertStrContains(gets[1].url, '10.0.0.6/json/state')
    gets[1].cb(1, '{"on":true,"seg":[{"id":0,"on":true,"bri":100,"cct":127}]}', 200, {}, nil)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 50)    -- halfway from the new controller's 100 to off
    lu.assertEquals(tt(rec.posts[1]), 590)
end

-- Holds every POST answer: returns a list of { body, cb } and installs the fake.
local function hold_posts(rec)
    local held = {}
    C4.urlPost = function(_, url, body, headers, cb)
        table.insert(rec.posts, body)
        table.insert(held, { body = body, cb = cb })
    end
    return held
end

function TestDriver:test_long_ramp_straight_after_a_preset_lasts_the_time_set()
    -- A 10-minute ramp sent while the preset write is still on its way used to be cut to 65.5 s.
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    local held = hold_posts(rec)
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    fire(pending(rec, 500)[1])
    fire(pending(rec, 500)[1])                -- preset still not answered: nothing sent yet
    lu.assertEquals(#rec.posts, 0)
    -- The preset lands at segment bri 25; the next try reads it.
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); cb(1, '{"success":true}', 200, {}, nil) end
    held[1].cb(1, '{"success":true}', 200, {}, nil)
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":25,"cct":127}]}'
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 48)    -- a tenth of the way from 25 to 255
    lu.assertEquals(tt(rec.posts[1]), 590)
    for i = 2, 10 do
        local next_step = pending(rec, 60000)
        lu.assertEquals(#next_step, 1, 'step ' .. i)
        fire(next_step[1])
    end
    lu.assertEquals(#rec.posts, 10)
    lu.assertEquals(bri(rec.posts[10]), 255)
    lu.assertEquals(#pending(rec, 60000), 0)
end

function TestDriver:test_reading_waits_after_the_preset_is_answered()
    -- The preset is answered just before a try is due: WLED may not have applied it yet, so that
    -- try must not read. The old level (255) equals the ramp target, which would make one write.
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    local held = hold_posts(rec)
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    local gets = 0
    local real_get = C4.urlGet
    C4.urlGet = function(...) gets = gets + 1; return real_get(...) end
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); cb(1, '{"success":true}', 200, {}, nil) end
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    held[1].cb(1, '{"success":true}', 200, {}, nil)   -- answered just before the try
    fire(pending(rec, 500)[1])
    lu.assertEquals(gets, 0)                  -- no reading yet: a fresh half-second wait
    lu.assertEquals(#rec.posts, 0)
    -- WLED has applied the preset (bri 25) by the next try.
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":25,"cct":127}]}'
    quiet_period(rec)
    fire(pending(rec, 500)[1])
    lu.assertEquals(gets, 1)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 48)    -- a tenth of the way from 25 to 255
    lu.assertEquals(tt(rec.posts[1]), 590)
    lu.assertEquals(#pending(rec, 60000), 1)
end

function TestDriver:test_poll_just_after_the_preset_answer_is_not_trusted()
    -- A regular poll goes out just after the preset is answered and still sees the old level
    -- (255, the ramp target). The ramp must not start from it: that made one 65.5 s write.
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    local held = hold_posts(rec)
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    C4.urlPost = function(_, url, body, headers, cb) table.insert(rec.posts, body); cb(1, '{"success":true}', 200, {}, nil) end
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    held[1].cb(1, '{"success":true}', 200, {}, nil)   -- the preset is answered
    local poll_tick = rec.timers[1]                   -- the repeating 10 s poll, right after
    lu.assertTrue(poll_tick.rep)
    poll_tick.fn(poll_tick)                           -- reads the old level, 255
    -- WLED applies the preset (bri 25); the quiet period passes and the next try reads it.
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":25,"cct":127}]}'
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 48)    -- a tenth of the way from 25 to 255
    lu.assertEquals(tt(rec.posts[1]), 590)
    for _ = 2, 10 do fire(pending(rec, 60000)[1]) end
    lu.assertEquals(#rec.posts, 10)
    lu.assertEquals(bri(rec.posts[10]), 255)
end

function TestDriver:test_a_failed_reading_is_tried_again()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '0', TIME = '120000' })
    r['/json/state'] = nil                    -- one reading fails
    quiet_period(rec)
    fire(pending(rec, 500)[1])
    lu.assertEquals(#rec.posts, 0)
    lu.assertEquals(#pending(rec, 500), 1)    -- tried again, not cut short
    r['/json/state'] = '{"on":true,"bri":255,"seg":[{"id":0,"on":true,"bri":200,"cct":127}]}'
    fire(pending(rec, 500)[1])
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 100)   -- halfway from 200 to off
    lu.assertEquals(tt(rec.posts[1]), 590)
end

function TestDriver:test_ramp_after_preset_reads_level_when_preset_already_landed()
    -- Preset answered, after-write poll not yet run: the ramp reads the level itself.
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    r['/json/state'] = '{"on":true,"bri":200,"seg":[{"id":0,"on":false,"bri":128,"cct":127}]}'
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '300000' })   -- from off
    settle(rec)
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 51)    -- a fifth of the way from off to 255
    lu.assertEquals(tt(rec.posts[1]), 590)
end

function TestDriver:test_new_command_while_reading_drops_the_old_ramp()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    -- The new command arrives while the preset is in flight and the reading is waiting.
    local held = hold_posts(rec)
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    local try = pending(rec, 500)[1]
    rec.posts = {}
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '30' })
    lu.assertTrue(try.cancelled)
    held[1].cb(1, '{"success":true}', 200, {}, nil)   -- the preset
    held[2].cb(1, '{"success":true}', 200, {}, nil)   -- the 30%
    lu.assertEquals(#rec.posts, 1)
    lu.assertEquals(bri(rec.posts[1]), 77)
    lu.assertEquals(#pending(rec, 500), 0)
    lu.assertEquals(#pending(rec, 60000), 0)
end

function TestDriver:test_new_command_while_the_reading_is_out_drops_the_old_ramp()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    local gets = {}
    C4.urlGet = function(_, url, cb) table.insert(gets, cb) end
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    quiet_period(rec)
    fire(pending(rec, 500)[1])
    lu.assertEquals(#gets, 1)                 -- the reading is on its way
    ReceivedFromProxy(5001, 'SET_LEVEL', { LEVEL = '30' })
    gets[1](1, '{"on":true,"seg":[{"id":0,"on":true,"bri":25,"cct":127}]}', 200, {}, nil)
    lu.assertEquals(#rec.posts, 1)            -- only the 30%; the ramp never starts
    lu.assertEquals(bri(rec.posts[1]), 77)
    lu.assertEquals(#pending(rec, 60000), 0)
end

function TestDriver:test_reading_gives_up_when_writes_never_finish()
    local r = responses()
    local rec = load_driver(base_props('0'), r)
    OnDriverInit()
    OnDriverLateInit()
    hold_posts(rec)                           -- never answered
    ExecuteCommand('Activate Preset', { PresetID = '1: Warm' })
    rec.posts = {}
    ReceivedFromProxy(5001, 'RAMP_TO_LEVEL', { LEVEL = '100', TIME = '600000' })
    for _ = 1, 19 do fire(pending(rec, 500)[1]) end
    lu.assertEquals(#rec.posts, 0)            -- still waiting after 9.5 s
    fire(pending(rec, 500)[1])
    lu.assertEquals(#pending(rec, 500), 0)
    lu.assertEquals(#rec.posts, 1)            -- after 10 s: one write, as long as WLED allows
    lu.assertEquals(tt(rec.posts[1]), 655)
end
