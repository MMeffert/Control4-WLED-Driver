-- driver.lua -- main Control4 DriverWorks entry point for WLED CCT Driver.
-- Pure-logic modules live in src/lib/ and are unit-tested outside the Director runtime.

local capability = require('capability')
local state_lib  = require('state')
local wled_api   = require('wled_api')
local logger_lib = require('logger')
local fade_lib   = require('fade')

-- Runtime singletons populated in OnDriverInit
local log
local last_state       = nil
local poll_timer       = nil
local preset_timer     = nil
local after_write_timer = nil
local fade_timer       = nil   -- next step of a fade longer than WLED can do in one write
local fade_expect      = nil   -- { on, bri } the running stepped fade last set
local fade_gen         = 0     -- bumped by stop_fade, so a start-level reading for an old fade is dropped
local known            = nil   -- latest known { on, bri } of the segment, from our writes and polls
local write_seq        = 0     -- bumped on every write, so a poll can tell a write happened meanwhile
local writes_in_flight = 0
local settle_timer     = nil   -- runs for WRITE_SETTLE_MS after each write is answered
local offline_fails    = 0
local OFFLINE_THRESHOLD = 3
local POLL_INTERVAL_MS  = 10 * 1000
local PRESET_REFRESH_MS = 5 * 60 * 1000
local POST_WRITE_DELAY_MS = 1000
local WRITE_SETTLE_MS     = 400   -- WLED applies a preset in its main loop, just after answering
local FADE_READ_DELAY_MS  = 500   -- wait before each try to read a long fade's start level
local FADE_READ_TRIES     = 20    -- so up to 10 s for a preset write to be answered
local LIGHT_PROXY = 5001
local current_cap = 'CCT'
local preset_labels = {}   -- "<id>: <name>" entries for the Activate Preset dropdown

-- ---------- timers ----------
-- C4:SetTimer returns a timer object that is stopped with :Cancel() (C4:KillTimer is for
-- C4:AddTimer ids). Returns nil so callers can write `t = cancel_timer(t)`.
local function cancel_timer(t)
    if t and t.Cancel then t:Cancel() end
    return nil
end

-- True when no write is in flight and the last one was answered at least WRITE_SETTLE_MS ago,
-- so a reading taken now shows what the writes did (a preset is applied after its answer).
local function settled()
    return writes_in_flight == 0 and settle_timer == nil
end

local function stop_fade()
    fade_timer = cancel_timer(fade_timer)
    fade_expect = nil
    fade_gen = fade_gen + 1
end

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

-- ---------- color conversion (Light v2 proxy speaks CIE 1931 xy) ----------
local function kelvin_to_xy(k)
    if C4 and C4.ColorCCTtoXY then return C4:ColorCCTtoXY(k) end
    return capability.kelvin_to_xy(k)
end

local function xy_to_kelvin(x, y)
    if C4 and C4.ColorXYtoCCT then
        local k = C4:ColorXYtoCCT(x, y)
        if k then return k end
    end
    return capability.xy_to_kelvin(x, y)
end

local function is_cct() return current_cap:sub(1, 3) == 'CCT' end

-- Tell the light proxy which controls this segment has (color temperature or brightness only).
local function advertise_capability(cap)
    current_cap = cap
    C4:SendToProxy(LIGHT_PROXY, 'DYNAMIC_CAPABILITIES_CHANGED', capability.proxy_capabilities(cap), 'NOTIFY')
end

