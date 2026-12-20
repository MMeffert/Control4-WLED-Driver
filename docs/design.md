# Control4 WLED CCT Driver -- Design Spec

**Date:** 2026-04-22
**Status:** Draft, awaiting implementation
**Author:** Mitchell Meffert (with Claude assist)

## 1. Purpose

Build a free, open-source Control4 DriverWorks driver for [WLED](https://kno.wled.ge/)-based LED controllers that exposes **native tunable-white (CCT)** control via the Lightv2 proxy. Commercial alternatives either cost $100+ (preset-only, no CCT slider), are dealer-gated (Innovo), or are unmaintained (WLED-PresetCycler, 2022). This driver fills the gap: direct CCT handling for discrete warm-white + cool-white PWM strips.

## 2. Goals and Non-Goals

### Goals

- Native tunable-white color wheel in Control4 Navigator for CCT segments
- Brightness-only light entity for single-channel white segments (e.g., task lighting)
- Trigger any WLED-saved preset from Control4 programming via a dynamically-populated dropdown
- HTTP polling state sync with graceful offline handling
- Reusable across multiple WLED controllers (one driver, many instances)
- No cloud dependencies, no license server, no recurring costs

### Non-goals (v1)

- RGB / RGBW / RGB+CCT modes
- Multi-device auto-discovery on the LAN
- WLED effect or animation control from Control4
- Audio-reactive features
- Cloud-based licensing or activation
- Support for CCT IC bulbs (Athom 15W style) -- analog PWM WW/CW only

### Future versions (explicitly deferred)

- v2: RGB support
- v2+: Network discovery of WLED devices
- v3: Effect selection and speed/intensity controls
- v3+: Audio-reactive integration

## 3. Architecture Overview

### Driver type

Control4 DriverWorks driver (`.c4z` file), built with the official `snap-one/drivers-driverpackager` tooling. Written in Lua (driver logic) + XML (capabilities, properties, commands). Uses the **Lightv2 proxy** for each instance.

### Instance model

One driver instance per WLED segment. The `.c4z` is added to Composer Pro once but instantiated multiple times -- one per physical light zone.

Example setup (three lights on one WLED controller):

| Composer instance | Controller IP | Segment ID | Physical strip |
|-------------------|---------------|------------|----------------|
| Mirror Top | `<WLED_IP>` | `0` | CCT, 2700K-6500K |
| Mirror Bottom | `<WLED_IP>` | `1` | CCT, 2700K-6500K |
| Task Light | `<WLED_IP>` | `2` | Single-channel white |

All three point at the same controller; each reports on its own segment.

### Communication

HTTP to WLED's JSON API. No MQTT, WebSocket, or UDP in v1.

| Operation | Method | Endpoint | Frequency |
|-----------|--------|----------|-----------|
| Write state | `POST` | `/json/state` | On command |
| Read state | `GET` | `/json/state` | 10s poll + 1s post-write |
| Discover capability | `GET` | `/json/info` | On startup, on IP change |
| Fetch preset list | `GET` | `/presets.json` | On startup, every 5 minutes |

### Proxy exposure

- **CCT instances:** Lightv2 with `is_color_temp=true`, `is_dimmer=true`, Kelvin range 2700-6500
- **Brightness instances:** Lightv2 with `is_dimmer=true`, no color_temp
- **All instances:** one custom action, `Activate Preset`, dynamically-populated dropdown

### Dependencies

- Composer Pro (any DriverWorks-capable tier)
- `snap-one/drivers-common-public` -- reference library; only used helpers copied into `src/lib/` so the `.c4z` is self-contained
- No runtime network services; no cloud; no license server

## 4. Composer Properties

### Editable (user configures)

| Property | Type | Default | Required | Purpose |
|----------|------|---------|----------|---------|
| `Controller IP Address` | String (IPv4) | empty | Yes | WLED device IP |
| `Segment` | Dynamic Dropdown | (first available) | Yes | Segment selection by name. Populated from `GET /json/state`. Falls back to static `0..15` list if offline. |
| `Segment Type Override` | Dropdown | `Auto` | No | `Auto` / `CCT` / `Brightness`. Manual override when auto-detection is unwanted or unreachable. |
| `Debug Logging` | Boolean | `Off` | No | Verbose driver logs (INFO level) when enabled. |

### Read-only (driver populates, shown in Composer)

| Property | Purpose |
|----------|---------|
| `Driver Version` | Semver, e.g., `0.1.0` |
| `WLED Firmware Version` | From `/json/info.ver` |
| `Detected Capability` | `CCT` / `Brightness` / `Unknown (using manual)` |
| `Preset Count` | Number of presets fetched from `/presets.json` |
| `Last Poll` | ISO timestamp + `OK` / `failed Nx` |
| `Connection Status` | `Online` / `Offline` / `Initializing` |

### Explicitly not exposed (v1 scope cuts)

- Polling interval (hardcoded 10s; revisit if operators ask)
- Default transition time (C4 ramp-through is the only mechanism)
- Authentication (WLED is unauthenticated by default; add if WLED password is enabled)
- Per-instance preset filter (show all WLED presets; filtering deferred to v2)

## 5. Capability Detection and Kelvin Mapping

### Detection flow (per instance, runs in `OnDriverInit`)

```
1. Load PersistData (PersistGetValue) for last_known_capability.
2. If Segment Type Override is CCT or Brightness:
     capability := override
     skip detection
3. If Segment Type Override is Auto:
     a. GET /json/info with 3-second timeout
     b. On success:
          lc := leds.seglc[segment_id]
          if lc & 0x04:  capability := "CCT"
          elif lc & 0x02: capability := "Brightness"
          else:           capability := last_known_capability or "CCT" (permissive default)
     c. On failure:
          capability := last_known_capability or "CCT"
4. Persist capability via PersistSetValue
5. Update "Detected Capability" property
6. Advertise Lightv2 capabilities to the proxy
```

### Advertised Lightv2 capabilities

Static defaults are in `driver.xml` `<capabilities>` (CCT); the detected type is sent with
`DYNAMIC_CAPABILITIES_CHANGED`, color flags together as the proxy docs require.

| Segment type | `supports_color_correlated_temperature` | `supports_color` | `dimmer` | `color_correlated_temperature_min` | `color_correlated_temperature_max` |
|--------------|------|-------|------|--------|--------|
| CCT | `true` | `false` | `true` | `2700` | `6500` |
| Brightness | `false` | `false` | `true` | (not sent) | (not sent) |

### Kelvin ↔ WLED `cct` value mapping

WLED's segment `cct` field is a 0-255 integer linearly mapped to the strip's Kelvin range.

```lua
-- Write: C4 Kelvin → WLED 0-255 scalar
function KelvinToWLED(kelvin)
  if kelvin < 2700 then kelvin = 2700 end
  if kelvin > 6500 then kelvin = 6500 end
  return math.floor((kelvin - 2700) * 255 / 3800 + 0.5)
end

-- Read: WLED 0-255 → Kelvin for C4
function WLEDToKelvin(cct_value)
  if cct_value < 0 then cct_value = 0 end
  if cct_value > 255 then cct_value = 255 end
  return math.floor(2700 + (cct_value * 3800 / 255) + 0.5)
end
```

### Mapping sanity checks (embedded in unit tests)

| Kelvin in | WLED cct out | WLED cct in | Kelvin out |
|-----------|--------------|-------------|------------|
| 2700 | 0 | 0 | 2700 |
| 3600 | 60 | 60 | 3594 |
| 4600 | 127 | 127 | 4592 |
| 5500 | 188 | 188 | 5501 |
| 6500 | 255 | 255 | 6500 |

Mid-range round-trip drift is ≤10K, imperceptible. Endpoints are exact.

### Brightness mapping

C4 uses 0-100 percent; WLED segment `bri` uses 0-255.

```lua
wled_bri = math.floor(pct * 255 / 100 + 0.5)
pct      = math.floor(wled_bri * 100 / 255 + 0.5)
```

## 6. Command Handling

### Lightv2 proxy commands (in `ReceivedFromProxy`)

| C4 Command | Params | WLED HTTP call | Notes |
|------------|--------|----------------|-------|
| `ON` | `LEVEL` (0-100 optional), `RATE` (ms) | `POST /json/state {seg:[{id:N, on:true, bri:B}], tt:R/100}` | If `LEVEL` omitted, WLED restores last-known `bri`. |
| `OFF` | `RATE` (ms) | `POST /json/state {seg:[{id:N, on:false}], tt:R/100}` | |
| `SET_LEVEL` | `LEVEL` (0-100), `RATE` (ms) | `POST /json/state {seg:[{id:N, on:true, bri:B}], tt:R/100}` | `LEVEL=0` → `on:false`. |
| `SET_BRIGHTNESS_TARGET` | `LIGHT_BRIGHTNESS_TARGET` (0-100), `RATE` (ms); `LEVEL`, `TIME` (ms) without `supports_target` | Same as `SET_LEVEL` | Sent instead of `SET_LEVEL` when `supports_target` is on or the light has color. |
| `SET_COLOR_TARGET` | `LIGHT_COLOR_TARGET_X`, `LIGHT_COLOR_TARGET_Y` (CIE 1931), `LIGHT_COLOR_TARGET_RATE` (ms) | `POST /json/state {seg:[{id:N, cct:C}], tt:R/100}` | x/y converted to Kelvin (`C4:ColorXYtoCCT`, pure fallback in `capability.lua`). CCT instances only; brightness instances log and ignore. |
| `RAMP_TO_LEVEL` | `LEVEL`, `TIME` (ms) | Same as `SET_LEVEL` with `tt:T/100` | Explicit ramp (programming's "Ramp to level"). |
| `GOTO_LAST_LEVEL` | (none) | `POST /json/state {seg:[{id:N, on:true}]}` | No explicit `bri`; WLED restores. |

`tt` is WLED's one-off transition (100 ms units). WLED keeps it as a 16-bit millisecond count, so it is capped at
655 (65.5 s); a longer brightness fade is sent as steps about 60 s apart along a straight line from the last level
the driver set or read (`src/lib/fade.lua`), each fading 1 s less than the gap to the next step (WLED 0.15 ends a
change that arrives mid-fade when the running fade ends). A new brightness command or preset stops it, and so does a
poll, taken with no write in flight and none answered in the last 400 ms (WLED applies a preset just after
answering), that shows a level other than the step's. The start level is the last one the
driver wrote or read from such a poll; it is forgotten after a preset, a failed write or an IP or segment change. A long
fade with no known start first reads `GET /json/state` itself, under the same rule (no write in flight, none answered in
the last 400 ms). A try that has to wait, or a failed reading, is tried again, up to 20 tries 500 ms apart; only if
no level can be had (not even from such a poll) is it sent as one 65.5 s write.

### Custom driver actions (in Composer Programming)

| Action | Params | WLED HTTP call | Notes |
|--------|--------|----------------|-------|
| `Activate Preset` | `PresetID` (dropdown from `/presets.json`) | `POST /json/state {ps:<id>}` | Master-level command. Affects all segments per the preset's saved state, not just this instance's segment. |

### Debouncing

Rapid writes (e.g., keypad hold producing a stream) are debounced: if a new write arrives within 100ms of a pending one, the older write is dropped and only the latest is sent. All writes use `C4:urlPost` callbacks (async, non-blocking).

### Post-write reconciliation

Every write schedules a 1-second `GET /json/state` follow-up. If the returned state differs from what was sent (clamping, scheduled preset, etc.), the driver trusts WLED and updates C4 to match.

### Error paths

- HTTP timeout / 5xx / connection refused → log error, increment offline counter
- HTTP success with unexpected JSON → log warning, trust WLED's response, don't re-raise

## 7. State Sync, Polling, Offline Behavior

### Polling loop (per instance, independent timer)

```
Startup:
  - Fetch /presets.json
  - Start 10s repeating poll timer
  - Schedule preset refresh every 5 min

Poll tick (every 10s):
  - GET /json/state (3s timeout)
  - On success:
      fail_counter := 0
      extract seg[N]: on, bri, cct
      diff vs last_known; if changed, C4:UpdateProperty + C4:SendToProxy
      if was offline, mark online + full resync
  - On failure:
      fail_counter += 1
      if fail_counter >= 3: mark offline in C4
      log WARNING (1-2) or ERROR (3+)

Post-write (1s after any command):
  - GET /json/state (3s timeout)
  - Same reconciliation logic as poll tick
  - If this succeeds while offline, immediately mark online
```

### Direction of sync

| Field | WLED source | C4 proxy property | Notes |
|-------|-------------|-------------------|-------|
| Power | `seg[N].on` | Light On/Off | |
| Brightness | `seg[N].bri` | Brightness (0-100) | The segment's own value, the same one the driver writes. Master `bri` is not folded in (it was until 2026-12-12, which made the slider read back lower than it was set whenever master < 255). |
| CCT | `seg[N].cct` | Color Temperature (K) | CCT instances only |
| Online | poll fail counter | Lightv2 online flag + `Connection Status` | 3 fails → offline; any success → online |

### Offline recovery (hybrid pattern from design Q7)

- Polls continue at 10s during offline, so recovery is detected within one cycle
- Writes always attempt the HTTP call regardless of online state; a successful write immediately marks online
- First success after offline triggers a full resync, not just a delta check, to catch changes that occurred while disconnected

### Initial state on fresh load

- `Connection Status = Initializing` at startup
- First successful poll populates state
- If first poll fails: `Connection Status = Offline`; C4 shows last-known values from `PersistData` (capability, last-seen bri/cct)

### Log levels

| Level | Events | Visible when `Debug Logging` is |
|-------|--------|----------------------------------|
| INFO | Poll succeeded, state change, preset fired | `On` |
| WARNING | Transient failure (first 1-2 poll errors, unexpected JSON shape) | Always |
| ERROR | Sustained failure (3+ polls, write timeouts) | Always |

## 8. Project Structure

```
2026-04-22-control4-wled-cct-driver/
├── README.md                      # What this is, quickstart
├── .gitignore                     # build/, .env*, .DS_Store, etc.
├── .env.example                   # Template; .env.local is gitignored
├── src/
│   ├── driver.xml                 # DriverWorks capabilities, properties, commands
│   ├── driver.lua                 # Main driver logic, callbacks
│   ├── lib/
│   │   ├── wled_api.lua           # HTTP client + JSON state/cfg/presets
│   │   ├── capability.lua         # Auto-detect + Kelvin/brightness math
│   │   ├── state.lua              # Diff detector, reconciliation
│   │   └── logger.lua             # Debug-flag-aware logger
│   ├── www/                       # Icons shown in Composer
│   │   ├── icon_device_sm.png
│   │   ├── icon_device_lg.png
│   │   └── driver_documentation.rtf
│   └── squishy.json               # driverpackager build config
├── scripts/
│   ├── build.sh                   # Package into .c4z
│   └── deploy.sh                  # (future) copy to Composer watch folder
├── tests/
│   ├── run_tests.lua              # Test runner
│   ├── test_capability.lua        # Unit: Kelvin/WLED mapping, auto-detect bits
│   ├── test_state_diff.lua        # Unit: state comparison logic
│   ├── test_wled_api_live.lua     # Integration: real WLED at WLED_TEST_IP
│   └── fixtures/
│       ├── info.json              # Sample /json/info response
│       ├── state.json             # Sample /json/state
│       └── presets.json           # Sample /presets.json
├── build/                         # .c4z output (gitignored)
└── docs/
    ├── design.md                  # This file
    ├── dev-notes.md               # Ongoing implementation notes
    └── composer-setup.md          # How to install the driver (user-facing)
```

## 9. Testing Strategy

Layered from fast to slow.

### Layer 1: Unit tests (Lua + luaunit)

Pure-function tests, no network, no C4 runtime.

- `test_capability.lua`
  - `KelvinToWLED(2700) == 0`, `(6500) == 255`
  - `WLEDToKelvin(0) == 2700`, `(255) == 6500`
  - Round-trip drift at 3600, 4600, 5500 within tolerance
  - Clamp out-of-range Kelvin input
  - Bit decoding: `seglc=0x06` → CCT, `0x02` → Brightness, `0x03` → last-known fallback
- `test_state_diff.lua`
  - Same state → no delta
  - bri change → delta { bri }
  - cct change → delta { cct }
  - on toggle → delta { on }
- Run: `lua tests/run_tests.lua`. Completes in <1s.

### Layer 2: Integration tests (bash + curl)

Run on demand against a real WLED device. Uses `WLED_TEST_IP` from `.env.local` or env var. CI skips if var is absent.

- Verify `GET /json/info` returns expected schema keys (`leds.seglc`, `ver`, `name`)
- POST a known-good state, GET it back, diff
- Fetch `/presets.json`, assert array structure

### Layer 3: Composer smoke test (manual checklist)

After every driver build:
- [ ] Install `.c4z` in Composer Pro
- [ ] Add three instances (two CCT, one brightness) pointed at test WLED
- [ ] Navigator: on/off/brightness for each
- [ ] Navigator: color wheel on CCT instances
- [ ] Navigator: color wheel absent on brightness instance
- [ ] Composer Programming: `Activate Preset` dropdown populated
- [ ] Composer Programming: keypad button → `Activate Preset` fires correct preset
- [ ] Kill WLED (reboot VM or pull plug) → instances go offline within 30s
- [ ] Restore WLED → instances recover online within 10s
- [ ] Change state in WLED web UI → polling picks it up within 10s

### Layer 4: Soak test

One instance runs for 48 hours. Grep driver logs for errors, memory warnings, unexpected reconnects. Pass criteria: zero ERROR entries from the driver itself.

## 10. Development Workflow

### Setup (one-time)

```bash
# 1. Clone driverpackager
git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager

# 2. Install Lua 5.3 (Homebrew)
brew install lua luarocks

# 3. Install luaunit
luarocks install luaunit

# 4. Install VS Code extension
# annex4-inc.vscode-control4-ext

# 5. Copy env template
cp .env.example .env.local
# edit WLED_TEST_IP
```

### Edit-build-test cycle

```bash
# Edit src/*.lua or src/driver.xml in VS Code
# Run unit tests (fast)
lua tests/run_tests.lua

# Build c4z
scripts/build.sh

# Install in Composer Pro -- manual:
#   1. In Composer: File -> Remove Driver -> (remove old version)
#   2. Composer: Add Driver -> Select File -> build/wled_cct.c4z
#   3. Refresh Navigator on iPad/touchscreen to pick up capability changes
```

Composer dev loop is the slowest part of the workflow (~60-90 seconds per iteration). Minimize Composer round trips by validating everything possible with unit tests first.

### Git workflow

- `main` is always installable
- Feature branches for larger work
- Tags: `v0.1.0`, `v0.2.0`, etc., on semver discipline
- CI (GitHub Actions, added at graduation): `lua tests/run_tests.lua` on every push

## 11. Risks and Mitigations

| Risk | Likelihood | Impact | Mitigation |
|------|-----------|--------|------------|
| Lightv2 proxy XML is thinly documented outside the dealer portal | High | Medium | Study `corytron/Hue_Scenes` driver.xml + iterate in Composer. Budget 30% of hours for proxy-config trial-and-error. |
| Composer dev loop slowness slows iteration | Certain | Medium | Keep pure logic in testable modules (`lib/*.lua`), so unit tests catch 80% of bugs before a Composer round trip. |
| WLED firmware upgrade changes JSON API shape | Low | High | Integration test suite covers API assumptions. Pin to 0.15.x behavior with a defensive parser. |
| Kelvin/WLED value math edge cases (negative, overflow) | Medium | Low | Explicit clamping + unit tests for boundaries. |
| PersistData size limits on Control4 Director | Low | Medium | Persist only minimal state (capability string + last-seen bri/cct ints per instance) -- tiny footprint. |
| C4 OS update breaks Lightv2 behavior | Low | High | Pin target OS in README; retest on OS upgrades. |

## 12. Graduation Plan

### When to graduate to `~/Git/Personal/`

Criteria:
- All unit tests pass
- Full manual smoke test checklist passes on real hardware
- At least one real keypad scene in a production C4 system binds to the driver and works
- 48-hour soak test: zero driver ERROR log entries
- Design spec (this doc) has been updated with any discoveries from implementation

### Graduation steps

1. **Personal-data sanitization pass** (required before any public release):
   - `grep -rE "10\.0\.10\.|meffert|mitchell|cassie|<family names>|<house name>" .` -- must return no results outside `.env.local` (which is gitignored)
   - Replace all real IPs with RFC 5737 documentation addresses (`192.0.2.X`, `198.51.100.X`, `203.0.113.X`) in any docs/examples
   - Strip any fitness-room-specific preset names from example screenshots
   - Verify `.env.local` is in `.gitignore` and not staged
2. **Move to `~/Git/Personal/Control4-WLED-Driver/`** via `git mv` (preserves history)
3. **Bump version** to `1.0.0` in `driver.xml` and `driver.lua`
4. **Write / add GitHub repo files:**
   - `LICENSE` -- MIT
   - `CHANGELOG.md` -- Keep-a-changelog format, start with `[1.0.0] - YYYY-MM-DD`
   - `CONTRIBUTING.md` -- how to set up dev env, run tests, propose changes
   - `.github/workflows/test.yml` -- GitHub Actions CI running `lua tests/run_tests.lua`
   - `.github/ISSUE_TEMPLATE/bug_report.md` and `feature_request.md`
   - `.github/pull_request_template.md`
   - Updated `README.md` for a public audience (install from releases, not from source)
5. **Create public GitHub repo** (`Control4-WLED-Driver`) and push
6. **Create release `v1.0.0`** with the built `.c4z` attached as an asset
7. **Announce** on c4forums.com and r/Control4 (optional but recommended for discoverability and feedback)

## 13. Out of Scope for v1

Explicitly deferred. These are good ideas; they're excluded only to keep v1 shippable in ~30 developer-hours.

- RGB / RGBW / RGB+CCT segment support
- Multi-device auto-discovery (mDNS scan of the LAN)
- Power consumption monitoring (`/json/info.leds.pwr`)
- Effect / animation selection from C4
- Audio-reactive integration
- Multi-WLED sync groups
- DriverCentral-style cloud licensing

## 14. Appendix: API references

- WLED JSON API: https://kno.wled.ge/interfaces/json-api/
- WLED firmware target: 0.14.3+ (developed against 0.15.4)
- Control4 DriverWorks docs: https://github.com/snap-one/docs-driverworks-api, https://github.com/snap-one/docs-driverworks-proxyprotocol
- Common-public helpers: https://github.com/snap-one/drivers-common-public
- Reference Lightv2 driver: https://github.com/corytron/Hue_Scenes
- Build tool: https://github.com/snap-one/drivers-driverpackager
- VS Code extension: https://github.com/annex4-inc/vscode-control4-ext
