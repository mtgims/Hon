package io.reader.hon

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** A class of its own, so its address can't clash with a plugin's. */
class ShareProvider : FileProvider()

/**
 * Sends a file to another app through Android's share sheet (lib/platform/save_file.dart). The
 * other app reads it from the cache through a FileProvider that reaches only [DIR], for as long as
 * it likes, so the copies go when Hon's process next starts, not its window.
 */
class ShareFile(private val activity: Activity) {
    private val dir = File(activity.cacheDir, DIR)

    fun share(call: MethodCall, result: MethodChannel.Result) {
        val name = File(call.argument<String>("name") ?: "page").name
        val bytes = call.argument<ByteArray>("bytes") ?: return result.error("failed", "Nothing to share", null)
        val mime = call.argument<String>("mime") ?: "application/octet-stream"
        Thread {
            val answer = runCatching {
                // Each in a folder of its own: an app may still be reading one of the same name.
                val file = File(dir, "${System.nanoTime()}/$name")
                file.parentFile!!.mkdirs()
                file.writeBytes(bytes)
                FileProvider.getUriForFile(activity, "${activity.packageName}.share", file)
            }
            activity.runOnUiThread {
                answer.mapCatching { uri ->
                    val send = Intent(Intent.ACTION_SEND)
                        .setType(mime)
                        .putExtra(Intent.EXTRA_STREAM, uri)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    // What the sheet itself reads its preview from.
                    send.clipData = ClipData.newRawUri(name, uri)
                    activity.startActivity(Intent.createChooser(send, null))
                }.fold({ result.success(null) }, { result.error("failed", it.message, null) })
            }
        }.start()
    }

    companion object {
        private const val DIR = "share"

        fun clear(context: Context) {
            val dir = File(context.cacheDir, DIR)
            Thread { dir.deleteRecursively() }.start()
        }
    }
}
