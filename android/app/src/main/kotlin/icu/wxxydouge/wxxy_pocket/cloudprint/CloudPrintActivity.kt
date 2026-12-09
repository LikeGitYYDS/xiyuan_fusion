package icu.wxxydouge.wxxy_pocket.cloudprint

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.webkit.CookieManager
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class CloudPrintActivity : ComponentActivity() {
    private lateinit var web: WebView
    private var chooser: ValueCallback<Array<Uri>>? = null
    private var download: Pair<String, String>? = null
    private val worker = Executors.newSingleThreadExecutor()

    private val chooseFile = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val files = WebChromeClient.FileChooserParams.parseResult(result.resultCode, result.data)
            ?.filter { it.scheme == "content" }?.toTypedArray()
        chooser?.onReceiveValue(files?.takeIf { it.isNotEmpty() })
        chooser = null
    }
    private val saveFile = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val pending = download
        download = null
        val target = result.data?.data
        if (result.resultCode == RESULT_OK && pending != null && target != null) {
            worker.execute {
                val ok = runCatching { saveDownload(pending.first, pending.second, target) }.isSuccess
                runOnUiThread { if (!isFinishing) notify(if (ok) "扫描件已保存" else "无法下载扫描件") }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val address = intent.getStringExtra("address")
        if (address == null || !CloudPrintOrigin.entry(address)) {
            finish()
            return
        }
        web = WebView(this)
        val bar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal)
        val back = Button(this).apply {
            text = "返回"
            setOnClickListener { onBackPressedDispatcher.onBackPressed() }
        }
        val refresh = Button(this).apply {
            text = "刷新"
            setOnClickListener { web.reload() }
        }
        val toolbar = LinearLayout(this).apply {
            addView(back)
            addView(refresh)
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(toolbar)
            addView(bar)
            addView(web, LinearLayout.LayoutParams(-1, 0, 1f))
        })
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (web.canGoBack()) web.goBack() else finish()
            }
        })
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            setSupportMultipleWindows(false)
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                !CloudPrintOrigin.navigation(request.url.toString())

            @Suppress("DEPRECATION")
            override fun shouldOverrideUrlLoading(view: WebView, url: String) = !CloudPrintOrigin.navigation(url)

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) notify("无法打开图书馆云打印，请检查所选网络")
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, progress: Int) {
                bar.progress = progress
                bar.visibility = if (progress < 100) View.VISIBLE else View.GONE
            }
            override fun onShowFileChooser(
                view: WebView,
                callback: ValueCallback<Array<Uri>>,
                params: FileChooserParams,
            ): Boolean {
                if (view.url?.let(CloudPrintOrigin::navigation) != true) {
                    callback.onReceiveValue(null)
                    return true
                }
                chooser?.onReceiveValue(null)
                chooser = callback
                try {
                    chooseFile.launch(params.createIntent().addCategory(Intent.CATEGORY_OPENABLE))
                } catch (_: RuntimeException) {
                    chooser = null
                    callback.onReceiveValue(null)
                    notify("无法打开文件选择器")
                }
                return true
            }
        }
        web.setDownloadListener { url, agent, disposition, mime, _ ->
            if (!CloudPrintOrigin.navigation(url) || download != null) return@setDownloadListener
            val name = CloudPrintOrigin.fileName(URLUtil.guessFileName(url, disposition, mime))
            val type = mime?.takeIf { '/' in it } ?: "application/octet-stream"
            download = url to agent.orEmpty()
            try {
                saveFile.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    this.type = type
                    putExtra(Intent.EXTRA_TITLE, name)
                })
            } catch (_: RuntimeException) {
                download = null
                notify("无法选择扫描件保存位置")
            }
        }
        web.loadUrl(address)
    }

    private fun saveDownload(initial: String, agent: String, target: Uri) {
        val temporary = java.io.File.createTempFile("cloud-scan-", ".part", cacheDir)
        try {
            var current = initial
            repeat(6) {
                if (!CloudPrintOrigin.navigation(current)) throw IOException("Untrusted redirect")
                val uri = URL(current)
                val connection = (uri.openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 10_000
                    readTimeout = 20_000
                    if (agent.isNotEmpty()) setRequestProperty("User-Agent", agent)
                    CookieManager.getInstance().getCookie(current)?.let { setRequestProperty("Cookie", it) }
                }
                try {
                    val status = connection.responseCode
                    if (status in listOf(301, 302, 303, 307, 308)) {
                        val next = connection.getHeaderField("Location") ?: throw IOException("Missing redirect")
                        current = URL(uri, next).toExternalForm()
                        return@repeat
                    }
                    if (status != 200 || connection.contentType.orEmpty().startsWith("text/html", ignoreCase = true)) {
                        throw IOException("Unexpected response")
                    }
                    connection.inputStream.use { input ->
                        temporary.outputStream().use { output ->
                            val buffer = ByteArray(16 * 1024)
                            var received = 0L
                            while (true) {
                                val size = input.read(buffer)
                                if (size < 0) break
                                received += size
                                if (received > 100L * 1024 * 1024 || Thread.currentThread().isInterrupted) {
                                    throw IOException("Download interrupted or too large")
                                }
                                output.write(buffer, 0, size)
                            }
                            if (received == 0L) throw IOException("Empty document")
                        }
                    }
                    val output = contentResolver.openOutputStream(target, "wt") ?: throw IOException("Cannot write document")
                    output.use { sink -> temporary.inputStream().use { it.copyTo(sink) } }
                    return
                } finally {
                    connection.disconnect()
                }
            }
            throw IOException("Too many redirects")
        } finally {
            temporary.delete()
        }
    }

    private fun notify(message: String) = Toast.makeText(this, message, Toast.LENGTH_SHORT).show()

    override fun onDestroy() {
        chooser?.onReceiveValue(null)
        chooser = null
        worker.shutdownNow()
        if (::web.isInitialized) {
            web.stopLoading()
            (web.parent as? android.view.ViewGroup)?.removeView(web)
            web.destroy()
        }
        super.onDestroy()
    }
}
