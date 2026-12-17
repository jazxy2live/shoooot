package com.shoooot.app

import android.content.ContentResolver
import android.content.ContentUris
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.provider.MediaStore.Images.Media

/** Calls `onScreenshot` for each screenshot taken after `start`. */
class ScreenshotWatcher(
    private val resolver: ContentResolver,
    private val handler: Handler,
    private val onScreenshot: (Uri) -> Unit,
) : ContentObserver(handler) {
    private var since = 0L
    private val seen = mutableSetOf<Long>()

    fun start() {
        since = System.currentTimeMillis() / 1000
        // Anything from this very second is from before.
        handler.post { find().forEach { seen += it } }
        resolver.registerContentObserver(Media.EXTERNAL_CONTENT_URI, true, this)
    }

    fun stop() = resolver.unregisterContentObserver(this)

    override fun onChange(selfChange: Boolean) {
        for (id in find()) if (seen.add(id)) onScreenshot(ContentUris.withAppendedId(Media.EXTERNAL_CONTENT_URI, id))
    }

    /** Files still being written don't show up here until they're finished. */
    private fun find(): List<Long> {
        // Every maker has its own place for them, but they all call it Screenshots. Going by the folder
        // and not the name keeps a screenshot sent from the Mac from bouncing straight back.
        val where = "${Media.DATE_ADDED} >= ? AND ${Media.RELATIVE_PATH} LIKE '%screenshot%'"
        return resolver.query(Media.EXTERNAL_CONTENT_URI, arrayOf(Media._ID), where, arrayOf(since.toString()), "${Media._ID} ASC")
            ?.use { rows -> buildList { while (rows.moveToNext()) add(rows.getLong(0)) } }
            .orEmpty()
    }
}
