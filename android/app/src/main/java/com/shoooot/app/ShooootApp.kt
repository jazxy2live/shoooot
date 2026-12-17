package com.shoooot.app

import android.app.Application
import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import kotlin.concurrent.thread

class ShooootApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Pairing.adoptSeed(this)
        Pairing.load(this)?.let { offerInShareSheet(this, it) }
        thread { Pairing.introduceIfNew(this) }
    }

    companion object {
        /** Puts the Mac in the share sheet's top row. */
        fun offerInShareSheet(context: Context, pairing: Pairing) {
            val shortcut = ShortcutInfoCompat.Builder(context, "mac")
                .setShortLabel(context.getString(R.string.shoot_it))
                .setLongLabel("${context.getString(R.string.shoot_it)}: ${pairing.macName}")
                .setIcon(IconCompat.createWithResource(context, R.mipmap.ic_launcher))
                .setCategories(setOf("com.shoooot.app.MAC"))
                .setIntent(Intent(context, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
                .setLongLived(true)
                .setRank(0)
                .build()
            ShortcutManagerCompat.pushDynamicShortcut(context, shortcut)
        }
    }
}
