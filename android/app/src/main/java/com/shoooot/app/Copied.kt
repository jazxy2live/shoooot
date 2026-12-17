package com.shoooot.app

import android.app.PendingIntent
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Shoots whatever was copied last. Works with every app, since they all have a Copy button, while
 * few show "Shoot it" in their own menus. Invisible, and not open to other apps.
 */
class CopiedActivity : ShareActivity() {
    private var isDone = false

    override fun begin(pairing: Pairing) {
        // Android only shows the clipboard to the app in front, which this isn't until it has focus.
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        val pairing = Pairing.load(this)
        if (!hasFocus || isDone || pairing == null) return
        isDone = true

        val clip = getSystemService(ClipboardManager::class.java).primaryClip
        val items = (0 until (clip?.itemCount ?: 0)).map { clip!!.getItemAt(it) }
        val files: List<Uri> = items.mapNotNull { it.uri }.filter(::isShareable)
        val text = items.mapNotNull { it.text?.toString() }.joinToString("\n")
        take(pairing, files, text.takeIf(String::isNotBlank), ifNothing = R.string.copy_first)
    }
}

/** "Shoot copied" in the pull-down panel. */
class CopiedTile : TileService() {
    override fun onTileAdded() = remember(this, true)
    override fun onTileRemoved() = remember(this, false)

    override fun onStartListening() {
        // Android only listens to tiles that are in the panel, however they got there.
        remember(this, true)
        qsTile?.apply {
            // A button, not a switch: never shown as on.
            state = Tile.STATE_INACTIVE
            subtitle = getString(R.string.tile_copied_hint)
        }?.updateTile()
    }

    override fun onClick() = unlockAndRun {
        val intent = Intent(this, CopiedActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 3, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        private fun preferences(context: Context) = context.getSharedPreferences("tile", Context.MODE_PRIVATE)
        fun remember(context: Context, isAdded: Boolean) = preferences(context).edit().putBoolean("added", isAdded).apply()
        fun isAdded(context: Context) = preferences(context).getBoolean("added", false)
    }
}
