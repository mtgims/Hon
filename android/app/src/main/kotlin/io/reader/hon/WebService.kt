package io.reader.hon

import android.annotation.SuppressLint
import android.app.Presentation
import android.app.Service
import android.content.Intent
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout

// Pages nobody sees (HiddenWeb.kt asks for them), in a process of their own (":web" in the
// manifest). WebView does its browser work on the main thread of the process it is in, and in
// Hon's that thread draws Hon too: making a page, and every frame of a check page, held Hon's
// frames up. Here they hold up nothing but this process, which ends once nobody is bound to it.
class WebService : Service() {
    companion object {
        const val OPEN = 1
        const val EVAL = 2
        const val COOKIES = 3
        const val AGENT = 4
        const val CLOSE = 5
    }

    private val pages = HashMap<Int, WebView>()
    private var next = 1
    private var stage: FrameLayout? = null
    private var shown: Presentation? = null
    private var display: VirtualDisplay? = null
    private var frames: ImageReader? = null

    private val messenger by lazy { Messenger(Handler(Looper.getMainLooper()) { m -> handle(m); true }) }

    override fun onCreate() {
        super.onCreate()
        // Its own profile: another process can't share Hon's. A page gets the cookies it is
        // given, so nothing is carried over from an earlier run of this process either.
        WebView.setDataDirectorySuffix("web")
        CookieManager.getInstance().removeAllCookies(null)
        WebStorage.getInstance().deleteAllData()
    }

    override fun onBind(intent: Intent): IBinder = messenger.binder

    override fun onDestroy() {
        pages.values.forEach { it.destroy() }
        pages.clear()
        shown?.dismiss()
        display?.release()
        frames?.close()
        super.onDestroy()
        // Unbound for good: give the memory back now instead of waiting as a cached process.
        Process.killProcess(Process.myPid())
    }

    private fun handle(m: Message) {
        val to = m.replyTo ?: return
        val what = m.what
        val ask = m.arg1
        val data = m.data
        fun reply(fill: Bundle.() -> Unit) = to.send(Message.obtain(null, what, ask, 0).apply { this.data = Bundle().apply(fill) })
        try {
            when (what) {
                OPEN -> reply { putInt("id", open(data)) }
                EVAL -> {
                    val web = pages[data.getInt("id")] ?: return reply { putString("value", null) }
                    web.evaluateJavascript(data.getString("js") ?: "") { v -> reply { putString("value", v) } }
                }
                COOKIES -> reply { putString("value", CookieManager.getInstance().getCookie(data.getString("url")) ?: "") }
                AGENT -> reply { putString("value", pages[data.getInt("id")]?.settings?.userAgentString) }
                CLOSE -> {
                    pages.remove(data.getInt("id"))?.let { web ->
                        (web.parent as? ViewGroup)?.removeView(web)
                        web.stopLoading()
                        web.destroy()
                    }
                    reply {}
                }
            }
        } catch (e: Exception) {
            reply { putString("error", e.toString()) }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun open(data: Bundle): Int {
        val url = data.getString("url")!!
        val check = data.getBoolean("check")
        val jar = CookieManager.getInstance()
        jar.setAcceptCookie(true)
        data.getStringArrayList("cookies")?.forEach { jar.setCookie(url, it) }
        // A check is drawn, as on screen: Cloudflare's waits on a page that renders.
        val web = WebView(if (check) stage().context else this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            // Only the site's scripts are needed, except by a check, which wants a whole page.
            settings.blockNetworkImage = !check
            webViewClient = WebViewClient()
            if (check) webChromeClient = WebChromeClient()
        }
        // Its frame from challenges.cloudflare.com never finishes without its cookie.
        jar.setAcceptThirdPartyCookies(web, check)
        if (check) stage().addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        val html = data.getString("html")
        if (html != null) web.loadDataWithBaseURL(url, html, "text/html", "utf-8", null) else web.loadUrl(url)
        val id = next++
        pages[id] = web
        return id
    }

    // A screen nobody sees: a display of this process's own, as big as the phone's in CSS pixels
    // but at half its resolution, whose frames are dropped as they come.
    private fun stage(): FrameLayout {
        stage?.let { return it }
        val m = resources.displayMetrics
        val w = m.widthPixels / 2
        val h = m.heightPixels / 2
        val reader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2).also { frames = it }
        reader.setOnImageAvailableListener({ r -> r.acquireLatestImage()?.close() }, Handler(Looper.getMainLooper()))
        val d = getSystemService(DisplayManager::class.java).createVirtualDisplay("hon-web", w, h, m.densityDpi / 2, reader.surface, 0)
        display = d
        val p = Presentation(this, d.display)
        val root = FrameLayout(p.context)
        p.setContentView(root)
        p.show()
        shown = p
        stage = root
        return root
    }
}
