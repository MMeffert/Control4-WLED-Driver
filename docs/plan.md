# Control4 WLED CCT Driver Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Control4 DriverWorks driver (`.c4z`) that exposes WLED segments as native tunable-white or brightness-only Lightv2 lights in Control4, with saved WLED presets available as dynamic scene triggers.

**Architecture:** Lua driver using Lightv2 proxy. One driver instance per WLED segment. HTTP-only communication via WLED JSON API. Pure-logic helpers in `src/lib/` are unit-tested with luaunit before touching any Composer integration. Design spec at `docs/design.md` is authoritative.

**Tech Stack:** Lua 5.3 (dev) / Lua 5.1 compatible (Director runtime); XML for DriverWorks manifest; Python `drivers-driverpackager` for `.c4z` build; luaunit for unit tests; bash + curl for live integration tests; Control4 Composer Pro for smoke tests.

---

## Phase 1: Development Environment

### Task 1: Install tooling and verify

**Files:**
- No repo files modified
- Installs into `$HOME/tools/` and system brew

- [ ] **Step 1: Install Lua 5.3 and luarocks**

```bash
brew install lua luarocks
```

Expected: `lua -v` reports `Lua 5.3.x` or `5.4.x`.

- [ ] **Step 2: Install luaunit**

```bash
luarocks install luaunit
lua -e 'require("luaunit")'
```

Expected: no output and no error. If error, add `$(luarocks path --lr-path)` to Lua path.

- [ ] **Step 3: Clone driverpackager**

```bash
mkdir -p ~/tools && git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager
python3 -m pip install --user -r ~/tools/drivers-driverpackager/requirements.txt
```

Expected: clone success, pip install success.

- [ ] **Step 4: Install VS Code extension**

Via VS Code UI: Extensions → search `annex4-inc.vscode-control4-ext` → Install.

Expected: extension listed in Installed Extensions; Lua files get syntax highlighting.

- [ ] **Step 5: Clone reference drivers for offline reading**

```bash
git clone https://github.com/snap-one/drivers-common-public ~/tools/drivers-common-public
git clone https://github.com/corytron/Hue_Scenes ~/tools/reference-Hue_Scenes
```

Expected: both clones succeed.

- [ ] **Step 6: Copy env template**

```bash
cd ~/Git/Sandbox/2026-04-22-control4-wled-cct-driver
cp .env.example .env.local
```

Edit `.env.local` and set `WLED_TEST_IP` to a reachable WLED device. `.env.local` is gitignored.

- [ ] **Step 7: Verify .env.local is ignored**

```bash
cd ~/Git/Sandbox/2026-04-22-control4-wled-cct-driver
git status --porcelain | grep -E '\.env\.local' && echo "LEAK" || echo "OK: .env.local is ignored"
```

Expected: `OK: .env.local is ignored`.

- [ ] **Step 8: Commit tooling documentation**

No repo changes yet (tooling is installed outside). No commit.

---

## Phase 2: Pure Helper Libraries (TDD)

Each library in `src/lib/` is pure Lua: no I/O, no C4 runtime, fully unit-testable.

### Task 2: `lib/capability.lua` -- Kelvin/WLED mapping and bit decoding

**Files:**
- Create: `src/lib/capability.lua`
- Create: `tests/run_tests.lua`
- Create: `tests/test_capability.lua`

- [ ] **Step 1: Create test runner**

Create `tests/run_tests.lua`:

```lua
-- Runs all test_*.lua files in this directory via luaunit
package.path = package.path .. ';tests/?.lua;src/?.lua;src/lib/?.lua'

local lu = require('luaunit')

require('test_capability')
-- Additional test files added as they are created

os.exit(lu.LuaUnit.run())
```

- [ ] **Step 2: Write the failing tests**

Create `tests/test_capability.lua`:

```lua
local lu = require('luaunit')
local cap = require('capability')

TestCapability = {}

function TestCapability:test_kelvin_to_wled_endpoints()
    lu.assertEquals(cap.kelvin_to_wled(2700), 0)
    lu.assertEquals(cap.kelvin_to_wled(6500), 255)
end

function TestCapability:test_kelvin_to_wled_midpoints()
    lu.assertEquals(cap.kelvin_to_wled(3600), 60)
    lu.assertEquals(cap.kelvin_to_wled(4600), 127)
    lu.assertEquals(cap.kelvin_to_wled(5500), 188)
end

function TestCapability:test_kelvin_to_wled_clamps_low()
    lu.assertEquals(cap.kelvin_to_wled(1000), 0)
    lu.assertEquals(cap.kelvin_to_wled(-5), 0)
end

function TestCapability:test_kelvin_to_wled_clamps_high()
    lu.assertEquals(cap.kelvin_to_wled(10000), 255)
end

function TestCapability:test_wled_to_kelvin_endpoints()
    lu.assertEquals(cap.wled_to_kelvin(0), 2700)
    lu.assertEquals(cap.wled_to_kelvin(255), 6500)
end

function TestCapability:test_wled_to_kelvin_roundtrip_drift_under_10k()
    for _, k in ipairs({2700, 3200, 3600, 4000, 4600, 5000, 5500, 6000, 6500}) do
        local rt = cap.wled_to_kelvin(cap.kelvin_to_wled(k))
        lu.assertTrue(math.abs(rt - k) <= 10,
            string.format("Round-trip drift too large at %dK -> %dK (drift %d)", k, rt, math.abs(rt - k)))
    end
end

function TestCapability:test_wled_to_kelvin_clamps()
    lu.assertEquals(cap.wled_to_kelvin(-5), 2700)
    lu.assertEquals(cap.wled_to_kelvin(999), 6500)
end

function TestCapability:test_decode_seglc_cct()
    lu.assertEquals(cap.decode_seglc(0x04), 'CCT')  -- bit 2
    lu.assertEquals(cap.decode_seglc(0x06), 'CCT')  -- bits 1+2; CCT wins
    lu.assertEquals(cap.decode_seglc(0x07), 'CCT')  -- bits 0+1+2; CCT wins (RGB deferred in v1)
end

function TestCapability:test_decode_seglc_brightness()
    lu.assertEquals(cap.decode_seglc(0x02), 'Brightness')
    lu.assertEquals(cap.decode_seglc(0x03), 'Brightness')  -- bits 0+1 without CCT; last-known is caller's concern, we return Brightness
end

function TestCapability:test_decode_seglc_unknown()
    lu.assertEquals(cap.decode_seglc(0x00), nil)
    lu.assertEquals(cap.decode_seglc(0x01), nil)  -- RGB only; not supported in v1
end

function TestCapability:test_brightness_pct_to_wled()
    lu.assertEquals(cap.pct_to_wled_bri(0), 0)
    lu.assertEquals(cap.pct_to_wled_bri(100), 255)
    lu.assertEquals(cap.pct_to_wled_bri(50), 128)
end

function TestCapability:test_brightness_wled_to_pct()
    lu.assertEquals(cap.wled_bri_to_pct(0), 0)
    lu.assertEquals(cap.wled_bri_to_pct(255), 100)
    lu.assertEquals(cap.wled_bri_to_pct(128), 50)
end
```

