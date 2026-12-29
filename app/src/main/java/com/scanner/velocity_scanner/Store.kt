package com.scanner.velocity_scanner

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONObject

val DEFAULTS = mapOf("vel" to "2", "change" to "1", "tf" to "1m", "pause" to "30",
    "markets" to "100", "minVolume" to "0", "limit" to "100", "sort" to "vel",
    "notify" to "true", "filter" to "all")

fun JSONArray.objects() = (0 until length()).map { getJSONObject(it) }

object Store {
    private lateinit var p: SharedPreferences
    val version = MutableStateFlow(0)
    val running = MutableStateFlow(false)

    fun init(c: Context) {
        p = c.applicationContext.getSharedPreferences("scanner", Context.MODE_PRIVATE)
    }
    fun get(k: String): String = p.getString(k, null) ?: DEFAULTS[k] ?: ""
    fun set(k: String, v: String) {
        p.edit().putString(k, v).apply()
        version.update { it + 1 }
    }
    fun signals(): List<JSONObject> = JSONArray(get("alerts").ifEmpty { "[]" }).objects()

    @Synchronized
    fun edit(change: (List<JSONObject>) -> List<JSONObject>) =
        set("alerts", JSONArray(change(signals())).toString())

    fun log(msg: String) {
        val time = java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(java.util.Date())
        set("log", (listOf("$time  $msg") + get("log").lines()).take(100).joinToString("\n"))
    }
}
