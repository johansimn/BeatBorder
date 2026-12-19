package local.beatborder.app

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.function.Consumer

/**
 * System state the light reacts to, like the Mac's LightEngine and OverlayController:
 *
 *  - reduceMotion: Android's "Remove animations" (animator or transition scale 0), the counterpart
 *    of Reduce Motion; the light treats it like Reduce Flashing. Android has no "Dim flashing
 *    lights" setting, so dimFlashingLights is null.
 *  - powerSave (Battery Saver, the Mac's Low Power Mode: cap at 30 fps) and thermal (nominal, fair,
 *    serious, critical; serious and above cap at 60 fps), with Android's raw thermalStatus.
 *  - screenRecording (Android 15+, null before): a recording or cast shows BeatBorder's windows.
 *    With "Hide glow in screen recordings" on, the light hides while it's true.
 *  - screenOn / locked: nothing to draw on a dark or locked screen (the Mac stops on lock).
 *  - appVisible: BeatBorder's own UI is in front.
 *
 * Watches only while a Dart engine listens. Main thread only.
 */
object EnvironmentMonitor {
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private var watching = false
    private var appVisible = false
    private var screenRecording: Boolean? = null
    private var last: Map<String, Any?>? = null

    fun install(context: Context) {
        app = context.applicationContext
        Hub.snapshots[Stream.ENVIRONMENT] = { snapshot().also { last = it } }
        Hub.watch(Stream.ENVIRONMENT) { n -> if (n > 0) start() else stop() }
    }

    fun setAppVisible(visible: Boolean) {
        appVisible = visible
        changed()
    }

    private val observer = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) = changed()
    }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = changed()
    }

    private val thermalListener = PowerManager.OnThermalStatusChangedListener { changed() }

    private val recordingListener = Consumer<Int> { state ->
        main.post {
            screenRecording = state == WindowManager.SCREEN_RECORDING_STATE_VISIBLE
            changed()
        }
    }

    private fun start() {
        if (watching) return
        watching = true
        val cr = app.contentResolver
        for (key in listOf(Settings.Global.ANIMATOR_DURATION_SCALE, Settings.Global.TRANSITION_ANIMATION_SCALE)) {
            cr.registerContentObserver(Settings.Global.getUriFor(key), false, observer)
        }
        val filter = IntentFilter().apply {
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else app.registerReceiver(receiver, filter)
        app.getSystemService(PowerManager::class.java).addThermalStatusListener(app.mainExecutor, thermalListener)
        if (Build.VERSION.SDK_INT >= 35) {
            try {
                val initial = app.getSystemService(WindowManager::class.java).addScreenRecordingCallback(app.mainExecutor, recordingListener)
                screenRecording = initial == WindowManager.SCREEN_RECORDING_STATE_VISIBLE
            } catch (_: Exception) {
                screenRecording = null
            }
        }
        changed()
    }

    private fun stop() {
        if (!watching) return
        watching = false
        app.contentResolver.unregisterContentObserver(observer)
        try { app.unregisterReceiver(receiver) } catch (_: IllegalArgumentException) {}
        app.getSystemService(PowerManager::class.java).removeThermalStatusListener(thermalListener)
        if (Build.VERSION.SDK_INT >= 35) {
            try { app.getSystemService(WindowManager::class.java).removeScreenRecordingCallback(recordingListener) } catch (_: Exception) {}
        }
        screenRecording = null
    }

    private fun changed() {
        if (!::app.isInitialized) return
        val now = snapshot()
        if (now == last) return
        last = now
        Hub.emit(Stream.ENVIRONMENT, now)
    }

    fun snapshot(): Map<String, Any?> {
        val cr = app.contentResolver
        val animator = Settings.Global.getFloat(cr, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        val transition = Settings.Global.getFloat(cr, Settings.Global.TRANSITION_ANIMATION_SCALE, 1f)
        val pm = app.getSystemService(PowerManager::class.java)
        val thermal = pm.currentThermalStatus
        val locked = app.getSystemService(KeyguardManager::class.java).isKeyguardLocked
        return mapOf(
            "reduceMotion" to (animator == 0f || transition == 0f),
            "animationsDisabled" to (animator == 0f),
            "dimFlashingLights" to null,
            "powerSave" to pm.isPowerSaveMode,
            "thermal" to when (thermal) {
                PowerManager.THERMAL_STATUS_NONE -> "nominal"
                PowerManager.THERMAL_STATUS_LIGHT, PowerManager.THERMAL_STATUS_MODERATE -> "fair"
                PowerManager.THERMAL_STATUS_SEVERE -> "serious"
                else -> "critical"
            },
            "thermalStatus" to thermal,
            "screenRecording" to screenRecording,
            "screenOn" to pm.isInteractive,
            "locked" to locked,
            "appVisible" to appVisible,
        )
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "get" -> result.success(snapshot())
            else -> return false
        }
        return true
    }
}
