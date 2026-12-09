package icu.wxxydouge.wxxy_pocket.campusnet

import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.wifi.WifiManager
import android.os.Build

internal class WeakWifiSamples {
    private var lastSsid: String? = null
    private var count = 0

    fun confirm(ssid: String?, weak: Boolean): Boolean {
        if (!weak || ssid == null) {
            lastSsid = null
            count = 0
            return false
        }
        if (lastSsid != ssid) count = 0
        lastSsid = ssid
        count = (count + 1).coerceAtMost(3)
        return count == 3
    }
}

internal object MonitorWifiRules {
    data class Connection(val ssid: String?, val rssi: Int)

    private fun wifi(context: Context) =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager

    @Suppress("DEPRECATION")
    fun connection(context: Context): Connection? {
        val info = runCatching { wifi(context)?.connectionInfo }.getOrNull() ?: return null
        if (info.networkId == -1 && info.rssi <= -127) return null
        val ssid = info.ssid?.removeSurrounding("\"")?.takeUnless { it == WifiManager.UNKNOWN_SSID }
        return Connection(ssid, info.rssi)
    }

    fun canDisconnect(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 29) return true
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM != 0) return true
        val manager = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager
        return manager?.isDeviceOwnerApp(context.packageName) == true ||
            manager?.isProfileOwnerApp(context.packageName) == true
    }

    @Suppress("DEPRECATION")
    fun disconnect(context: Context, expected: Connection): Boolean =
        canDisconnect(context) && expected.ssid != null && connection(context)?.ssid == expected.ssid &&
            runCatching { wifi(context)?.disconnect() == true }.getOrDefault(false)
}
