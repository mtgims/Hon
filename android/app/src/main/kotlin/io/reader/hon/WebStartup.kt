package io.reader.hon

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewOutcomeReceiver
import androidx.webkit.WebViewStartUpConfig
import androidx.webkit.WebViewStartUpResult
import androidx.webkit.WebViewStartupException
import java.util.concurrent.Executors

// WebView's first start in the process loads and starts Chromium. On Android the UI thread is
// Flutter's too, so doing that there froze Hon wherever the first web page of a run was needed (a
// hidden page, a browser check, sign-in). Everything here that makes a WebView or touches its
// cookies waits for it to have started instead, with the work that can run elsewhere off the UI
// thread. Call from the UI thread.
object WebStartup {
    private var started = false
    private var waiting: MutableList<() -> Unit>? = null

    @androidx.annotation.OptIn(markerClass = [WebViewCompat.ExperimentalAsyncStartUp::class])
    fun then(context: Context, f: () -> Unit) {
        if (started) return f()
        waiting?.let { it += f; return }
        waiting = mutableListOf(f)
        val background = Executors.newSingleThreadExecutor()
        val main = Handler(Looper.getMainLooper())
        fun done() = main.post {
            background.shutdown()
            started = true
            val run = waiting.orEmpty()
            waiting = null
            run.forEach { it() }
        }
        // Run anyway when it fails: the WebView then fails as it would have, and says why.
        WebViewCompat.startUpWebView(context.applicationContext, WebViewStartUpConfig.Builder(background).build(),
            object : WebViewOutcomeReceiver<WebViewStartUpResult, WebViewStartupException> {
                override fun onResult(r: WebViewStartUpResult) {
                    Log.i("flutter", "HONWEB started ui=${r.totalTimeInUiThreadMillis} uiMax=${r.maxTimePerTaskInUiThreadMillis}")
                    done()
                }

                override fun onError(e: WebViewStartupException) {
                    Log.w("flutter", "HONWEB start failed: $e")
                    done()
                }
            })
    }
}
