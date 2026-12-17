package com.shoooot.app

import android.content.Context
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.IOException

/**
 * Empties the outbox into the computer: straight there when they share a Wi-Fi or a hotspot, and over
 * the internet when they don't.
 */
object Sender {
    private val oneAtATime = Mutex()

    /** Why something is still waiting. */
    @Volatile var problem: String? = null
        private set

    /** Returns whether everything got there. Whatever didn't stays in the outbox. */
    suspend fun sendAll(context: Context): Boolean = withContext(Dispatchers.IO) {
        val pairing = Pairing.load(context) ?: return@withContext true
        oneAtATime.withLock {
            val entries = Outbox(context).entries()
            if (entries.isEmpty()) return@withLock true
            val relay = pairing.relay?.let { RelayLink(it, pairing.key) }
            val lan = LanLink(context, pairing).takeIf { it.find(1200) }
            // Opened once for everything, and only if it turns out to be needed.
            val far = lazy { FarLink.open(context, pairing, 20_000) }
            val lanes = Semaphore(3)
            entries.map { entry ->
                async {
                    if (entry.isStale) { entry.delete(); return@async true }
                    lanes.withPermit {
                        try {
                            deliver(entry, pairing.key, lan, far, relay)
                            entry.delete()
                            problem = null
                            true
                        } catch (e: IOException) {
                            Log.i("Shoooot", "Not sent yet: ${e.message}")
                            problem = e.message
                            false
                        }
                    }
                }
            }.awaitAll().all { it }.also { if (far.isInitialized()) far.value?.close() }
        }
    }

    private fun deliver(entry: Outbox.Entry, key: PairKey, lan: LanLink?, far: Lazy<FarLink?>, relay: RelayLink?) {
        if (lan != null) {
            try {
                return lan.send(entry.id, entry.offer, entry.blob)
            } catch (e: IOException) {
                Log.i("Shoooot", "Not over Wi-Fi: ${e.message}")
            }
        }
        far.value?.let { link ->
            try {
                link.send(entry.id, entry.offer, entry.blob)
                Log.i("Shoooot", "Sent over the internet, ${if (link.isDirect) "directly" else "through a relay"}")
                return
            } catch (e: IOException) {
                if (relay == null) throw e
            }
        }
        if (relay == null) throw IOException(FarLink.problem ?: "The computer can't be reached")
        relay.send(entry.id, entry.offerWithPreview(key), entry.blob)
    }
}
