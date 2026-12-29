package com.scanner.velocity_scanner

import kotlinx.coroutines.*
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import kotlin.math.abs

private val EXCLUDED = ("USDC FDUSD TUSD BUSD USDP DAI BTC ETH SOL PAXG XAU XAG KORU SOXL SKHYNIX MU " +
    "SNDK CL SPCX MSTR BZ SAMSUNG NVDA CRCL CLU SKHY DRAM INTC META MRVL QQQ CBRS AMD HOOD TSLA " +
    "NBIS COIN LITE SPY ORCL").split(" ").toSet()

fun analyze(symbol: String, tf: String, k: JSONArray, now: Long): JSONObject? {
    val dur = if (tf == "5m") 300 else 60
    val n = 3600 / dur
    if (k.length() < n + 1) return null
    val rows = (0 until k.length()).map { k.getJSONArray(it) }
    val avg = rows.take(n).sumOf { it.getDouble(7) } / n
    val last = rows.last()
    val high = rows.maxOf { it.getDouble(2) }
    val low = rows.minOf { it.getDouble(3) }
    val secs = (now - last.getLong(0)) / 1000.0
    val vel = if (avg > 0) last.getDouble(7) * dur / secs.coerceIn(dur / 3.0, dur.toDouble()) / avg else 0.0
    val open = last.getDouble(1)
    return JSONObject()
        .put("id", "$symbol-$tf-${last.getLong(0)}").put("symbol", symbol)
        .put("time", last.getLong(0)).put("price", last.getString(4))
        .put("volatility", (high - low) / low * 100).put("vel", vel)
        .put("change", (last.getDouble(4) - open) / open * 100)
}

class Scanner {
    private val http = OkHttpClient.Builder().callTimeout(12, TimeUnit.SECONDS).build()
    private val sent = HashMap<String, Long>()
    private var valid = emptySet<String>()
    private var top = emptyList<String>()
    private var validAt = 0L
    private var topAt = 0L
    private var topKey = ""
    @Volatile private var blockedUntil = 0L
    @Volatile var lastError: Throwable? = null
    var watched = 0
    var failed = 0

    private suspend fun get(path: String): String = withContext(Dispatchers.IO) {
        var attempt = 0
        var body: String? = null
        while (body == null) {
            if (System.currentTimeMillis() < blockedUntil) error("Binance rate limit, waiting")
            try {
                http.newCall(Request.Builder().url("https://fapi.binance.com$path").build()).execute().use { r ->
                    if (r.code == 429 || r.code == 418) {
                        val wait = r.header("retry-after")?.toLongOrNull() ?: 60
                        blockedUntil = System.currentTimeMillis() + wait * 1000
                    }
                    check(r.isSuccessful) { "Binance ${r.code}" }
                    body = r.body!!.string()
                }
            } catch (e: Exception) {
                if (attempt >= 2) throw e
                delay(1000L shl attempt++)
            }
        }
        body!!
    }

    private suspend fun markets(count: Int, minVolume: Double): List<String> {
        val now = System.currentTimeMillis()
        if (now - validAt >= 900_000) {
            valid = JSONObject(get("/fapi/v1/exchangeInfo")).getJSONArray("symbols").objects()
                .filter { it.optString("status") == "TRADING" && it.optString("contractType") == "PERPETUAL" &&
                    it.optString("quoteAsset") == "USDT" && it.optString("baseAsset") !in EXCLUDED }
                .map { it.getString("symbol") }.toSet()
            validAt = now
        }
        return JSONArray(get("/fapi/v1/ticker/24hr")).objects()
            .filter { it.getString("symbol") in valid && it.getDouble("quoteVolume") >= minVolume }
            .sortedByDescending { it.getDouble("quoteVolume") }
            .take(count).map { it.getString("symbol") }
    }

    suspend fun scan(): List<JSONObject> = coroutineScope {
        val count = Store.get("markets").toInt()
        val minVolume = Store.get("minVolume").toDouble()
        val tf = Store.get("tf")
        val minVel = Store.get("vel").toDouble()
        val minChange = Store.get("change").toDouble()
        val now = System.currentTimeMillis()
        if (topKey != "$count-$minVolume" || now - topAt >= 900_000) {
            top = markets(count, minVolume)
            topAt = now
            topKey = "$count-$minVolume"
        }
        val limit = 3600 / (if (tf == "5m") 300 else 60) + 1
        val results = top.chunked(10).flatMap { part ->
            part.map { s ->
                async {
                    runCatching {
                        val k = JSONArray(get("/fapi/v1/klines?symbol=$s&interval=$tf&limit=$limit"))
                        analyze(s, tf, k, System.currentTimeMillis())
                    }.onFailure { if (it is CancellationException) throw it; lastError = it }
                }
            }.awaitAll()
        }
        failed = results.count { it.isFailure }
        watched = top.size - failed
        sent.values.removeAll { it < System.currentTimeMillis() - 900_000 }
        val hits = results.mapNotNull { it.getOrNull() }
            .sortedByDescending { it.getDouble("volatility") }.take(40)
            .filter { it.getDouble("vel") > minVel && abs(it.getDouble("change")) > minChange }
            .filter { it.getString("id") !in sent }
        hits.forEach { c ->
            val s = c.getString("symbol")
            sent[c.getString("id")] = c.getLong("time")
            c.put("at", System.currentTimeMillis())
            runCatching {
                val h = JSONArray(get("/futures/data/openInterestHist?symbol=$s&period=5m&limit=2"))
                val a = h.getJSONObject(0).getDouble("sumOpenInterest")
                val b = h.getJSONObject(h.length() - 1).getDouble("sumOpenInterest")
                if (h.length() == 2 && a > 0) c.put("oi", (b - a) / a * 100)
            }
            runCatching {
                val p = JSONObject(get("/fapi/v1/premiumIndex?symbol=$s"))
                c.put("funding", p.getDouble("lastFundingRate") * 100)
            }
        }
        hits
    }
}
