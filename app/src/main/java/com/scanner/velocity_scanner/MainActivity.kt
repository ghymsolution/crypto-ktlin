package com.scanner.velocity_scanner

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.*
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject

val BG = Color(0xFF181A20)
val YELLOW = Color(0xFFF0B90B)
val GREEN = Color(0xFF0ECB81)
val RED = Color(0xFFF6465D)

fun visible(all: List<JSONObject>, filter: String, sort: String): List<JSONObject> {
    val list = all.filter { filter == "all" || (it.getDouble("change") > 0) == (filter == "up") }
    return when (sort) {
        "high" -> list.sortedByDescending { it.getDouble("change") }
        "low" -> list.sortedBy { it.getDouble("change") }
        "oi" -> list.sortedByDescending { it.optDouble("oi", -Double.MAX_VALUE) }
        "new" -> list.sortedByDescending { it.getLong("at") }
        else -> list.sortedByDescending { it.getDouble("vel") }
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        Store.init(this)
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        setContent {
            MaterialTheme(darkColorScheme(primary = YELLOW, onPrimary = BG, background = BG, surface = BG)) {
                Surface(Modifier.fillMaxSize()) { Home() }
            }
        }
    }

    private fun toggle(running: Boolean) {
        val service = Intent(this, ScanService::class.java)
        if (running) { stopService(service); return }
        startForegroundService(service)
        if (!getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName))
            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
    }

    @Composable
    private fun Home() {
        val version by Store.version.collectAsState()
        val running by Store.running.collectAsState()
        var dialog by remember { mutableStateOf("") }
        val all = remember(version) { Store.signals() }
        val filter = remember(version) { Store.get("filter") }
        val sort = remember(version) { Store.get("sort") }

        Column(Modifier.safeDrawingPadding().padding(12.dp)) {
            Text("Velocity Scanner", fontSize = 22.sp)
            Row {
                TextButton({ dialog = "log" }) { Text("Log") }
                TextButton({ dialog = "settings" }) { Text("Settings") }
                TextButton({ dialog = "clear" }, enabled = all.isNotEmpty()) { Text("Clear all") }
            }
            Text(remember(version, running) {
                if (running) "${Store.get("state")} · ${Store.get("count")} markets\n${Store.get("error")}" else "Stopped"
            })
            Row {
                val sorts = listOf("vel", "high", "low", "oi", "new")
                TextButton({ Store.set("sort", sorts[(sorts.indexOf(sort) + 1) % sorts.size]) }) { Text("Sort: $sort") }
                listOf("all", "up", "down").forEach { f ->
                    TextButton({ Store.set("filter", f) }) { Text(f, color = if (f == filter) YELLOW else Color.Gray) }
                }
            }
            LazyColumn(Modifier.weight(1f)) {
                items(visible(all, filter, sort), key = { it.getString("id") }) { SignalCard(it) }
            }
            Button({ toggle(running) }, Modifier.fillMaxWidth()) {
                Text(if (running) "Stop scanning" else "Start scanning")
            }
        }
        when (dialog) {
            "log" -> AlertDialog({ dialog = "" }, { TextButton({ dialog = "" }) { Text("OK") } },
                text = { Column(Modifier.verticalScroll(rememberScrollState())) { Text(Store.get("log")) } })
            "clear" -> AlertDialog({ dialog = "" },
                { TextButton({ Store.edit { emptyList() }; dialog = "" }) { Text("Clear All") } },
                dismissButton = { TextButton({ dialog = "" }) { Text("Cancel") } },
                title = { Text("Clear all signals?") })
            "settings" -> SettingsDialog { dialog = "" }
        }
    }

    @Composable
    private fun SignalCard(a: JSONObject) {
        val symbol = a.getString("symbol")
        val change = a.getDouble("change")
        Card(Modifier.fillMaxWidth().padding(bottom = 10.dp)) {
            Column(Modifier.padding(14.dp)) {
                Text("%s  %+.2f%%".format(symbol, change), fontSize = 18.sp, color = if (change > 0) GREEN else RED)
                Text("%.1f×  ·  %s".format(a.getDouble("vel"), a.getString("price")), fontSize = 22.sp)
                Text("OI " + (if (a.has("oi")) "%.2f%%".format(a.getDouble("oi")) else "n/a") +
                    (if (a.has("funding")) "  FR %.4f%%".format(a.getDouble("funding")) else ""))
                Row {
                    TextButton({ runCatching { startActivity(Intent(Intent.ACTION_VIEW,
                        Uri.parse("https://www.binance.com/en/futures/$symbol"))) } }) { Text("Binance") }
                    TextButton({ Store.edit { l -> l.filter { it.getString("id") != a.getString("id") } } }) { Text("Delete") }
                }
            }
        }
    }

    @Composable
    private fun SettingsDialog(close: () -> Unit) {
        val rules = mapOf("vel" to 0.1..1000.0, "change" to 0.0..100.0, "pause" to 10.0..3600.0,
            "markets" to 10.0..200.0, "minVolume" to 0.0..1e12, "limit" to 1.0..500.0)
        val whole = setOf("pause", "markets", "limit")
        val values = remember { mutableStateMapOf<String, String>().apply { DEFAULTS.keys.forEach { put(it, Store.get(it)) } } }
        var error by remember { mutableStateOf("") }
        AlertDialog(close, {
            TextButton({
                val bad = rules.entries.firstOrNull { (k, range) ->
                    val v = values[k]!!.trim()
                    val n = if (k in whole) v.toIntOrNull()?.toDouble() else v.toDoubleOrNull()
                    n == null || n !in range
                }
                if (bad != null) error = "${bad.key}: ${bad.value}"
                else {
                    (rules.keys + "tf" + "notify").forEach { Store.set(it, values[it]!!.trim()) }
                    close()
                }
            }) { Text("Save") }
        }, dismissButton = {
            TextButton({ DEFAULTS.forEach { (k, v) -> values[k] = v } }) { Text("Defaults") }
        }, text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                rules.keys.forEach { k -> OutlinedTextField(values[k]!!, { values[k] = it }, label = { Text(k) }) }
                TextButton({ values["tf"] = if (values["tf"] == "1m") "5m" else "1m" }) { Text("Timeframe: ${values["tf"]}") }
                TextButton({ values["notify"] = (values["notify"] != "true").toString() }) { Text("Notifications: ${values["notify"]}") }
                Text(error, color = RED)
            }
        })
    }
}