-- ---------- capability detection ----------
local function detect_capability_and_advertise(on_complete)
    local override = prop('Segment Type Override') or 'Auto'
    if override == 'CCT' or override == 'Brightness' then
        set_prop('Detected Capability', override)
        persist_set('last_capability', override)
        advertise_capability(override)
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
        advertise_capability(detected)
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
    -- A reading shows WLED's settled state only if no write of ours was in flight or sent meanwhile.
    local seq, quiet = write_seq, settled()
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
        if quiet and seq == write_seq then
            known = { on = seg_state.on, bri = seg_state.bri }
            -- Someone else (a preset, the WLED app, another instance) changed the light: stop the
            -- stepped fade so its next step does not undo that.
            if fade_timer and fade_expect and
               (seg_state.on ~= fade_expect.on or seg_state.bri ~= fade_expect.bri) then
                log:warning('fade stopped: the light was changed from outside this driver')
                stop_fade()
            end
        end
        local delta = force_full_sync and seg_state or state_lib.diff(last_state, seg_state)
        if delta.on ~= nil or delta.bri ~= nil then
            local level = seg_state.on and capability.wled_bri_to_pct(seg_state.bri) or 0
            C4:SendToProxy(LIGHT_PROXY, 'LIGHT_BRIGHTNESS_CHANGED', { LIGHT_BRIGHTNESS_CURRENT = level }, 'NOTIFY')
        end
        if delta.cct ~= nil and is_cct() then
            local x, y = kelvin_to_xy(capability.wled_to_kelvin(seg_state.cct))
            C4:SendToProxy(LIGHT_PROXY, 'LIGHT_COLOR_CHANGED', {
                LIGHT_COLOR_CURRENT_X = x,
                LIGHT_COLOR_CURRENT_Y = y,
                LIGHT_COLOR_CURRENT_COLOR_MODE = 1,  -- 1 = color temperature
            }, 'NOTIFY')
        end
        last_state = seg_state
    end)
end

local function start_poll_loop()
    poll_timer = cancel_timer(poll_timer)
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
end

-- Proxy notifications and UpdatePropertyList must wait until Director has wired the
-- driver up, so start-up work happens here rather than in OnDriverInit.
function OnDriverLateInit()
    set_prop('Connection Status', 'Initializing')
    detect_capability_and_advertise(function(cap)
        log:warning('capability detected: %s', cap)
        poll_once(true)
        start_poll_loop()
        populate_segment_list()
        populate_preset_list()
        preset_timer = cancel_timer(preset_timer)
        preset_timer = C4:SetTimer(PRESET_REFRESH_MS, populate_preset_list, true)
    end)
end

function OnPropertyChanged(property_name)
    if property_name == 'Debug Logging' then
        if log then log:set_debug(is_debug()) end
    elseif property_name == 'Controller IP Address' then
        -- IP changed: re-detect capability and refresh both dropdowns
        if log then log:warning('IP changed to %s; re-initializing', ip()) end
        stop_fade()
        known = nil
        write_seq = write_seq + 1   -- a reading still on its way is from the old controller
        detect_capability_and_advertise(function()
            poll_once(true)
            populate_segment_list()
            populate_preset_list()
        end)
    elseif property_name == 'Segment Type Override' then
        detect_capability_and_advertise(function() poll_once(true) end)
    elseif property_name == 'Segment' then
        -- Another segment may be the other light type; forget the old segment's state.
        last_state = nil
        known = nil
        write_seq = write_seq + 1
        stop_fade()
        detect_capability_and_advertise(function() poll_once(true) end)
    end
end

function OnDriverDestroyed()
    poll_timer        = cancel_timer(poll_timer)
    preset_timer      = cancel_timer(preset_timer)
    after_write_timer = cancel_timer(after_write_timer)
    settle_timer      = cancel_timer(settle_timer)
    stop_fade()
end

-- ---------- proxy command dispatch ----------
local function schedule_post_write_reconcile()
    after_write_timer = cancel_timer(after_write_timer)
    after_write_timer = C4:SetTimer(POST_WRITE_DELAY_MS, function()
        poll_once(false)
    end, false)
end

-- Every POST to /json/state goes through here so polls can tell a write was in flight.
local function post_state(body, callback)
    write_seq = write_seq + 1
    writes_in_flight = writes_in_flight + 1
    http_post_json('/json/state', body, function(ok, data)
        writes_in_flight = math.max(0, writes_in_flight - 1)
        settle_timer = cancel_timer(settle_timer)
        settle_timer = C4:SetTimer(WRITE_SETTLE_MS, function() settle_timer = nil end, false)
        callback(ok, data)
    end)
end

local function send_write(payload_opts, on_fail)
    -- Remember the level this write sets, so a fade sent straight after starts from it.
    -- WLED keeps a segment's brightness while it is off and turns it back on at that level.
    if payload_opts.bri then
        known = { on = payload_opts.on ~= false, bri = payload_opts.bri }
    elseif payload_opts.on == false then
        known = { on = false, bri = known and known.bri }
    elseif payload_opts.on == true and known then
        known.on = true
    end
    local body = wled_api.build_write(payload_opts)
    post_state(body, function(ok, _)
        if ok then mark_online_if_was_offline()
        else
            known = nil   -- the level is unknown until the next reading
            log:warning('write failed: offline_counter=%d', offline_fails)
            if on_fail then on_fail() end
            -- writes do not themselves push offline count past threshold; leave poll loop to do that
        end
        schedule_post_write_reconcile()
    end)
