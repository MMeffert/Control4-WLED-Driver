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