- [ ] **Step 3: Run the tests and verify they fail**

Run: `lua tests/run_tests.lua`

Expected: All tests fail with `module 'capability' not found` or similar.

- [ ] **Step 4: Write minimal implementation**

Create `src/lib/capability.lua`:

```lua
-- capability.lua -- pure Lua helpers for CCT mapping, brightness math, WLED bit decoding.
-- No side effects. Unit-testable outside the Control4 runtime.

local M = {}

local KELVIN_MIN = 2700
local KELVIN_MAX = 6500
local KELVIN_SPAN = KELVIN_MAX - KELVIN_MIN  -- 3800

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function iround(x)
    return math.floor(x + 0.5)
end

function M.kelvin_to_wled(kelvin)
    kelvin = clamp(kelvin, KELVIN_MIN, KELVIN_MAX)
    return iround((kelvin - KELVIN_MIN) * 255 / KELVIN_SPAN)
end

function M.wled_to_kelvin(cct_value)
    cct_value = clamp(cct_value, 0, 255)
    return iround(KELVIN_MIN + cct_value * KELVIN_SPAN / 255)
end

function M.pct_to_wled_bri(pct)
    pct = clamp(pct, 0, 100)
    return iround(pct * 255 / 100)
end

function M.wled_bri_to_pct(wled_bri)
    wled_bri = clamp(wled_bri, 0, 255)
    return iround(wled_bri * 100 / 255)
end

-- SEG_CAPABILITY_RGB = 0x01, W = 0x02, CCT = 0x04
-- v1 returns "CCT" if CCT bit is set, "Brightness" if W bit set (and CCT is not),
-- nil for anything else (caller uses last-known or permissive default).
function M.decode_seglc(lc)
    if type(lc) ~= 'number' then return nil end
    if math.floor(lc / 4) % 2 == 1 then return 'CCT' end       -- bit 2
    if math.floor(lc / 2) % 2 == 1 then return 'Brightness' end -- bit 1
    return nil
end

return M
```

- [ ] **Step 5: Run the tests and verify they pass**

Run: `lua tests/run_tests.lua`

Expected: `OK (12 tests passed)` or similar. If any fail, fix the implementation, not the test.

- [ ] **Step 6: Commit**

```bash
git add src/lib/capability.lua tests/run_tests.lua tests/test_capability.lua
git commit -m "feat(lib): capability.lua -- Kelvin/WLED math and seglc decoding"
```

---

### Task 3: `lib/state.lua` -- state diffing

**Files:**
- Create: `src/lib/state.lua`
- Create: `tests/test_state.lua`

- [ ] **Step 1: Write the failing tests**

Create `tests/test_state.lua`:

```lua
local lu = require('luaunit')
local state = require('state')

TestState = {}

function TestState:test_equal_states_no_diff()
    local a = {on=true, bri=255, cct=127}
    local b = {on=true, bri=255, cct=127}
    lu.assertEquals(state.diff(a, b), {})
end

function TestState:test_bri_changed()
    local a = {on=true, bri=100, cct=127}
    local b = {on=true, bri=200, cct=127}
    lu.assertEquals(state.diff(a, b), {bri=200})
end

function TestState:test_cct_changed()
    local a = {on=true, bri=100, cct=50}
    local b = {on=true, bri=100, cct=200}
    lu.assertEquals(state.diff(a, b), {cct=200})
end

function TestState:test_on_toggle()
    local a = {on=false, bri=0, cct=127}
    local b = {on=true, bri=255, cct=127}
    local d = state.diff(a, b)
    lu.assertEquals(d.on, true)
    lu.assertEquals(d.bri, 255)
end

function TestState:test_nil_previous_all_fields_are_new()
    local b = {on=true, bri=255, cct=127}
    local d = state.diff(nil, b)
    lu.assertEquals(d.on, true)
    lu.assertEquals(d.bri, 255)
    lu.assertEquals(d.cct, 127)
end

function TestState:test_extract_segment_from_wled_state()
    local wled = {
        on=true, bri=200,
        seg={
            {id=0, on=true, bri=255, cct=50},
            {id=1, on=false, bri=255, cct=127},
        },
    }
    local s = state.extract_segment(wled, 0)
    lu.assertEquals(s.on, true)
    lu.assertEquals(s.bri, 200)       -- effective = master_bri (seg.bri == 255 implies delegate to master)
    lu.assertEquals(s.cct, 50)
end

function TestState:test_extract_segment_missing_returns_nil()
    local wled = {on=true, bri=200, seg={{id=0, on=true, bri=255, cct=50}}}
    lu.assertNil(state.extract_segment(wled, 99))
end

function TestState:test_effective_brightness_respects_segment()
    -- Segment has its own lower brightness
    local wled = {on=true, bri=200, seg={{id=0, on=true, bri=128, cct=50}}}
    local s = state.extract_segment(wled, 0)
    -- effective = (seg_bri * master_bri) / 255 = (128 * 200) / 255 = 100
    lu.assertEquals(s.bri, 100)
end

function TestState:test_off_master_overrides_segment_on()
    local wled = {on=false, bri=200, seg={{id=0, on=true, bri=255, cct=50}}}
    local s = state.extract_segment(wled, 0)
    lu.assertEquals(s.on, false)
end
```

