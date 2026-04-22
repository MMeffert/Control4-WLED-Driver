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

   On macOS, `lxml` must be installed in a Python venv (PEP 668):

    ```
    python3 -m venv .venv
    .venv/bin/pip install lxml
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
- No I/O in `lib` modules; HTTP belongs in `driver.lua`.
- Lua 5.1 compatibility required (Control4 Director runtime).

## PRs

- Keep PRs focused on one concern.
- Update `CHANGELOG.md` under `[Unreleased]` for any user-visible change.
- All tests must pass before review.
- Be prepared to smoke-test in your own Composer Pro environment.