end

local function rate_to_ms(rate)
    local n = tonumber(rate) or 0
    if n < 0 then n = 0 end
    return math.floor(n)
end

-- This segment's level as a WLED bri (0 = off); nil when not known (no reading yet).
local function current_bri()
    if not known then return nil end
    if known.on then return known.bri end   -- nil if its brightness was never seen
    return 0
end

-- Read the segment's level for a long fade that has no start level (a preset was just fired, a
-- write failed, the driver just started). Each try waits FADE_READ_DELAY_MS and reads only when
-- settled(), so WLED has applied a preset first; otherwise, or if the reading fails, it tries
-- again. After FADE_READ_TRIES tries callback(bri) gets the level a settled poll found, or nil.
-- Pending tries use fade_timer and gen, so stop_fade (a newer command) drops them.
local function read_start_bri(gen, tries, callback)
    fade_timer = C4:SetTimer(FADE_READ_DELAY_MS, function()
        fade_timer = nil
        if gen ~= fade_gen then return end
        local function retry()
            if tries <= 1 then callback(current_bri()) ; return end
            read_start_bri(gen, tries - 1, callback)
        end
        if not settled() then retry() ; return end
        local seq = write_seq
        http_get('/json/state', function(ok, body)
            if gen ~= fade_gen then return end
            local wled = ok and wled_api.parse_state(body)
            local seg_state = wled and state_lib.extract_segment(wled, segment_id_int())
            if not seg_state then retry() ; return end   -- no usable answer: try again
            if seq ~= write_seq or writes_in_flight > 0 then retry() ; return end
            known = { on = seg_state.on, bri = seg_state.bri }
            callback(current_bri())
        end)
    end, false)
end

-- Fade this segment's brightness to target_bri (WLED 0-255; 0 = off) over ms milliseconds.
-- One WLED write can fade for at most 65.5 s, so longer fades are sent as steps (fade.lua),
-- timed by fade_timer. A new brightness command or preset stops a fade that is still running.
local function fade_to(seg, target_bri, ms)
    stop_fade()
    local gen = fade_gen

    local function run(start)
        if gen ~= fade_gen then return end
        if start == nil and ms > fade_lib.MAX_SINGLE_MS then
            -- The current level could not be read, so no line to fade along: fade as long as
            -- one write allows.
            log:warning('fade of %d ms shortened to %d ms: current level not known', ms, fade_lib.MAX_SINGLE_MS)
            ms = fade_lib.MAX_SINGLE_MS
        end
        local steps = fade_lib.plan(start or target_bri, target_bri, ms)
        if #steps > 1 then log:info('fade of %d ms sent as %d steps', ms, #steps) end
        local i = 0
        local function send_next()
            fade_timer = nil
            i = i + 1
            local step = steps[i]
            local expect = { on = step.on, bri = step.bri }
            fade_expect = expect
            send_write({ segment_id=seg, on=step.on, bri=step.bri, transition_ms=step.transition_ms }, function()
                -- WLED may still be at the previous step: don't read that as an outside change.
                if fade_expect == expect then fade_expect = nil end
            end)
            local following = steps[i + 1]
            if following then
                fade_timer = C4:SetTimer(following.at_ms - step.at_ms, send_next, false)
            end
        end
        send_next()
    end

    local start = current_bri()
    if start == nil and ms > fade_lib.MAX_SINGLE_MS then
        -- A long fade needs its start level to fade along a line: read it first.
        read_start_bri(gen, FADE_READ_TRIES, run)
    else
        run(start)
    end
end

