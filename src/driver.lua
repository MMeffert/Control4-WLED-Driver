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
        poll_once(true)           -- immediate first sync
        start_poll_loop()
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

-- Subsequent tasks add: poll_once, start_poll_loop, ReceivedFromProxy, ExecuteCommand, populate_segment_list, populate_preset_list.
