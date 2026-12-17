package com.shoooot.app

import org.json.JSONObject
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Base64

/** Reaches the Mac through the relay, from any network. See "Relay HTTP API" in PROTOCOL.md. */
class RelayLink(relay: String, private val key: PairKey) {
    private val base = "$relay/v1/channels/${key.channel}"

    /** Introduces this phone. */
    fun sayHello(phoneName: String) {
        val name = key.seal(JSONObject().put("name", phoneName).toString().toByteArray(), "device", key.channel)
        val body = JSONObject().put("device", Base64.getEncoder().encodeToString(name)).toString().toByteArray()
        request("POST", "/devices", body.size) { it.write(body) }
    }

    /** One request carries everything, and the Mac starts reading before we finish writing. */
    fun send(id: String, offer: JSONObject, blob: File?) {
        val head = offer.toString().toByteArray()
        request("PUT", "/items/$id", 4 + head.size + (blob?.length()?.toInt() ?: 0)) { output ->
            DataOutputStream(output).run {
                writeInt(head.size)
                write(head)
                flush()
            }
            blob?.inputStream()?.use { it.copyTo(output, 64 * 1024) }
        }
    }

    private fun request(method: String, path: String, size: Int, write: (java.io.OutputStream) -> Unit) {
        val connection = URL(base + path).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = method
            connection.connectTimeout = 10_000
            connection.readTimeout = 30_000
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer ${key.token}")
            connection.setRequestProperty("Content-Type", "application/octet-stream")
            connection.setFixedLengthStreamingMode(size)
            connection.outputStream.use(write)
            val status = connection.responseCode
            if (status !in 200..299) throw IOException("The relay answered $status")
            // Read to the end, so the connection can carry the next item too.
            connection.inputStream.use { it.readBytes() }
        } catch (e: IOException) {
            connection.disconnect()
            throw e
        }
    }
}
