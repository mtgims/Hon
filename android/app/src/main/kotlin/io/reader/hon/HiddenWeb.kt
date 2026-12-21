package io.reader.hon

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Pages the user doesn't see, for host.browser.run and browser checks (lib/platform/web_views.dart),
// kept in WebService's process. Bound while a page is open and for a little after, so the pages
// of one search share a start of that process; then let go, which ends it.
object HiddenWeb {
    private const val KEEP_MS = 15_000L

    private val main = Handler(Looper.getMainLooper())
    private lateinit var app: Context
    private var service: Messenger? = null
    private var bound = false
    private val queued = mutableListOf<(Messenger) -> Unit>()
    private val asked = HashMap<Int, (Bundle) -> Unit>()
    private var nextAsk = 1
    private var open = 0

    private val replies = Messenger(Handler(Looper.getMainLooper()) { m ->
        asked.remove(m.arg1)?.invoke(m.data)
        true
    })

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
        MethodChannel(engine.dartExecutor.binaryMessenger, "hon/hidden-web").setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            fun answer(b: Bundle, value: (Bundle) -> Any?) =
                b.getString("error")?.let { result.error("web", it, null) } ?: result.success(value(b))
            when (call.method) {
                "open" -> {
                    open++
                    main.removeCallbacks(letGo)
                    ask(WebService.OPEN, Bundle().apply {
                        putString("url", args["url"] as String)
                        putString("html", args["html"] as String?)
                        putBoolean("check", args["check"] == true)
                        putStringArrayList("cookies", ArrayList((args["cookies"] as? List<*>)?.map { "$it" } ?: emptyList()))
                    }) { b ->
                        if (b.containsKey("error")) closed()
                        answer(b) { it.getInt("id") }
                    }
                }
                // The JSON Android gives for the expression's value.
                "eval" -> ask(WebService.EVAL, Bundle().apply {
                    putInt("id", args["id"] as Int)
                    putString("js", args["js"] as String)
                }) { b -> answer(b) { it.getString("value") } }
                // "a=1; b=2" for that URL, HttpOnly ones included.
                "cookies" -> ask(WebService.COOKIES, Bundle().apply { putString("url", args["url"] as String) }) { b -> answer(b) { it.getString("value") } }
                // What the page sends, kept with a check's cookie: Cloudflare ties the two.
                "userAgent" -> ask(WebService.AGENT, Bundle().apply { putInt("id", args["id"] as Int) }) { b -> answer(b) { it.getString("value") } }
                "close" -> {
                    ask(WebService.CLOSE, Bundle().apply { putInt("id", args["id"] as Int) }) { _ -> }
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

    private fun ask(what: Int, data: Bundle, done: (Bundle) -> Unit) {
        val id = nextAsk++
        asked[id] = done
        val send = { s: Messenger ->
            s.send(Message.obtain(null, what, id, 0).apply {
                this.data = data
                replyTo = replies
            })
        }
        service?.let { return send(it) }
        queued += send
        if (!bound) bound = app.bindService(Intent(app, WebService::class.java), connection, Context.BIND_AUTO_CREATE)
        if (!bound) lost()
    }
}
