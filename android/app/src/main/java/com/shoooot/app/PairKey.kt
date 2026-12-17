package com.shoooot.app

import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** The secret shared with the Mac. Everything else derives from it; see PROTOCOL.md. */
class PairKey(val bytes: ByteArray) {
    init { require(bytes.size == 32) }

    private val sealKey = SecretKeySpec(derive("seal", 32), "AES")

    /** Names our channel on the relay. */
    val channel: String = derive("channel", 16).joinToString("") { "%02x".format(it) }

    /** Says where to call the computer from another network. */
    val farSecret: ByteArray = derive("far", 32)

    /** Gets us past the door when we do. */
    val farPass: ByteArray = derive("far-pass", 32)

    /** Proves to the relay that we belong to it. */
    val token: String = Base64.getUrlEncoder().withoutPadding().encodeToString(derive("token", 32))

    fun seal(plain: ByteArray, purpose: String, context: String): ByteArray {
        val nonce = ByteArray(12).also(SecureRandom()::nextBytes)
        val cipher = cipher(Cipher.ENCRYPT_MODE, nonce, purpose, context)
        return nonce + cipher.doFinal(plain)
    }

    fun open(box: ByteArray, purpose: String, context: String): ByteArray =
        cipher(Cipher.DECRYPT_MODE, box.copyOf(12), purpose, context).doFinal(box, 12, box.size - 12)

    private fun cipher(mode: Int, nonce: ByteArray, purpose: String, context: String) =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, sealKey, GCMParameterSpec(128, nonce))
            updateAAD("shoooot/v1/$purpose/$context".toByteArray())
        }

    /** HKDF-SHA256 with an empty salt. One block is all we ever need. */
    private fun derive(info: String, length: Int): ByteArray {
        fun hmac(key: ByteArray, data: ByteArray) =
            Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }
        val extracted = hmac(ByteArray(32), bytes)
        return hmac(extracted, "shoooot/v1/$info".toByteArray() + 1).copyOf(length)
    }
}
