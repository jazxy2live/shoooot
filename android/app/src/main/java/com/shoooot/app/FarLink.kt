package com.shoooot.app

import android.content.Context
import android.net.ConnectivityManager
import android.util.Log
import java.io.Closeable
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * To the computer from any other network: mobile data, a cafe, anywhere. Two networks that allow it
 * are connected directly. Otherwise it goes through a public relay, which can't read what passes.
 */
class FarLink private constructor(pairing: Pairing, private val far: Long) : Link(pairing), Closeable {
    private val port = Far.port(far)
    @Volatile private var line: Socket? = null

    /** Whether it goes straight there, rather than through a relay. */
    val isDirect = Far.isDirect(far)

    override fun connected(work: (DataInputStream, DataOutputStream) -> Unit) {
        Socket().use { socket ->
            line = socket
            socket.tcpNoDelay = true
            socket.connect(InetSocketAddress(HERE, port), 1000)
            // A slow connection may need minutes. One that is gone gets closed within 40 seconds.
            socket.soTimeout = 10 * 60_000
            val output = DataOutputStream(socket.getOutputStream())
            output.write(pairing.key.farPass)
            work(DataInputStream(socket.getInputStream().buffered()), output)
        }
    }

    override fun setPatience(milliseconds: Int) {
        line?.soTimeout = milliseconds
    }

    override fun hangUp() {
        line?.close()
    }

    /** For whoever opened it, once nothing else is using it. */
    override fun close() = Far.stop(far)

    companion object {
        /** The bridge listens on 127.0.0.1. Android's own getLoopbackAddress() is always ::1 instead. */
        private val HERE = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

        /** Why the last call didn't get through, in the bridge's words. */
        @Volatile var problem: String? = null
            private set

        /** Null if the computer can't be reached. Takes up to `patience` milliseconds to find out. */
        fun open(context: Context, pairing: Pairing, patience: Long): FarLink? {
            problem = when {
                context.getSystemService(ConnectivityManager::class.java).activeNetwork == null -> "This phone is offline"
                !Far.ready(context) -> "This phone can only use Wi-Fi"
                else -> {
                    val far = Far.start(pairing.key.farSecret, patience)
                    if (far != 0L) {
                        problem = null
                        return FarLink(pairing, far)
                    }
                    Far.problem()
                }
            }
            Log.i("Shoooot", "Not reachable from afar: $problem")
            return null
        }
    }
}
