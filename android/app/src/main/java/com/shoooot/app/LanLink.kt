package com.shoooot.app

import android.content.Context
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.Socket
import java.util.Optional
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Straight to the computer, over a shared Wi-Fi or this phone's hotspot. */
class LanLink(private val context: Context, pairing: Pairing) : Link(pairing) {
    /** How the computer was reached. */
    @Volatile private var known: Path? = null

    /** Tries every local way to the computer at once, and gives up after `patience` milliseconds. */
    fun find(patience: Int): Boolean {
        val paths = Paths(context)
        val attempts = mutableListOf<() -> Path?>()
        for (network in paths.local) for (host in pairing.hosts) attempts += {
            paths.resolve(host, network).also { it.connect(pairing.port, patience).close() }
        }
        for (own in paths.hotspots) attempts += { Paths.findGuest(own, pairing.port, patience) }

        val found = LinkedBlockingQueue<Optional<Path>>()
        for (attempt in attempts) {
            thread(isDaemon = true) {
                found += try {
                    Optional.ofNullable(attempt())
                } catch (e: IOException) {
                    Optional.empty()
                }
            }
        }
        val deadline = System.nanoTime() + patience * 1_000_000L
        repeat(attempts.size) {
            val answer = found.poll(deadline - System.nanoTime(), TimeUnit.NANOSECONDS) ?: return false
            if (answer.isPresent) {
                known = answer.get()
                return true
            }
        }
        return false
    }

    @Volatile private var line: Socket? = null

    override fun connected(work: (DataInputStream, DataOutputStream) -> Unit) {
        val path = known ?: throw IOException("The computer isn't on this network")
        path.connect(pairing.port, 1500).use { socket ->
            socket.soTimeout = 20_000
            line = socket
            work(DataInputStream(socket.getInputStream().buffered()), DataOutputStream(socket.getOutputStream()))
        }
    }

    override fun setPatience(milliseconds: Int) {
        line?.soTimeout = milliseconds
    }

    override fun hangUp() {
        line?.close()
    }
}
