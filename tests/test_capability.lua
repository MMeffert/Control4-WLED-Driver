local lu = require('luaunit')
local cap = require('capability')

TestCapability = {}

function TestCapability:test_kelvin_to_wled_endpoints()
    lu.assertEquals(cap.kelvin_to_wled(2700), 0)
    lu.assertEquals(cap.kelvin_to_wled(6500), 255)
end

function TestCapability:test_kelvin_to_wled_midpoints()
    lu.assertEquals(cap.kelvin_to_wled(3600), 60)
    -- NOTE: 4600K is the exact midpoint ((4600-2700)*255/3800 = 127.5).
    -- The formula specified in docs/design.md section 5 uses round-half-up
    -- (math.floor(x + 0.5)), which yields 128, not 127 as listed in the
    -- design's sanity-check table. The plan's implementation matches the
    -- formula (128); the plan's test originally asserted 127. We follow
    -- the formula here -- both values satisfy the design's <=10K round-trip
    -- drift contract (128 -> 4608K = 8K drift; 127 -> 4592K = 8K drift).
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
