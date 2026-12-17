package com.shoooot.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build

/**
 * Off, this app only does something while it's open or being shared to. On, it keeps running: each
 * screenshot goes to the Mac by itself, and things from the Mac come in at any time.
 */
class AlwaysOn(context: Context) {
    private val preferences = context.getSharedPreferences("always_on", Context.MODE_PRIVATE)

    var isOn: Boolean
        get() = preferences.getBoolean("on", false)
        set(value) = preferences.edit().putBoolean("on", value).apply()

    companion object {
        val photoPermission =
            if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE

        /** False if only some photos were allowed: a new screenshot is never among those. */
        fun canSeeScreenshots(context: Context) =
            context.checkSelfPermission(photoPermission) == PackageManager.PERMISSION_GRANTED
    }
}