Add to `tests/run_tests.lua`: `require('test_state')`.

- [ ] **Step 2: Run tests and verify failure**

Run: `lua tests/run_tests.lua`

Expected: failures in the new `TestState` tests.

- [ ] **Step 3: Write minimal implementation**

Create `src/lib/state.lua`:

```lua
-- state.lua -- pure helpers for state diff and WLED segment extraction.

local M = {}

local function iround(x) return math.floor(x + 0.5) end
local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- Compute the delta from prev -> next. Returns a table with only changed fields.
-- If prev is nil, every non-nil field in next is "changed".
function M.diff(prev, next)
    local d = {}
    if prev == nil then prev = {} end
    for k, v in pairs(next) do
        if prev[k] ~= v then d[k] = v end
    end
    return d
end

-- Extract a segment's effective state from a full WLED /json/state response.
-- Returns nil if segment id is not present.
-- Effective brightness = (seg.bri * master.bri) / 255, clamped 0-255.
-- Effective on = master.on AND seg.on.
function M.extract_segment(wled_state, segment_id)
    if not wled_state or not wled_state.seg then return nil end
    for _, seg in ipairs(wled_state.seg) do
        if seg.id == segment_id then
            local master_bri = wled_state.bri or 255
            local seg_bri = seg.bri or 255
            local effective_bri = iround(seg_bri * master_bri / 255)
            effective_bri = clamp(effective_bri, 0, 255)
            return {
                on  = (wled_state.on ~= false) and (seg.on ~= false),
                bri = effective_bri,
                cct = seg.cct or 127,
            }
        end
    end
    return nil
end

return M
```

- [ ] **Step 4: Run tests and verify pass**

Run: `lua tests/run_tests.lua`

Expected: all tests (including `TestCapability`) pass.

- [ ] **Step 5: Commit**

```bash
git add src/lib/state.lua tests/test_state.lua tests/run_tests.lua
git commit -m "feat(lib): state.lua -- state diff and segment extraction"
```

---

### Task 4: `lib/wled_api.lua` -- HTTP payload builders

Note: actual HTTP calls happen in driver.lua via `C4:urlPost`. This lib is only the payload construction and response parsing, which is fully pure and testable.

**Files:**
- Create: `src/lib/wled_api.lua`
- Create: `tests/test_wled_api.lua`
- Create: `tests/fixtures/state.json`
- Create: `tests/fixtures/info.json`
- Create: `tests/fixtures/presets.json`

- [ ] **Step 1: Create fixtures**

Create `tests/fixtures/state.json`:

```json
{"on":true,"bri":200,"seg":[{"id":0,"on":true,"bri":255,"cct":50},{"id":1,"on":false,"bri":255,"cct":127},{"id":2,"on":true,"bri":255,"cct":127}]}
```

Create `tests/fixtures/info.json`:

```json
{"ver":"0.15.4","name":"Test WLED","leds":{"count":3,"seglc":[6,6,2]}}
```

Create `tests/fixtures/presets.json`:

```json
{"0":{},"1":{"n":"Warm"},"2":{"n":"Cool"},"3":{"n":"Workout"}}
```

- [ ] **Step 2: Write the failing tests**

Create `tests/test_wled_api.lua`:

```lua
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
    -- {"seg":[{"id":0,"on":true,"bri":255}],"transition":5}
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
    -- {"ps":3}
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
    -- Skip preset 0 (empty), return {id=1,name="Warm"}, {id=2,name="Cool"}, {id=3,name="Workout"}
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
```

Add to `tests/run_tests.lua`: `require('test_wled_api')`.

- [ ] **Step 3: Run tests, verify failure**

Run: `lua tests/run_tests.lua`

Expected: `TestWLEDApi` tests fail; others still pass.

- [ ] **Step 4: Write minimal implementation**

The driver runtime on the Director has a builtin JSON library (`require('json')` or `C4:JsonDecode`). For unit tests, use `dkjson`. Detect at load time:

```bash
luarocks install dkjson
```

Create `src/lib/wled_api.lua`:

