package com.shoooot.app

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.view.View
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.ListenableWorker.Result
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLooper
import org.robolectric.shadows.ShadowNetwork
import org.robolectric.shadows.ShadowNetworkCapabilities
import org.robolectric.shadows.ShadowToast
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Base64
import java.util.concurrent.TimeUnit

/** Drives "Shoot it" the way a gallery does, up to the outbox, and on to a real Mac if there is one. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ShareTest {
    private val app: Application = ApplicationProvider.getApplicationContext()
    private val offline = "shoooot://pair?v=1&k=${"A".repeat(43)}&h=127.0.0.1&p=1&n=Test%20Mac"

    @Before fun setUp() {
        Paths.ignoreHotspots = true
        WorkManagerTestInitHelper.initializeTestWorkManager(app, Configuration.Builder().build())
        joinWifi()
    }

    /** Wi-Fi without internet, while mobile data is what Android uses for everything else. */
    private fun joinWifi() {
        val manager = app.getSystemService(ConnectivityManager::class.java)
        val wifi = ShadowNetwork.newInstance(77)
        val abilities = ShadowNetworkCapabilities.newInstance()
        shadowOf(abilities).addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        shadowOf(manager).addNetwork(wifi, null)
        shadowOf(manager).setNetworkCapabilities(wifi, abilities)
    }

    private fun picture(name: String, size: Int) = Uri.parse("content://gallery/$name").also {
        shadowOf(app.contentResolver).registerInputStreamSupplier(it) { ByteArrayInputStream(ByteArray(size) { i -> i.toByte() }) }
    }

    private fun share(intent: Intent) {
        val activity = Robolectric.buildActivity(ShareActivity::class.java, intent).create().get()
        val deadline = System.currentTimeMillis() + 10_000
        while (!activity.isFinishing && System.currentTimeMillis() < deadline) {
            Thread.sleep(10)
            ShadowLooper.idleMainLooper()
        }
        assertTrue("the share screen closes itself", activity.isFinishing)
    }

    private fun shareBatch(vararg uris: Uri) = share(
        Intent(Intent.ACTION_SEND_MULTIPLE).setType("image/*").putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(*uris))
    )

    private fun metas(key: PairKey) = Outbox(app).entries().map {
        val sealed = Base64.getDecoder().decode(it.offer.getString("meta"))
        JSONObject(String(key.open(sealed, "meta", it.id)))
    }

    @Test fun aBatchGoesIntoTheOutboxInOrder() {
        val pairing = Pairing.parse(offline)!!.also { Pairing.save(app, it) }
        shareBatch(picture("a.png", 1000), picture("b.png", 2000), picture("c.png", 3000))
        assertEquals(listOf("a.png", "b.png", "c.png"), metas(pairing.key).map { it.getString("name") })
        assertEquals("Shooting 3 things to Test Mac", ShadowToast.getTextOfLatestToast())

        val first = Outbox(app).entries().first()
        assertEquals(1000, pairing.key.open(first.blob!!.readBytes(), "blob", first.id).size)
    }

    @Test fun itemsWaitWhenTheMacIsAway() = runBlocking {
        Pairing.save(app, Pairing.parse(offline)!!)
        shareBatch(picture("a.png", 1000))
        assertEquals(Result.retry(), TestListenableWorkerBuilder<SendWorker>(app).build().doWork())
        assertEquals(1, Outbox(app).entries().size)
    }

    @Test fun saysSoWhenAFileIsTooBig() {
        Pairing.save(app, Pairing.parse(offline)!!)
        shareBatch(picture("huge.png", Outbox.MAX_FILE + 1))
        assertEquals(app.getString(R.string.too_big), ShadowToast.getTextOfLatestToast())
        shareBatch(picture("huge.png", Outbox.MAX_FILE + 1), picture("ok.png", Outbox.MAX_FILE))
        assertEquals("Shooting 1. The rest are over 10 MB.", ShadowToast.getTextOfLatestToast())
    }

    @Test fun textAndLinksAreToldApart() {
        val pairing = Pairing.parse(offline)!!.also { Pairing.save(app, it) }
        for (text in listOf("See https://a.com for more", "https://a.com/b?c=1", "x".repeat(300_000))) {
            share(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text))
        }
        assertEquals(listOf("text", "link", "file"), metas(pairing.key).map { it.getString("kind") })
    }

    @Test fun shootsWhateverWasCopied() {
        val pairing = Pairing.parse(offline)!!.also { Pairing.save(app, it) }
        val clipboard = app.getSystemService(ClipboardManager::class.java)
        fun tapTile() {
            val activity = Robolectric.buildActivity(CopiedActivity::class.java).create().start().resume()
            assertFalse("waits until it may read the clipboard", activity.get().isFinishing)
            activity.get().onWindowFocusChanged(true)
            val deadline = System.currentTimeMillis() + 10_000
            while (!activity.get().isFinishing && System.currentTimeMillis() < deadline) {
                Thread.sleep(10)
                ShadowLooper.idleMainLooper()
            }
            assertTrue(activity.get().isFinishing)
        }
        tapTile()
        assertEquals(app.getString(R.string.copy_first), ShadowToast.getTextOfLatestToast())

        clipboard.setPrimaryClip(ClipData.newPlainText("", "a post worth keeping"))
        tapTile()
        clipboard.setPrimaryClip(ClipData.newPlainText("", "https://x.com/someone/status/1"))
        tapTile()
        clipboard.setPrimaryClip(ClipData.newRawUri("", picture("copied.png", 500)))
        tapTile()
        assertEquals(listOf("text", "link", "image"), metas(pairing.key).map { it.getString("kind") })
        assertEquals("a post worth keeping", metas(pairing.key)[0].getString("text"))
    }

    @Test fun saysWhatIsWaitingOnlyWhileItIs() {
        Pairing.save(app, Pairing.parse(offline)!!)
        shareBatch(picture("a.png", 10))
        val screen = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        val label = screen.findViewById<TextView>(R.id.waiting)
        assertEquals(View.GONE, label.visibility)
        ShadowLooper.idleMainLooper(5, TimeUnit.SECONDS)
        assertEquals(View.VISIBLE, label.visibility)
        // The reason, if one is known yet, goes below.
        assertEquals("1 item is waiting for your computer", label.text.lines().first())
        Outbox(app).entries().forEach { it.delete() }
        ShadowLooper.idleMainLooper(2, TimeUnit.SECONDS)
        assertEquals(View.GONE, label.visibility)
    }

    @Test fun saysWhatItSent() {
        Pairing.save(app, Pairing.parse(offline)!!)
        fun said(text: String): String {
            share(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text))
            return ShadowToast.getTextOfLatestToast()
        }
        assertEquals("Shooting “Gate code is 2290” to Test Mac", said("Gate code\nis 2290"))
        assertEquals("Shooting “Ring twice, the bell is…” to Test Mac", said("Ring twice, the bell is shy and so am I"))
        assertEquals("Shooting openstreetmap.org to Test Mac", said("https://www.openstreetmap.org/directions"))
    }

    @Test fun asksToPairFirst() {
        shareBatch(picture("a.png", 10))
        assertEquals(app.getString(R.string.pair_first), ShadowToast.getTextOfLatestToast())
        assertEquals(MainActivity::class.java.name, shadowOf(app).nextStartedActivity.component?.className)
    }

    @Test fun findsTheMacAmongHotspotGuests() {
        ServerSocket(0, 10, InetAddress.getByName("127.0.0.1")).use { mac ->
            val phone = InetAddress.getByName("127.0.0.9") as Inet4Address
            val path = Paths.findGuest(phone, mac.localPort, 1000)
            assertNotNull(path)
            path!!.connect(mac.localPort, 1000).close()
        }
        val nobody = ServerSocket(0).use { it.localPort }
        assertNull(Paths.findGuest(InetAddress.getByName("127.0.0.9") as Inet4Address, nobody, 300))
    }

    /** Set SHOOOOT_SEEDED_APK to a package that docs/app/personalize.js has been through. */
    @Test fun aPersonalizedCopyPairsItself() {
        val apk = System.getenv("SHOOOOT_SEEDED_APK")
        assumeNotNull(apk)
        assertNull(Pairing.load(app))
        app.applicationInfo.sourceDir = apk
        Pairing.adoptSeed(app)
        assertEquals("Sam's", Pairing.load(app)!!.macName)

        // Pairing with another Mac afterwards sticks.
        Pairing.save(app, Pairing.parse(offline)!!)
        Pairing.adoptSeed(app)
        assertEquals("Test Mac", Pairing.load(app)!!.macName)
    }

    @Test @GraphicsMode(GraphicsMode.Mode.NATIVE) fun picturesGetASmallPreviewForTheRelay() {
        val pairing = Pairing.parse(offline)!!.also { Pairing.save(app, it) }
        val screenshot = Bitmap.createBitmap(1080, 2400, Bitmap.Config.ARGB_8888)
        val random = java.util.Random(1)
        for (y in 0 until 2400 step 8) for (x in 0 until 1080 step 8) screenshot.setPixel(x, y, random.nextInt())
        val png = ByteArrayOutputStream().also { screenshot.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        val real = Uri.parse("content://gallery/real.png")
        shadowOf(app.contentResolver).registerInputStreamSupplier(real) { ByteArrayInputStream(png) }
        shareBatch(real, picture("broken.png", 100_000))

        val (first, second) = Outbox(app).entries()
        val sealed = Base64.getDecoder().decode(first.offerWithPreview(pairing.key).getString("thumb"))
        val preview = pairing.key.open(sealed, "thumb", first.id)
        val size = BitmapFactory.decodeByteArray(preview, 0, preview.size)
        assertEquals(216 to 480, size.width to size.height)
        assertTrue(preview.size < 120_000)
        // Can't be drawn, so it goes without one rather than not at all.
        assertFalse(second.offerWithPreview(pairing.key).has("thumb"))
    }

    /** Set SHOOOOT_PAIR_LINK to the Mac's "Copy Pairing Link" to try the whole way across. */
    @Test fun reachesARealMac() = runBlocking<Unit> {
        val link = System.getenv("SHOOOOT_PAIR_LINK")
        assumeNotNull(link)
        val pairing = Pairing.parse(link!!)!!
        Pairing.save(app, pairing)
        shareBatch(picture("one.png", 900_000), picture("two.png", Outbox.MAX_FILE), picture("three.png", 10))
        share(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "From the phone's own code"))
        val started = System.currentTimeMillis()
        assertEquals(Result.success(), TestListenableWorkerBuilder<SendWorker>(app).build().doWork())
        println("Sent 4 items, 11 MB, in ${System.currentTimeMillis() - started} ms, on the LAN: ${LanLink(app, pairing).find(350)}")
        assertEquals(0, Outbox(app).entries().size)
        assertTrue(pairing.introduce(app))
    }
}
