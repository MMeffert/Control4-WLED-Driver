-- Runs all test_*.lua files in this directory via luaunit.
-- Prepend the vendored module dir so `require('luaunit')` resolves without
-- a system-wide install (see tests/lua_modules/README.md). The vendored path
-- MUST come before `require('luaunit')` below.
package.path = './tests/lua_modules/?.lua;' .. package.path
    .. ';tests/?.lua;src/?.lua;src/lib/?.lua'

local lu = require('luaunit')

require('test_capability')
require('test_state')
require('test_wled_api')
require('test_fade')
require('test_logger')
require('test_driver')
-- Additional test files added as they are created

os.exit(lu.LuaUnit.run())
