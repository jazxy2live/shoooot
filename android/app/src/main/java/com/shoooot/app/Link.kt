package com.shoooot.app

import android.os.SystemClock
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.util.UUID

/** The conversation with the computer, whichever way it travels. See "LAN transfer" in PROTOCOL.md. */
abstract class Link(protected val pairing: Pairing) {
    private val key = pairing.key

    /** Opens a fresh line for one conversation, and closes it afterwards. */
    protected abstract fun connected(work: (DataInputStream, DataOutputStream) -> Unit)

    /** How long to wait for the computer to say something before giving up, in milliseconds. */
    protected abstract fun setPatience(milliseconds: Int)

    /** Ends the conversation from another thread. */
    abstract fun hangUp()

    /** Introduces this phone. Returning at all proves that the right Mac is listening. */
    fun sayHello(phoneName: String) = connected { input, output ->
        output.writeHeader(JSONObject().put("device", phoneName))
        if (input.readStatus("hello") != "ok") throw IOException("The Mac declined")
    }

    /** Returns once the Mac has the item on its disk. */
    fun send(id: String, offer: JSONObject, blob: File?) = connected { input, output ->
        output.writeHeader(offer)
        var status = input.readStatus(id)
        if (status == "go" && blob != null) {
            blob.inputStream().use { it.copyTo(output, 256 * 1024) }
            output.flush()
            status = input.readStatus(id)
        }
        if (status != "ok" && status != "have") throw IOException("The Mac answered $status")
    }

    /** When the Mac last said anything on the line, by the clock that keeps going while the phone sleeps. */
    @Volatile var lastHeard = 0L
        private set

    /**
     * Stays on the line and hands over whatever the Mac sends, until the line drops. `take` says
     * whether it could keep it.
     */
    fun listen(phoneName: String, onOpen: () -> Unit, take: (String, JSONObject, ByteArray?) -> Boolean) = connected { input, output ->
        // New for each call, so nothing recorded from an earlier one can be played back to us.
        val nonce = UUID.randomUUID().toString().replace("-", "")
        output.writeHeader(JSONObject().put("listen", phoneName).put("nonce", nonce))
        if (input.readStatus(nonce) != "ok") throw IOException("The Mac declined")
        lastHeard = SystemClock.elapsedRealtime()
        onOpen()
        // The Mac speaks up at least every 45 seconds.
        setPatience(100_000)
        while (true) {
            val push = JSONObject(String(input.readBox("push", nonce, 2 * 1024 * 1024)))
            lastHeard = SystemClock.elapsedRealtime()
            val context: String
            var isKept = true
            if (push.has("ping")) {
                context = nonce
            } else {
                context = push.getString("id")
                val size = push.getInt("size")
                if (size !in 0..Outbox.MAX_FILE + 28) throw IOException("Unexpected size")
                val file = if (size == 0) null else opened {
                    key.open(ByteArray(size).also(input::readFully), "blob", context)
                }
                isKept = take(context, push.getJSONObject("meta"), file)
            }
            output.writeBox(key.seal(JSONObject().put("status", if (isKept) "ok" else "no").toString().toByteArray(), "reply", context))
        }
    }

    private fun DataOutputStream.writeHeader(message: JSONObject) {
        writeBytes("SHT1")
        writeBox(key.seal(message.toString().toByteArray(), "offer", "direct"))
    }

    private fun DataOutputStream.writeBox(box: ByteArray) {
        writeInt(box.size)
        write(box)
        flush()
    }

    private fun DataInputStream.readBox(purpose: String, context: String, limit: Int): ByteArray {
        val length = readInt()
        if (length !in 28..limit) throw IOException("Unexpected reply")
        val box = ByteArray(length).also(::readFully)
        return opened { key.open(box, purpose, context) }
    }

    private fun opened(open: () -> ByteArray): ByteArray = try {
        open()
    } catch (e: GeneralSecurityException) {
        throw IOException("Not from the Mac", e)
    }

    /** Only the real Mac can seal a reply, so a stranger at its old address can't accept anything. */
    private fun DataInputStream.readStatus(context: String): String =
        JSONObject(String(readBox("reply", context, 4096))).getString("status")
}
