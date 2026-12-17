package com.shoooot.app

import android.content.Context

/** The bridge in `far/`, which reaches the computer from other networks. */
internal object Far {
    /** False on the few phones it isn't built for. They still have Wi-Fi. */
    private val isHere by lazy { runCatching { System.loadLibrary("shoooot_far") }.isSuccess }
    private var isPrepared = false

    /** Returns whether it can be used on this phone. */
    @Synchronized fun ready(context: Context): Boolean {
        if (!isHere) return false
        if (!isPrepared) prepare(context.applicationContext)
        isPrepared = true
        return true
    }

    @JvmStatic private external fun prepare(context: Context)

    /** Calls the computer and returns a handle, or 0 if it can't be reached. Takes up to `milliseconds`. */
    @JvmStatic external fun start(secret: ByteArray, milliseconds: Long): Long

    /** Why `start` last returned 0. */
    @JvmStatic external fun problem(): String

    /** The port on this phone that leads to the computer. */
    @JvmStatic external fun port(far: Long): Int
    @JvmStatic external fun isDirect(far: Long): Boolean

    /** The handle is no use afterwards. */
    @JvmStatic external fun stop(far: Long)
}
