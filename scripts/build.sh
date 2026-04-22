#!/usr/bin/env bash
# ========================================================================
# build.sh - Package the WLED CCT driver into a .c4z archive
# ========================================================================
# Uses Snap One's drivers-driverpackager (dp3 / Python 3) to produce
# build/wled_cct.c4z from src/. Invokes the tool with an explicit XML
# manifest (src/wled_cct.c4zproj) rather than letting it auto-discover,
# so the build works regardless of the containing directory name.
#
# Requirements:
#   - Python 3 with lxml installed (auto-uses .venv if present)
#   - drivers-driverpackager cloned at ~/tools/drivers-driverpackager
# ========================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKGER="${HOME}/tools/drivers-driverpackager/dp3/driverpackager.py"
MANIFEST="wled_cct.c4zproj"

if [ ! -f "$PKGER" ]; then
    echo "drivers-driverpackager not found at $PKGER" >&2
    echo "Run: git clone https://github.com/snap-one/drivers-driverpackager ~/tools/drivers-driverpackager" >&2
    exit 1
fi

# Prefer the project-local venv (has lxml) if it exists; else system python3.
if [ -x "$ROOT/.venv/bin/python3" ]; then
    PYTHON="$ROOT/.venv/bin/python3"
else
    PYTHON="python3"
fi

# Verify lxml is importable before invoking the packager (it imports lxml).
if ! "$PYTHON" -c "import lxml.etree" >/dev/null 2>&1; then
    echo "lxml not available to $PYTHON" >&2
    echo "Install: $PYTHON -m venv .venv && .venv/bin/pip install lxml" >&2
    exit 1
fi

mkdir -p "$ROOT/build"

# The packager wants: srcdir dstdir [manifest]
# manifest is relative to srcdir.
"$PYTHON" "$PKGER" -v "$ROOT/src" "$ROOT/build" "$MANIFEST"

# Verify a .c4z was produced. The packager names the output from the
# manifest's Driver/@name attribute (wled_cct) with a .c4z extension.
OUTPUT="$ROOT/build/wled_cct.c4z"
if [ -f "$OUTPUT" ]; then
    SIZE=$(stat -f%z "$OUTPUT" 2>/dev/null || stat -c%s "$OUTPUT")
    echo "OK: $OUTPUT ($SIZE bytes)"
else
    # Fallback: some tool versions use the manifest filename as the base.
    ALT=$(ls "$ROOT/build"/*.c4z 2>/dev/null | head -1 || true)
    if [ -n "$ALT" ]; then
        echo "OK: $ALT"
    else
        echo "Build did not produce a .c4z; check the output above for errors" >&2
        exit 2
    fi
fi
