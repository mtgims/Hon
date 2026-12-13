package io.reader.hon

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Pages the user doesn't see, for host.browser.run and browser checks (lib/ui/web_login.dart).
// Each run gets its own WebView, which is gone once the value is read or the time is up.
object HiddenWeb {
    private val pages = HashMap<Int, WebView>()
    private var next = 1

    @SuppressLint("SetJavaScriptEnabled")
    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "hon/hidden-web").setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            when (call.method) {
                "open" -> WebStartup.then(context) {
                    val url = args["url"] as String
                    val html = args["html"] as String?
                    val check = args["check"] == true
                    val web = WebView(context)
                    web.settings.javaScriptEnabled = true
                    web.settings.domStorageEnabled = true
                    // Only the site's scripts are needed, except by a check, which wants a whole page.
                    web.settings.blockNetworkImage = !check
                    web.webViewClient = WebViewClient()
                    if (check) {
                        // As the check page on screen (LoginWebView): Cloudflare's check runs in a frame
                        // from challenges.cloudflare.com and never ends without its cookie.
                        CookieManager.getInstance().apply {
                            setAcceptCookie(true)
                            setAcceptThirdPartyCookies(web, true)
                        }
                        web.webChromeClient = WebChromeClient()
                    }
                    // A WebView that isn't in a window has no size and never draws, and Cloudflare's
                    // check waits on it forever. Laid out full size under Flutter's view, it renders
                    // like a page on screen while the app's surface covers it.
                    val root = (context as? Activity)?.findViewById<ViewGroup>(android.R.id.content)
                    if (check && root != null) {
                        web.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                        web.isFocusable = false
                        root.addView(web, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                    }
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
                            (web.parent as? ViewGroup)?.removeView(web)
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
