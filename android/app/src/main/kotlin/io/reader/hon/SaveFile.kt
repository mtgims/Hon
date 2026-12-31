package io.reader.hon

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Exports (lib/platform/save_file.dart): Android's document picker lets the user choose the
 * folder and name, so nothing lands in the library or in Hon's own folder under Android/data,
 * which Files can't open and which goes with Hon when it's uninstalled.
 */
class SaveFile(private val activity: Activity, private val pickFiles: PickFiles) {
    private var waiting: MethodChannel.Result? = null
    private var bytes: ByteArray? = null
    private val shareFile = ShareFile(activity)

    fun register(messenger: BinaryMessenger) {
        pickFiles.register(messenger)
        shareFile.clear()
        MethodChannel(messenger, "hon/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "save" -> {}
                "share" -> return@setMethodCallHandler shareFile.share(call, result)
                "pick" -> return@setMethodCallHandler pickFiles.pick(call, result)
                "stopPick" -> {
                    pickFiles.stopPick()
                    return@setMethodCallHandler result.success(null)
                }
                else -> return@setMethodCallHandler result.notImplemented()
            }
            // One picker at a time: an earlier one still open counts as cancelled.
            waiting?.success(null)
            waiting = result
            bytes = call.argument<ByteArray>("bytes")
            val pick = Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(call.argument<String>("mime") ?: "application/octet-stream")
                .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
            try {
                activity.startActivityForResult(pick, REQUEST)
            } catch (e: Exception) {
                finish { it.error("unavailable", e.message, null) }
            }
        }
    }

    /** True when this was the picker's answer. */
    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val uri = data?.data
        val out = bytes
        if (resultCode != Activity.RESULT_OK || uri == null || out == null) {
            finish { it.success(null) }
            return true
        }
        Thread {
            val answer = runCatching {
                activity.contentResolver.openOutputStream(uri, "w")!!.use { it.write(out) }
                shown(uri)
            }
            activity.runOnUiThread {
                finish { r -> answer.fold({ r.success(it) }, { r.error("failed", it.message, null) }) }
            }
        }.start()
        return true
    }

    private fun finish(answer: (MethodChannel.Result) -> Unit) {
        val r = waiting ?: return
        waiting = null
        bytes = null
        answer(r)
    }

    /** "Download/hon_settings.json" for a file on the phone's storage; else the file's name. */
    private fun shown(uri: Uri): String {
        val name = activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: uri.lastPathSegment ?: ""
        if (!DocumentsContract.isDocumentUri(activity, uri)) return name
        val id = DocumentsContract.getDocumentId(uri)
        return when (uri.authority) {
            // "primary:Download/hon_settings.json"
            "com.android.externalstorage.documents" -> id.substringAfter(':', "").ifEmpty { name }
            // The Downloads root: "raw:/storage/emulated/0/Download/…" for a path, else an id like "msf:42"
            // for a file straight in Download.
            "com.android.providers.downloads.documents" ->
                if (id.startsWith("raw:")) id.removePrefix("raw:").substringAfter("/storage/emulated/0/") else "Download/$name"
            else -> name
        }
    }

    companion object {
        private const val REQUEST = 7301
    }
}
