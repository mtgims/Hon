package io.reader.hon

import android.content.Context
import android.os.Build
import android.provider.Settings
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Hon's one Flutter engine, kept for the life of the process. The window uses it, and so does a
 * scheduled check for new chapters (ChapterCheck) when Hon isn't open, so two copies of Hon
 * never write its files at the same time.
 *
 * Touched only on the main thread.
 */
object HonEngine {
    private var engine: FlutterEngine? = null
    private lateinit var channel: MethodChannel
    private lateinit var app: Context

    /** The extensions' engine: no window, only a heap of their own (lib/platform/extension_home.dart). */
    private var extensions: FlutterEngine? = null

    /** Dart has read the library and answers "check" (lib/main.dart). */
    private var ready = false
    private val waiting = mutableListOf<() -> Unit>()

    fun get(context: Context): FlutterEngine = engine ?: FlutterEngine(context.applicationContext).also { e ->
        engine = e
        app = context.applicationContext
        // Pages a site needs run without a window too; the window swaps in its own while open.
        withoutWindow(e)
        ShareFile.clear(app)
        EventChannel(e.dartExecutor.binaryMessenger, "hon/battery").setStreamHandler(Battery(app))
        channel = MethodChannel(e.dartExecutor.binaryMessenger, "hon/background").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> KeepRunning.show(app, call.argument<String>("text"), call.argument<String>("channel") ?: "")
                    "schedule" -> ChapterCheck.schedule(app, call.arguments as Int)
                    "watchNetwork" -> Network.watch(app) { channel.invokeMethod("metered", it) }
                    "extensionHome" -> startExtensions()
                    "deviceName" -> return@setMethodCallHandler result.success(
                        Settings.Global.getString(app.contentResolver, "device_name") ?: Build.MODEL)
                    "ready" -> {
                        ready = true
                        waiting.toList().forEach { it() }
                        waiting.clear()
                    }
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            }
        }
        e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    private fun startExtensions() {
        if (extensions != null) return
        extensions = FlutterEngine(app, null, false).also {
            it.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(), "package:hon/platform/extension_home.dart", "extensionHome"))
        }
    }

    fun withoutWindow(e: FlutterEngine) {
        LoginWeb.register(e, app)
        HiddenWeb.register(e, app)
    }

    /** Runs [then] once Dart is ready, starting Hon first if it isn't running. */
    fun whenReady(context: Context, then: () -> Unit) {
        get(context)
        if (ready) then() else waiting.add(then)
    }

    /** Asks Dart to check for new chapters; [done] gets what the notice should say, or null. */
    fun check(context: Context, done: (Map<*, *>?) -> Unit) = whenReady(context) {
        channel.invokeMethod("check", null, object : MethodChannel.Result {
            override fun success(result: Any?) = done(result as? Map<*, *>)
            override fun error(code: String, message: String?, details: Any?) = done(null)
            override fun notImplemented() = done(null)
        })
    }

    fun stopCheck() {
        if (ready) channel.invokeMethod("stopCheck", null)
    }

    /** Android ended the job that keeps downloads going, or started it (again). */
    fun downloads(running: Boolean) {
        if (ready) channel.invokeMethod(if (running) "started" else "ended", null)
    }

    /** Opens a section of Hon (a notice's tap). */
    fun open(context: Context, section: String) = whenReady(context) { channel.invokeMethod("open", section) }
}
