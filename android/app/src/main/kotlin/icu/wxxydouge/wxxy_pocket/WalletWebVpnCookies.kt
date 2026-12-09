package icu.wxxydouge.wxxy_pocket

import android.webkit.CookieManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal object WalletWebVpnCookies {
    private const val GATEWAY = "https://webvpn.cwxu.edu.cn/"
    private const val NAME = "wengine_vpn_ticketwebvpn_cwxu_edu_cn"
    private const val ATTRIBUTES = "; Path=/; Secure; HttpOnly"
    private var owner: Int? = null

    fun handle(call: MethodCall, reply: MethodChannel.Result) {
        val cookies = CookieManager.getInstance()
        when (call.method) {
            "bind" -> {
                val next = call.argument<Int>("owner")
                val cookie = call.argument<String>("cookie")
                if (next == null || cookie == null || cookie.length !in 1..4096 ||
                    cookie.any { it !in '!'..'~' || it in "\";,\\" }) {
                    reply.success(false)
                    return
                }
                owner = next
                cookies.setCookie(GATEWAY, "$NAME=$cookie$ATTRIBUTES") { ok ->
                    reply.success(ok && owner == next)
                }
            }
            "release" -> {
                val requested = call.arguments as? Int
                if (owner != null && requested != null && requested != owner) {
                    reply.success(null)
                    return
                }
                owner = null
                cookies.setCookie(GATEWAY, "$NAME=$ATTRIBUTES; Max-Age=0") {
                    reply.success(null)
                }
            }
            else -> reply.notImplemented()
        }
    }
}
