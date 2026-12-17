package com.shoooot.app

import android.content.Context
import java.io.File
import java.io.IOException
import java.net.URLDecoder
import java.util.Base64

/**
 * What the QR code says: which Mac, the key to talk to it, where it is on its own network, and the
 * relay to meet at from anywhere else, if it has one.
 */
class Pairing(
    val link: String,
    val key: PairKey,
    val macName: String,
    val hosts: List<String>,
    val port: Int,
    val relay: String?,
) {
    /** Says hello to the Mac by whichever way works. False if none does. */
    fun introduce(context: Context): Boolean {
        val name = Outbox.phoneName(context)
        try {
            val lan = LanLink(context, this)
            if (lan.find(1500)) {
                lan.sayHello(name)
                return true
            }
        } catch (e: IOException) {
            // Something else lives at that address here.
        }
        try {
            FarLink.open(context, this, 15_000)?.use { far ->
                far.sayHello(name)
                return true
            }
        } catch (e: IOException) {
            // Try the relay, if there is one.
        }
        return try {
            relay?.let { RelayLink(it, key).sayHello(name) } != null
        } catch (e: IOException) {
            false
        }
    }

    companion object {
        /** The address in the QR code, or the link its page opens. */
        private val LINK = Regex("""(?:shoooot://pair/?\?|https?://[^?#]+#)(.+)""")

        /** Null if the text isn't a pairing link. */
        fun parse(link: String): Pairing? = runCatching {
            val query = LINK.matchEntire(link.trim())!!.groupValues[1]
            val values = query.split("&").associate {
                val (name, value) = it.split("=", limit = 2)
                // URLDecoder is for forms, where + means a space.
                name to URLDecoder.decode(value.replace("+", "%2B"), "UTF-8")
            }
            require(values["v"] == "1")
            val port = values.getValue("p").toInt()
            require(port in 1..65535)
            Pairing(
                link = link.trim(),
                key = PairKey(Base64.getUrlDecoder().decode(values.getValue("k"))),
                macName = values["n"]?.ifBlank { null } ?: "your computer",
                hosts = values.getValue("h").split(",").filter { it.isNotBlank() }.also { require(it.isNotEmpty()) },
                port = port,
                relay = values["r"]?.trimEnd('/')?.also { require(Regex("https?://[^/?#]+").matches(it)) },
            )
        }.getOrNull()

        fun load(context: Context): Pairing? =
            preferences(context).getString("pairing", null)?.let(::parse)

        fun save(context: Context, pairing: Pairing) =
            preferences(context).edit().putString("pairing", pairing.link).apply()

        /**
         * Pairs with the Mac this copy of the app was downloaded for. Each download counts once, so
         * pairing with another Mac later isn't undone at the next launch.
         */
        fun adoptSeed(context: Context) {
            val link = Seed.read(File(context.applicationInfo.sourceDir)) ?: return
            val preferences = preferences(context)
            if (preferences.getString("seed", null) == link) return
            val pairing = parse("shoooot://pair?$link")
            if (pairing != null) adopt(context, pairing)
            preferences.edit().putString("seed", link).putBoolean("introduced", pairing == null).apply()
        }

        fun adopt(context: Context, pairing: Pairing) {
            // Anything still waiting was sealed for the previous Mac.
            if (load(context)?.key?.bytes?.contentEquals(pairing.key.bytes) == false) {
                Outbox(context).entries().forEach { it.delete() }
            }
            save(context, pairing)
            ShooootApp.offerInShareSheet(context, pairing)
        }

        /** Tells the Mac who we are, if it hasn't heard since the app was installed. */
        fun introduceIfNew(context: Context) {
            val preferences = preferences(context)
            val pairing = load(context) ?: return
            if (preferences.getBoolean("introduced", true)) return
            if (pairing.introduce(context)) preferences.edit().putBoolean("introduced", true).apply()
        }

        private fun preferences(context: Context) =
            context.getSharedPreferences("shoooot", Context.MODE_PRIVATE)
    }
}
