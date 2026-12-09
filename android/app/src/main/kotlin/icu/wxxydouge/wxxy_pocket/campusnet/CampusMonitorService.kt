package icu.wxxydouge.wxxy_pocket.campusnet

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.it_nomads.fluttersecurestorage.FlutterSecureStorage
import icu.wxxydouge.wxxy_pocket.MainActivity
import org.json.JSONObject
import org.json.JSONArray
import java.util.Calendar
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal object NativeCampusMonitor {
    init {
        System.loadLibrary("campus_network_ffi")
    }

    private external fun command(args: ByteArray): ByteArray?

    fun call(args: JSONObject): String? {
        val bytes = args.toString().toByteArray(Charsets.UTF_8)
        return try {
            command(bytes)?.toString(Charsets.UTF_8)
        } finally {
            bytes.fill(0)
        }
    }
}

internal fun monitorMessage(payload: String): String {
    val data = JSONObject(payload).optJSONObject("data") ?: return "校园网检测失败"
    return when {
        data.optBoolean("online") -> "校园网已连接"
        data.optBoolean("login_available") || data.optBoolean("reachable") -> "校园网未认证"
        else -> "当前网络无法访问校园网"
    }
}

internal fun isCaptiveForReconnect(payload: String): Boolean {
    val data = JSONObject(payload).optJSONObject("data") ?: return false
    return !data.optBoolean("online") &&
        (data.optBoolean("login_available") || data.optBoolean("loginAvailable"))
}

class CampusMonitorService : Service() {
    companion object {
        private const val CHANNEL = "campus_network_monitor"
        private const val NOTIFICATION = 0x579a
        private const val STOP = "icu.wxxydouge.wxxy_pocket.STOP_CAMPUS_MONITOR"

        @Volatile private var running = false
        @Volatile private var message: String? = null

        private fun prefs(context: Context) =
            context.getSharedPreferences("campus_monitor", Context.MODE_PRIVATE)

        fun status(context: Context): Map<String, Any?> = mapOf(
            "enabled" to prefs(context).getBoolean("enabled", false),
            "running" to running,
            "message" to message
        )

        fun setEnabled(context: Context, enabled: Boolean): Boolean {
            val intent = Intent(context, CampusMonitorService::class.java)
            val previous = prefs(context).getBoolean("enabled", false)
            prefs(context).edit().putBoolean("enabled", enabled).apply()
            return try {
                if (enabled) ContextCompat.startForegroundService(context, intent)
                if (!enabled && running) context.stopService(intent)
                true
            } catch (_: RuntimeException) {
                prefs(context).edit().putBoolean("enabled", previous).apply()
                message = "系统限制开机或后台启动，请打开应用手动开启"
                false
            }
        }

        fun setLogoutPause(context: Context, paused: Boolean) {
            prefs(context).edit().putLong("paused_until",
                if (paused) System.currentTimeMillis() + 5 * 60_000L else 0L).apply()
        }

        fun resumeAfterBoot(context: Context) {
            if (prefs(context).getBoolean("enabled", false)) setEnabled(context, true)
        }
    }

