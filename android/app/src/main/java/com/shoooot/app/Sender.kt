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
 * Empties the outbox into the Mac: straight there when they share a Wi-Fi or a hotspot, through the
 * relay when they don't.
 */
object Sender {
    private val oneAtATime = Mutex()

    /** Returns whether everything got there. Whatever didn't stays in the outbox. */
    suspend fun sendAll(context: Context): Boolean = withContext(Dispatchers.IO) {
        val pairing = Pairing.load(context) ?: return@withContext true
        oneAtATime.withLock {
            val entries = Outbox(context).entries()
            if (entries.isEmpty()) return@withLock true
            val relay = pairing.relay?.let { RelayLink(it, pairing.key) }
            // With a relay to fall back on, there's no sense in waiting long for an answer.
            val lan = LanLink(context, pairing).takeIf { it.find(if (relay == null) 2000 else 350) }
            val lanes = Semaphore(3)
            entries.map { entry ->
                async {
                    if (entry.isStale) { entry.delete(); return@async true }
                    lanes.withPermit {
                        try {
                            deliver(entry, pairing.key, lan, relay)
                            entry.delete()
                            true
                        } catch (e: IOException) {
                            Log.i("Shoooot", "Not sent yet: ${e.message}")
                            false
                        }
                    }
                }
            }.awaitAll().all { it }
        }
    }

    private fun deliver(entry: Outbox.Entry, key: PairKey, lan: LanLink?, relay: RelayLink?) {
        if (lan != null) {
            try {
                return lan.send(entry.id, entry.offer, entry.blob)
            } catch (e: IOException) {
                if (relay == null) throw e
            }
        }
        if (relay == null) throw IOException("The Mac isn't on this network")
        relay.send(entry.id, entry.offerWithPreview(key), entry.blob)
    }
}
