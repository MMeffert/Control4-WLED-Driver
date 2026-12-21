-- wled_api.lua -- pure payload builders and response parsers for WLED JSON API.
-- HTTP is handled in driver.lua; this module does not perform I/O.

local M = {}

-- Try Director's C4 JSON helper first, fall back to dkjson for unit tests.
local json_encode, json_decode
if C4 and C4.JsonEncode then
    json_encode = function(t) return C4:JsonEncode(t) end
    json_decode = function(s) return C4:JsonDecode(s) end
else
    local ok, dk = pcall(require, 'dkjson')
    if ok then
        json_encode = function(t) return dk.encode(t) end
        json_decode = function(s)
            local obj, _, err = dk.decode(s)
            if err then return nil end
            return obj
        end
    else
        error('No JSON library available (need dkjson or Control4 C4:JsonEncode)')
    end
end

--- Build a POST /json/state payload for a single segment write.
--- opts: { segment_id, on?, bri?, cct?, transition_ms? }
--- transition_ms is sent as `tt`, WLED's one-off transition in 100 ms units, so a fade from
--- Control4 does not change WLED's own default transition (used by presets and the WLED app).
--- WLED holds the time as a 16-bit millisecond count, so values over 655 units wrap around
--- (a 10-minute fade would become about 10 s); the value is capped at 655 (65.5 s). Longer fades
--- are split into steps by fade.lua.
M.MAX_TRANSITION_UNITS = 655

function M.build_write(opts)
    local seg = { id = opts.segment_id }
    if opts.on  ~= nil then seg.on  = opts.on  end
    if opts.bri ~= nil then seg.bri = opts.bri end
    if opts.cct ~= nil then seg.cct = opts.cct end
    local root = { seg = { seg } }
    -- Lighting a segment also switches WLED's master power on: with the master off, a segment
    -- that is "on" stays dark. Turning a segment off leaves the master alone (other segments).
    if opts.on == true then root.on = true end
    if opts.transition_ms ~= nil then
        local units = math.floor(math.max(0, opts.transition_ms) / 100)
        root.tt = math.min(units, M.MAX_TRANSITION_UNITS)
    end
    return json_encode(root)
end

--- Build a POST /json/state payload to activate a saved preset by ID.
function M.build_preset(preset_id)
    return json_encode({ ps = preset_id })
end

--- Parse /json/state response. Returns nil on parse error.
function M.parse_state(raw)
    if raw == nil or raw == '' then return nil end
    local obj = json_decode(raw)
    if type(obj) ~= 'table' then return nil end
    return obj
end

--- Parse /json/info response. Returns { version, name, seglc } or nil.
function M.parse_info(raw)
    if raw == nil or raw == '' then return nil end
    local obj = json_decode(raw)
    if type(obj) ~= 'table' or type(obj.leds) ~= 'table' then return nil end
    return {
        version = obj.ver,
        name    = obj.name,
        seglc   = obj.leds.seglc or {},
    }
end

--- Parse /presets.json response. Returns a sorted list of {id, name} for non-empty presets.
function M.parse_presets(raw)
    if raw == nil then return nil end
    local obj = json_decode(raw)
    if type(obj) ~= 'table' then return nil end
    local list = {}
    for id_str, body in pairs(obj) do
        local id = tonumber(id_str)
        if id and id > 0 and type(body) == 'table' and body.n and body.n ~= '' then
            table.insert(list, { id = id, name = body.n })
        end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
end

--- Read a preset ID from the Activate Preset dropdown value.
--- Control4 passes the chosen label ("3: Evening"); a bare number ("3" or 3) also works.
--- Returns a positive integer or nil.
function M.parse_preset_id(value)
    if type(value) == 'number' then
        if value >= 1 and value == math.floor(value) then return math.floor(value) end
        return nil
    end
    if type(value) ~= 'string' then return nil end
    local digits = value:match('^%s*(%d+)')
    local id = digits and tonumber(digits)
    if id and id >= 1 then return math.floor(id) end
    return nil
end

return M
