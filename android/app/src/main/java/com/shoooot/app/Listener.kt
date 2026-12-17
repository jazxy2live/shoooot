package com.shoooot.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.io.IOException
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Stays on the line with the Mac and takes what it sends, from `start` until `stop`. `onChange` and
 * `onArrival` are called on a thread of its own.
 */
class Listener(
    private val context: Context,
    val pairing: Pairing,
    private val onChange: () -> Unit,
    private val onArrival: () -> Unit = {},
) {
    private val lan = LanLink(context, pairing)
    @Volatile private var link: Link = lan
    private val arrivals = Arrivals(context)
    private val nudge = Semaphore(0)
    @Volatile private var isStopped = false
    @Volatile var isConnected = false
        private set

    /** Reasons to think the Mac might be reachable now. */
    private val networks = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            // Wi-Fi may lead straight to the computer, which beats going the long way round.
            if (link is FarLink) link.hangUp()
            tryNow()
        }
    }
    private val internet = object : ConnectivityManager.NetworkCallback() {
        private var last: Network? = null

        override fun onAvailable(network: Network) {
            if (link is FarLink && network != last) link.hangUp()
            last = network
            tryNow()
        }
    }
    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                // Staying on the line over the internet all day would cost battery.
                if (link is FarLink) link.hangUp()
                return
            }
            // While the phone slept the Mac may have given up without us hearing about it.
            if (isConnected && SystemClock.elapsedRealtime() - link.lastHeard > 60_000) link.hangUp()
            tryNow()
        }
    }

    private fun tryNow() {
        if (!isConnected && nudge.availablePermits() == 0) nudge.release()
    }

    fun start() {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        manager.registerDefaultNetworkCallback(internet)
        manager.registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(),
            networks,
        )
        context.registerReceiver(screen, IntentFilter(Intent.ACTION_SCREEN_ON).apply { addAction(Intent.ACTION_SCREEN_OFF) })
        thread(name = "shoooot-line") { run() }
    }

    fun stop() {
        isStopped = true
        context.getSystemService(ConnectivityManager::class.java).run {
            unregisterNetworkCallback(networks)
            unregisterNetworkCallback(internet)
        }
        context.unregisterReceiver(screen)
        nudge.release()
        link.hangUp()
    }

    private var misses = 0

    private fun run() {
        while (!isStopped) {
            try {
                if (lan.find(2000)) {
                    listen(lan)
                } else if (!isStopped && isInUse) {
                    FarLink.open(context, pairing, 15_000)?.use(::listen)
                }
            } catch (e: IOException) {
                Log.i("Shoooot", "Off the line: ${e.message}")
            } finally {
                link = lan
            }
            if (isConnected) changed(false)
            misses++
            // Nobody sends anything to a phone in a pocket, so with the screen off it can wait for
            // the screen or the network to change. That spares the battery.
            val pause = if (isInUse) minOf(30L, 1L shl minOf(misses, 5)) else 15 * 60L
            if (!isStopped) nudge.tryAcquire(pause, TimeUnit.SECONDS)
        }
    }

    private val isInUse get() = context.getSystemService(PowerManager::class.java).isInteractive

    private fun listen(link: Link) {
        this.link = link
        if (isStopped) return
        link.listen(Outbox.phoneName(context), onOpen = {
            misses = 0
            changed(true)
            // Stopped while it was still dialling.
            if (isStopped) link.hangUp()
        }) { id, meta, file -> arrivals.take(id, meta, file).also { if (it) onArrival() } }
    }

    private fun changed(isConnected: Boolean) {
        this.isConnected = isConnected
        if (!isStopped) onChange()
    }
}
