package com.shoooot.app

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.Base64

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ProtocolTest {
    private val vectors = JSONObject(javaClass.classLoader!!.getResource("vectors.json")!!.readText())
    private val key = PairKey(ByteArray(32) { it.toByte() })

    @Test fun opensTheSharedVectors() {
        val boxes = vectors.getJSONArray("boxes")
        for (i in 0 until boxes.length()) {
            val box = boxes.getJSONObject(i)
            val sealed = Base64.getDecoder().decode(box.getString("sealed"))
            assertEquals(box.getString("plaintext"), String(key.open(sealed, box.getString("purpose"), box.getString("context"))))
        }
    }

    @Test fun readsThePairingLink() {
        val pairing = Pairing.parse(vectors.getString("pairLink"))!!
        assertArrayEquals(key.bytes, pairing.key.bytes)
        assertEquals(vectors.getString("macName"), pairing.macName)
        assertEquals(listOf("192.168.1.20", "Sams-MacBook.local"), pairing.hosts)
        assertEquals(47240, pairing.port)
        assertArrayEquals(key.bytes, Pairing.parse("shoooot://pair?" + pairing.link.substringAfter('#'))!!.key.bytes)
    }

    @Test fun knowsWhereToMeetWhenAway() {
        assertNull(Pairing.parse(vectors.getString("pairLink"))!!.relay)
        assertEquals("https://relay.example.com", Pairing.parse(vectors.getString("awayLink"))!!.relay)
        assertEquals(vectors.getString("channel"), key.channel)
        assertEquals(vectors.getString("token"), key.token)
        val base64 = Base64.getUrlEncoder().withoutPadding()
        assertEquals(vectors.getString("farSecret"), base64.encodeToString(key.farSecret))
        assertEquals(vectors.getString("farPass"), base64.encodeToString(key.farPass))
    }

    @Test fun refusesOtherCodes() {
        val good = vectors.getString("pairLink")
        assertNotNull(Pairing.parse(" $good\n"))
        for (bad in listOf("", "https://example.com", "shoooot://pair", good.replace("v=1", "v=2"), good.replace("k=A", "k="), good.replace("p=47240", "p=0"))) {
            assertNull(bad, Pairing.parse(bad))
        }
    }

    @Test fun aBoxOnlyOpensForItsOwnItem() {
        val box = key.seal("hi".toByteArray(), "blob", "a")
        assertEquals("hi", String(key.open(box, "blob", "a")))
        assertThrows(java.security.GeneralSecurityException::class.java) { key.open(box, "blob", "b") }
    }
}
