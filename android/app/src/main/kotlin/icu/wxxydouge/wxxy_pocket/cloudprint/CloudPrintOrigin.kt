package icu.wxxydouge.wxxy_pocket.cloudprint

import java.net.URI
import java.util.Locale

internal object CloudPrintOrigin {
    private const val PRINT_HOST = "zzwy.cwxu.edu.cn"
    private const val VPN_HOST = "webvpn.cwxu.edu.cn"
    private val entryPaths = setOf(
        "/api/client/new/cprintPc/printDoc.html",
        "/client/new/cprintPc/scanDoc.html",
    )
    private val wrappedEntry = Regex("^/http-9130/[0-9a-fA-F]{34,}(/.*)$")

    fun entry(raw: String): Boolean {
        val uri = parse(raw) ?: return false
        val path = uri.rawPath.orEmpty()
        if (uri.rawQuery != null || uri.rawFragment != null) return false
        if (isPrint(uri)) return path in entryPaths
        if (uri.host.lowercase(Locale.ROOT) != VPN_HOST || !isSchoolHttps(uri)) return false
        val target = wrappedEntry.matchEntire(path)?.groupValues?.get(1)
        return target in entryPaths
    }

    fun navigation(raw: String): Boolean {
        val uri = parse(raw) ?: return false
        return isPrint(uri) || isSchoolHttps(uri)
    }

    fun fileName(raw: String): String = raw
        .substringAfterLast('/').substringAfterLast('\\')
        .filter { it >= ' ' && it != '\u007f' }
        .trim().take(120).takeUnless { it.isBlank() || it == "." || it == ".." }
        ?: "扫描件"

    private fun parse(raw: String): URI? = runCatching { URI(raw) }.getOrNull()
        ?.takeIf { !it.isOpaque && it.host != null && it.rawUserInfo == null }

    private fun isPrint(uri: URI) = uri.scheme.equals("http", true) &&
        uri.host.equals(PRINT_HOST, true) && uri.port == 9130

    private fun isSchoolHttps(uri: URI): Boolean {
        val host = uri.host.lowercase(Locale.ROOT)
        return uri.scheme.equals("https", true) && uri.port in listOf(-1, 443) &&
            (host == "cwxu.edu.cn" || host.endsWith(".cwxu.edu.cn"))
    }
}
