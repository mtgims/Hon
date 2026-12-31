package io.reader.hon

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Pages the user doesn't see, for host.browser.run and browser checks (lib/platform/web_views.dart),
// kept in WebService's process. Bound while a page is open and for a little after, so the pages
// of one search share a start of that process; then let go, which ends it.
// Bound plainly, so it runs as Hon does: bound as not foreground or not perceptible, browser
// checks that pass in it stopped passing.
object HiddenWeb {
    private const val KEEP_MS = 15_000L

    private val main = Handler(Looper.getMainLooper())
    // Long strings go through files (Handover): read and written here, not on Hon's main thread.
    private val io by lazy { Handler(HandlerThread("hon-web-io").apply { start() }.looper) }
    private lateinit var app: Context
    private var cleared = false
    private var service: Messenger? = null
    private var bound = false
    private val queued = mutableListOf<(Messenger) -> Unit>()
    private val asked = HashMap<Int, (Bundle) -> Unit>()
    // A page's watch keeps its ask until the page closes: it answers each time the page changes.
    private val watching = HashMap<Int, Int>()
    private var nextAsk = 1
    private var open = 0

    private val replies by lazy {
        Messenger(Handler(io.looper) { m ->
            val ask = m.arg1
            val data = Bundle(m.data)
            val value = runCatching { Handover.take(data, "value") }
            main.post {
                value.fold({ data.putString("value", it) }, { data.putString("error", "$it") })
                val keep = ask in watching.values && !data.containsKey("error")
                val done = (if (keep) asked[ask] else asked.remove(ask)) ?: return@post
                done(data)
            }
            true
        })
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            val s = Messenger(binder)
            service = s
            queued.toList().forEach { it(s) }
            queued.clear()
        }

        // The process went (Android ended it, or it crashed): what it held is gone.
        override fun onServiceDisconnected(name: ComponentName) = lost()

        override fun onBindingDied(name: ComponentName) = lost()
    }

    private fun lost() {
        service = null
        if (bound) app.unbindService(connection)
        bound = false
        open = 0
        val gone = asked.values.toList()
        asked.clear()
        watching.clear()
        queued.clear()
        gone.forEach { it(Bundle().apply { putString("error", "The hidden page stopped working") }) }
    }

    private val letGo = Runnable {
        if (open > 0 || !bound) return@Runnable
        app.unbindService(connection)
        bound = false
        service = null
    }

    fun register(engine: FlutterEngine, context: Context) {
        app = context.applicationContext
        if (!cleared) {
            cleared = true
            io.post { Handover.clear(app) }
        }
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "hon/hidden-web")
        channel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            fun answer(b: Bundle, value: (Bundle) -> Any?) =
                b.getString("error")?.let { result.error("web", it, null) } ?: result.success(value(b))
            when (call.method) {
                "open" -> {
                    open++
                    main.removeCallbacks(letGo)
                    val html = args["html"] as String?
                    io.post {
                        val data = Bundle()
                        val written = runCatching { Handover.put(app, data, "html", html) }
                        main.post {
                            written.exceptionOrNull()?.let {
                                closed()
                                return@post result.error("web", "$it", null)
                            }
                            ask(WebService.OPEN, data.apply {
                                putString("url", args["url"] as String)
                                putBoolean("check", args["check"] == true)
                                putBoolean("plain", args["plain"] == true)
                                putString("profile", args["profile"] as String?)
                                putStringArrayList("cookies", ArrayList((args["cookies"] as? List<*>)?.map { "$it" } ?: emptyList()))
                            }) { b ->
                                if (b.containsKey("error")) closed()
                                answer(b) { it.getInt("id") }
                            }
                        }
                    }
                }
                // The JSON Android gives for the expression's value.
                "eval" -> ask(WebService.EVAL, Bundle().apply {
                    putInt("id", args["id"] as Int)
                    putString("js", args["js"] as String)
                }) { b -> answer(b) { it.getString("value") } }
                // Told on the channel as "seen" (value, cookies) whenever either changes, or "gone".
                "watch" -> {
                    val id = args["id"] as Int
                    val ask = ask(WebService.WATCH, Bundle().apply {
                        putInt("id", id)
                        putString("js", args["js"] as String)
                        putString("url", args["url"] as String?)
                        putLong("every", (args["every"] as Number).toLong())
                    }) { b ->
                        val error = b.getString("error")
                        if (error != null) watching.remove(id)
                        channel.invokeMethod(if (error == null) "seen" else "gone", mapOf(
                            "id" to id,
                            "value" to b.getString("value"),
                            "cookies" to b.getString("cookies"),
                            "error" to error,
                        ))
                    }
                    if (service != null || bound) watching[id] = ask
                    result.success(null)
                }
                // "a=1; b=2" for that URL, HttpOnly ones included.
                "cookies" -> ask(WebService.COOKIES, Bundle().apply {
                    putInt("id", args["id"] as Int? ?: 0)
                    putString("url", args["url"] as String)
                    putString("profile", args["profile"] as String?)
                }) { b -> answer(b) { it.getString("value") } }
                // What the page sends, kept with a check's cookie: Cloudflare ties the two.
                "userAgent" -> ask(WebService.AGENT, Bundle().apply { putInt("id", args["id"] as Int) }) { b -> answer(b) { it.getString("value") } }
                // Whether one extension's pages are kept from another's (WebView profiles).
                "apart" -> {
                    open++
                    main.removeCallbacks(letGo)
                    ask(WebService.APART, Bundle()) { b ->
                        closed()
                        answer(b) { it.getBoolean("value") }
                    }
                }
                "close" -> {
                    val id = args["id"] as Int
                    watching.remove(id)?.let { asked.remove(it) }
                    // Unbound, the page went with its process: asking would start a new one.
                    if (bound) ask(WebService.CLOSE, Bundle().apply { putInt("id", id) }) { _ -> }
                    closed()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun closed() {
        open = (open - 1).coerceAtLeast(0)
        if (open == 0) {
            main.removeCallbacks(letGo)
            main.postDelayed(letGo, KEEP_MS)
        }
    }

    private fun ask(what: Int, data: Bundle, done: (Bundle) -> Unit): Int {
        val id = nextAsk++
        asked[id] = done
        val send = { s: Messenger ->
            s.send(Message.obtain(null, what, id, 0).apply {
                this.data = data
                replyTo = replies
            })
        }
        service?.let {
            send(it)
            return id
        }
        queued += send
        if (!bound) bound = app.bindService(Intent(app, WebService::class.java), connection, Context.BIND_AUTO_CREATE)
        if (!bound) lost()
        return id
    }
}
