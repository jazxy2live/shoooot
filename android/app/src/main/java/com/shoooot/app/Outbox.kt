package com.shoooot.app

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URLConnection
import java.nio.ByteBuffer
import java.util.Base64
import java.util.UUID

/**
 * Things on their way to the Mac, sealed and kept on disk until they arrive. Apps only lend us a
 * shared file for a moment, so it has to be copied before the share sheet closes.
 */
class Outbox(private val context: Context) {
    class TooBig : Exception()

    class Entry(val id: String, private val folder: File) {
        val offer get() = JSONObject(File(folder, OFFER).readText())
        val blob get() = File(folder, BLOB).takeIf(File::exists)
        /**
         * The offer with a small preview of the picture, if it is one. Over the relay that lets the
         * Mac print something at once, while the original is still on its way.
         */
        fun offerWithPreview(key: PairKey): JSONObject {
            val offer = offer
            val meta = JSONObject(String(key.open(Base64.getDecoder().decode(offer.getString("meta")), "meta", id)))
            val blob = blob
            if (meta.getString("kind") != "image" || blob == null || blob.length() < 60_000) return offer
            val preview = preview(key.open(blob.readBytes(), "blob", id)) ?: return offer
            return offer.put("thumb", Base64.getEncoder().encodeToString(key.seal(preview, "thumb", id)))
        }

        private fun preview(image: ByteArray): ByteArray? = try {
            val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(image))) { decoder, info, _ ->
                val scale = minOf(1f, 480f / maxOf(info.size.width, info.size.height))
                decoder.setTargetSize(
                    (info.size.width * scale).toInt().coerceAtLeast(1), (info.size.height * scale).toInt().coerceAtLeast(1)
                )
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, 72, it) }.toByteArray()
                .takeIf { it.size < 120_000 }
        } catch (e: IOException) {
            // Not a format this phone can draw. The Mac makes its own preview once the file is there.
            null
        }

        val isStale get() = System.currentTimeMillis() - folder.lastModified() > LIFETIME
        fun delete() = folder.deleteRecursively()
    }

    private val root = File(context.filesDir, "outbox")

    /** Oldest first, in the order they were picked. */
    fun entries(): List<Entry> = root.listFiles { file -> File(file, OFFER).exists() }.orEmpty()
        .sortedBy { it.name }
        .map { Entry(it.name.substringAfter('-'), it) }

    fun addText(key: PairKey, text: String) {
        val bytes = text.toByteArray()
        // Long text travels better as a file.
        if (bytes.size > MAX_INLINE_TEXT) return add(key, "file", "Text.txt", "text/plain", bytes)
        if (isLink(text)) add(key, "link", "", "text/plain", null, text.trim()) else add(key, "text", "", "text/plain", null, text)
    }

    fun addFile(key: PairKey, uri: Uri) {
        val resolver = context.contentResolver
        // Not every app says what it's handing over.
        val mime = resolver.getType(uri) ?: URLConnection.guessContentTypeFromName(nameOf(resolver, uri, "")) ?: "application/octet-stream"
        val bytes = resolver.openInputStream(uri)?.use { it.readNBytesCompat(MAX_FILE + 1) }
            ?: throw java.io.FileNotFoundException(uri.toString())
        if (bytes.size > MAX_FILE) throw TooBig()
        add(key, if (mime.startsWith("image/")) "image" else "file", nameOf(resolver, uri, mime), mime, bytes)
    }

    private fun add(key: PairKey, kind: String, name: String, mime: String, bytes: ByteArray?, text: String? = null) {
        val id = UUID.randomUUID().toString().replace("-", "")
        val now = System.currentTimeMillis()
        val meta = JSONObject()
            .put("kind", kind).put("name", name).put("mime", mime)
            .put("size", bytes?.size ?: text.orEmpty().length)
            .put("from", phoneName(context)).put("sentAt", now)
        if (text != null) meta.put("text", text)
        val blob = bytes?.let { key.seal(it, "blob", id) }
        val offer = JSONObject()
            .put("id", id)
            .put("meta", Base64.getEncoder().encodeToString(key.seal(meta.toString().toByteArray(), "meta", id)))
            .put("size", blob?.size ?: 0)

        // The offer goes in last: an entry without one is unfinished, and ignored.
        val folder = File(root, "%015d%04d-%s".format(now, counter.getAndIncrement() % 10_000, id)).apply { mkdirs() }
        if (blob != null) File(folder, BLOB).writeBytes(blob)
        File(folder, OFFER + ".part").apply { writeText(offer.toString()) }.renameTo(File(folder, OFFER))
    }

    private fun nameOf(resolver: ContentResolver, uri: Uri, mime: String): String {
        val name = runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/') ?: "File"
        if ('.' in name) return name
        return MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)?.let { "$name.$it" } ?: name
    }

    companion object {
        const val MAX_FILE = 10 * 1024 * 1024
        private const val MAX_INLINE_TEXT = 256 * 1024
        private const val LIFETIME = 24 * 60 * 60 * 1000L
        private const val OFFER = "offer.json"
        private const val BLOB = "blob"
        private val counter = java.util.concurrent.atomic.AtomicInteger()

        fun isLink(text: String) =
            text.trim().let { it.startsWith("https://") || it.startsWith("http://") } && text.trim().none(Char::isWhitespace)

        /** What the owner calls it. The model is often just a part number. */
        fun phoneName(context: Context): String =
            Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.ifBlank { null }
                ?: Build.MODEL ?: "Android phone"
    }
}

/** InputStream.readNBytes, which Android only has from version 13. */
private fun java.io.InputStream.readNBytesCompat(limit: Int): ByteArray {
    val out = java.io.ByteArrayOutputStream(maxOf(available(), 64 * 1024).coerceAtMost(limit))
    val buffer = ByteArray(64 * 1024)
    while (out.size() < limit) {
        val count = read(buffer, 0, minOf(buffer.size, limit - out.size()))
        if (count < 0) break
        out.write(buffer, 0, count)
    }
    return out.toByteArray()
}
