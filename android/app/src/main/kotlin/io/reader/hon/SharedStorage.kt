package io.reader.hon

import android.Manifest.permission.READ_EXTERNAL_STORAGE
import android.Manifest.permission.WRITE_EXTERNAL_STORAGE
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * A library folder outside the app (lib/platform/shared_storage.dart). Pages are read and written
 * by path, so it takes Android's "All files access"; the folder picker only says which folder,
 * since what it grants works through documents, one slow call per file.
 */
class SharedStorage(private val activity: Activity) {
    private var allowing: MethodChannel.Result? = null
    private var picking: MethodChannel.Result? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "hon/storage").setMethodCallHandler { call, result ->
            when (call.method) {
                "home" -> result.success(home().path)
                "allowed" -> result.success(allowed())
                "allow" -> allow(result)
                "pick" -> pick(result)
                "dateFolders" -> {
                    val dates = call.arguments as Map<*, *>
                    Thread {
                        // Some cards refuse dates: those folders are listed as new.
                        for ((path, at) in dates) File(path as String).setLastModified((at as Number).toLong())
                        activity.runOnUiThread { result.success(null) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    /** "Hon" beside Download; Hon Test's has its own name, so it never shares Hon's. */
    private fun home() = File(
        Environment.getExternalStorageDirectory(),
        activity.applicationInfo.loadLabel(activity.packageManager).toString(),
    )

    private fun allowed() =
        if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            activity.checkSelfPermission(WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }

    private fun allow(result: MethodChannel.Result) {
        if (allowed()) return result.success(true)
        allowing?.success(false)
        allowing = result
        if (Build.VERSION.SDK_INT < 30) {
            return activity.requestPermissions(arrayOf(WRITE_EXTERNAL_STORAGE, READ_EXTERNAL_STORAGE), ALLOW)
        }
        try {
            val own = Uri.parse("package:${activity.packageName}")
            activity.startActivityForResult(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, own), ALLOW)
        } catch (_: Exception) {
            // Some phones only have the list of all apps.
            try {
                activity.startActivityForResult(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION), ALLOW)
            } catch (_: Exception) {
                answerAllow()
            }
        }
    }

    private fun answerAllow() {
        allowing?.success(allowed())
        allowing = null
    }

    private fun pick(result: MethodChannel.Result) {
        picking?.success(null)
        picking = result
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).putExtra(Intent.EXTRA_LOCAL_ONLY, true), PICK)
        } catch (e: Exception) {
            picking = null
            result.error("unusable", e.message, null)
        }
    }

    /** True when this was an answer to one of these screens. */
    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == ALLOW) {
            // That screen has no result: what counts is what's allowed now.
            answerAllow()
            return true
        }
        if (requestCode != PICK) return false
        val result = picking
        picking = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
        } else {
            val path = runCatching { pathOf(uri) }.getOrNull()
            if (path == null) result?.error("unusable", uri.authority, null) else result?.success(path)
        }
        return true
    }

    fun onPermissions(requestCode: Int): Boolean {
        if (requestCode != ALLOW) return false
        answerAllow()
        return true
    }

    /** Where a picked folder is on the device's storage; null when it's elsewhere, as a cloud drive's is. */
    fun placeOf(uri: Uri): String? = runCatching { pathOf(uri) }.getOrNull()

    /** A picked document on the device's storage, if Hon may read it where it is. */
    fun readable(uri: Uri, folder: Boolean): File? {
        if (!allowed()) return null
        val file = runCatching { pathOf(uri, folder) }.getOrNull()?.let(::File) ?: return null
        return file.takeIf { it.canRead() && it.isDirectory == folder }
    }

    /** The path of a picked document: "primary:Manga", "1A2B-3C4D:Manga" on a card. */
    private fun pathOf(uri: Uri, folder: Boolean = true): String? {
        val id = if (folder) DocumentsContract.getTreeDocumentId(uri) else DocumentsContract.getDocumentId(uri)
        if (uri.authority == "com.android.providers.downloads.documents") return id.removePrefix("raw:").takeIf { it.startsWith("/") }
        if (uri.authority != "com.android.externalstorage.documents") return null
        val below = id.substringAfter(':', "")
        val root = when (val volume = id.substringBefore(':')) {
            "primary" -> Environment.getExternalStorageDirectory()
            "home" -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            else -> card(volume)
        }
        return if (below.isEmpty()) root.path else File(root, below).path
    }

    private fun card(uuid: String): File {
        if (Build.VERSION.SDK_INT >= 30) {
            val volumes = activity.getSystemService(StorageManager::class.java).storageVolumes
            volumes.firstOrNull { it.uuid.equals(uuid, ignoreCase = true) }?.directory?.let { return it }
        }
        return File("/storage", uuid)
    }

    companion object {
        private const val ALLOW = 7311
        private const val PICK = 7312
    }
}
