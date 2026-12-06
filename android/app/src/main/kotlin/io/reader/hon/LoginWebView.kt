package io.reader.hon

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

// The sign-in page's web view (lib/ui/web_login.dart, _AndroidWeb) and its cookies. Only
// android.webkit, so the build needs nothing from Google's Maven.
object LoginWeb {
    fun register(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        engine.platformViewsController.registry.registerViewFactory("hon/login-web", Factory(messenger))
        MethodChannel(messenger, "hon/login-cookies").setMethodCallHandler { call, result ->
            val jar = CookieManager.getInstance()
            when (call.method) {
                // "a=1; b=2" for that URL, HttpOnly ones included.
                "get" -> result.success(jar.getCookie(call.arguments as String) ?: "")
                "clear" -> {
                    WebStorage.getInstance().deleteAllData()
                    jar.removeAllCookies {
                        jar.flush()
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}

private class Factory(val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return LoginWebView(
            context,
            MethodChannel(messenger, "hon/login-web/$viewId"),
            params["url"] as? String ?: "about:blank",
        )
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class LoginWebView(context: Context, val channel: MethodChannel, url: String) : PlatformView {
    private val web = WebView(context)

    init {
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
        }
        // Cloudflare's check runs in a frame from challenges.cloudflare.com; without its
        // cookie the page reloads into the same check forever.
        CookieManager.getInstance().apply {
            setAcceptCookie(true)
            setAcceptThirdPartyCookies(web, true)
        }
        web.clearCache(true)
        web.webViewClient = object : WebViewClient() {
            // Stay on web pages: no intents, files or other apps.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                request.url.scheme !in setOf("http", "https")

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) = page(url, false)

            override fun onPageFinished(view: WebView, url: String) = page(url, true)

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) channel.invokeMethod("error", error.description.toString())
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                channel.invokeMethod("progress", newProgress)
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "reload" -> {
                    web.reload()
                    result.success(null)
                }
                // A passed browser check is tied to this.
                "userAgent" -> result.success(web.settings.userAgentString)
                // The JSON Android gives for the expression's value.
                "eval" -> web.evaluateJavascript(call.arguments as String) { result.success(it) }
                else -> result.notImplemented()
            }
        }
        web.loadUrl(url)
    }

    private fun page(url: String, finished: Boolean) =
        channel.invokeMethod("page", mapOf("url" to url, "finished" to finished))

    override fun getView(): View = web

    override fun dispose() {
        channel.setMethodCallHandler(null)
        web.stopLoading()
        web.clearCache(true)
        web.destroy()
    }
}
