local lu = require('luaunit')
local cap = require('capability')

TestCapability = {}

function TestCapability:test_kelvin_to_wled_endpoints()
    lu.assertEquals(cap.kelvin_to_wled(2700), 0)
    lu.assertEquals(cap.kelvin_to_wled(6500), 255)
end

function TestCapability:test_kelvin_to_wled_midpoints()
    lu.assertEquals(cap.kelvin_to_wled(3600), 60)
    -- Note: midpoint values follow the canonical formula floor(x + 0.5); see docs/design.md section 5.
    lu.assertEquals(cap.kelvin_to_wled(4600), 128)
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
    lu.assertEquals(cap.decode_seglc(0x04), 'CCT')
    lu.assertEquals(cap.decode_seglc(0x06), 'CCT')
    lu.assertEquals(cap.decode_seglc(0x07), 'CCT')
end

function TestCapability:test_decode_seglc_brightness()
    lu.assertEquals(cap.decode_seglc(0x02), 'Brightness')
    lu.assertEquals(cap.decode_seglc(0x03), 'Brightness')
end

function TestCapability:test_decode_seglc_unknown()
    lu.assertEquals(cap.decode_seglc(0x00), nil)
    lu.assertEquals(cap.decode_seglc(0x01), nil)
end

function TestCapability:test_decode_seglc_rejects_non_number()
    lu.assertNil(cap.decode_seglc(nil))
    lu.assertNil(cap.decode_seglc('4'))
    lu.assertNil(cap.decode_seglc({}))
    lu.assertNil(cap.decode_seglc(true))
end

function TestCapability:test_decode_seglc_rejects_invalid_numbers()
    lu.assertNil(cap.decode_seglc(-1))
    lu.assertNil(cap.decode_seglc(0/0))       -- NaN
    lu.assertNil(cap.decode_seglc(math.huge)) -- +inf
end

function TestCapability:test_decode_seglc_normalizes_floats()
    -- 3.99 and 4.0 must agree; floor-normalization handles this
    lu.assertEquals(cap.decode_seglc(3.99), 'Brightness')
    lu.assertEquals(cap.decode_seglc(4.0),  'CCT')
    lu.assertEquals(cap.decode_seglc(4.99), 'CCT')
end

function TestCapability:test_decode_seglc_ignores_higher_bits()
    lu.assertEquals(cap.decode_seglc(0xFF), 'CCT')   -- all bits, CCT wins
    lu.assertEquals(cap.decode_seglc(0xF4), 'CCT')   -- bit 2 set + noise (high bits)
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

function TestCapability:test_kelvin_to_xy_known_points()
    -- Planckian locus reference points (CIE 1931): 2700 K ~ (0.460, 0.411), 6500 K ~ (0.313, 0.324)
    local x, y = cap.kelvin_to_xy(2700)
    lu.assertAlmostEquals(x, 0.460, 0.003)
    lu.assertAlmostEquals(y, 0.411, 0.003)
    x, y = cap.kelvin_to_xy(6500)
    lu.assertAlmostEquals(x, 0.313, 0.003)
    lu.assertAlmostEquals(y, 0.324, 0.003)
end

function TestCapability:test_xy_kelvin_roundtrip_within_50k()
    for _, k in ipairs({2700, 3000, 3500, 4000, 4500, 5000, 5500, 6000, 6500}) do
        local rt = cap.xy_to_kelvin(cap.kelvin_to_xy(k))
        lu.assertTrue(math.abs(rt - k) <= 50,
            string.format('xy round-trip drift too large at %dK -> %dK', k, rt))
    end
end

function TestCapability:test_xy_to_kelvin_rejects_bad_input()
    lu.assertNil(cap.xy_to_kelvin(nil, 0.3))
    lu.assertNil(cap.xy_to_kelvin(0.3, '0.3'))
    lu.assertNil(cap.xy_to_kelvin(0/0, 0.3))
end

function TestCapability:test_proxy_capabilities_cct()
    for _, c in ipairs({'CCT', 'CCT (default)', 'CCT (last-known)'}) do
        local caps = cap.proxy_capabilities(c)
        lu.assertTrue(caps.dimmer)
        lu.assertFalse(caps.supports_color)
        lu.assertTrue(caps.supports_color_correlated_temperature)
        lu.assertEquals(caps.color_correlated_temperature_min, 2700)
        lu.assertEquals(caps.color_correlated_temperature_max, 6500)
    end
end

function TestCapability:test_proxy_capabilities_brightness_only()
    local caps = cap.proxy_capabilities('Brightness')
    lu.assertTrue(caps.dimmer)
    lu.assertFalse(caps.supports_color)
    lu.assertFalse(caps.supports_color_correlated_temperature)
    lu.assertNil(caps.color_correlated_temperature_min)
end