```lua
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

-- Build a POST /json/state payload for a single segment write.
-- opts: { segment_id, on?, bri?, cct?, transition_ms? }
-- transition_ms is mapped to WLED's 100ms-unit transition field.
function M.build_write(opts)
    local seg = { id = opts.segment_id }
    if opts.on  ~= nil then seg.on  = opts.on  end
    if opts.bri ~= nil then seg.bri = opts.bri end
    if opts.cct ~= nil then seg.cct = opts.cct end
    local root = { seg = { seg } }
    if opts.transition_ms ~= nil then
        root.transition = math.floor(opts.transition_ms / 100)
    end
    return json_encode(root)
end

-- Build a POST /json/state payload to activate a saved preset by ID.
function M.build_preset(preset_id)
    return json_encode({ ps = preset_id })
end

-- Parse /json/state response. Returns nil on parse error.
function M.parse_state(raw)
    if raw == nil or raw == '' then return nil end
    local obj = json_decode(raw)
    if type(obj) ~= 'table' then return nil end
    return obj
end

-- Parse /json/info response. Returns { version, name, seglc } or nil.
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

-- Parse /presets.json response. Returns a sorted list of {id, name} for non-empty presets.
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

return M
```

- [ ] **Step 5: Run tests, verify pass**

Run: `lua tests/run_tests.lua`

Expected: all `TestWLEDApi` tests pass (and all previous tests still pass).

- [ ] **Step 6: Commit**

```bash
git add src/lib/wled_api.lua tests/test_wled_api.lua tests/fixtures/ tests/run_tests.lua
git commit -m "feat(lib): wled_api.lua -- payload builders and JSON parsers"
```

---

### Task 5: `lib/logger.lua` -- debug-aware logger

**Files:**
- Create: `src/lib/logger.lua`
- Create: `tests/test_logger.lua`

- [ ] **Step 1: Write the failing tests**

Create `tests/test_logger.lua`:

```lua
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
```

Add to `tests/run_tests.lua`: `require('test_logger')`.

- [ ] **Step 2: Run tests, verify failure**

Run: `lua tests/run_tests.lua`

Expected: `TestLogger` tests fail.

- [ ] **Step 3: Write minimal implementation**

Create `src/lib/logger.lua`:

```lua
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

function M.new(opts)
    opts = opts or {}
    local sink = opts.sink or function(level, msg) print(string.format('[%s] %s', level, msg)) end
    return setmetatable({ _sink = sink, _debug = false }, Logger)
end

return M
```

- [ ] **Step 4: Run tests, verify pass**

Run: `lua tests/run_tests.lua`

Expected: all tests pass.

- [ ] **Step 5: Commit**

```bash
git add src/lib/logger.lua tests/test_logger.lua tests/run_tests.lua
git commit -m "feat(lib): logger.lua -- debug-aware leveled logger"
```

---

## Phase 3: Driver XML

### Task 6: `driver.xml` -- DriverWorks manifest

**Files:**
- Create: `src/driver.xml`

Study `~/tools/reference-Hue_Scenes/driver.xml` for the exact Lightv2 proxy structure and property formatting. The template below is the skeleton; verify proxy IDs and property types match the currently supported Lightv2 schema.

- [ ] **Step 1: Study the reference**

```bash
less ~/tools/reference-Hue_Scenes/driver.xml
```

Note: Lightv2 proxy block, property `type` values, `command` and `notification` structure. Keep the file open in a second terminal while writing `driver.xml`.

- [ ] **Step 2: Write `src/driver.xml`**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<devicedata>
    <copyright>Copyright 2026 Mitchell Meffert. Licensed MIT (planned).</copyright>
    <creator>Mitchell Meffert</creator>
    <manufacturer>WLED community</manufacturer>
    <model>WLED CCT Driver</model>
    <created>2026-04-22</created>
    <modified>2026-04-22</modified>
    <name>WLED CCT Driver</name>
    <version>0.1.0</version>
    <small>icons/icon_device_sm.png</small>
    <large>icons/icon_device_lg.png</large>
    <control>lua_gen</control>
    <controlmethod>other</controlmethod>
    <driver>DriverWorks</driver>
    <proxies qty="1">
        <proxy proxybindingid="5001" name="WLED Segment">light_v2</proxy>
    </proxies>
    <connections>
        <connection>
            <id>5001</id>
            <facing>6</facing>
            <connectionname>WLED Segment</connectionname>
            <type>1</type>
            <consumer>False</consumer>
            <audiosource>False</audiosource>
            <videosource>False</videosource>
            <linelevel>False</linelevel>
            <classes>
                <class>
                    <classname>LIGHT_V2</classname>
                </class>
            </classes>
        </connection>
    </connections>
    <config>
        <power_management>false</power_management>
        <documentation file="www/driver_documentation.rtf"/>
        <script file="driver.lua"/>
        <properties>
            <property>
                <name>Driver Version</name>
                <type>STRING</type>
                <default>0.1.0</default>
                <readonly>true</readonly>
            </property>
            <property>
                <name>Controller IP Address</name>
                <type>STRING</type>
                <default></default>
                <readonly>false</readonly>
            </property>
            <property>
                <name>Segment</name>
                <type>LIST</type>
                <default>0</default>
                <readonly>false</readonly>
                <items>
                    <item>0</item>
                </items>
            </property>
            <property>
                <name>Segment Type Override</name>
                <type>LIST</type>
                <default>Auto</default>
                <readonly>false</readonly>
                <items>
                    <item>Auto</item>
                    <item>CCT</item>
                    <item>Brightness</item>
                </items>
            </property>
            <property>
                <name>Debug Logging</name>
                <type>LIST</type>
                <default>Off</default>
                <readonly>false</readonly>
                <items>
                    <item>Off</item>
                    <item>On</item>
                </items>
            </property>
            <property>
                <name>WLED Firmware Version</name>
                <type>STRING</type>
                <default></default>
                <readonly>true</readonly>
            </property>
            <property>
                <name>Detected Capability</name>
                <type>STRING</type>
                <default>Unknown</default>
                <readonly>true</readonly>
            </property>
            <property>
                <name>Preset Count</name>
                <type>STRING</type>
                <default>0</default>
                <readonly>true</readonly>
            </property>
            <property>
                <name>Last Poll</name>
                <type>STRING</type>
                <default>never</default>
                <readonly>true</readonly>
            </property>
            <property>
                <name>Connection Status</name>
                <type>STRING</type>
                <default>Initializing</default>
                <readonly>true</readonly>
            </property>
        </properties>
        <commands>
            <command>
                <name>Refresh Segments</name>
                <description>Query WLED for current segment list and update the Segment dropdown.</description>
            </command>
            <command>
                <name>Activate Preset</name>
                <description>Activate a saved WLED preset.</description>
                <params>
                    <param>
                        <name>PresetID</name>
                        <type>LIST</type>
                        <default></default>
                    </param>
                </params>
            </command>
        </commands>
        <actions/>
        <events/>
    </config>
