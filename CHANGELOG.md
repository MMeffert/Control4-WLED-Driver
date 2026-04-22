# Changelog

All notable changes to this project will be documented in this file. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html).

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
