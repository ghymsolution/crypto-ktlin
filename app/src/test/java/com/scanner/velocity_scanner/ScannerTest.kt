package com.scanner.velocity_scanner

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ScannerTest {
    private fun candle(t: Long, close: String, vol: String) =
        JSONArray(listOf(t, "100", "110", "90", close, "0", 0, vol))

    @Test fun velocityAndChange() {
        val k = JSONArray()
        repeat(60) { k.put(candle(it * 60_000L, "100", "10")) }
        k.put(candle(3_600_000L, "102", "50"))
        val r = analyze("XUSDT", "1m", k, 3_660_000L)!!
        assertEquals(5.0, r.getDouble("vel"), 0.001)
        assertEquals(2.0, r.getDouble("change"), 0.001)
    }

    @Test fun notEnoughCandles() = assertNull(analyze("XUSDT", "1m", JSONArray(), 0))
}