</devicedata>
```

- [ ] **Step 3: Validate XML syntax**

```bash
xmllint --noout src/driver.xml && echo "OK"
```

Expected: `OK`. If error, fix syntax and re-run.

- [ ] **Step 4: Commit**

```bash
git add src/driver.xml
git commit -m "feat(driver): driver.xml manifest with Lightv2 proxy and properties"
```

---

## Phase 4: Main Driver Lua

### Task 7: `driver.lua` -- skeleton, OnDriverInit, property glue

**Files:**
- Create: `src/driver.lua`

- [ ] **Step 1: Write the skeleton**

Create `src/driver.lua`:

```lua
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
        -- Task 8 starts the poll loop here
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
```

- [ ] **Step 2: Sanity check with a Lua linter**

```bash
luac -p src/driver.lua && echo "OK: syntax valid"
```

Expected: `OK: syntax valid`.

- [ ] **Step 3: Commit**

```bash
git add src/driver.lua
git commit -m "feat(driver): driver.lua skeleton with capability detection and lifecycle callbacks"
```

---

### Task 8: Polling loop and state sync

**Files:**
- Modify: `src/driver.lua`

- [ ] **Step 1: Append polling functions**

Append to `src/driver.lua` (before the trailing comment):

```lua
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

-- Replace OnDriverInit's capability callback to also start polling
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
```

Remove the earlier `OnDriverInit` definition (the skeleton one) so only one remains.

- [ ] **Step 2: Syntax check**

```bash
luac -p src/driver.lua && echo "OK"
```

- [ ] **Step 3: Commit**

```bash
git add src/driver.lua
git commit -m "feat(driver): 10s poll loop + C4 state sync + offline tracking"
```

---

### Task 9: `ReceivedFromProxy` -- Lightv2 command dispatch

**Files:**
- Modify: `src/driver.lua`

- [ ] **Step 1: Append proxy command handler**

Append to `src/driver.lua`:

```lua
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
```

- [ ] **Step 2: Syntax check**

```bash
luac -p src/driver.lua && echo "OK"
```

- [ ] **Step 3: Commit**

```bash
git add src/driver.lua
git commit -m "feat(driver): ReceivedFromProxy handler for Lightv2 commands"
```

---

### Task 10: Custom action + dynamic dropdowns

**Files:**
- Modify: `src/driver.lua`

- [ ] **Step 1: Append custom action handler and dropdown populators**

Append to `src/driver.lua`:

```lua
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
        C4:UpdateProperty_List('Segment', list)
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
        -- The dropdown for the Activate Preset command param is populated dynamically.
        -- Director API: C4:UpdateCommandList("Activate Preset", "PresetID", names)
        if C4.UpdateCommandList then C4:UpdateCommandList('Activate Preset', 'PresetID', names) end
    end)
end

-- Extend OnDriverInit to populate dropdowns after capability detection.
local original_OnDriverInit = OnDriverInit
function OnDriverInit()
    original_OnDriverInit()
    populate_segment_list()
    populate_preset_list()
    if preset_timer then C4:KillTimer(preset_timer) end
    preset_timer = C4:SetTimer(PRESET_REFRESH_MS, populate_preset_list, true)
end
```

- [ ] **Step 2: Syntax check**

```bash
luac -p src/driver.lua && echo "OK"
```

- [ ] **Step 3: Commit**

```bash
git add src/driver.lua
git commit -m "feat(driver): custom action Activate Preset + dynamic dropdowns"
```

---

## Phase 5: Build Tooling

### Task 11: `squishy.json` + `build.sh`

**Files:**
- Create: `src/squishy.json`
- Create: `scripts/build.sh`

- [ ] **Step 1: Write squishy.json**

Create `src/squishy.json`:

```json
{
    "driver": "wled_cct",
    "version": "0.1.0",
    "source": ".",
    "artifact_output": "../build",
    "manifest": "driver.xml",
    "encrypt": false,
    "include": ["driver.xml", "driver.lua", "lib/*.lua", "www/**/*"]
}
```

- [ ] **Step 2: Write the build script**

Create `scripts/build.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKGER="${HOME}/tools/drivers-driverpackager/src/driver-package.py"

if [ ! -f "$PKGER" ]; then
    echo "drivers-driverpackager not found at $PKGER" >&2
    echo "Run: git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager" >&2
    exit 1
fi

mkdir -p "$ROOT/build"
cd "$ROOT/src"

python3 "$PKGER" -s squishy.json

