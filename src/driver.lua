-- driver.lua -- main Control4 DriverWorks entry point for WLED CCT Driver.
-- Pure-logic modules live in src/lib/ and are unit-tested outside the Director runtime.

local capability = require('capability')
local state_lib  = require('state')
local wled_api   = require('wled_api')
local logger_lib = require('logger')

-- Runtime singletons populated in OnDriverInit
local log
local last_state       = nil
local poll_timer       = nil
local preset_timer     = nil
local after_write_timer = nil
local offline_fails    = 0
local OFFLINE_THRESHOLD = 3
local POLL_INTERVAL_MS  = 10 * 1000
local PRESET_REFRESH_MS = 5 * 60 * 1000
local POST_WRITE_DELAY_MS = 1000

-- ---------- property convenience ----------
local function prop(name)      return Properties[name] end
local function set_prop(name, v) C4:UpdateProperty(name, tostring(v)) end

local function is_debug() return prop('Debug Logging') == 'On' end

local function ip() return prop('Controller IP Address') or '' end

local function segment_id_int()
    -- "Segment" dropdown stores either "0: Name" or raw "0"
    local v = prop('Segment') or '0'
    local n = tonumber(v:match('^(%d+)'))
    return n or 0
end

-- ---------- HTTP helpers ----------
local function wled_url(path) return 'http://' .. ip() .. path end

local function http_get(path, callback)
    if ip() == '' then callback(false, 'no IP configured') ; return end
    C4:urlGet(wled_url(path), function(ticketId, strData, responseCode, tHeaders, strError)
        if strError and strError ~= '' then callback(false, strError) ; return end
        if responseCode and responseCode >= 400 then callback(false, 'http ' .. tostring(responseCode)) ; return end
        callback(true, strData)
    end)
end

local function http_post_json(path, body, callback)
    if ip() == '' then callback(false, 'no IP configured') ; return end
    C4:urlPost(wled_url(path), body, { ['Content-Type']='application/json' },
        function(ticketId, strData, responseCode, tHeaders, strError)
            if strError and strError ~= '' then callback(false, strError) ; return end
            if responseCode and responseCode >= 400 then callback(false, 'http ' .. tostring(responseCode)) ; return end
            callback(true, strData)
        end)
end

-- ---------- persistence ----------
-- PersistGetValue/PersistSetValue are Director-provided.
local function persist_get(key)
    if PersistGetValue then return PersistGetValue(key) end
    return nil
end
local function persist_set(key, value)
    if PersistSetValue then PersistSetValue(key, value) end
end

-- ---------- capability detection ----------
local function detect_capability_and_advertise(on_complete)
    local override = prop('Segment Type Override') or 'Auto'
    if override == 'CCT' or override == 'Brightness' then
        set_prop('Detected Capability', override)
        persist_set('last_capability', override)
        if on_complete then on_complete(override) end
        return
    end
    http_get('/json/info', function(ok, body)
        local detected
        if ok then
            local info = wled_api.parse_info(body)
            if info then
                set_prop('WLED Firmware Version', info.version or '')
                local lc = info.seglc and info.seglc[segment_id_int() + 1]
                detected = lc and capability.decode_seglc(lc) or nil
            end
        end
        if not detected then
            local last = persist_get('last_capability')
            if last then
                detected = last
                set_prop('Detected Capability', last .. ' (last-known)')
            else
                detected = 'CCT'
                set_prop('Detected Capability', 'CCT (default)')
            end
        else
            set_prop('Detected Capability', detected)
            persist_set('last_capability', detected)
        end
        if on_complete then on_complete(detected) end
    end)
end

-- ---------- polling ----------
local function mark_online_if_was_offline()
    if offline_fails >= OFFLINE_THRESHOLD then
        log:warning('reconnected to WLED')
    end
    offline_fails = 0
    set_prop('Connection Status', 'Online')
end

local function mark_offline_if_threshold_reached()
    offline_fails = offline_fails + 1
    if offline_fails == OFFLINE_THRESHOLD then
        log:error('marking offline after %d consecutive poll failures', offline_fails)
        set_prop('Connection Status', 'Offline')
    elseif offline_fails < OFFLINE_THRESHOLD then
        log:warning('poll failure %d/%d', offline_fails, OFFLINE_THRESHOLD)
    end
