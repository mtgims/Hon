package io.reader.hon

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
// Each run gets a page of its own until it closes it. Making a WebView costs the UI thread, which
// is Flutter's too, so a closed page is blanked and kept for the next run instead of destroyed.
// All WebViews of the app share one profile (cookies, storage, cache), so a kept page carries
// nothing over that a new one wouldn't see: only its history, cleared once it is blank.
object HiddenWeb {
    private val main = Handler(Looper.getMainLooper())
    private val open = HashMap<Int, Page>()
    private val spares = mutableListOf<Spare>()
    private var next = 1
    private lateinit var context: Context

    // A registration with another context (the window opened or went) drops the spares, so no
    // WebView outlives its activity; pages still open then are destroyed when they close.
    private var generation = 0

    // Long enough for runs that follow each other (a source reading chapter after chapter, the
    // checks of one search) to share pages, short enough that an idle Hon holds none.
    private const val KEEP_MS = 60_000L
    private const val BLANK = "about:blank"

    private class Page(val web: WebView, val generation: Int) : WebViewClient() {
        var onBlank: (() -> Unit)? = null

        override fun onPageFinished(view: WebView, url: String?) {
            if (url != BLANK) return
            onBlank?.also { onBlank = null }?.invoke()
        }
    }

    private class Spare(val page: Page, val since: Long) {
        var ready = false
    }

    fun register(engine: FlutterEngine, context: Context) {
        if (!this::context.isInitialized || this.context !== context) {
            this.context = context
            generation++
            spares.toList().forEach { drop(it) }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "hon/hidden-web").setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            when (call.method) {
                "open" -> WebStartup.then(context) {
                    val page = take()
                    val web = page.web
                    show(web, check = args["check"] == true)
                    val url = args["url"] as String
                    val html = args["html"] as String?
                    if (html != null) web.loadDataWithBaseURL(url, html, "text/html", "utf-8", null) else web.loadUrl(url)
                    val id = next++
                    open[id] = page
                    result.success(id)
                }
                // The JSON Android gives for the expression's value.
                "eval" -> {
                    val web = open[args["id"] as Int]?.web
                    if (web == null) result.success(null) else web.evaluateJavascript(args["js"] as String) { result.success(it) }
                }
                // What the page sends, kept with a check's cookie: Cloudflare ties the two.
                "userAgent" -> result.success(open[args["id"] as Int]?.web?.settings?.userAgentString)
                "close" -> {
                    open.remove(args["id"] as Int)?.let { page -> main.post { release(page) } }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun take(): Page {
        spares.firstOrNull { it.ready }?.let {
            spares.remove(it)
            return it.page
        }
        val web = WebView(context).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            isFocusable = false
        }
        return Page(web, generation).also { web.webViewClient = it }
    }

    // What differs between a check and a run, set on every use since a kept page may have been either.
    private fun show(web: WebView, check: Boolean) {
        // Only the site's scripts are needed, except by a check, which wants a whole page.
        web.settings.blockNetworkImage = !check
        // As the check page on screen (LoginWebView): Cloudflare's check runs in a frame from
        // challenges.cloudflare.com and never ends without its cookie.
        CookieManager.getInstance().apply {
            if (check) setAcceptCookie(true)
            setAcceptThirdPartyCookies(web, check)
        }
        web.webChromeClient = if (check) WebChromeClient() else null
        // A WebView that isn't in a window has no size and never draws, and Cloudflare's check
        // waits on it forever. Laid out full size under Flutter's view, it renders like a page on
        // screen while the app's surface covers it.
        val root = (context as? Activity)?.findViewById<ViewGroup>(android.R.id.content)
        if (check && root != null) root.addView(web, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    // Offered again only once blank: what the last run left running, or an eval it sent before
    // closing, then acts on its own page and never on the next run's, which starts with no
    // history behind it.
    private fun release(page: Page) {
        val web = page.web
        (web.parent as? ViewGroup)?.removeView(web)
        web.stopLoading()
        if (page.generation != generation) return web.destroy()
        val spare = Spare(page, SystemClock.uptimeMillis())
        spares += spare
        page.onBlank = {
            web.clearHistory()
            spare.ready = true
        }
        web.loadUrl(BLANK)
        sweepLater()
    }

    private fun drop(spare: Spare) {
        spares.remove(spare)
        spare.page.onBlank = null
        spare.page.web.destroy()
    }

    // Also takes a spare whose blank page never finished: it would never be used.
    private val sweep = Runnable {
        val now = SystemClock.uptimeMillis()
        spares.filter { now - it.since >= KEEP_MS }.forEach { drop(it) }
        sweepLater()
    }

    private fun sweepLater() {
        main.removeCallbacks(sweep)
        val first = spares.minOfOrNull { it.since } ?: return
        main.postDelayed(sweep, (first + KEEP_MS - SystemClock.uptimeMillis()).coerceAtLeast(0))
    }
}
