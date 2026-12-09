package icu.wxxydouge.wxxy_pocket

import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.FileProvider
import icu.wxxydouge.wxxy_pocket.campusnet.CampusMonitorService
import icu.wxxydouge.wxxy_pocket.campusnet.CampusWifiSource
import icu.wxxydouge.wxxy_pocket.campusnet.MonitorWifiRules
import icu.wxxydouge.wxxy_pocket.cloudprint.CloudPrintActivity
import icu.wxxydouge.wxxy_pocket.cloudprint.CloudPrintOrigin
import icu.wxxydouge.wxxy_pocket.cloudprint.CloudScanFiles
import icu.wxxydouge.wxxy_pocket.widget.LaunchIntents
import icu.wxxydouge.wxxy_pocket.widget.WidgetDiagnostics
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executor
import java.util.zip.ZipFile

class MainActivity : FlutterFragmentActivity() {
    private val cloudScanFiles = CloudScanFiles(this)

    override fun onNewIntent(intent: Intent) {
        if (intent.action == LaunchIntents.ACTION) setIntent(intent)
        super.onNewIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ResourceFiles.register(this, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/wallet_webvpn")
            .setMethodCallHandler(WalletWebVpnCookies::handle)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/cloud_print")
            .setMethodCallHandler { call, result ->
                val address = call.arguments as? String
                when {
                    call.method == "viewScan" -> cloudScanFiles.view(address, result)
                    call.method == "saveScan" -> cloudScanFiles.save(address, result)
                    call.method != "open" -> result.notImplemented()
                    address == null || !CloudPrintOrigin.entry(address) ->
                        result.error("invalid_print_address", "云打印入口无效", null)
                    else -> {
                        startActivity(Intent(this, CloudPrintActivity::class.java).putExtra("address", address))
                        result.success(null)
                    }
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/widget_diagnostics")
            .setMethodCallHandler { call, result ->
                if (call.method != "status") {
                    result.notImplemented()
                } else {
                    try {
                        result.success(WidgetDiagnostics.snapshot(this))
                    } catch (_: RuntimeException) {
                        result.error("widget_status_unavailable", "无法读取桌面小组件状态", null)
                    }
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/android_network")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "privateDnsStatus" -> result.success(privateDnsStatus())
                    "monitorStatus" -> result.success(CampusMonitorService.status(this))
                    "campusWifiSource" -> result.success(CampusWifiSource.route(this)?.arguments())
                    "wifiRuleCapabilities" -> result.success(mapOf(
                        "disconnect" to MonitorWifiRules.canDisconnect(this),
                        "ssidVisible" to (MonitorWifiRules.connection(this)?.ssid != null)
                    ))
                    "pauseMonitorLogin" -> {
                        CampusMonitorService.setLogoutPause(this, true)
                        result.success(null)
                    }
                    "resumeMonitorLogin" -> {
                        CampusMonitorService.setLogoutPause(this, false)
                        result.success(null)
                    }
                    "setMonitorEnabled" -> {
                        val enabled = call.arguments as? Boolean
                        if (enabled == null) {
                            result.error("invalid_argument", "缺少后台监测设置", null)
                        } else {
                            result.success(CampusMonitorService.setEnabled(this, enabled))
                        }
                    }
                    "openNetworkSettings" -> {
                        val opened = runCatching {
                            startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS))
                        }.recoverCatching {
                            startActivity(Intent(Settings.ACTION_SETTINGS))
                        }.isSuccess
                        result.success(opened)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/android_update")
            .setMethodCallHandler { call, result ->
                if (call.method != "installVerified") {
                    result.notImplemented()
                } else {
                    try {
                        result.success(installUpdate())
                    } catch (_: Exception) {
                        result.error("install_rejected", "安装包签名、版本或架构校验未通过", null)
                    }
                }
            }

        // 桌面小组件的数据桥已整体迁移到 home_widget 插件（v1.0.0）：
        //   Dart 侧 HomeWidget.saveWidgetData → HomeWidget.updateWidget
        //   原生侧 WidgetDataStore.read 读同一份存储 → TodayWidgetRenderer 渲染
        // 原先的 icu.wxxydouge.wxxy_pocket/widget MethodChannel 已整体移除。
        //
        // 已随功能下线移除的通道（Dart 侧零调用，删于 v2.4.9）：
        //   · .../gallery —— 保存图片到相册（九宫格切图时代；权限 WRITE_EXTERNAL_STORAGE 一并移除）
        //   · .../text    —— GBK 解码（已由 Dart 侧 TextDecodeService.decodeSmart 取代）

        // v2.3.6：Android 16 实时更新（Live Updates / OPPO 流体云）状态诊断与设置跳转
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "icu.wxxydouge.wxxy_pocket/live_update")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(liveUpdateStatus())
                    "openSettings" -> result.success(openPromotedSettings())
                    else -> result.notImplemented()
                }
            }

        // 校园步行导航：只读地读取随包路网。
        // 资源物理位置 android/app/src/main/assets/campus_nav/campus_graph.geojson，
        // 同一份文件也被 pubspec 声明为 Flutter asset（非 Android 平台测试走 rootBundle），
        // 两边不会出现版本漂移。这里只负责给字节，解析与校验全在 Dart 侧。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/campus_nav")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "loadCampusGraph" -> {
                        val name = call.argument<String>("assetPath")
                            ?: "campus_nav/campus_graph.geojson"
                        try {
                            result.success(readAsset(name))
                        } catch (e: IOException) {
                            result.error("asset_unavailable", e.message ?: "路网资源读取失败", name)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // 敏感操作验证：BiometricPrompt（指纹 / 人脸 / 设备凭据）。
        // 生物数据由系统保管，应用只拿到「是否通过」。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiyuan_pocket/user_verification")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(biometricStatus())
                    "authenticate" -> {
                        val requestId = call.argument<String>("requestId") ?: ""
                        val message = call.argument<String>("message") ?: "验证身份后继续"
                        startBiometric(requestId, message, result)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun privateDnsStatus(): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return mapOf("supported" to false)
        }
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val network = connectivity?.activeNetwork ?: return mapOf("connected" to false)
        val properties = connectivity.getLinkProperties(network)
            ?: return mapOf("connected" to false)
        val capabilities = connectivity.getNetworkCapabilities(network)
        return mapOf(
            "connected" to true,
            "privateDnsActive" to properties.isPrivateDnsActive,
            "server" to properties.privateDnsServerName,
            "validated" to capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        )
    }

    @Suppress("DEPRECATION")
    private fun installUpdate(): String {
        val apk = File(cacheDir, "arm64_updates/app-release.apk")
        require(apk.isFile)
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
            else PackageManager.GET_SIGNATURES
        val installed = packageManager.getPackageInfo(packageName, flags)
        val incoming = requireNotNull(packageManager.getPackageArchiveInfo(apk.path, flags))
        require(incoming.packageName == packageName)
        require(versionCodeOf(incoming) > versionCodeOf(installed))
        val signers = certificatesOf(installed)
        require(signers.isNotEmpty() && signers == certificatesOf(incoming))
        ZipFile(apk).use { zip ->
            val abis = zip.entries().asSequence().map { it.name }
                .filter { it.startsWith("lib/") && it.endsWith(".so") }
                .map { it.split('/')[1] }.toSet()
            require(abis == setOf("arm64-v8a"))
        }
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
            return "permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.files", apk)
        startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })
        return "started"
    }

    @Suppress("DEPRECATION")
    private fun versionCodeOf(info: PackageInfo): Long = if (Build.VERSION.SDK_INT >= 28) {
        info.longVersionCode
    } else {
        info.versionCode.toLong()
    }

    @Suppress("DEPRECATION")
    private fun certificatesOf(info: PackageInfo): Set<String> {
        val certificates = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        return certificates.orEmpty().map { cert ->
            MessageDigest.getInstance("SHA-256").digest(cert.toByteArray()).joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    /// 读 assets 下的只读资源，返回原始字节。文件不存在或读失败抛 IOException。
    /// 路网文件很小（试点规模几 KB），一次性读入内存即可。
    private fun readAsset(name: String): ByteArray =
        assets.open(name).use { it.readBytes() }

    private fun authenticators(): Int {
        // API 30+ 使用 BIOMETRIC_WEAK | DEVICE_CREDENTIAL；较低版本由 androidx 兼容映射。
        return BiometricManager.Authenticators.BIOMETRIC_WEAK or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL
    }

    private fun biometricStatus(): Map<String, Any?> {
        val manager = BiometricManager.from(this)
        val code = manager.canAuthenticate(authenticators())
        return mapOf(
            "available" to (code == BiometricManager.BIOMETRIC_SUCCESS),
            "code" to code,
            "message" to biometricMessage(code),
        )
    }

    private fun biometricMessage(code: Int): String = when (code) {
        BiometricManager.BIOMETRIC_SUCCESS -> ""
        BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "设备没有可用的生物识别硬件"
        BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "生物识别硬件暂不可用"
        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "设备尚未录入指纹或人脸，也未设置锁屏密码"
        BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> "需要先更新系统安全补丁"
        else -> "设备不支持生物识别验证"
    }

    private fun startBiometric(
        requestId: String,
        message: String,
        result: MethodChannel.Result,
    ) {
        val code = BiometricManager.from(this).canAuthenticate(authenticators())
        if (code != BiometricManager.BIOMETRIC_SUCCESS) {
            result.success(
                mapOf(
                    "available" to false,
                    "message" to biometricMessage(code),
                )
            )
            return
        }
        val executor: Executor = androidx.core.content.ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(
                    authResult: BiometricPrompt.AuthenticationResult,
                ) {
                    result.success(
                        mapOf(
                            "available" to true,
                            "verified" to true,
                            "message" to "验证通过",
                        )
                    )
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    result.success(
                        mapOf(
                            "available" to true,
                            "verified" to false,
                            "message" to errString.toString(),
                        )
                    )
                }

                override fun onAuthenticationFailed() {
                    // 单次指纹不匹配：让系统提示重试，不结束验证流程。
                }
            },
        )
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("身份验证")
            .setSubtitle(message)
            .setAllowedAuthenticators(authenticators())
            .build()
        prompt.authenticate(info)
    }

    /** Android 16 实时更新（胶囊/流体云）诊断：全部反射读取，缺 API 时返回 null 而非崩溃。 */
    private fun liveUpdateStatus(): Map<String, Any?> {
        val map = mutableMapOf<String, Any?>()
        map["sdkInt"] = Build.VERSION.SDK_INT
        map["supported"] = Build.VERSION.SDK_INT >= 36
        // Manifest 是否声明且被授予 POST_PROMOTED_NOTIFICATIONS
        map["promoPermission"] = if (Build.VERSION.SDK_INT >= 33) {
            checkSelfPermission("android.permission.POST_PROMOTED_NOTIFICATIONS") ==
                PackageManager.PERMISSION_GRANTED
        } else true
        val nm = getSystemService(NotificationManager::class.java)
        if (nm == null) {
            map["canPost"] = null
            return map
        }
        // 系统是否允许本应用发布提升通知（用户在设置里可关闭）
        map["canPost"] = try {
            nm.javaClass.getMethod("canPostPromotedNotifications").invoke(nm) as? Boolean
        } catch (_: Throwable) {
            null
        }
        var active = 0
        var promoted = 0
        var promotable = 0
        var lastTitle: String? = null
        try {
            val acts = nm.activeNotifications
            active = acts.size
            val flagPromoted = try {
                Class.forName("android.app.Notification")
                    .getField("FLAG_PROMOTED_ONGOING").getInt(null)
            } catch (_: Throwable) {
                0
            }
            for (sbn in acts) {
                val n = sbn.notification
                if (flagPromoted != 0 && (n.flags and flagPromoted) != 0) promoted++
                try {
                    if (n.javaClass.getMethod("hasPromotableCharacteristics")
                            .invoke(n) as? Boolean == true
                    ) promotable++
                } catch (_: Throwable) {
                }
                lastTitle = n.extras?.getCharSequence("android.title")?.toString() ?: lastTitle
            }
        } catch (_: Throwable) {
        }
        map["activeCount"] = active
        map["promotedCount"] = promoted
        map["promotableCount"] = promotable
        map["lastTitle"] = lastTitle
        return map
    }

    /** 跳转系统「实时更新」设置页（Android 16；失败回退到本应用通知设置）。 */
    private fun openPromotedSettings(): Boolean {
        try {
            val intent = Intent("android.settings.MANAGE_APP_PROMOTED_NOTIFICATIONS")
            intent.data = Uri.parse("package:$packageName")
            startActivity(intent)
            return true
        } catch (_: Throwable) {
        }
        return try {
            val intent = Intent("android.settings.APP_NOTIFICATION_SETTINGS")
            intent.putExtra("android.provider.extra.APP_PACKAGE", packageName)
            startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }
}
