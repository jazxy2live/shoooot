package com.shoooot.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.view.View
import android.widget.Button
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlin.concurrent.thread

/** The one screen: pair with a Mac, or see which Mac this phone is paired with. */
class MainActivity : ComponentActivity() {
    private enum class State { UNPAIRED, PAIRING, PAIRED, UNREACHABLE }

    private val scanner = registerForActivityResult(ScanContract()) { result ->
        result.contents?.let { text ->
            Pairing.parse(text)?.let(::pair)
                ?: Toast.makeText(this, R.string.not_a_code, Toast.LENGTH_LONG).show()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContentView(R.layout.main)
        val root = findViewById<View>(R.id.root)
        val bottom = root.paddingBottom
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            view.updatePadding(top = bars.top, bottom = bottom + bars.bottom)
            insets
        }
        findViewById<Button>(R.id.secondary).setOnClickListener { scan() }
        val switch = findViewById<Switch>(R.id.always_on)
        switch.setOnClickListener { flip(switch.isChecked) }
        // A small switch is easy to miss, so the whole card works too.
        findViewById<View>(R.id.always_on_row).setOnClickListener { switch.performClick() }
        findViewById<Button>(R.id.add_tile).setOnClickListener { addTile() }
        findViewById<Button>(R.id.keep_running).setOnClickListener { askToKeepRunning() }
        findViewById<Button>(R.id.autostart).setOnClickListener { openAutostart() }
        if (savedInstanceState == null) openLink(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openLink(intent)
    }

    override fun onResume() {
        super.onResume()
        val pairing = Pairing.load(this)
        show(if (pairing == null) State.UNPAIRED else State.PAIRED, pairing)
        if (pairing != null && Outbox(this).entries().isNotEmpty()) SendWorker.start(this)
        // Permissions may have changed in Settings, and Android may have stopped the service.
        LinkService.sync(this)
    }

    // While this is open, things from the Mac come straight in

    private var listener: Listener? = null
    private var arrived = 0
    private var isTakingLong = false
    private val giveUp = Runnable { isTakingLong = true; drawStatus() }

    /** Since when the outbox has had something in it, as far as this screen knows. */
    private var waitingSince = 0L

    /** Keeps itself current for as long as something is waiting. */
    private val showWaiting = object : Runnable {
        override fun run() {
            window.decorView.removeCallbacks(this)
            val count = if (Pairing.load(this@MainActivity) == null) 0 else Outbox(this@MainActivity).entries().size
            val now = SystemClock.elapsedRealtime()
            if (count == 0) waitingSince = 0 else if (waitingSince == 0L) waitingSince = now
            findViewById<TextView>(R.id.waiting).apply {
                // Most things are gone in well under a second, which isn't worth a mention.
                visibility = if (count > 0 && now - waitingSince >= 3000) View.VISIBLE else View.GONE
                text = listOfNotNull(resources.getQuantityString(R.plurals.waiting, count, count), Sender.problem).joinToString("\n")
            }
            if (count > 0) window.decorView.postDelayed(this, 1000)
        }
    }

    override fun onStart() {
        super.onStart()
        arrived = 0
        listen()
    }

    override fun onStop() {
        super.onStop()
        listener?.stop()
        listener = null
        window.decorView.removeCallbacks(giveUp)
        window.decorView.removeCallbacks(showWaiting)
    }

    /** With "Always on" the service does this instead. */
    private fun listen() {
        listener?.stop()
        listener = null
        val pairing = Pairing.load(this)
        if (pairing != null && !AlwaysOn(this).isOn) {
            listener = Listener(
                applicationContext, pairing,
                onChange = { runOnUiThread(::drawStatus) },
                onArrival = { runOnUiThread { arrived++; drawStatus() } },
            ).also { it.start() }
            isTakingLong = false
            window.decorView.removeCallbacks(giveUp)
            window.decorView.postDelayed(giveUp, 6000)
        }
        drawStatus()
    }

    private fun drawStatus() {
        val isOn = AlwaysOn(this).isOn
        findViewById<TextView>(R.id.status).text = when {
            isOn -> getString(R.string.status_always)
            arrived > 0 -> resources.getQuantityString(R.plurals.status_arrived, arrived, arrived)
            listener?.isConnected == true -> getString(R.string.status_connected)
            else -> getString(if (isTakingLong) R.string.status_not_found else R.string.status_looking)
        }
        findViewById<Switch>(R.id.always_on).isChecked = isOn
        findViewById<TextView>(R.id.always_on_state).setText(if (isOn) R.string.always_on_on else R.string.always_on_off)
        val hasTile = CopiedTile.isAdded(this)
        val canAdd = Build.VERSION.SDK_INT >= 33 && !hasTile
        findViewById<View>(R.id.add_tile).visibility = if (canAdd) View.VISIBLE else View.GONE
        findViewById<TextView>(R.id.tile_hint).apply {
            visibility = if (canAdd) View.GONE else View.VISIBLE
            setText(if (hasTile) R.string.tile_added else R.string.tile_by_hand)
        }
        val isLimited = !getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
        findViewById<View>(R.id.keep_running_step).visibility = if (isOn && isLimited) View.VISIBLE else View.GONE
        findViewById<View>(R.id.autostart_step).visibility = if (isOn && hasAutostart()) View.VISIBLE else View.GONE
    }

    /** Android asks, and puts it there. Without this people would have to edit the panel by hand. */
    private fun addTile() {
        if (Build.VERSION.SDK_INT < 33) return
        getSystemService(StatusBarManager::class.java).requestAddTileService(
            ComponentName(this, CopiedTile::class.java), getString(R.string.shoot_copied),
            Icon.createWithResource(this, R.drawable.ic_notice), mainExecutor,
        ) { answer ->
            val isThere = answer == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED ||
                answer == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED
            if (isThere) CopiedTile.remember(this, true)
            drawStatus()
        }
    }

    // Always on

    private val askForPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        // It still receives without them, so this is only worth a mention.
        if (!AlwaysOn.canSeeScreenshots(this)) explainPhotos()
        LinkService.sync(this)
    }

