package io.reader.hon

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Pages the user doesn't see, for host.browser.run (lib/ui/web_login.dart, browserRun). Each
// run gets its own WebView, which is gone once the value is read or the time is up.
object HiddenWeb {
    private val pages = HashMap<Int, WebView>()
    private var next = 1

    @SuppressLint("SetJavaScriptEnabled")
    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "hon/hidden-web").setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            when (call.method) {
                "open" -> {
                    val url = args["url"] as String
                    val html = args["html"] as String?
                    val web = WebView(context)
                    web.settings.javaScriptEnabled = true
                    web.settings.domStorageEnabled = true
                    // Only the site's scripts are needed.
                    web.settings.blockNetworkImage = true
                    web.webViewClient = WebViewClient()
                    if (html != null) web.loadDataWithBaseURL(url, html, "text/html", "utf-8", null) else web.loadUrl(url)
                    val id = next++
                    pages[id] = web
                    result.success(id)
                }
                // The JSON Android gives for the expression's value.
                "eval" -> {
                    val web = pages[args["id"] as Int]
                    if (web == null) result.success(null) else web.evaluateJavascript(args["js"] as String) { result.success(it) }
                }
                // What the page sends, kept with a check's cookie: Cloudflare ties the two.
                "userAgent" -> result.success(pages[args["id"] as Int]?.settings?.userAgentString)
                "close" -> {
                    pages.remove(args["id"] as Int)?.let { web ->
                        Handler(Looper.getMainLooper()).post {
                            web.stopLoading()
                            web.destroy()
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