# drivers-driverpackager leaves the .c4z in the parent of source
if [ -f "$ROOT/build/wled_cct.c4z" ]; then
    echo "OK: $ROOT/build/wled_cct.c4z"
    ls -la "$ROOT/build/wled_cct.c4z"
else
    echo "Build did not produce expected .c4z; check driver-package.py output above" >&2
    exit 2
fi
```

- [ ] **Step 3: Make it executable and test**

```bash
chmod +x scripts/build.sh
scripts/build.sh
```

Expected: `OK: <path>/build/wled_cct.c4z` with a nonzero size. If driver-package.py errors, read its output carefully and adjust `squishy.json` or the source layout.

- [ ] **Step 4: Commit**

```bash
git add src/squishy.json scripts/build.sh
git commit -m "feat(build): squishy.json and build.sh for .c4z packaging"
```

---

## Phase 6: Live Integration Test

### Task 12: Live WLED integration script

**Files:**
- Create: `tests/test_wled_api_live.sh`

- [ ] **Step 1: Write the script**

Create `tests/test_wled_api_live.sh`:

```bash
#!/usr/bin/env bash
# Integration test -- hits the real WLED device configured in .env.local
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$ROOT/.env.local" ] && . "$ROOT/.env.local"

if [ -z "${WLED_TEST_IP:-}" ]; then
    echo "WLED_TEST_IP not set; skipping live integration tests"
    exit 0
fi

BASE="http://${WLED_TEST_IP}"
fail=0

assert_json_has_key() {
    local url="$1" key="$2"
    if curl -sf --max-time 3 "$url" | python3 -c "import sys,json; d=json.load(sys.stdin); sys.exit(0 if '$key' in str(d) else 1)"; then
        echo "PASS: $url contains $key"
    else
        echo "FAIL: $url missing $key"; fail=$((fail+1))
    fi
}

assert_json_has_key "$BASE/json/info" "ver"
assert_json_has_key "$BASE/json/info" "seglc"
assert_json_has_key "$BASE/json/state" "seg"
assert_json_has_key "$BASE/presets.json" "n"

if [ "$fail" -gt 0 ]; then
    echo ""; echo "$fail checks failed"
    exit 1
fi
echo ""; echo "All integration checks passed against $WLED_TEST_IP"
```

- [ ] **Step 2: Run it**

```bash
chmod +x tests/test_wled_api_live.sh
tests/test_wled_api_live.sh
```

Expected: all four checks pass against the WLED at `WLED_TEST_IP`.

- [ ] **Step 3: Commit**

```bash
git add tests/test_wled_api_live.sh
git commit -m "test(integration): live WLED JSON API smoke test"
```

---

## Phase 7: Composer Smoke Test

### Task 13: Install and verify in Composer Pro (manual checklist)

**Files:**
- Create: `docs/composer-setup.md`

- [ ] **Step 1: Write setup doc**

Create `docs/composer-setup.md`:

```markdown
# Composer Setup

## Install

1. Open Composer Pro.
2. **System Design** tab → select an empty room.
3. **Search** pane → **Add Driver** → **Browse** → pick `build/wled_cct.c4z`.
4. The driver appears as "WLED CCT Driver" under the room.

## Configure

1. Select the instance. Set:
   - `Controller IP Address`: IP of the WLED controller
   - Click the **Refresh Segments** action in the Actions tab
   - `Segment`: select from the now-populated dropdown
   - Leave `Segment Type Override` as `Auto`
2. Give the instance a descriptive name (e.g., "Mirror Top").
3. Save. The `Detected Capability`, `WLED Firmware Version`, and `Connection Status` properties populate within 10 seconds.

## Verify in Navigator

1. Refresh Navigator on iPad / touchscreen.
2. The light appears in the room.
3. Test:
   - On / Off
   - Brightness slider
   - Color wheel (CCT instances only; absent on brightness-only segments)

## Program a keypad to fire a WLED preset

1. **Programming** tab.
2. Select the keypad button → Actions panel → your WLED driver instance.
3. **Commands** dropdown → `Activate Preset`.
4. The `PresetID` param is a dropdown of WLED presets. Select one.
5. Save & refresh Navigator.

## Uninstall / update

1. **System Design** → right-click the instance → **Remove**.
2. To update: rebuild `.c4z`, remove the old driver via the System Design tree, add the new `.c4z` via Search → Add Driver.
3. Instance property values are not preserved; re-enter IP and segment.
```

- [ ] **Step 2: Walk through the smoke-test checklist**

```
- [ ] Install .c4z per docs/composer-setup.md
- [ ] Add 3 instances: CCT top, CCT bottom, brightness-only
- [ ] On/off for each instance from Navigator
- [ ] Brightness slider 0-100 for each
- [ ] Color wheel on CCT instances (shows 2700K-6500K range)
- [ ] Color wheel NOT present on brightness instance
- [ ] Refresh Segments action repopulates the dropdown
- [ ] Activate Preset dropdown lists all presets from /presets.json
- [ ] Keypad button -> Activate Preset fires the correct preset on WLED
- [ ] Kill WLED controller (power cycle) -> Connection Status goes Offline within 30s
- [ ] Restore WLED -> Connection Status returns to Online within 10s
- [ ] Change WLED state from web UI -> driver state syncs within 10s
- [ ] Driver logs (with Debug Logging=On) show expected INFO entries
- [ ] Driver logs (Debug Logging=Off) show only WARNING/ERROR
```

Do the smoke test yourself, in Composer, against the real WLED. Mark the task list as you go. If any item fails, open an issue in `docs/dev-notes.md` and fix before continuing.

- [ ] **Step 3: Commit setup doc**

```bash
git add docs/composer-setup.md
git commit -m "docs: Composer Pro setup guide and smoke test checklist"
```

---

## Phase 8: Soak Test

### Task 14: 48-hour soak

**Files:**
- Modify: `docs/dev-notes.md` (create if absent)

- [ ] **Step 1: Start soak**

Ensure one instance is installed, `Debug Logging=On`, pointed at the production WLED. Let it run for 48 hours. Don't touch it.

- [ ] **Step 2: Capture driver logs after 48 hours**

In Composer: Tools → Director Diagnostic Logs → filter for your driver's logger prefix. Export to a file.

- [ ] **Step 3: Grep for errors**

```bash
grep -E '\[ERROR\]' director-log.txt
```

Expected: no ERROR entries from this driver.

- [ ] **Step 4: Record outcome**

Append to `docs/dev-notes.md`:

```markdown
## 2026-MM-DD: 48-hour soak test