end

local function poll_once(force_full_sync)
    http_get('/json/state', function(ok, body)
        set_prop('Last Poll', os.date('%H:%M:%S') .. (ok and ' OK' or ' failed'))
        if not ok then
            mark_offline_if_threshold_reached()
            return
        end
        local wled = wled_api.parse_state(body)
        if not wled then
            log:warning('unparseable /json/state response')
            mark_offline_if_threshold_reached()
            return
        end
        mark_online_if_was_offline()
        local seg_state = state_lib.extract_segment(wled, segment_id_int())
        if not seg_state then return end
        local delta = force_full_sync and seg_state or state_lib.diff(last_state, seg_state)
        if next(delta) ~= nil then
            if delta.on  ~= nil then C4:SendToProxy(5001, delta.on and 'ON' or 'OFF', {}) end
            if delta.bri ~= nil then C4:SendToProxy(5001, 'LIGHT_LEVEL_CHANGED', { LIGHT_LEVEL = capability.wled_bri_to_pct(delta.bri) }) end
            if delta.cct ~= nil then C4:SendToProxy(5001, 'COLOR_TEMPERATURE_CHANGED', { COLOR_TEMPERATURE = capability.wled_to_kelvin(delta.cct) }) end
        end
        last_state = seg_state
    end)
end

local function start_poll_loop()
    if poll_timer then C4:KillTimer(poll_timer) end
    poll_timer = C4:SetTimer(POLL_INTERVAL_MS, function()
        poll_once(false)
    end, true)  -- repeating
end

-- ---------- event handlers (stubs, fleshed out in later tasks) ----------
function OnDriverInit()
    log = logger_lib.new({ sink = function(level, msg)
        C4:DebugLog(string.format('[%s] %s', level, msg))
    end })
    log:set_debug(is_debug())
    log:warning('WLED CCT Driver initializing, segment=%d', segment_id_int())
    set_prop('Connection Status', 'Initializing')
    detect_capability_and_advertise(function(cap)
        log:warning('capability detected: %s', cap)
        poll_once(true)
        start_poll_loop()
        populate_segment_list()
        populate_preset_list()
        if preset_timer then C4:KillTimer(preset_timer) end
        preset_timer = C4:SetTimer(PRESET_REFRESH_MS, populate_preset_list, true)
    end)
end

function OnPropertyChanged(property_name)
    if property_name == 'Debug Logging' then
        if log then log:set_debug(is_debug()) end
    elseif property_name == 'Controller IP Address' then
        -- IP changed: re-detect capability and (Task 11) refresh dropdowns
        if log then log:warning('IP changed to %s; re-initializing', ip()) end
        detect_capability_and_advertise(function() end)
    elseif property_name == 'Segment Type Override' then
        detect_capability_and_advertise(function() end)
    end
end

function OnDriverLateInit()
    -- Task 8 starts polling here (after Director has finished wiring up)
end

function OnDriverDestroyed()
    if poll_timer       then C4:KillTimer(poll_timer)       ; poll_timer = nil end
    if preset_timer     then C4:KillTimer(preset_timer)     ; preset_timer = nil end
    if after_write_timer then C4:KillTimer(after_write_timer) ; after_write_timer = nil end
end

-- ---------- proxy command dispatch ----------
local function schedule_post_write_reconcile()
    if after_write_timer then C4:KillTimer(after_write_timer) end
    after_write_timer = C4:SetTimer(POST_WRITE_DELAY_MS, function()
        poll_once(false)
    end, false)
end

local function send_write(payload_opts)
    local body = wled_api.build_write(payload_opts)
    http_post_json('/json/state', body, function(ok, _)
        if ok then mark_online_if_was_offline()
        else
            log:warning('write failed: offline_counter=%d', offline_fails)
            -- writes do not themselves push offline count past threshold; leave poll loop to do that
        end
        schedule_post_write_reconcile()
    end)
end