-- LEVEL is a percentage; 0 or less turns the segment off.
local function fade_to_pct(seg, pct, ms)
    fade_to(seg, pct > 0 and capability.pct_to_wled_bri(pct) or 0, ms)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}
    log:info('proxy command %s params=%s', strCommand, tostring(C4 and C4.JsonEncode and C4:JsonEncode(tParams) or ''))

    local seg = segment_id_int()
    local trans = rate_to_ms(tParams.RATE)

    if strCommand == 'ON' then
        local lvl = tonumber(tParams.LEVEL)
        if lvl then
            fade_to_pct(seg, lvl, trans)
        else
            stop_fade()
            send_write({ segment_id=seg, on=true, transition_ms=trans })
        end

    elseif strCommand == 'OFF' then
        fade_to(seg, 0, trans)

    elseif strCommand == 'SET_LEVEL' then
        fade_to_pct(seg, tonumber(tParams.LEVEL) or 0, trans)

    elseif strCommand == 'RAMP_TO_LEVEL' then
        -- Programming's "ramp to level": TIME is the ramp length in milliseconds.
        fade_to_pct(seg, tonumber(tParams.LEVEL) or 0, rate_to_ms(tParams.TIME))

    elseif strCommand == 'SET_BRIGHTNESS_TARGET' then
        -- Sent instead of SET_LEVEL when supports_target is on or the light has color: RATE (ms).
        -- Without supports_target (before OS 3.3.0) it carries LEVEL and TIME (ms).
        local lvl = tonumber(tParams.LIGHT_BRIGHTNESS_TARGET or tParams.LEVEL) or 0
        fade_to_pct(seg, lvl, rate_to_ms(tParams.RATE or tParams.TIME))

    elseif strCommand == 'SET_COLOR_TARGET' then
        -- Navigator's color-temperature control: the target arrives as CIE 1931 x/y.
        if not is_cct() then
            log:warning('SET_COLOR_TARGET ignored: segment is not CCT')
            return
        end
        local x = tonumber(tParams.LIGHT_COLOR_TARGET_X)
        local y = tonumber(tParams.LIGHT_COLOR_TARGET_Y)
        local k = x and y and xy_to_kelvin(x, y)
        if not k then
            log:warning('SET_COLOR_TARGET ignored: no usable x/y')
            return
        end
        local ms = rate_to_ms(tParams.LIGHT_COLOR_TARGET_RATE or tParams.RATE)
        send_write({ segment_id=seg, cct=capability.kelvin_to_wled(k), transition_ms=ms })

    elseif strCommand == 'GOTO_LAST_LEVEL' then
        stop_fade()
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
        -- The dropdown value is the label "<id>: <name>"; take the leading ID.
        local id = wled_api.parse_preset_id(tParams.PresetID)
        if id then
            stop_fade()  -- the preset sets its own level
            known = nil  -- unknown until the next reading
            local body = wled_api.build_preset(id)
            post_state(body, function(ok, _)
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
        -- WLED unreachable and the dropdown already holds a named segment: keep it as it is.
        if not ok and (prop('Segment') or ''):find(':') then return end
        if ok then
            local parsed = wled_api.parse_state(body)
            if parsed and parsed.seg then
                list = {}
                for _, s in ipairs(parsed.seg) do
                    local name = (s.n and s.n ~= '') and s.n or '(unnamed)'
                    -- UpdatePropertyList takes a comma-separated list
                    table.insert(list, string.format('%d: %s', s.id, (name:gsub(',', ' '))))
                end
            end
        end
        -- Keep the segment this instance is set to; only the list and its label change.
        local current_id = segment_id_int()
        local selected
        for _, label in ipairs(list) do
            if tonumber(label:match('^(%d+)')) == current_id then selected = label ; break end
        end
        if not selected then
            selected = tostring(current_id)
            table.insert(list, 1, selected)
        end
        C4:UpdatePropertyList('Segment', table.concat(list, ','), selected)
    end)
end

function populate_preset_list()
    http_get('/presets.json', function(ok, body)
        if not ok then return end  -- keep the last list
        local presets = wled_api.parse_presets(body)
        if not presets then return end
        local labels = {}
        for _, p in ipairs(presets) do
            table.insert(labels, string.format('%d: %s', p.id, p.name))
        end
        preset_labels = labels
        set_prop('Preset Count', tostring(#presets))
    end)
end

-- Director calls this when Composer opens a DYNAMIC_LIST command parameter.
function GetCommandParamList(command, param)
    if command == 'Activate Preset' and param == 'PresetID' then
        return preset_labels
    end
    return {}
end