    private fun flip(isOn: Boolean) {
        AlwaysOn(this).isOn = isOn
        listen()
        LinkService.sync(this)
        AlwaysOnTile.refresh(this)
        if (isOn) {
            val notices = if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.POST_NOTIFICATIONS) else emptyArray()
            askForPermissions.launch(arrayOf(AlwaysOn.photoPermission) + notices)
        }
    }

    private fun explainPhotos() {
        AlertDialog.Builder(this)
            .setMessage(R.string.needs_photos)
            .setPositiveButton(R.string.open_settings) { _, _ ->
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
            }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    @SuppressLint("BatteryLife")
    private fun askToKeepRunning() =
        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.fromParts("package", packageName, null)))

    /** Xiaomi phones have a list of their own for apps that may start after a restart. */
    private val autostart = Intent().setClassName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")

    private fun hasAutostart() = packageManager.resolveActivity(autostart, 0) != null

    private fun openAutostart() {
        try {
            startActivity(autostart)
        } catch (e: RuntimeException) {
            // Moved or locked in this version of their system.
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
        }
    }

    /** Any web page can open a pairing link, so unlike a scan it needs a yes. */
    private fun openLink(intent: Intent) {
        val pairing = intent.dataString?.let(Pairing::parse) ?: return
        AlertDialog.Builder(this)
            .setTitle(getString(R.string.confirm_title, pairing.macName))
            .setMessage(R.string.confirm_body)
            .setPositiveButton(R.string.confirm_yes) { _, _ -> pair(pairing) }
            .setNegativeButton(R.string.cancel, null)
            .show()
    }

    private fun scan() = scanner.launch(
        ScanOptions()
            .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
            .setPrompt(getString(R.string.scan_prompt))
            .setBeepEnabled(false)
            .setOrientationLocked(true)
    )

    private fun pair(pairing: Pairing) {
        show(State.PAIRING, pairing)
        thread {
            val reached = pairing.introduce(this)
            if (reached) {
                Pairing.adopt(this, pairing)
                LinkService.sync(this)
            }
            runOnUiThread { if (reached && !isDestroyed) listen() }
            runOnUiThread { if (!isDestroyed) show(if (reached) State.PAIRED else State.UNREACHABLE, pairing) }
        }
    }

    private fun show(state: State, pairing: Pairing?) {
        val name = pairing?.macName.orEmpty()
        val (title, body) = when (state) {
            State.UNPAIRED -> getString(R.string.title_unpaired) to getString(R.string.body_unpaired)
            State.PAIRING -> getString(R.string.title_pairing) to ""
            State.PAIRED -> getString(R.string.title_paired, name) to
                getString(R.string.body_paired)
            State.UNREACHABLE -> getString(R.string.title_unreachable, name) to
                getString(R.string.body_unreachable)
        }
        findViewById<TextView>(R.id.title).text = title
        findViewById<TextView>(R.id.body).text = body

        findViewById<Button>(R.id.primary).apply {
            visibility = if (state == State.PAIRING) View.GONE else View.VISIBLE
            when (state) {
                State.PAIRED -> {
                    setText(R.string.shoot_what_i_copied)
                    setOnClickListener { startActivity(Intent(this@MainActivity, CopiedActivity::class.java)) }
                }
                State.UNREACHABLE -> {
                    setText(R.string.try_again)
                    setOnClickListener { pairing?.let(::pair) }
                }
                else -> {
                    setText(R.string.scan)
                    setOnClickListener { scan() }
                }
            }
        }
        findViewById<Button>(R.id.secondary).visibility =
            if (state == State.PAIRED || state == State.UNREACHABLE) View.VISIBLE else View.GONE

        for (part in listOf(R.id.status, R.id.paired)) {
            findViewById<View>(part).visibility = if (state == State.PAIRED) View.VISIBLE else View.GONE
        }
        drawStatus()

        showWaiting.run()
    }
}
