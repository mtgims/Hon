package io.reader.hon

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The user's own comics (lib/platform/pick_files.dart). Android's document picker gives documents,
 * not paths: what's on the device is read where it is once Hon may use all files, and of the rest
 * what Hon can use is copied into its cache, a piece at a time. Also any one file ("one"), of at
 * most "max" bytes. A file is read to its end: the size a provider gives can be wrong.
 */
class PickFiles(private val activity: Activity, private val storage: SharedStorage) {
    private var channel: MethodChannel? = null
    private var waiting: MethodChannel.Result? = null
    private var call: MethodCall? = null
    private var stop = AtomicBoolean(false)

    fun register(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "hon/files")
    }

    fun pick(asked: MethodCall, result: MethodChannel.Result) {
        // One picker at a time: an earlier one still open counts as cancelled.
        stop.set(true)
        waiting?.success(null)
        waiting = result
        call = asked
        val folder = asked.argument<Boolean>("folder") == true
        val pick =
            if (folder) Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
            // Any type: many .cbz files have none Android knows, and a narrower picker hides them.
            else Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, asked.argument<Boolean>("one") != true)
        try {
            activity.startActivityForResult(pick, REQUEST)
        } catch (e: Exception) {
            finish { it.error("unavailable", e.message, null) }
        }
    }

    fun stopPick() = stop.set(true)

    /** True when this was the picker's answer. */
    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val asked = call
        val clip = data?.clipData
        val uris = if (clip != null) (0 until clip.itemCount).map { clip.getItemAt(it).uri } else listOfNotNull(data?.data)
        if (resultCode != Activity.RESULT_OK || asked == null || uris.isEmpty()) {
            finish { it.success(null) }
            return true
        }
        val stopped = AtomicBoolean(false)
        stop = stopped
        val mine = waiting
        if (asked.argument<Boolean>("folder") == true) storage.placeOf(uris.first())?.let { channel?.invokeMethod("place", it) }
        channel?.invokeMethod("copied", 0)
        Thread {
            val answer = runCatching { Copy(asked, stopped).run(uris) }
            activity.runOnUiThread {
                if (waiting === mine) finish { r -> answer.fold({ r.success(it) }, { r.error(if (it is TooLarge) "tooLarge" else "failed", it.message, null) }) }
            }
        }.start()
        return true
    }

    private fun finish(answer: (MethodChannel.Result) -> Unit) {
        val r = waiting ?: return
        waiting = null
        call = null
        answer(r)
    }

    private class TooLarge : IOException()

    private inner class Copy(asked: MethodCall, private val stopped: AtomicBoolean) {
        private val folder = asked.argument<Boolean>("folder") == true
        private val to = File(asked.argument<String>("to")!!)
        private val one = asked.argument<Boolean>("one") == true
        private val max = asked.argument<Number>("max")?.toLong() ?: Long.MAX_VALUE
        private val take = asked.argument<List<String>>("take").orEmpty().toSet()
        private val names = asked.argument<List<String>>("names").orEmpty().toSet()
        private val report = asked.argument<List<String>>("report").orEmpty().toSet()
        private val paths = mutableListOf<String>()
        private val skipped = mutableListOf<String>()
        private var bytes = 0L
        private var told = 0L

        fun run(uris: List<Uri>): Map<String, List<String>> {
            for (uri in uris) {
                val here = storage.readable(uri, folder)
                if (here != null) {
                    paths += here.path
                } else if (folder) {
                    val id = DocumentsContract.getTreeDocumentId(uri)
                    val name = nameOf(DocumentsContract.buildDocumentUriUsingTree(uri, id)) ?: "Import"
                    val home = free(to, name)
                    tree(uri, id, home, 0)
                    paths += home.path
                } else {
                    val name = nameOf(uri) ?: uri.lastPathSegment ?: "file"
                    if (!wanted(name)) {
                        skipped += name
                        continue
                    }
                    val file = free(folderOf(uri)?.let { File(to, safe(it)) } ?: to, name)
                    copy(uri, file)
                    paths += file.path
                }
            }
            return mapOf("paths" to paths, "skipped" to skipped)
        }

        private fun ext(name: String) = name.substringAfterLast('.', "").lowercase()

        private fun wanted(name: String) = one || ext(name) in take || name.lowercase() in names

        private fun tree(root: Uri, id: String, home: File, depth: Int) {
            if (depth > 8) return
            if (!home.isDirectory && !home.mkdirs()) throw IOException("Can't write to ${home.path}")
            val children = mutableListOf<Triple<String, String, Boolean>>()
            val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
            activity.contentResolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(root, id), columns, null, null, null)?.use {
                while (it.moveToNext()) {
                    children += Triple(it.getString(0), it.getString(1) ?: continue, it.getString(2) == Document.MIME_TYPE_DIR)
                }
            } ?: throw IOException("Can't list ${home.name}")
            for ((child, name, isFolder) in children) {
                check()
                when {
                    isFolder -> if (!name.startsWith(".")) tree(root, child, free(home, name), depth + 1)
                    wanted(name) -> copy(DocumentsContract.buildDocumentUriUsingTree(root, child), free(home, name))
                    ext(name) in report -> skipped += name
                }
            }
        }

        private fun check() {
            if (stopped.get()) throw IOException("Stopped")
        }

        /** The folder a file was picked from, which may name its series: only the phone's own storage says. */
        private fun folderOf(uri: Uri): String? =
            if (uri.authority != "com.android.externalstorage.documents") null
            else DocumentsContract.getDocumentId(uri).substringAfter(':').substringBeforeLast('/', "").substringAfterLast('/').ifEmpty { null }

        /** The names come from other apps: one name, never a path. */
        private fun safe(name: String) =
            name.replace(Regex("[/\\\\\\u0000-\\u001f]"), "_").let { if (it == "." || it == "..") "_" else it }

        private fun free(dir: File, name: String): File {
            val safe = safe(name)
            var f = File(dir, safe)
            var n = 2
            while (f.exists()) {
                val dot = safe.lastIndexOf('.')
                f = File(dir, if (dot > 0) "${safe.substring(0, dot)} ($n)${safe.substring(dot)}" else "$safe ($n)")
                n++
            }
            return f
        }

        private fun copy(uri: Uri, file: File) {
            check()
            file.parentFile?.mkdirs()
            val input = activity.contentResolver.openInputStream(uri) ?: throw IOException("Can't open ${file.name}")
            input.use { from ->
                file.outputStream().use { out ->
                    val piece = ByteArray(1 shl 18)
                    while (true) {
                        check()
                        val n = from.read(piece)
                        if (n < 0) break
                        out.write(piece, 0, n)
                        bytes += n
                        if (bytes > max) throw TooLarge()
                        if (bytes - told >= 1 shl 20) {
                            told = bytes
                            val now = bytes
                            activity.runOnUiThread { if (!stopped.get()) channel?.invokeMethod("copied", now) }
                        }
                    }
                }
            }
        }

        private fun nameOf(uri: Uri): String? =
            activity.contentResolver.query(uri, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
    }

    companion object {
        private const val REQUEST = 7302
    }
}
