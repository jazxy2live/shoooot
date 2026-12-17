package com.shoooot.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.runBlocking
import kotlin.concurrent.thread

/**
 * Runs while "Always on" is: watches for screenshots, and stays on the line with the Mac so that
 * things can come the other way. Android requires it to show a notification while it does.
 */
class LinkService : Service() {
    private val worker = HandlerThread("shoooot").apply { start() }
    private val handler by lazy { Handler(worker.looper) }
    private var watcher: ScreenshotWatcher? = null
    private var listener: Listener? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val alwaysOn = AlwaysOn(this)
        if (intent?.action == TURN_OFF) {
            alwaysOn.isOn = false
            AlwaysOnTile.refresh(this)
        }
        val pairing = Pairing.load(this)
        showNotice()
        if (pairing == null || !alwaysOn.isOn) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        if (watcher == null && AlwaysOn.canSeeScreenshots(this)) {
            watcher = ScreenshotWatcher(contentResolver, handler, ::shoot).also { it.start() }
        }
        if (listener?.pairing?.link != pairing.link) {
            listener?.stop()
            listener = Listener(this, pairing, onChange = ::refreshNotice).also { it.start() }
        }
        showNotice()
        return START_STICKY
    }

    override fun onDestroy() {
        watcher?.stop()
        listener?.stop()
        worker.quitSafely()
    }

    private fun shoot(uri: Uri) {
        val pairing = Pairing.load(this) ?: return
        try {
            Outbox(this).addFile(pairing.key, uri)
        } catch (e: Exception) {
            Log.w("Shoooot", "Couldn't read a screenshot", e)
            return
        }
        // Straight away, without waiting for Android to schedule it. If that fails, it keeps trying.
        thread { if (!runBlocking { Sender.sendAll(applicationContext) }) SendWorker.start(this) }
    }

    /** Keeps the notice up to date, unless it was swiped away. Then it stays away. */
    private fun refreshNotice() {
        if (getSystemService(NotificationManager::class.java).activeNotifications.any { it.id == 1 }) showNotice()
    }

    private fun showNotice() {
        val mac = Pairing.load(this)?.macName.orEmpty()
        val title = getString(if (listener?.isConnected == true) R.string.notice_connected else R.string.notice_waiting, mac)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("link", getString(R.string.channel_link), NotificationManager.IMPORTANCE_LOW).apply {
                setShowBadge(false)
            }
        )
        val immutable = PendingIntent.FLAG_IMMUTABLE
        val notice: Notification = NotificationCompat.Builder(this, "link")
            .setSmallIcon(R.drawable.ic_notice)
            .setColor(getColor(R.color.signal))
            .setContentTitle(title)
            .setContentText(if (watcher != null) getString(R.string.notice_screenshots_too) else null)
            .setOngoing(true)
            .setShowWhen(false)
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), immutable))
            .addAction(0, getString(R.string.turn_off), PendingIntent.getService(this, 1, Intent(this, LinkService::class.java).setAction(TURN_OFF), immutable))
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        else startForeground(1, notice)
    }

    companion object {
        private const val TURN_OFF = "com.shoooot.app.TURN_OFF"

        /** Starts, updates or ends the service to match the switch. Returns false if Android won't allow it now. */
        fun sync(context: Context): Boolean {
            val intent = Intent(context, LinkService::class.java)
            if (!AlwaysOn(context).isOn) {
                context.stopService(intent)
                return true
            }
            return try {
                context.startForegroundService(intent)
                true
            } catch (e: IllegalStateException) {
                // Android 12 and later only allow this at certain moments.
                Log.w("Shoooot", "Can't start in the background", e)
                false
            }
        }
    }
}

/** Picks up again after a restart or an update. */
class WakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) LinkService.sync(context)
    }
}
