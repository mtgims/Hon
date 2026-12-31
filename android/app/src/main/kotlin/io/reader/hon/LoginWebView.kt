package io.reader.hon

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

// The sign-in page's web view (lib/ui/web_login.dart, _AndroidWeb) and its cookies.
object LoginWeb {
    fun register(engine: FlutterEngine, context: Context) {
        val messenger = engine.dartExecutor.binaryMessenger
        engine.platformViewsController.registry.registerViewFactory("hon/login-web", Factory(messenger))
        MethodChannel(messenger, "hon/login-cookies").setMethodCallHandler { call, result -> WebStartup.then(context) {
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
        } }
    }
}

private class Factory(val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return LoginWebView(
            context,
            MethodChannel(messenger, "hon/login-web/$viewId"),
            params["url"] as? String ?: "about:blank",
            params["plain"] == true,
        )
    }
}

// The view is there at once; the WebView goes in it once WebView has started (WebStartup).
@SuppressLint("SetJavaScriptEnabled")
private class LoginWebView(context: Context, val channel: MethodChannel, url: String, private val plain: Boolean) : PlatformView {
    private val box = FrameLayout(context)
    private var web: WebView? = null
    private var disposed = false

    init {
        channel.setMethodCallHandler { c, result -> call(context, c, result) }
        WebStartup.then(context) {
            if (!disposed) {
                web = WebView(context).also {
                    box.addView(it, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                    open(it, url)
                }
            }
        }
    }

    private fun open(web: WebView, url: String) {
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            if (plain) leaveOutApp()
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
        web.loadUrl(url)
    }

    // After the WebView is made: the calls wait their turn behind it.
    private fun call(context: Context, call: MethodCall, result: MethodChannel.Result) = WebStartup.then(context) {
        val web = web ?: return@then result.success(null)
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

    private fun page(url: String, finished: Boolean) =
        channel.invokeMethod("page", mapOf("url" to url, "finished" to finished))

    override fun getView(): View = box

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        web?.apply {
            stopLoading()
            clearCache(true)
            destroy()
        }
    }
}
