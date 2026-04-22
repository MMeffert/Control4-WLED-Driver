# Vendored test dependencies

- `luaunit.lua` -- [luaunit](https://github.com/bluebird75/luaunit) (BSD license), used by `tests/run_tests.lua`
- `dkjson.lua` -- [dkjson](http://dkolf.de/src/dkjson-lua.fsl/home) (MIT/X11 license), used by `src/lib/wled_api.lua` when running outside the Control4 runtime

These are vendored for zero-friction local testing. In production on the Control4 Director, `dkjson` is not used -- the driver uses the built-in `C4:JsonEncode`/`C4:JsonDecode`.

For CI, the GitHub Actions workflow installs these via `luarocks install` instead of relying on the vendored copies.
