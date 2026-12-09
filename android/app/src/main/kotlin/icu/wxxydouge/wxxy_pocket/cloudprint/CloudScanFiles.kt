package icu.wxxydouge.wxxy_pocket.cloudprint

import android.app.Activity
import android.content.Intent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File

internal class CloudScanFiles(private val activity: FragmentActivity) {
    private var pending: Pair<File, MethodChannel.Result>? = null
    private val picker = activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { reply ->
        val (file, result) = pending ?: return@registerForActivityResult
        pending = null
        val destination = reply.data?.data
        if (reply.resultCode != Activity.RESULT_OK || destination == null) {
            result.success(false)
        } else {
            Thread {
                val written = runCatching {
                    file.inputStream().use { source ->
                        val output = activity.contentResolver.openOutputStream(destination, "wt")
                            ?: error("destination unavailable")
                        output.use { source.copyTo(it) }
                    }
                }.isSuccess
                activity.runOnUiThread {
                    if (written) result.success(true)
                    else result.error("scan_save_failed", "无法保存扫描件", null)
                }
            }.start()
        }
    }

    private fun scanFile(value: String?): File? = runCatching {
        val root = File(activity.cacheDir, "cloud_scans").canonicalFile
        val target = File(value ?: return null).canonicalFile
        target.takeIf {
            it.parentFile?.parentFile == root && it.isFile && it.length() in 1..100L * 1024 * 1024
        }
    }.getOrNull()

    private fun mime(file: File): String {
        val header = ByteArray(8)
        val read = file.inputStream().use { it.read(header) }
        if (read >= 5 && String(header, 0, 5, Charsets.US_ASCII) == "%PDF-") return "application/pdf"
        if (read >= 3 && header[0] == 0xff.toByte() && header[1] == 0xd8.toByte() &&
            header[2] == 0xff.toByte()) return "image/jpeg"
        if (read == 8 && header.contentEquals(byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))) {
            return "image/png"
        }
        if (read >= 4 && (header.copyOf(4).contentEquals(byteArrayOf(0x49, 0x49, 0x2a, 0)) ||
                header.copyOf(4).contentEquals(byteArrayOf(0x4d, 0x4d, 0, 0x2a)))) return "image/tiff"
        return "application/octet-stream"
    }

    fun view(value: String?, result: MethodChannel.Result) {
        val file = scanFile(value)
        if (file == null) {
            result.error("scan_missing", "扫描件已失效，请重新下载", null)
            return
        }
        val opened = runCatching {
            val type = mime(file)
            if (type == "application/octet-stream") return@runCatching false
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
            val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            activity.startActivity(intent)
            true
        }.getOrDefault(false)
        if (opened) result.success(true)
        else result.error("scan_viewer_unavailable", "当前没有可预览此文件的应用，可先下载扫描件", null)
    }

    fun save(value: String?, result: MethodChannel.Result) {
        val file = scanFile(value)
        if (file == null || pending != null) {
            result.error("scan_unavailable", "扫描件不可保存，请重试", null)
            return
        }
        val launched = runCatching {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(mime(file))
                .putExtra(Intent.EXTRA_TITLE, file.name)
            pending = file to result
            picker.launch(intent)
        }.isSuccess
        if (!launched) {
            pending = null
            result.error("scan_picker_failed", "无法打开系统文件选择器", null)
        }
    }
}
