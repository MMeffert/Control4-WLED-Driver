local lu = require('luaunit')
local logger = require('logger')

TestLogger = {}

function TestLogger:setUp()
    self.messages = {}
    self.log = logger.new({ sink = function(level, msg) table.insert(self.messages, {level=level, msg=msg}) end })
end

function TestLogger:test_warning_and_error_always_logged()
    self.log:set_debug(false)
    self.log:warning('w')
    self.log:error('e')
    lu.assertEquals(#self.messages, 2)
end

function TestLogger:test_info_suppressed_when_debug_off()
    self.log:set_debug(false)
    self.log:info('i')
    lu.assertEquals(#self.messages, 0)
end

function TestLogger:test_info_logged_when_debug_on()
    self.log:set_debug(true)
    self.log:info('i')
    lu.assertEquals(#self.messages, 1)
    lu.assertEquals(self.messages[1].level, 'INFO')
    lu.assertEquals(self.messages[1].msg, 'i')
end

function TestLogger:test_message_prefix_includes_level()
    self.log:set_debug(true)
    self.log:warning('careful')
    lu.assertEquals(self.messages[1].level, 'WARNING')
end

function TestLogger:test_format_string_interpolation()
    self.log:set_debug(true)
    self.log:info('value=%d name=%s', 42, 'x')
    lu.assertEquals(self.messages[1].msg, 'value=42 name=x')
end
