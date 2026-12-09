package icu.wxxydouge.wxxy_pocket.campusnet

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import java.net.Inet4Address
import java.util.Locale
import org.json.JSONObject

internal object CampusWifiSource {
    private val campusNames = setOf("i-wxxy", "iwxxy-2", "iwxxy-3")
    data class Route(val address: String, val handle: Long?, val gateway: String?) {
        fun arguments() = mapOf("adapterIp" to address, "wifiNetworkHandle" to handle, "gateway" to gateway)
    }

    fun isCampusSsid(value: String?): Boolean =
        value?.removeSurrounding("\"")?.lowercase(Locale.ROOT) in campusNames

    fun allowsAutomaticAuth(payload: String, handle: Long?, ssid: String?,
                            allowed: Set<String>, blocked: Set<String>): Boolean {
        val status = JSONObject(payload).optJSONObject("data") ?: return false
        if (handle == null || !status.optBoolean("wifiPortalVerified") ||
            !status.optBoolean("reachable") ||
            !(status.optBoolean("online") || status.optBoolean("login_available") ||
                status.optBoolean("loginAvailable"))) return false
        val name = ssid?.removeSurrounding("\"")?.takeUnless {
            it.isBlank() || it.equals("<unknown ssid>", ignoreCase = true)
        } ?: return true
        if (name in blocked || "*" in blocked) return false
        return name in allowed || (allowed.isEmpty() && isCampusSsid(name))
    }

    @Suppress("DEPRECATION")
    fun connectedSsid(context: Context, source: String): String? {
        val manager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return null
        val info = runCatching { manager.connectionInfo }.getOrNull() ?: return null
        val ip = info.ipAddress
        val address = (0..3).joinToString(".") { ((ip ushr (it * 8)) and 0xff).toString() }
        return info.ssid.takeIf { address == source }
    }

    @Suppress("DEPRECATION")
    fun route(context: Context): Route? {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return null
        val active = if (Build.VERSION.SDK_INT >= 23) manager.activeNetwork else null
        // Preserve the device's VPN route when it is the active network.
        if (active != null && manager.getNetworkCapabilities(active)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) != true) return null
        val candidates = manager.allNetworks.toList().sortedByDescending { it == active }
        for (network in candidates) {
            if (manager.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) != true) continue
            val properties = manager.getLinkProperties(network) ?: continue
            val ip = properties.linkAddresses.map { it.address }
                .firstOrNull { it is Inet4Address && !it.isLoopbackAddress && !it.isLinkLocalAddress }
            if (ip != null) {
                val address = ip.hostAddress ?: continue
                val gateway = properties.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }
                    ?.gateway?.hostAddress
                return Route(address, if (Build.VERSION.SDK_INT >= 23) network.networkHandle else null, gateway)
            }
        }
        return null
    }
}
