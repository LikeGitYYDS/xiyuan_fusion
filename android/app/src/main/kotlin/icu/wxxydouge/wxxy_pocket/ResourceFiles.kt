package icu.wxxydouge.wxxy_pocket

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.util.PathUtils
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.roundToInt

internal object ResourceFiles {
    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(
            messenger,
            "xiyuan_pocket/resource_files",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            if (call.method != "open" && call.method != "pdfPage") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val file = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                val downloads = File(PathUtils.getDataDirectory(activity), "resource_center/downloads")
                val previews = File(activity.cacheDir, "resource_previews")
                val isDownload = within(file, downloads)
                val isPreview = call.method == "pdfPage" && within(file, previews)
                require(file.isFile && (isDownload || isPreview))
                if (call.method == "pdfPage") {
                    require(file.extension.equals("pdf", ignoreCase = true))
                    result.success(render(file, requireNotNull(call.argument<Int>("page"))))
                } else {
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
                    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
                        ?: "application/octet-stream"
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, mime)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    activity.runOnUiThread {
                        try {
                            activity.startActivity(intent)
                            result.success(null)
                        } catch (_: ActivityNotFoundException) {
                            result.error("no_viewer", "手机上没有可打开该格式的应用", null)
                        } catch (_: SecurityException) {
                            result.error("resource_file", "无法打开此资源", null)
                        }
                    }
                }
            } catch (_: Exception) {
                result.error("resource_file", "无法读取此资源", null)
            }
        }
    }

    private fun within(file: File, root: File): Boolean =
        file.path.startsWith(root.canonicalPath + File.separator)

    private fun render(file: File, index: Int): Map<String, Any> =
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
            PdfRenderer(descriptor).use { renderer ->
                renderer.openPage(index).use { page ->
                    val scale = 1800.0 / maxOf(page.width, page.height)
                    val bitmap = Bitmap.createBitmap(
                        (scale * page.width).roundToInt().coerceAtLeast(1),
                        (scale * page.height).roundToInt().coerceAtLeast(1),
                        Bitmap.Config.ARGB_8888,
                    )
                    try {
                        bitmap.eraseColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val output = ByteArrayOutputStream()
                        check(bitmap.compress(Bitmap.CompressFormat.JPEG, 90, output))
                        mapOf("image" to output.toByteArray(), "pages" to renderer.pageCount)
                    } finally {
                        bitmap.recycle()
                    }
                }
            }
        }
}
