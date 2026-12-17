package com.shoooot.app

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** Turns "Always on" on and off from the pull-down panel. */
class AlwaysOnTile : TileService() {
    override fun onStartListening() = draw()

    override fun onClick() {
        // The first time needs permissions, which only the app itself can ask for.
        if (Pairing.load(this) == null || !AlwaysOn.canSeeScreenshots(this)) return openApp()
        val alwaysOn = AlwaysOn(this)
        alwaysOn.isOn = !alwaysOn.isOn
        if (!LinkService.sync(this)) openApp()
        draw()
    }

    private fun draw() {
        val tile = qsTile ?: return
        tile.state = if (AlwaysOn(this).isOn) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.updateTile()
    }

    @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 2, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        fun refresh(context: Context) = requestListeningState(context, ComponentName(context, AlwaysOnTile::class.java))
    }
}
