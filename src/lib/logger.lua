-- logger.lua -- a tiny leveled logger with a pluggable sink.
-- In the driver, sink routes to C4:DebugLog or print; in tests, we inject a capture.

local M = {}

local Logger = {}
Logger.__index = Logger

function Logger:set_debug(on) self._debug = (on == true) end

function Logger:_emit(level, fmt, ...)
    local msg = fmt
    if select('#', ...) > 0 then
        msg = string.format(fmt, ...)
    end
    self._sink(level, msg)
end

function Logger:info(fmt, ...)
    if self._debug then self:_emit('INFO', fmt, ...) end
end

function Logger:warning(fmt, ...)
    self:_emit('WARNING', fmt, ...)
end

function Logger:error(fmt, ...)
    self:_emit('ERROR', fmt, ...)
end

--- Create a new logger instance.
--- opts: { sink = function(level, msg) ... }  -- default prints to stdout
function M.new(opts)
    opts = opts or {}
    local sink = opts.sink or function(level, msg) print(string.format('[%s] %s', level, msg)) end
    return setmetatable({ _sink = sink, _debug = false }, Logger)
end

return M