local function rate_to_ms(rate)
    local n = tonumber(rate) or 0
    if n < 0 then n = 0 end
    return n
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}
    log:info('proxy command %s params=%s', strCommand, tostring(C4 and C4.JsonEncode and C4:JsonEncode(tParams) or ''))

    local seg = segment_id_int()
    local trans = rate_to_ms(tParams.RATE)

    if strCommand == 'ON' then
        local lvl = tonumber(tParams.LEVEL)
        if lvl then
            send_write({ segment_id=seg, on=true, bri=capability.pct_to_wled_bri(lvl), transition_ms=trans })
        else
            send_write({ segment_id=seg, on=true, transition_ms=trans })
        end

    elseif strCommand == 'OFF' then
        send_write({ segment_id=seg, on=false, transition_ms=trans })

    elseif strCommand == 'SET_LEVEL' then
        local lvl = tonumber(tParams.LEVEL) or 0
        if lvl <= 0 then
            send_write({ segment_id=seg, on=false, transition_ms=trans })
        else
            send_write({ segment_id=seg, on=true, bri=capability.pct_to_wled_bri(lvl), transition_ms=trans })
        end

    elseif strCommand == 'RAMP_TO_LEVEL' then
        local lvl = tonumber(tParams.LEVEL) or 0
        local secs = tonumber(tParams.TIME_PERIOD_IN_SECONDS) or 0
        local trans_ms = math.max(0, math.floor(secs * 1000))
        if lvl <= 0 then
            send_write({ segment_id=seg, on=false, transition_ms=trans_ms })
        else
            send_write({ segment_id=seg, on=true, bri=capability.pct_to_wled_bri(lvl), transition_ms=trans_ms })
        end

    elseif strCommand == 'SET_COLOR_TEMPERATURE' then
        if prop('Detected Capability'):sub(1, 3) ~= 'CCT' then
            log:warning('SET_COLOR_TEMPERATURE ignored: segment is not CCT')
            return
        end
        local k = tonumber(tParams.COLOR_TEMPERATURE) or 2700
        send_write({ segment_id=seg, cct=capability.kelvin_to_wled(k), transition_ms=trans })

    elseif strCommand == 'GOTO_LAST_LEVEL' then
        send_write({ segment_id=seg, on=true, transition_ms=trans })

    else
        log:warning('unhandled proxy command: %s', strCommand)
    end
end

-- ---------- custom actions ----------
function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    log:info('custom command %s', strCommand)

    if strCommand == 'Refresh Segments' then
        populate_segment_list()

    elseif strCommand == 'Activate Preset' then
        local id = tonumber(tParams.PresetID)
        if id then
            local body = wled_api.build_preset(id)
            http_post_json('/json/state', body, function(ok, _)
                if ok then mark_online_if_was_offline() end
                schedule_post_write_reconcile()
            end)
        else
            log:warning('Activate Preset: invalid PresetID %s', tostring(tParams.PresetID))
        end
    end
end

-- ---------- dynamic dropdowns ----------
function populate_segment_list()
    http_get('/json/state', function(ok, body)
        local list = { '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '10', '11', '12', '13', '14', '15' }
        if ok then
            local parsed = wled_api.parse_state(body)
            if parsed and parsed.seg then
                list = {}
                for _, s in ipairs(parsed.seg) do
                    local name = (s.n and s.n ~= '') and s.n or '(unnamed)'
                    table.insert(list, string.format('%d: %s', s.id, name))
                end
            end
        end
        C4:UpdateProperty('Segment', list[1] or '0')
        if C4.UpdateProperty_List then C4:UpdateProperty_List('Segment', list) end
    end)
end

function populate_preset_list()
    http_get('/presets.json', function(ok, body)
        local names = {}
        if ok then
            local presets = wled_api.parse_presets(body)
            if presets then
                for _, p in ipairs(presets) do
                    table.insert(names, string.format('%d: %s', p.id, p.name))
                end
                set_prop('Preset Count', tostring(#presets))
            end
        end
        if C4.UpdateCommandList then C4:UpdateCommandList('Activate Preset', 'PresetID', names) end
    end)
end

-- Subsequent tasks add: poll_once, start_poll_loop, ReceivedFromProxy, ExecuteCommand, populate_segment_list, populate_preset_list.
