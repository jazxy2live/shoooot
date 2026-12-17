package com.shoooot.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import android.util.Size
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.io.IOException

/** Puts what the Mac sent where you'd look for it: the gallery, Downloads, or the clipboard. */
class Arrivals(private val context: Context) {
    /** Returns false if it couldn't be kept. */
    fun take(id: String, meta: JSONObject, file: ByteArray?): Boolean = try {
        val text = meta.optString("text")
        when (meta.getString("kind")) {
            "link" -> {
                copy(text)
                tell(id, context.getString(R.string.arrived_link), text, Intent(Intent.ACTION_VIEW, Uri.parse(text)))
            }
            "text" -> {
                copy(text)
                tell(id, context.getString(R.string.arrived_text), text, null)
            }
            else -> save(id, meta, file ?: ByteArray(0))
        }
        true
    } catch (e: IOException) {
        Log.w("Shoooot", "Couldn't keep what the Mac sent", e)
        false
    }

    /** Android lets any app write the clipboard, though only the one in front can read it. */
    private fun copy(text: String) =
        context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("From your computer", text))

    private fun save(id: String, meta: JSONObject, file: ByteArray) {
        val isImage = meta.getString("kind") == "image"
        val name = meta.getString("name").substringAfterLast('/').ifBlank { "File" }
        val mime = meta.getString("mime")
        val (collection, parent) =
            if (isImage) MediaStore.Images.Media.EXTERNAL_CONTENT_URI to Environment.DIRECTORY_PICTURES
            else MediaStore.Downloads.EXTERNAL_CONTENT_URI to Environment.DIRECTORY_DOWNLOADS
        val resolver = context.contentResolver
        val entry = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, "$parent/$FOLDER/")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = try {
            resolver.insert(collection, entry)
        } catch (e: IllegalArgumentException) {
            // A picture format the gallery won't take.
            throw IOException(e)
        } ?: throw IOException("No place for $name")
        try {
            (resolver.openOutputStream(uri) ?: throw IOException("Can't write $name")).use { it.write(file) }
        } catch (e: IOException) {
            resolver.delete(uri, null, null)
            throw e
        }
        resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)

        val open = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val picture = if (isImage) runCatching { resolver.loadThumbnail(uri, Size(1024, 1024), null) }.getOrNull() else null
        tell(id, name, context.getString(if (isImage) R.string.arrived_image else R.string.arrived_file), open, picture)
    }

    private fun tell(id: String, title: String, body: String, open: Intent?, picture: Bitmap? = null) {
        val notices = context.getSystemService(NotificationManager::class.java)
        notices.createNotificationChannel(
            NotificationChannel("arrivals", context.getString(R.string.channel_arrivals), NotificationManager.IMPORTANCE_HIGH)
        )
        val notice = NotificationCompat.Builder(context, "arrivals")
            .setSmallIcon(R.drawable.ic_notice)
            .setColor(context.getColor(R.color.signal))
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setTimeoutAfter(24 * 60 * 60 * 1000L)
            .setStyle(
                if (picture != null) NotificationCompat.BigPictureStyle().bigPicture(picture).bigLargeIcon(null as Bitmap?)
                else NotificationCompat.BigTextStyle().bigText(body)
            )
        if (picture != null) notice.setLargeIcon(picture)
        if (open != null) {
            notice.setContentIntent(
                PendingIntent.getActivity(
                    context, id.hashCode(), open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
            )
        }
        // Does nothing if notifications aren't allowed. The thing itself has still arrived.
        notices.notify(id.hashCode(), notice.build())
    }

    companion object {
        const val FOLDER = "Shoooot"
    }
}
