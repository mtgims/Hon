package io.reader.hon

import android.content.Context
import android.os.Bundle
import java.io.File

// Strings between Hon and WebService's process. Binder refuses a transaction over 1 MB, a limit
// every message in flight shares, and a String crosses it as UTF-16: a page's HTML or what a
// script returns can be bigger. Those go through a file in the cache, deleted by whoever reads it.
object Handover {
    private const val INLINE = 64 * 1024

    private fun dir(context: Context) = File(context.cacheDir, "web-handover").apply { mkdirs() }

    fun put(context: Context, b: Bundle, key: String, value: String?) {
        if (value == null || value.length <= INLINE) return b.putString(key, value)
        val f = File.createTempFile("page", ".txt", dir(context))
        f.writeText(value)
        b.putString("$key.file", f.path)
    }

    fun take(b: Bundle, key: String): String? {
        val path = b.getString("$key.file") ?: return b.getString(key)
        val f = File(path)
        return try {
            f.readText()
        } finally {
            f.delete()
        }
    }

    // Left by a process that ended between writing one and its reader taking it.
    fun clear(context: Context) {
        dir(context).listFiles()?.forEach { it.delete() }
    }
}