- Instance: <name>
- Start: <date/time>
- End: <date/time>
- ERROR entries: <count>
- WARNING entries: <count, categorized>
- Director memory / CPU: <no change / spike / leak>
- Pass / Fail: <Pass>
```

- [ ] **Step 5: Commit**

```bash
git add docs/dev-notes.md
git commit -m "test: 48-hour soak pass"
```

---

## Phase 9: Graduation to Personal Repo

Only proceed once Phases 1-8 are all green.

### Task 15: Personal-data sanitization pass

**Files:**
- Modify: any file containing personal data found by the scan

- [ ] **Step 1: Run the scan**

```bash
cd ~/Git/Sandbox/2026-04-22-control4-wled-cct-driver
grep -rnE "10\.0\.10\.|192\.168\.|meffert|mitchell|cassie" . \
    --exclude-dir=.git \
    --exclude=.env.local \
    --include='*.md' --include='*.lua' --include='*.xml' --include='*.sh' --include='*.json'
```

- [ ] **Step 2: Review each hit**

Expected leakable: the author line in docs, the literal grep pattern in the sanitization step, and no real IPs.

Any actual leaks (real IP in an example, family name): replace with RFC 5737 placeholders (`192.0.2.X`, `198.51.100.X`) or generic names.

- [ ] **Step 3: Re-run scan**

Expected: no actionable hits.

- [ ] **Step 4: Commit sanitizations (if any)**

```bash
git add .
git commit -m "chore: personal-data sanitization pass for public release"
```

---

### Task 16: `git mv` to Personal

- [ ] **Step 1: Stop any running Composer driver instances pointed at the sandbox build** (not needed, the `.c4z` is already loaded into Director; moving source on disk doesn't affect it).

- [ ] **Step 2: Move the folder preserving git history**

```bash
mv ~/Git/Sandbox/2026-04-22-control4-wled-cct-driver ~/Git/Personal/Control4-WLED-Driver
```

- [ ] **Step 3: Verify the move**

```bash
cd ~/Git/Personal/Control4-WLED-Driver
git log --oneline | head -20
```

Expected: all prior commits present.

- [ ] **Step 4: Update the README's project-path references**

Search-and-replace `2026-04-22-control4-wled-cct-driver` with `Control4-WLED-Driver` in docs.

```bash
grep -rnE '2026-04-22-control4-wled-cct-driver' . --include='*.md' --include='*.sh' --include='*.lua'
```

Fix each hit.

- [ ] **Step 5: Bump version to 1.0.0**

In `src/driver.xml`: `<version>1.0.0</version>`.
In `src/squishy.json`: `"version": "1.0.0"`.

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "chore: move to Personal/Control4-WLED-Driver and bump to 1.0.0"
```

---

### Task 17: LICENSE, CHANGELOG, CONTRIBUTING

**Files:**
- Create: `LICENSE`
- Create: `CHANGELOG.md`
- Create: `CONTRIBUTING.md`

- [ ] **Step 1: Add MIT LICENSE**

Create `LICENSE` with the standard MIT text (year 2026, "Mitchell Meffert" as copyright holder).

- [ ] **Step 2: Create `CHANGELOG.md`**

```markdown
# Changelog

All notable changes to this project will be documented in this file. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-MM-DD

### Added
- Initial public release.
- Lightv2 proxy with CCT and brightness-only modes.
- HTTP polling for state synchronization with hybrid offline handling.
- Dynamically populated dropdowns for segments and WLED presets.
- Activate Preset action for Control4 programming.
- Auto-detection of segment capability with manual override.
- Persistence of last-known capability across Director restarts.

### Known limitations
- RGB / RGBW / RGB+CCT not supported in v1.
- No multi-device auto-discovery.
- Effect / animation control not exposed.
- Audio-reactive features not exposed.
```

- [ ] **Step 3: Create `CONTRIBUTING.md`**

```markdown
# Contributing

## Development setup

1. Install Lua 5.3+ and luarocks:

    ```
    brew install lua luarocks
    luarocks install luaunit dkjson
    ```

2. Clone the official DriverWorks packager:

    ```
    git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager
    ```

3. Copy `.env.example` to `.env.local` and set `WLED_TEST_IP` to a reachable test device.

## Workflow

- Write failing unit tests first (`tests/test_*.lua`).
- Implement the minimum code to make them pass.
- Run: `lua tests/run_tests.lua`
- For HTTP API changes, also run: `tests/test_wled_api_live.sh`
- Build: `scripts/build.sh`
- Smoke test in Composer Pro per `docs/composer-setup.md`.

## Style

- Lua: 4-space indent, no trailing whitespace.
- One responsibility per file in `src/lib/`.
- No I/O in lib modules; HTTP belongs in `driver.lua`.

## PRs

- Keep PRs focused on one concern.
- Update `CHANGELOG.md` under `[Unreleased]` for any user-visible change.
- All tests must pass before review.
```

