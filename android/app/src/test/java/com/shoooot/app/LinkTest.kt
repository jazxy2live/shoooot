package com.shoooot.app

import android.app.Application
import android.app.NotificationManager
import android.content.ClipboardManager
import android.content.ContentProvider
import android.content.ContentUris
import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLooper
import org.robolectric.shadows.ShadowNetwork
import org.robolectric.shadows.ShadowNetworkCapabilities
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

/** Enough of Android's media library to run real queries against. */
class FakeGallery : ContentProvider() {
    private lateinit var db: SQLiteDatabase
    val files = mutableMapOf<Long, ByteArrayOutputStream>()

    override fun onCreate(): Boolean {
        db = SQLiteDatabase.create(null)
        db.execSQL("CREATE TABLE media (_id INTEGER PRIMARY KEY, _display_name, mime_type, relative_path, date_added INTEGER, is_pending INTEGER DEFAULT 0)")
        return true
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri {
        val id = db.insertOrThrow("media", null, values)
        val item = ContentUris.withAppendedId(uri, id)
        files[id] = ByteArrayOutputStream().also { shadowOf(context!!.contentResolver).registerOutputStream(item, it) }
        return item
    }

    // Like the real one, keeps unfinished files to itself.
    override fun query(uri: Uri, columns: Array<String>?, where: String?, args: Array<String>?, order: String?) =
        db.query("media", columns, "is_pending = 0 AND ($where)", args, null, null, order)

    override fun update(uri: Uri, values: ContentValues?, where: String?, args: Array<String>?) =
        db.update("media", values, "_id = ?", arrayOf(uri.lastPathSegment))

    override fun delete(uri: Uri, where: String?, args: Array<String>?) = db.delete("media", "_id = ?", arrayOf(uri.lastPathSegment))
    override fun getType(uri: Uri) = null

    fun row(id: Long) = db.rawQuery("SELECT _display_name, relative_path, is_pending FROM media WHERE _id = $id", null)
        .use { it.moveToFirst(); listOf(it.getString(0), it.getString(1), it.getString(2)) }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class LinkTest {
    private val app: Application = ApplicationProvider.getApplicationContext()
    private val gallery = Robolectric.setupContentProvider(FakeGallery::class.java, MediaStore.AUTHORITY)
    private val images = MediaStore.Images.Media.EXTERNAL_CONTENT_URI

    @Before fun joinWifi() {
        Paths.ignoreHotspots = true
        val manager = app.getSystemService(ConnectivityManager::class.java)
        val wifi = ShadowNetwork.newInstance(77)
        val abilities = ShadowNetworkCapabilities.newInstance()
        shadowOf(abilities).addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        shadowOf(manager).addNetwork(wifi, null)
        shadowOf(manager).setNetworkCapabilities(wifi, abilities)
    }

    private fun take(folder: String, pending: Int = 0, at: Long = System.currentTimeMillis() / 1000): Uri {
        val values = ContentValues()
        values.put("relative_path", folder)
        values.put("date_added", at)
        values.put("is_pending", pending)
        return app.contentResolver.insert(images, values)!!
    }

    @Test fun noticesEachNewScreenshotOnce() {
        val old = take("DCIM/Screenshots/")
        val shots = mutableListOf<Uri>()
        val watcher = ScreenshotWatcher(app.contentResolver, Handler(Looper.getMainLooper())) { shots += it }
        watcher.start()
        ShadowLooper.idleMainLooper()

        val xiaomi = take("DCIM/Screenshots/")
        val pixel = take("Pictures/Screenshots/")
        take("DCIM/Camera/")
        take("Pictures/${Arrivals.FOLDER}/")
        val unfinished = take("DCIM/Screenshots/", pending = 1)
        watcher.onChange(false)
        watcher.onChange(false)
        assertEquals(listOf(xiaomi, pixel), shots)

        val values = ContentValues()
        values.put("is_pending", 0)
        app.contentResolver.update(unfinished, values, null, null)
        watcher.onChange(false)
        assertEquals(listOf(xiaomi, pixel, unfinished), shots)
        assertFalse(old in shots)
    }

    @Test fun textFromTheMacIsReadyToPaste() {
        assertTrue(Arrivals(app).take("a", JSONObject().put("kind", "text").put("text", "hello"), null))
        val clip = app.getSystemService(ClipboardManager::class.java).primaryClip!!
        assertEquals("hello", clip.getItemAt(0).text)
        assertEquals(1, app.getSystemService(NotificationManager::class.java).activeNotifications.size)
    }

    @Test fun filesFromTheMacLandWhereYouWouldLook() {
        fun meta(kind: String, name: String, mime: String) = JSONObject().put("kind", kind).put("name", name).put("mime", mime)
        assertTrue(Arrivals(app).take("a", meta("image", "Screenshot 1.png", "image/png"), byteArrayOf(1, 2)))
        assertTrue(Arrivals(app).take("b", meta("file", "../../evil/Notes.pdf", "application/pdf"), byteArrayOf(3)))
        assertEquals(listOf("Screenshot 1.png", "Pictures/Shoooot/", "0"), gallery.row(1))
        assertEquals(listOf("Notes.pdf", "Download/Shoooot/", "0"), gallery.row(2))
        assertArrayEquals(byteArrayOf(1, 2), gallery.files[1]!!.toByteArray())
    }

    /** Set SHOOOOT_LISTEN_LINK to a pairing link, then send 3 things from that Mac. */
    @Test fun staysOnTheLineWithARealMac() {
        val text = System.getenv("SHOOOOT_LISTEN_LINK")
        assumeNotNull(text)
        val link = LanLink(app, Pairing.parse(text!!)!!)
        assertTrue(link.find(2000))
        val taken = mutableListOf<String>()
        try {
            link.listen("Test phone", onOpen = { println("On the line") }) { _, meta, file ->
                taken += "${meta.getString("kind")} ${meta.optString("name")}${meta.optString("text").take(20)} ${file?.size}"
                println("From the Mac: ${taken.last()}")
                if (taken.size == 3) Thread { Thread.sleep(200); link.hangUp() }.start()
                true
            }
        } catch (e: IOException) {
            // Hung up.
        }
        assertEquals(3, taken.size)
    }

    /**
     * Over the internet, as if on mobile data. Start FarTests on a Mac with SHOOOOT_TEST_FAR, set
     * the same here once it has written the link, and run `far/build.sh test` first.
     */
    @Test fun reachesARealMacFromAnotherNetwork() = runBlocking {
        val text = System.getenv("SHOOOOT_TEST_FAR")
        assumeNotNull(text)
        val pairing = Pairing.parse(File(text!!).readText())!!
        Pairing.save(app, pairing)
        fun <T> timed(what: String, work: () -> T): T {
            val start = System.nanoTime()
            return work().also { println("PHONE $what in ${(System.nanoTime() - start) / 1_000_000} ms") }
        }
        assertTrue(timed("said hello") { pairing.introduce(app) })

        val outbox = Outbox(app)
        for ((name, size) in listOf("small.bin" to 200_000, "big.bin" to 10_000_000)) {
            val file = File(app.cacheDir, name).apply { writeBytes(ByteArray(size) { (it * 31 % 251).toByte() }) }
            shadowOf(app.contentResolver).registerInputStream(Uri.parse("content://test/$name"), file.inputStream())
            outbox.addFile(pairing.key, Uri.parse("content://test/$name"))
        }
        assertTrue(timed("sent everything") { runBlocking { Sender.sendAll(app) } })
        assertEquals(0, outbox.entries().size)

        var got: String? = null
        FarLink.open(app, pairing, 15_000)!!.use { link ->
            println("PHONE direct: ${link.isDirect}")
            try {
                link.listen("Far phone", onOpen = { println("PHONE on the line") }) { _, _, file ->
                    got = String(file!!)
                    Thread { Thread.sleep(300); link.hangUp() }.start()
                    true
                }
            } catch (e: IOException) {
                // Hung up.
            }
        }
        assertEquals("hello from far away", got)
    }
}