    private val worker = Executors.newSingleThreadScheduledExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val queued = AtomicBoolean()
    private val weakWifi = WeakWifiSamples()
    private val onNetworkChanged = Runnable { queueCheck() }
    private var manager: ConnectivityManager? = null
    @Volatile private var active = false
    private var nextLoginAt = 0L
    private val appPrefs by lazy { getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE) }
    private val securedCredentials by lazy { FlutterSecureStorage(this, HashMap<String, Any>()) }
    private val changes = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = debounceNetworkChange()
        override fun onLost(network: Network) = debounceNetworkChange()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            prefs(this).edit().putBoolean("enabled", false).apply()
        }
        val enabled = prefs(this).getBoolean("enabled", false)
        if (!active) {
            try {
                val serviceNotification = notification(if (enabled) "正在检测校园网" else "正在停止监测")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    startForeground(NOTIFICATION, serviceNotification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
                } else {
                    startForeground(NOTIFICATION, serviceNotification)
                }
            } catch (_: RuntimeException) {
                message = "系统限制开机或后台启动，请打开应用手动开启"
                stopSelf(startId)
                return START_NOT_STICKY
            }
        }
        if (!enabled) {
            @Suppress("DEPRECATION")
            stopForeground(true)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (active) return START_STICKY

        active = true
        running = true
        message = "正在检测校园网"
        val connectivity = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
        try {
            connectivity?.registerNetworkCallback(
                NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
                changes
            )
            manager = connectivity
        } catch (_: RuntimeException) {
            // Periodic checks still work if the system won't register the callback.
        }
        worker.scheduleWithFixedDelay({ queueCheck() }, 120, 120, TimeUnit.SECONDS)
        queueCheck()
        return START_STICKY
    }

    private fun debounceNetworkChange() {
        if (!active) return
        main.removeCallbacks(onNetworkChanged)
        main.postDelayed(onNetworkChanged, 2_000L)
    }

    private fun queueCheck() {
        if (!active || !queued.compareAndSet(false, true)) return
        try {
            worker.execute {
                try {
                    val next = checkCampusNetwork()
                    main.post { publish(next) }
                } catch (_: Exception) {
                    main.post { publish("校园网检测失败") }
                } catch (_: LinkageError) {
                    main.post { publish("校园网检测失败") }
                } finally {
                    queued.set(false)
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            queued.set(false)
        }
    }

    private fun checkCampusNetwork(): String {
        val rules = appPrefs.getString("flutter.campus_monitor_rules_v1", null)
            ?.let(::JSONObject) ?: JSONObject()
        val wifi = MonitorWifiRules.connection(this)
        val timing = Calendar.getInstance()
        val ruleResult = NativeCampusMonitor.call(JSONObject()
            .put("cmd", "monitorRules")
            .put("weekday", timing.get(Calendar.DAY_OF_WEEK) - Calendar.SUNDAY)
            .put("minute", timing.get(Calendar.HOUR_OF_DAY) * 60 + timing.get(Calendar.MINUTE))
            .put("restoreMinute", rules.optInt("restoreMinute", 450))
            .put("wifi", rules.optJSONObject("wifi"))
            .put("ssid", wifi?.ssid)
            .put("rssi", wifi?.rssi))?.let(::JSONObject)?.optJSONObject("data")
        val reason = ruleResult?.optString("wifiReason")
        val confirmedWeak = weakWifi.confirm(wifi?.ssid, reason == "weak")
        if (wifi != null) {
            when (reason) {
                "ssid_unavailable" -> if (rules.optJSONObject("wifi")?.optBoolean("enabled") == true) {
                    // Status follows the Portal result when Android does not expose the SSID.
                    android.util.Log.d("CampusMonitor", "Wi-Fi SSID not visible")
                }
                "ssid", "weak" -> {
                    if (reason == "ssid" || confirmedWeak) {
                        if (!active) return "后台监测已停止"
                        return if (MonitorWifiRules.disconnect(this, wifi)) "已按规则断开当前 Wi-Fi"
                        else "命中 Wi-Fi 规则，系统未允许自动断开"
                    }
                }
            }
        }
        val windows = appPrefs.getString("flutter.campus_monitor_windows_v1", null)
        val withinWindow = windows.isNullOrEmpty() || withinCheckWindow(windows)
        val carrierEnabled = rules.optBoolean("carrierEnabled") && ruleResult != null
        if (!withinWindow && !carrierEnabled) return "当前时段暂停巡检"
        val route = CampusWifiSource.route(this)
        val ip = route?.address
        val request = JSONObject().put("cmd", "detect")
        if (ip != null) request.put("adapterIp", ip)
        route?.handle?.let { request.put("wifiNetworkHandle", it) }
        val status = NativeCampusMonitor.call(request) ?: return "校园网检测失败"
        val current = monitorMessage(status)
        if (!active || ip == null) return current
        val original = appPrefs.getString("flutter.campus_net_last_operator", "").orEmpty()
        val operator = if (carrierEnabled && ruleResult?.optBoolean("night") == true) "" else original
        val switchSource = if (operator.isEmpty()) original else ""
        val online = JSONObject(status).optJSONObject("data")?.optBoolean("online") == true
        val maySwitch = carrierEnabled && route.handle != null &&
            original in setOf("@telecom", "@unicom", "@cmcc") &&
            (online || isCaptiveForReconnect(status))
        val mayReconnect = withinWindow && isCaptiveForReconnect(status) &&
            appPrefs.getBoolean("flutter.campus_auto_reconnect_enabled", false)
        if (!maySwitch && !mayReconnect) return current
        val wifiRules = rules.optJSONObject("wifi")
        val allowed = wifiRules.namesIn("allow")
        val blocked = wifiRules.namesIn("block")
        if (!CampusWifiSource.allowsAutomaticAuth(
                status, route.handle, CampusWifiSource.connectedSsid(this, ip), allowed, blocked
            )) return "校园 Wi-Fi 未确认，暂停自动登录"
        val paused = prefs(this).getLong("paused_until", 0L)
        if (System.currentTimeMillis() < paused) return "自动登录已暂停"
        if (SystemClock.elapsedRealtime() < nextLoginAt) return current
        val username = appPrefs.getString("flutter.campus_net_active_account", null)
            ?.trim()?.takeIf(String::isNotEmpty) ?: return "未保存自动重连账号"
        val storedKey = securedCredentials.addPrefixToKey("campus_net_pwd_$username")
        val password = runCatching { securedCredentials.read(storedKey) }.getOrNull()
            ?.takeIf(String::isNotEmpty) ?: return "未保存自动重连密码"
        if (maySwitch && online) {
            val uid = JSONObject(status).optJSONObject("data")?.optString("uid")
            if (uid != "$username$switchSource") return current
        }
        val interval = (appPrefs.all["flutter.campus_auto_reconnect_interval"] as? Number)
            ?.toLong()?.coerceIn(60, 3600) ?: 120L
        nextLoginAt = SystemClock.elapsedRealtime() + interval * 1_000L
        if (!active) return current
        val result = NativeCampusMonitor.call(JSONObject()
            .put("cmd", if (maySwitch) "switchOperator" else "login")
            .put("username", username).put("password", password)
            .put("operator", operator).put("adapterIp", ip).put("maxRetries", 1)
            .put("from", switchSource).put("wifiNetworkHandle", route.handle)
            .put("automatic", true).put("onlyIfCaptive", true))
        val outcome = result?.let(::JSONObject)?.optJSONObject("data")
        return when {
            outcome?.optBoolean("success") == true -> "校园网已连接"
            outcome?.optString("code") == "reconnect_paused" -> "自动登录已暂停"
            outcome?.optString("code") == "not_captive" -> current
            outcome?.optString("code") == "account_mismatch" -> current
            outcome?.optString("code") == "await_confirmation" -> "正在确认运营商认证状态"
            maySwitch -> "运营商切换未完成，稍后复核"
            else -> "自动登录失败，稍后重试"
        }
    }

    private fun withinCheckWindow(raw: String): Boolean {
        val now = Calendar.getInstance()
        val command = JSONObject()
            .put("cmd", "monitorWindow")
            .put("weekday", now.get(Calendar.DAY_OF_WEEK) - Calendar.SUNDAY)
            .put("minute", now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE))
            .put("groups", JSONArray(raw))
        return NativeCampusMonitor.call(command)?.let(::JSONObject)?.optJSONObject("data")
            ?.optBoolean("allowed") == true
    }

    private fun JSONObject?.namesIn(key: String): Set<String> {
        val values = this?.optJSONArray(key) ?: return emptySet()
        return (0 until values.length()).mapNotNull { values.optString(it).takeIf(String::isNotEmpty) }.toSet()
    }

    private fun publish(next: String) {
        if (!active || message == next) return
        message = next
        notificationManager().notify(NOTIFICATION, notification(next))
    }

    private fun notificationManager() = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

    private fun notification(status: String): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notificationManager().createNotificationChannel(
                NotificationChannel(CHANNEL, "校园网后台监测", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val open = PendingIntent.getActivity(
            this, 1, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 2, Intent(this, CampusMonitorService::class.java).setAction(STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("校园网后台监测")
            .setContentText(status)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(0, "停止", stop)
            .build()
    }

    override fun onDestroy() {
        active = false
        running = false
        main.removeCallbacksAndMessages(null)
        try {
            manager?.unregisterNetworkCallback(changes)
        } catch (_: IllegalArgumentException) {
            // Already unregistered by the platform.
        }
        worker.shutdownNow()
        super.onDestroy()
    }
}
