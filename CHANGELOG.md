# Changelog

All notable changes to this project will be documented in this file. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- Requires Control4 OS 3.3.0 or later (`minimum_os_version`), for the Light v2 color and brightness-target API.

### Fixed
- Turning the light on from Control4 works when WLED's own power is switched off. Writes that turn a segment on
  now also switch WLED's master power on (before, only the segment was turned on and the strip stayed dark).
- Timed fades from Control4 programming last the time set. `Ramp to level` read its time from a parameter Control4
  does not send, so it was instant; it now reads `TIME` (milliseconds).
- Fades longer than 65.5 seconds are sent to WLED in steps about a minute apart, because WLED wraps longer fade
  times (a 10-minute fade used to take about 10 seconds). The driver declares `brightness_rate_max` (24 hours) so
  the proxy no longer caps brightness fades at 65.5 seconds, and `color_rate_min`/`color_rate_max`/
  `color_rate_behavior` for color-temperature fades. A new brightness command or preset, or a change made
  elsewhere, stops a stepped fade; a stepped fade to off keeps the starting level for the next "on".
- A long fade sent straight after a preset (or a failed write, or at start-up) lasts the time set. The driver
  did not know the light's level yet and cut the fade to one 65.5-second write; it now reads the level from WLED
  first.
- Fade times are sent as WLED's one-off `tt`, so a fade from Control4 no longer changes WLED's default transition
  used by presets and the WLED app.
- Timers are stopped with `:Cancel()`, as `C4:SetTimer` requires; `C4:KillTimer` did not stop them.
- `Activate Preset` now fires the chosen preset; the dropdown label (`3: Evening`) was read as an invalid ID.
- Light capabilities are declared and updated per segment type, so brightness-only segments no longer show a
  color-temperature control.
- Color temperature and brightness use the Light v2 proxy's real commands and notifications
  (`SET_COLOR_TARGET`, `SET_BRIGHTNESS_TARGET`, `LIGHT_COLOR_CHANGED`, `LIGHT_BRIGHTNESS_CHANGED`).
- The preset and segment dropdowns use Control4's dynamic-list API (`GetCommandParamList`,
  `C4:UpdatePropertyList`); the old calls did not exist, so the preset list stayed empty.
- `Segment` keeps its value across Director restarts instead of resetting to segment 0.
- Changing `Segment` re-detects the light type; changing the IP refreshes both dropdowns.
- Start-up work moved to `OnDriverLateInit`, where proxy notifications are allowed.
- Brightness reads back the segment's own value, so the slider no longer drops when WLED's master brightness is
  below 100%.

## [1.0.0] - 2026-04-22

### Added
- Initial public release.
- Lightv2 proxy with CCT and brightness-only modes.
- HTTP polling for state synchronization with hybrid offline handling.
- Dynamically populated dropdowns for segments and WLED presets.
- Activate Preset action for Control4 programming.
- Auto-detection of segment capability with manual override.
- Persistence of last-known capability across Director restarts.
- Layered testing: 39 unit tests (luaunit) plus live WLED JSON API smoke test.

### Known limitations
- RGB / RGBW / RGB+CCT not supported in v1.
- No multi-device auto-discovery (one driver instance per segment; configure each in Composer).
- Effect / animation control not exposed to C4.
- Audio-reactive features not exposed to C4.
- Composer smoke test (14-item checklist) and 48-hour soak test are recommended before production use but are not enforced.
