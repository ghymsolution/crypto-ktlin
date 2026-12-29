package com.scanner.velocity_scanner

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.*
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import kotlinx.coroutines.*

class ScanService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var job: Job? = null
    private var lock: PowerManager.WakeLock? = null
    private val notes by lazy { getSystemService(NotificationManager::class.java) }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun note(channel: String, title: String, text: String) =
        NotificationCompat.Builder(this, channel)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title).setContentText(text)
            .setContentIntent(PendingIntent.getActivity(this, 0,
                Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))

    private fun status(s: String) {
        Store.set("state", s)
        notes.notify(1, note("service", "Velocity Scanner", s).setOnlyAlertOnce(true).build())
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Store.init(this)
        notes.createNotificationChannel(NotificationChannel("service", "Scanner", NotificationManager.IMPORTANCE_LOW))
        notes.createNotificationChannel(NotificationChannel("alerts", "Signals", NotificationManager.IMPORTANCE_HIGH))
        val type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
        ServiceCompat.startForeground(this, 1,
            note("service", "Velocity Scanner", "Scanning Binance Futures").build(), type)
        if (job == null) {
            lock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "velocity:scan").apply { acquire() }
            Store.running.value = true
            Store.log("Started")
            job = scope.launch { loop() }
        }
        return START_STICKY
    }

    private suspend fun loop() {
        val scanner = Scanner()
        var id = 100
        while (currentCoroutineContext().isActive) {
            try {
                status("Scanning now...")
                val hits = scanner.scan()
                if (hits.isNotEmpty()) Store.edit { (hits + it).take(Store.get("limit").toInt()) }
                if (Store.get("notify") == "true") hits.forEach {
                    notes.notify(id++, note("alerts",
                        "%s  %.2f%%  %.1fx".format(it.getString("symbol"), it.getDouble("change"), it.getDouble("vel")),
                        if (it.has("oi")) "OI %.2f%%".format(it.getDouble("oi")) else "OI n/a"
                    ).setAutoCancel(true).build())
                }
                val error = if (scanner.failed > 0)
                    "${scanner.failed} markets failed: ${scanner.lastError?.message}" else ""
                Store.set("error", error)
                Store.set("count", "${scanner.watched}")
                Store.log(error.ifEmpty { "OK: ${scanner.watched} markets, ${hits.size} signals" })
                status(if (error.isNotEmpty() && scanner.watched == 0) "Error" else "OK")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val msg = if (e is java.io.IOException) "No internet connection or timeout" else "${e.message}"
                Store.set("error", msg)
                Store.log("Error: $msg")
                status("Error: $msg")
            }
            delay(Store.get("pause").toLong() * 1000)
        }
    }

    override fun onDestroy() {
        scope.cancel()
        lock?.release()
        Store.running.value = false
        Store.log("Stopped")
        super.onDestroy()
    }
}
