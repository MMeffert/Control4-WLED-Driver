# Control4 WLED CCT Driver

A free Control4 DriverWorks driver for [WLED](https://kno.wled.ge/) LED controllers with native tunable-white (CCT)
support. Each driver instance controls one WLED segment and shows up in Control4 as a normal light (the Lightv2
proxy), so it can be switched, dimmed and set to a color temperature like other Control4 lights. It is for Control4
owners and integrators running discrete warm-white + cool-white PWM LED strips on a WLED controller such as the
QuinLED-An-Penta-Plus.

**Status:** finished at v1.0.0 (released 2026-04-22); no active development. The public GitHub repository
(`MMeffert/Control4-WLED-Driver`) is archived, so it is read-only: pushes, issues and pull requests are refused until
it is unarchived. The built driver is attached to the
[v1.0.0 release](https://github.com/MMeffert/Control4-WLED-Driver/releases/tag/v1.0.0) as `wled_cct.c4z`. The
driver runs on the Control4 Director, inside a home's Control4 system; there is no server or cloud part.

## Why this driver

Commercial WLED drivers for Control4 (Chowmain, Aircoookie WLED Project, Innovo) either cost money, require dealer
relationships, or only expose WLED presets as discrete scenes without a native CCT slider. This driver gives
Control4 direct CCT control for discrete warm-white + cool-white strips.

## Scope (v1)

- Tunable-white (CCT) segments: color temperature 2700K-6500K plus brightness
- Brightness-only segments (single-channel white): brightness only
- Activate any saved WLED preset from Control4 programming (dynamic dropdown)
- HTTP polling with graceful offline handling

Out of scope for v1: RGB / RGBW control, auto-discovery of WLED devices, effect or animation control, audio-reactive
features, and cloud licensing (such as DriverCentral). The full list and the planned later versions are in `docs/design.md` (sections 2
and 13).

## How it works

- **Language:** Lua. The code must stay compatible with Lua 5.1, the Control4 Director runtime. Tests run on any
  newer Lua (CI uses 5.3).
- **Driver format:** a `.c4z` archive (a zip of the driver files) built by Snap One's
  [drivers-driverpackager](https://github.com/snap-one/drivers-driverpackager), which needs Python 3 and `lxml`.
- **Device protocol:** HTTP to WLED's JSON API only (no MQTT, WebSocket or UDP). Developed against WLED 0.15.4,
  targets 0.14.3 and later.

```mermaid
flowchart LR
    Nav[Navigator / keypads] --> Dir[Control4 Director]
    Dir -- "Lightv2 proxy commands" --> Drv["driver.lua (one instance per segment)"]
    Drv -- "POST /json/state on command" --> WLED[WLED controller]
    Drv -- "GET /json/state every 10 s" --> WLED
    Drv -- "GET /json/info at start, IP change, override set to Auto" --> WLED
    Drv -- "GET /presets.json at start, every 5 min" --> WLED
    Drv -- "state and property updates" --> Dir
```

The driver polls each segment every 10 seconds and re-reads state 1 second after any command. After 3 failed
polls in a row it sets the `Connection Status` property to `Offline`; any successful poll or write sets it back to
`Online`. It does not send an offline signal to the light proxy, so Navigator does not show the light as
offline. It detects whether a segment is CCT or brightness-only from `/json/info` (the `seglc` field), unless
`Segment Type Override` is set, and remembers the last detected (or overridden) type across Director restarts.
Once the type is known it tells the light proxy (`DYNAMIC_CAPABILITIES_CHANGED`), so a brightness-only segment
drops the color-temperature control. The proxy speaks color as CIE 1931 x/y: the driver turns `SET_COLOR_TARGET`
x/y into Kelvin and reports color back with `LIGHT_COLOR_CHANGED` (color mode 1, color temperature); brightness
comes in as `SET_BRIGHTNESS_TARGET` and goes back as `LIGHT_BRIGHTNESS_CHANGED`.

Fades: every command's fade time is sent to WLED as `tt` (this write only, in 100 ms units), so Control4 does not
change WLED's own default transition. One WLED write can fade for at most 65.5 seconds, so a longer brightness fade
(up to 24 hours, declared to the proxy as `brightness_rate_max`) is sent as a series of writes about a minute apart,
each fading to the next point on a straight line from the current level (the last level the driver set or read) to
the target. When that level is not known, as right after a preset, the driver reads it from WLED before the first
step. Each step stops fading one second before the next is sent, because WLED 0.15 finishes a change that
arrives during a running fade when that fade was due to end. A fade to off puts back the starting level as it turns
off, so the next "on" returns to it. A new brightness command or preset on the same instance stops a stepped fade,
and so does a reading that shows the light was changed elsewhere (a preset from another instance, the WLED app).
Color-temperature fades are limited to 65.5 seconds (`color_rate_max`).

### Files

| Path | What it is |
| --- | --- |
| `src/driver.lua` | Driver entry point: Director lifecycle callbacks, HTTP calls, poll loop, proxy commands, custom actions |
| `src/driver.xml` | Driver manifest: name, version, Lightv2 proxy (binding 5001), Composer properties and commands |
| `src/lib/capability.lua` | Kelvin <-> WLED `cct` math, Kelvin <-> x/y, brightness math, `seglc` decoding, proxy capabilities (no I/O) |
| `src/lib/state.lua` | Extracts a segment's state from WLED JSON and diffs it against the last known state (no I/O) |
| `src/lib/wled_api.lua` | Builds WLED JSON payloads and parses responses (no I/O) |
| `src/lib/fade.lua` | Splits a fade longer than one WLED write can do into timed steps (no I/O) |
| `src/lib/logger.lua` | Small leveled logger; debug messages only when `Debug Logging` is On |
| `src/wled_cct.c4zproj` | Packaging manifest: which files go into the `.c4z` |
| `src/www/driver_documentation.rtf` | Documentation shown in Composer's driver documentation pane |
| `src/icons/` | Driver icons |
| `scripts/build.sh` | Builds `build/wled_cct.c4z` |
| `tests/run_tests.lua` | Runs the unit tests (`tests/test_*.lua`) with luaunit |
| `tests/test_wled_api_live.sh` | Live check against a real WLED device |
| `tests/fixtures/` | Sample WLED `info`, `state` and `presets` JSON used by the unit tests |
| `tests/lua_modules/` | Vendored copies of luaunit and dkjson so tests run without installing anything |
| `docs/` | Design spec, implementation plan, Composer setup guide (see "Where to read more") |

## Setup

Prerequisites:

- Lua (any 5.x; 5.3 or newer is what has been used). On macOS: `brew install lua luarocks`. luaunit and dkjson are
  vendored in `tests/lua_modules/`, so `luarocks install` is optional locally.
- To build the `.c4z`: Python 3, and the packager cloned to the exact path `scripts/build.sh` expects:

  ```sh
  git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager
  python3 -m venv .venv && .venv/bin/pip install lxml
  ```

  `scripts/build.sh` uses `.venv/bin/python3` if it exists, otherwise the system `python3`.
- To try the driver for real: Composer Pro, a Control4 system, and a WLED controller on the same network.

Run locally (from the repo root):

```sh
lua tests/run_tests.lua        # unit tests, no device needed
scripts/build.sh               # writes build/wled_cct.c4z
```

Then install `build/wled_cct.c4z` in Composer Pro per `docs/composer-setup.md`.

## Config and secrets

There are no secrets. Nothing in this repo needs a password, token or API key; the WLED JSON API is unauthenticated
on the local network.

Developer settings:

| Setting | Where it comes from | Used by |
| --- | --- | --- |
| `WLED_TEST_IP` | `.env.local` at the repo root (copy `.env.example`; gitignored), or the environment | `tests/test_wled_api_live.sh`; the test skips if it is unset |
| Packager location | Fixed at `~/tools/drivers-driverpackager` in `scripts/build.sh` | `scripts/build.sh` |

Driver settings, set per instance in Composer Pro (defined in `src/driver.xml`):

| Property | Meaning |
| --- | --- |
| `Controller IP Address` | IP or hostname of the WLED controller |
| `Segment` | WLED segment number; dropdown filled from the device |
| `Segment Type Override` | `Auto` (detect), `CCT` or `Brightness` |
| `Debug Logging` | `Off` (warnings and errors only) or `On` |

Read-only properties the driver fills in: `Driver Version`, `WLED Firmware Version`, `Detected Capability`,
`Preset Count`, `Last Poll`, `Connection Status`. Commands: `Refresh Segments` and `Activate Preset` (with a
`PresetID` dropdown).

## Tests and CI

- **Unit tests:** `lua tests/run_tests.lua` (84 tests across capability, state, wled_api, fade, logger, and `test_driver.lua`, which loads
  `src/driver.lua` against a fake Control4 runtime). To add a test
  file, create `tests/test_<name>.lua` and add a `require('test_<name>')` line to `tests/run_tests.lua`; files are
  not picked up automatically.
- **Live device check:** set `WLED_TEST_IP`, then run `tests/test_wled_api_live.sh`. It is a loose smoke check:
  it fetches `/json/info`, `/json/state` and `/presets.json` and looks for the strings `ver`, `seglc`, `seg` and
  `n` anywhere in each response (values included), so it proves the device answers but not that every field is intact. Needs
  `curl` and `python3`.
- **Manual Composer smoke test:** the 15-item checklist in `docs/composer-setup.md`. Recommended before a release,
  not enforced.

CI has one GitHub Actions workflow, `.github/workflows/test.yml` ("Unit tests"). It runs on pushes to `main` and on
every pull request, on Ubuntu with Lua 5.3: installs luaunit and dkjson with luarocks, runs
`lua5.3 tests/run_tests.lua`, syntax-checks `src/*.lua` and `src/lib/*.lua` with `luac5.3 -p`, and validates
`src/driver.xml` with `xmllint`. It does not build the `.c4z` or run the live device check.

## Release

There is no deploy; users install the `.c4z` themselves. A release is: bump `<version>` in `src/driver.xml`, add a
`CHANGELOG.md` entry, build with `scripts/build.sh`, smoke-test in Composer Pro, tag `vX.Y.Z`, and attach
`build/wled_cct.c4z` to a GitHub release (as was done for `v1.0.0`). There is no DEPLOY.md.

## Known issues

- **The released v1.0.0 driver switches every light to the first segment when the Director restarts.** On each
  start, and whenever `Refresh Segments` runs, v1.0.0 sets `Segment` to the first segment WLED reports (segment 0
  if WLED does not answer). Every instance then controls that one segment, so lights set up for other segments
  control the wrong part of the strip until `Segment` is chosen again in Composer. The fix (keep the chosen
  segment) is on `main` but not released: the only published build is still v1.0.0, and the fix has not been
  checked on a real Director. Until a new release, either re-select `Segment` on each instance after a restart, or
  build the driver from `main` (see Setup) and install that; updating means removing and re-adding each instance
  and setting it up again.

## Gotchas and history

- **2026-04-22:** designed, built and released as v1.0.0 in one day. It started as a sandbox project and was
  moved to its own repository when it reached 1.0.0 ("graduated"; plan in `docs/design.md` section 12).
- **2026-04-22:** the first CI run failed because luarocks could not build without the Lua headers; the workflow now
  installs `liblua5.3-dev`.
- **By 2026-05-04:** the GitHub repository was archived (GitHub's last change to it is dated 2026-05-04; the last
  push was 2026-04-22). A new release or any push needs it unarchived first.
- Lua 5.1 compatibility is required on the Director, but CI only checks syntax with Lua 5.3, so 5.3-only features
  (such as integer division `//` or bitwise operators) would pass CI and break on a real controller.
- No module in `src/lib/` may do I/O; HTTP stays in `src/driver.lua`. That is what lets the unit tests run outside
  Control4.
- `wled_api.lua` uses the Director's built-in `C4:JsonEncode`/`C4:JsonDecode` when present and falls back to
  dkjson only in tests.
- The `Driver Version` property defaults to `0.1.0` in `src/driver.xml` and `driver.lua` does not update it, so
  Composer shows 0.1.0 even on 1.0.0. The real version is the `<version>` tag in `src/driver.xml`.
- The Lightv2 proxy binding id `5001` appears in the proxy and connection sections of `src/driver.xml` and is
  hard-coded in the `C4:SendToProxy` calls in `src/driver.lua`. Change all of them together. (A comment in
  `driver.xml` mentions a `LIGHT_PROXY_BINDING` constant; it does not exist.)
- When `/json/info` is unreachable at start-up, the driver uses the last detected type (shown as
  "(last-known)"), or assumes CCT ("CCT (default)") on a first install. Set `Segment Type Override` if that guess
  is wrong.
- The `Activate Preset` dropdown is a `DYNAMIC_LIST` parameter: Director asks `GetCommandParamList` for it, the
  driver answers with `<id>: <name>` labels, and Control4 passes the chosen label back, so the driver takes the
  leading digits (`wled_api.parse_preset_id`). The `Segment` dropdown is a `DYNAMIC_LIST` property filled with
  `C4:UpdatePropertyList`, keeping the chosen segment. Up to 2026-12-12 the driver called `UpdateCommandList` and
  `UpdateProperty_List`, which are not in Control4's API, read the label with `tonumber`, and reset `Segment` to
  the first segment on every start (see Known issues), so presets chosen in programming most likely never fired.
- Proxy notifications and `UpdatePropertyList` are not allowed in `OnDriverInit`, so start-up work runs in
  `OnDriverLateInit`.
- The driver needs Control4 OS 3.3.0 or later (`minimum_os_version` in `driver.xml`): the Light v2 color API it
  uses (x/y color, `SET_COLOR_TARGET`, `SET_BRIGHTNESS_TARGET`) arrived in 3.3.0.
- Brightness is the segment's own `bri`, the value the driver writes; WLED's master brightness is not folded in.
- Up to 2026-12-12 the driver declared no light capabilities and used command and notification names the Light v2
  proxy does not have (`SET_COLOR_TEMPERATURE`, `COLOR_TEMPERATURE_CHANGED`, `LIGHT_LEVEL_CHANGED`), so CCT and
  brightness-only segments showed the same controls and state did not reach Navigator. The names now follow
  Control4's proxy protocol docs and template code (`snap-one/docs-driverworks-proxyprotocol`,
  `snap-one/drivers-template-code-public`); not yet checked on a real Director.
- Up to 2026-12-14 timed fades from programming did not last the time set. `RAMP_TO_LEVEL` was read from a
  `TIME_PERIOD_IN_SECONDS` parameter Control4 does not send (it sends `TIME` in milliseconds), so every ramp was
  instant; WLED keeps a fade time as a 16-bit millisecond count, so fades over 65.5 seconds wrapped around (a
  10-minute fade came out at about 10 seconds); and with no `brightness_rate_max` declared, the proxy caps fades at
  65,535 ms. Fades also used WLED's `transition` field, which changes WLED's default for presets and the WLED app.
  The driver also stopped its timers with `C4:KillTimer`, which is for `C4:AddTimer` ids; `C4:SetTimer` timers are
  stopped with `:Cancel()`. Fixed in code; not yet checked on a real Director.
- WLED runs one fade at a time per segment, for brightness and color together. On WLED 0.15 a color or brightness
  change sent while a fade is running ends when that fade was due to end (up to about a minute during a stepped
  fade), and a change with no fade time stops the running fade at once. WLED 0.15 also stops every segment's fade
  when the controller's most recent fade ends, so a short fade sent to another segment of the same controller can
  make a long fade on this one jump to its current step's level (the next step carries on from there).
- WLED only fades if its LED setting "Enable transitions" (crossfade) is on (WLED 0.15 skips the fade time when it
  is off).
- Updating the driver in Composer means removing and re-adding it; instance settings (IP, segment) are not kept.
- The previous README pointed to `docs/dev-notes.md`; that file never existed.

## Where to read more

- `docs/design.md`: the design spec (architecture, properties, Kelvin mapping, polling and offline behavior,
  testing strategy, risks). Its status line still says "Draft"; the code is the final word where they differ.
- `docs/composer-setup.md`: installing in Composer Pro, configuring an instance, programming a keypad preset,
  the smoke-test checklist and troubleshooting.
- `docs/plan.md`: the original 20-task implementation plan, kept for history.
- `CONTRIBUTING.md`: development setup, code style and pull request rules.
- `CHANGELOG.md`: release notes and known limitations.
- `tests/lua_modules/README.md`: why luaunit and dkjson are vendored.

## License

MIT, see [LICENSE](LICENSE).
