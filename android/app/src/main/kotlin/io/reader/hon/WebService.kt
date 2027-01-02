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
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebStorage
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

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
        const val WATCH = 6
        const val APART = 7
    }

    // Looks at a page for Hon and tells it only what changed, so a search's pages cost Hon's
    // main thread nothing while they load.
    private inner class Watch(val page: Int, val js: String, val url: String?, val every: Long, val to: Messenger, val ask: Int, val jar: CookieManager) : Runnable {
        var busy = false
        var said: Pair<String?, String>? = null

        override fun run() {
            main.removeCallbacks(this)
            val web = pages[page] ?: return
            if (!busy) {
                busy = true
                web.evaluateJavascript(js) { v ->
                    busy = false
                    if (watches[page] !== this) return@evaluateJavascript
                    val now = v to (url?.let { jar.getCookie(it) } ?: "")
                    if (now != said) {
                        said = now
                        say { Handover.put(this@WebService, this, "value", now.first); putString("cookies", now.second) }
                    }
                }
            }
            main.postDelayed(this, every)
        }

        fun say(fill: Bundle.() -> Unit) = to.send(Message.obtain(null, WATCH, ask, 0).apply { data = Bundle().apply(fill) })
    }

    private val main = Handler(Looper.getMainLooper())
    private val watches = HashMap<Int, Watch>()
    private val pages = HashMap<Int, WebView>()
    private val jars = HashMap<Int, CookieManager>()
    private val alone = HashSet<Int>()

    // Each extension's pages get a WebView profile of their own (cookies, storage, cache), so one
    // extension's page never sees another's cookies, sign-ins included. A WebView too old for
    // profiles keeps every page in the default one.
    private val profiles by lazy { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }

    private fun profile(owner: String?): String? =
        if (owner.isNullOrEmpty() || !profiles) null else "ext-" + owner.replace(Regex("[^A-Za-z0-9._-]"), "_")

    private fun jar(profile: String?): CookieManager =
        profile?.let { ProfileStore.getInstance().getOrCreateProfile(it).cookieManager } ?: CookieManager.getInstance()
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
        if (profiles) {
            val store = ProfileStore.getInstance()
            store.allProfileNames.filter { it != Profile.DEFAULT_PROFILE_NAME }.forEach { store.deleteProfile(it) }
        }
    }

    override fun onBind(intent: Intent): IBinder = messenger.binder

    override fun onDestroy() {
        watches.values.forEach { main.removeCallbacks(it) }
        watches.clear()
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
                    web.evaluateJavascript(data.getString("js") ?: "") { v -> reply { Handover.put(this@WebService, this, "value", v) } }
                }
                WATCH -> {
                    val id = data.getInt("id")
                    if (pages[id] == null) return reply { putString("error", "gone") }
                    val w = Watch(id, data.getString("js") ?: "", data.getString("url"), data.getLong("every").coerceAtLeast(50), to, ask,
                        jars[id] ?: CookieManager.getInstance())
                    watches.put(id, w)?.let { main.removeCallbacks(it) }
                    w.run()
                }
                APART -> reply { putBoolean("apart", profiles) }
                COOKIES -> reply { putString("value", (jars[data.getInt("id")] ?: jar(profile(data.getString("profile")))).getCookie(data.getString("url")) ?: "") }
                AGENT -> reply { putString("value", pages[data.getInt("id")]?.settings?.userAgentString) }
                CLOSE -> {
                    drop(data.getInt("id"))
                    reply {}
                }
            }
        } catch (e: Exception) {
            reply { putString("error", e.toString()) }
        }
    }

    private fun drop(id: Int) {
        watches.remove(id)?.let { main.removeCallbacks(it) }
        jars.remove(id)
        val own = alone.remove(id)
        pages.remove(id)?.let { web ->
            (web.parent as? ViewGroup)?.removeView(web)
            web.stopLoading()
            // WebView keeps a renderer per profile after its last page is destroyed,
            // until this process ends. Only one no page can share is ended: the next page
            // of its profile could start in it while it ends, and fail.
            if (own && WebViewFeature.isFeatureSupported(WebViewFeature.GET_WEB_VIEW_RENDERER) &&
                WebViewFeature.isFeatureSupported(WebViewFeature.WEB_VIEW_RENDERER_TERMINATE)) {
                WebViewCompat.getWebViewRenderProcess(web)?.terminate()
            }
            web.destroy()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun open(data: Bundle): Int {
        val id = next++
        val url = data.getString("url")!!
        val check = data.getBoolean("check")
        // A check starts clean: with the pass of one just before, the site shows no check and sets
        // no new pass, and Hon would wait for it until its limit.
        val own = if (check && profiles) "check-$id" else profile(data.getString("profile"))
        val jar = jar(own)
        jar.setAcceptCookie(true)
        data.getStringArrayList("cookies")?.forEach {
            // Without a path a cookie counts only under the page's own folder, not for the site's
            // scripts. These names are refused without Secure.
            jar.setCookie(url, if (it.startsWith("__Host-") || it.startsWith("__Secure-")) "$it; Path=/; Secure" else "$it; Path=/")
        }
        // A check is drawn, as on screen: Cloudflare's waits on a page that renders.
        val web = WebView(if (check) stage().context else this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            if (data.getBoolean("plain")) settings.leaveOutApp()
            // Only the site's scripts are needed, except by a check, which wants a whole page.
            settings.blockNetworkImage = !check
            webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView, url: String?) {
                    watches[id]?.run()
                }

                // Its renderer ended (Android took the memory back, or it crashed). Left to the
                // default, that ends this whole process too.
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    val w = watches[id]
                    drop(id)
                    w?.say { putString("error", "gone") }
                    return true
                }
            }
            if (check) webChromeClient = WebChromeClient()
        }
        // Before it loads anything: a page's profile can't change after.
        own?.let { WebViewCompat.setProfile(web, it) }
        jars[id] = jar
        if (check && profiles) alone += id
        // Its frame from challenges.cloudflare.com never finishes without its cookie.
        jar.setAcceptThirdPartyCookies(web, check)
        if (check) stage().addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        val html = Handover.take(data, "html")
        pages[id] = web
        if (html != null) web.loadDataWithBaseURL(url, html, "text/html", "utf-8", null) else web.loadUrl(url)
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

// Without what WebView adds to Chrome's own User-Agent; some sites block any page inside an app.
fun WebSettings.leaveOutApp() {
    userAgentString = userAgentString.replace("; wv)", ")").replace(" Version/4.0", "")
}
