# Composer Setup

## Install

1. Open Composer Pro.
2. **System Design** tab → select an empty room.
3. **Search** pane → **Add Driver** → **Browse** → pick `build/wled_cct.c4z`.
4. The driver appears as "WLED CCT Driver" under the room.

## Configure

1. Select the instance. Set:
   - `Controller IP Address`: IP of the WLED controller
   - `Segment`: select from the dropdown, which fills from WLED a few seconds after the IP is set (reselect the driver to see it)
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

## Smoke test checklist

After installing a fresh build, walk through these in order. Any failure blocks promotion.

- [ ] Install `.c4z` per "Install" above
- [ ] Add 3 instances: two CCT (top + bottom mirror), one brightness-only (task light)
- [ ] On/off for each instance from Navigator
- [ ] Brightness slider 0-100 for each
- [ ] Color wheel on CCT instances (shows 2700K-6500K range)
- [ ] Color wheel NOT present on brightness-only instance
- [ ] `Segment` dropdown fills from WLED after the IP is set, and keeps its value after a Director restart
- [ ] Programming → `Ramp to level` over 10 seconds takes about 10 seconds; over 2 minutes takes about 2 minutes
  (the brightness moves in steps about every minute)
- [ ] `Activate Preset` dropdown lists all presets from `/presets.json`
- [ ] Keypad button → `Activate Preset` fires the correct preset on WLED
- [ ] Kill WLED controller (power cycle or VM stop) → Connection Status goes `Offline` within 30s
- [ ] Restore WLED → Connection Status returns to `Online` within 10s
- [ ] Change WLED state from web UI → driver state syncs within 10s
- [ ] Driver logs (with `Debug Logging = On`) show expected INFO entries
- [ ] Driver logs (`Debug Logging = Off`) show only WARNING/ERROR

## Troubleshooting

- **Driver loads but `Connection Status` stays `Initializing`:** bad IP, firewall, or WLED down. Check `curl http://<ip>/json/info` from the Director or your Mac.
- **CCT instance shows brightness-only UI:** the capability auto-detect may have fallen back to a stale last-known value. Set `Segment Type Override` to `CCT` manually; reload Navigator.
- **Preset dropdown is empty:** check `Preset Count`. If it is 0, the driver has not reached `/presets.json` yet; re-enter `Controller IP Address` to fetch it now (it also refreshes every 5 minutes).
- **"Activate Preset" fires wrong preset:** the dropdown's label format is `<id>: <name>`; the driver fires the preset whose ID is the number before the colon. If presets were renumbered in WLED, the list refreshes every 5 minutes (or remove and re-add the instance), then pick the preset again in programming.
- **Brightness-only instance still shows a color-temperature control:** check `Detected Capability`; if it says CCT, set `Segment Type Override` to `Brightness`, then refresh Navigator.
