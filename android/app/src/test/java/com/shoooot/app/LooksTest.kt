package com.shoooot.app

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLooper
import java.io.File
import java.util.concurrent.TimeUnit

/** Draws the app's screen. Set SHOOOOT_LOOKS to a folder to get the pictures. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w411dp-h891dp-420dpi")
class LooksTest {
    private val app: Application = ApplicationProvider.getApplicationContext()

    private fun draw(name: String) {
        val folder = System.getenv("SHOOOOT_LOOKS")
        assumeNotNull(folder)
        val screen = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        ShadowLooper.idleMainLooper(1, TimeUnit.SECONDS)
        val root = screen.findViewById<ViewGroup>(R.id.root)
        val width = screen.resources.displayMetrics.widthPixels
        val all = root.getChildAt(0)
        all.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY), View.MeasureSpec.UNSPECIFIED)
        all.layout(0, 0, width, all.measuredHeight)
        val picture = Bitmap.createBitmap(width, all.measuredHeight, Bitmap.Config.ARGB_8888)
        Canvas(picture).apply { drawColor(screen.getColor(R.color.ground)) }.let(all::draw)
        File(folder!!, "$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun pair() = Pairing.save(app, Pairing.parse("shoooot://pair?v=1&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&h=127.0.0.1&p=9&n=Sam%27s%20MacBook%20Pro")!!)

    @Test fun new() = draw("new")
    @Test fun paired() { pair(); draw("paired") }
    @Test fun pairedInTheDark() { RuntimeEnvironment.setQualifiers("+night"); pair(); draw("dark") }
    @Test fun alwaysOn() { pair(); AlwaysOn(app).isOn = true; CopiedTile.remember(app, true); draw("always-on") }
    @Test fun withBigText() { RuntimeEnvironment.setFontScale(1.5f); pair(); draw("big-text") }

    @Test fun theWholeCardTurnsItOn() {
        pair()
        val screen = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        screen.findViewById<View>(R.id.always_on_row).performClick()
        assertTrue(AlwaysOn(app).isOn)
        assertEquals(View.VISIBLE, screen.findViewById<View>(R.id.keep_running_step).visibility)
    }
}
