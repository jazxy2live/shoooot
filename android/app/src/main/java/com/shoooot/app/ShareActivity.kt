package com.shoooot.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.util.Log
import android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
import android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
import android.widget.Toast
import androidx.core.content.IntentCompat
import kotlin.concurrent.thread

/** "Shoot it" in the share sheet. Invisible: it takes what it was given and leaves. */
open class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pairing = Pairing.load(this)
        if (pairing == null) {
            say(getString(R.string.pair_first))
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return finish()
        }
        begin(pairing)
    }

    protected open fun begin(pairing: Pairing) {
        // Whatever is underneath stays usable in the meantime.
        window.addFlags(FLAG_NOT_TOUCHABLE or FLAG_NOT_FOCUSABLE)
        take(pairing, sharedUris(intent), sharedText(intent), ifNothing = R.string.nothing_to_send)
    }

    protected fun take(pairing: Pairing, uris: List<Uri>, text: String?, ifNothing: Int) {
        // Permission to read the files ends with this activity, so it stays until they're copied.
        thread {
            val outbox = Outbox(applicationContext)
            var added = 0
            var tooBig = 0
            for (uri in uris) {
                try {
                    outbox.addFile(pairing.key, uri)
                    added++
                } catch (e: Outbox.TooBig) {
                    tooBig++
                } catch (e: Exception) {
                    Log.w("Shoooot", "Couldn't read a shared file", e)
                }
                // Get the first ones moving while the rest are still being read.
                if (added == 1) SendWorker.start(applicationContext)
            }
            // Browsers attach a screenshot to a shared link. Files win, unless there are none.
            if (uris.isEmpty() && text != null) {
                outbox.addText(pairing.key, text)
                added++
            }
            if (added > 0) SendWorker.start(applicationContext)
            runOnUiThread {
                say(
                    when {
                        added == 0 && tooBig > 0 -> getString(R.string.too_big)
                        added == 0 -> getString(ifNothing)
                        tooBig > 0 -> resources.getQuantityString(R.plurals.sending_some_too_big, added, added)
                        else -> getString(R.string.sending_this, describe(uris, added, text.orEmpty().trim()), pairing.macName)
                    }
                )
                finish()
            }
        }
    }

    /** So that it's clear what just left, above all when it came from the clipboard. */
    private fun describe(uris: List<Uri>, added: Int, text: String): String = when {
        uris.isNotEmpty() -> {
            val arePhotos = uris.all { contentResolver.getType(it)?.startsWith("image/") == true }
            resources.getQuantityString(if (arePhotos) R.plurals.photos else R.plurals.things, added, added)
        }
        Outbox.isLink(text) -> Uri.parse(text).host?.removePrefix("www.") ?: text.take(24)
        else -> {
            val line = text.replace(Regex("\\s+"), " ")
            getString(R.string.quoted, if (line.length > 26) line.take(24).trimEnd() + "…" else line)
        }
    }

    private fun sharedUris(intent: Intent): List<Uri> {
        val uris = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE ->
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            Intent.ACTION_ATTACH_DATA -> listOfNotNull(intent.data)
            else -> emptyList()
        }
        return uris.filter(::isShareable)
    }

    /** A file:// address could point at our own private files. */
    protected fun isShareable(uri: Uri) = uri.scheme == "content" && uri.authority?.startsWith(packageName) != true

    private fun sharedText(intent: Intent): String? {
        val text = if (intent.action == Intent.ACTION_PROCESS_TEXT) {
            intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
        } else {
            intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
        }
        return text?.toString()?.takeIf(String::isNotBlank)
    }

    private fun say(message: String) = Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
}