- [ ] **Step 4: Commit**

```bash
git add LICENSE CHANGELOG.md CONTRIBUTING.md
git commit -m "docs: LICENSE (MIT), CHANGELOG, CONTRIBUTING for 1.0.0 release"
```

---

### Task 18: GitHub Actions CI

**Files:**
- Create: `.github/workflows/test.yml`

- [ ] **Step 1: Write the workflow**

Create `.github/workflows/test.yml`:

```yaml
name: Unit tests

on:
  push:
    branches: [main]
  pull_request:

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Install Lua and luarocks
        run: |
          sudo apt-get update
          sudo apt-get install -y lua5.3 luarocks

      - name: Install dependencies
        run: |
          sudo luarocks install luaunit
          sudo luarocks install dkjson

      - name: Run unit tests
        run: lua5.3 tests/run_tests.lua

      - name: Lint Lua syntax
        run: |
          for f in src/*.lua src/lib/*.lua; do
            luac5.3 -p "$f"
          done

      - name: Validate XML manifest
        run: |
          sudo apt-get install -y libxml2-utils
          xmllint --noout src/driver.xml
```

- [ ] **Step 2: Commit**

```bash
git add .github/workflows/test.yml
git commit -m "ci: GitHub Actions workflow for unit tests and lint"
```

---

### Task 19: Issue and PR templates

**Files:**
- Create: `.github/ISSUE_TEMPLATE/bug_report.md`
- Create: `.github/ISSUE_TEMPLATE/feature_request.md`
- Create: `.github/pull_request_template.md`

- [ ] **Step 1: Bug report template**

Create `.github/ISSUE_TEMPLATE/bug_report.md`:

```markdown
---
name: Bug report
about: Something isn't working
title: ''
labels: bug
---

**Summary**

**WLED version** (e.g., 0.15.4):

**Control4 OS version** (e.g., OS 4.1):

**Driver version**:

**Reproduction steps**
1.
2.
3.

**Expected behavior**

**Actual behavior**

**Driver log excerpt** (enable Debug Logging, filter for this driver):

```

```

- [ ] **Step 2: Feature request template**

Create `.github/ISSUE_TEMPLATE/feature_request.md`:

```markdown
---
name: Feature request
about: Suggest an enhancement
title: ''
labels: enhancement
---

**Problem**

**Proposal**

**Alternatives considered**

**WLED capability this depends on** (if any):
```

- [ ] **Step 3: PR template**

Create `.github/pull_request_template.md`:

```markdown
## Summary

## Changes

## Testing

- [ ] Unit tests pass: `lua tests/run_tests.lua`
- [ ] Integration tests pass (if applicable): `tests/test_wled_api_live.sh`
- [ ] Composer smoke test passes
- [ ] CHANGELOG updated under `[Unreleased]`

## Related issues
```

- [ ] **Step 4: Commit**

```bash
git add .github/
git commit -m "docs: issue and PR templates"
```

---

### Task 20: Public GitHub repo + v1.0.0 release

- [ ] **Step 1: Create the repo**

```bash
cd ~/Git/Personal/Control4-WLED-Driver
gh repo create Control4-WLED-Driver --public --source . --remote origin --description "Control4 driver for WLED with native tunable-white (CCT) control"
```

Expected: repo created, remote added.

- [ ] **Step 2: Push**

```bash
git push -u origin main
```

Expected: main pushed, CI workflow starts.

- [ ] **Step 3: Verify CI passes**

Watch in `gh run watch` or the GitHub Actions tab. Expected: green.

- [ ] **Step 4: Build a release artifact**

```bash
scripts/build.sh
```

- [ ] **Step 5: Tag and release**

```bash
git tag -a v1.0.0 -m "v1.0.0 -- initial public release"
git push origin v1.0.0
gh release create v1.0.0 \
    build/wled_cct.c4z \
    --title "v1.0.0" \
    --notes-file <(sed -n '/## \[1.0.0\]/,/## \[/p' CHANGELOG.md | sed '$d')
```

Expected: release page at `github.com/<you>/Control4-WLED-Driver/releases/tag/v1.0.0` with `wled_cct.c4z` attached.

- [ ] **Step 6: (Optional) announce**

Post a short thread at `c4forums.com` and `r/Control4` linking to the release, noting the tunable-white angle and that it's free / MIT.

---

## Appendix: Plan Self-Review Results

Reviewed 2026-04-22 by author:

- **Spec coverage:** every section of `docs/design.md` (§§1-13 + appendix) is implemented by at least one task. §7 polling+offline → Task 8; §6 commands → Task 9; §5 capability+Kelvin → Tasks 2 and 7; §9 testing layers → Tasks 2-5 unit, 12 integration, 13 smoke, 14 soak.
- **Placeholders:** none. All steps carry either exact code, exact commands, or explicit manual checklists.
- **Type consistency:** `capability` module members (`kelvin_to_wled`, `wled_to_kelvin`, `pct_to_wled_bri`, `wled_bri_to_pct`, `decode_seglc`) and `state` members (`diff`, `extract_segment`) and `wled_api` members (`build_write`, `build_preset`, `parse_state`, `parse_info`, `parse_presets`) are used consistently across tasks and tests.
- **Scope:** single spec, single plan, single release target. Does not decompose further.
