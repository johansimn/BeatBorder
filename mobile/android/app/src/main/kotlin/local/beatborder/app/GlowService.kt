package local.beatborder.app

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Starts and stops the light like the Mac's OverlayController: the light is on exactly while the
 * `enabled` setting is on and Android lets BeatBorder draw over other apps. Main thread only.
 *
 * States: off · starting · on · stopping (fading out) · needsOverlayPermission · blocked (Android
 * refused to start the service from the background; opening the app or the tile retries).
 */
object GlowController {
    private lateinit var app: Context
    var service: GlowService? = null
        internal set
    var state = "off"
        private set
    /** Frame rate the overlay engine asked for (0 = no preference). */
    var frameRate = 0f
        private set
    /** Album accent for the mini player (the Mac uses the palette's first colour), set by Dart. */
    var miniPlayerAccent = Color.WHITE
        private set

    fun install(context: Context) {
        app = context.applicationContext
        SettingsStore.addListener { changes, _ -> if ("enabled" in changes) sync(app) }
        Hub.snapshots[Stream.GLOW] = { snapshot() }
    }

    /**
     * Makes the service match the setting. Returns false when the light should be on but can't be
     * started from here (no overlay permission, or a background start Android refused).
     */
    fun sync(context: Context): Boolean {
        if (!SettingsStore.bool("enabled")) {
            if (service == null) setState("off")
            return true   // a running service fades out and stops by itself
        }
        if (!Settings.canDrawOverlays(context)) {
            setState("needsOverlayPermission")
            return false
        }
        if (service != null) return true
        return try {
            context.startForegroundService(Intent(context, GlowService::class.java))
            setState("starting")
            true
        } catch (e: Exception) {
            // ForegroundServiceStartNotAllowedException (Android 12+) or IllegalStateException.
            setState("blocked")
            false
        }
    }

    internal fun setState(s: String) {
        if (s == state) return
        state = s
        publish()
    }

    fun publish() = Hub.emit(Stream.GLOW, snapshot())

    fun snapshot(): Map<String, Any?> = mapOf(
        "state" to state,
        "inApp" to false,
        "overlayEngineRunning" to (service?.overlay?.isShown == true),
        "firstFrameRendered" to (service?.overlay?.firstFrameRendered == true),
        "windowAlpha" to OverlayWindow.touchPassThroughAlpha(app).toDouble(),
        "miniPlayerShown" to (service?.miniPlayer?.isShown == true),
        "frameRate" to frameRate.toDouble(),
    )

    fun handle(context: Context, bridge: EngineBridge, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "getState" -> result.success(snapshot())
            "setFrameRate" -> {
                frameRate = (call.argument<Number>("fps")?.toFloat() ?: 0f).coerceIn(0f, 480f)
                service?.overlay?.applyFrameRate()
                result.success(null)
            }
            "setMiniPlayerAccent" -> {
                miniPlayerAccent = call.argument<Number>("color")?.toInt() ?: Color.WHITE
                service?.miniPlayer?.setAccent(miniPlayerAccent)
                result.success(null)
            }
            else -> return false
        }
        return true
    }
}

/**
 * Foreground service that owns the light while it's on: the full-screen overlay window and its
 * Flutter engine (Dart `overlayMain`, the app's brain while the light is on), the mini player,
 * system-audio capture and the now-playing monitor. Turning the light off lets the light fade
 * (2.2 s, like the Mac) and then removes everything: off means nothing drawn and nothing running.
 *
 * Foreground service types: specialUse for drawing the light (Android 14+), plus mediaProjection
 * while capturing the music apps' audio or microphone while listening to the room.
 */
class GlowService : Service(), SettingsStore.Listener {
    companion object {
        const val ACTION_LIGHT_OFF = "local.beatborder.app.LIGHT_OFF"
        const val ACTION_PROJECTION = "local.beatborder.app.PROJECTION"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_RESULT_DATA = "resultData"
        const val NOTIFICATION_ID = 1
        private const val FADE_OUT_MS = 2200L

        private val baseType: Int
            get() = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
    }

    var overlay: OverlayWindow? = null
        private set
    var miniPlayer: MiniPlayerWindow? = null
        private set
    private val handler = Handler(Looper.getMainLooper())
    private var teardown: Runnable? = null
    private var captureType = 0
    private var inForeground = false

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            overlay?.displayChanged()
            miniPlayer?.keepOnScreen()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        GlowController.service = this
        SettingsStore.addListener(this)
        NowPlaying.acquire(this)
        getSystemService(DisplayManager::class.java).registerDisplayListener(displayListener, handler)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // startForeground first: Android allows only a few seconds after startForegroundService.
        if (!inForeground) startForegroundWith(captureType)
        when (intent?.action) {
            ACTION_LIGHT_OFF -> SettingsStore.set("enabled", false)
            ACTION_PROJECTION -> {
                val code = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
                @Suppress("DEPRECATION")
                val data: Intent? = if (Build.VERSION.SDK_INT >= 33)
                    intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
                else intent.getParcelableExtra(EXTRA_RESULT_DATA)
                if (data != null) AudioCapture.projectionGranted(this, code, data)
            }
        }
        if (SettingsStore.bool("enabled")) lightOn() else scheduleTeardown(if (overlay?.isShown == true) FADE_OUT_MS else 0)
        AudioCapture.serviceStarted(this)
        return START_STICKY
    }

    private fun startForegroundWith(extraType: Int): Boolean {
        return try {
            val types = baseType or extraType
            startForeground(NOTIFICATION_ID, Notifications.build(this), types)
            inForeground = true
            true
        } catch (e: Exception) {
            // SecurityException: a capture type without its consent or permission (or while in the
            // background for microphone). Keep running as a plain light.
            if (extraType != 0) startForegroundWith(0) && false else false
        }
    }

    /**
     * Adds (or drops, with 0) the capture type: ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
     * or FOREGROUND_SERVICE_TYPE_MICROPHONE. Must happen before the projection or mic is used.
     */
    fun setCaptureType(type: Int): Boolean {
        if (type == captureType && inForeground) return true
        val ok = startForegroundWith(type)
        captureType = if (ok) type else 0
        return ok
    }

    fun updateNotification() {
        if (!inForeground) return
        getSystemService(android.app.NotificationManager::class.java)
            .notify(NOTIFICATION_ID, Notifications.build(this))
    }

    private fun lightOn() {
        cancelTeardown()
        if (overlay == null) overlay = OverlayWindow(this)
        overlay?.show()
        updateMiniPlayer()
        GlowController.setState("on")
        GlowController.publish()
    }

    private fun scheduleTeardown(delayMs: Long) {
        if (teardown != null) return
        GlowController.setState(if (delayMs > 0) "stopping" else "off")
        val work = Runnable {
            teardown = null
            if (!SettingsStore.bool("enabled")) stopSelf()
        }
        teardown = work
        handler.postDelayed(work, delayMs)
    }

    private fun cancelTeardown() {
        teardown?.let { handler.removeCallbacks(it) }
        teardown = null
    }

    private fun updateMiniPlayer() {
        val want = SettingsStore.bool("miniPlayer") && SettingsStore.bool("enabled")
        if (want && miniPlayer == null) {
            miniPlayer = MiniPlayerWindow(this).also { it.show() }
        } else if (!want && miniPlayer != null) {
            miniPlayer?.hide()
            miniPlayer = null
        }
        GlowController.publish()
    }

    override fun onSettingsChanged(changes: Map<String, Any?>, origin: String) {
        if ("enabled" in changes) {
            if (SettingsStore.bool("enabled")) lightOn() else scheduleTeardown(FADE_OUT_MS)
        }
        if ("miniPlayer" in changes || "enabled" in changes) updateMiniPlayer()
        if ("hideFromCapture" in changes) overlay?.applySecure()
    }

    override fun onDestroy() {
        cancelTeardown()
        GlowController.service = null
        SettingsStore.removeListener(this)
        getSystemService(DisplayManager::class.java).unregisterDisplayListener(displayListener)
        AudioCapture.serviceStopped()
        miniPlayer?.hide()
        miniPlayer = null
        overlay?.hide()
        overlay = null
        NowPlaying.release(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        inForeground = false
        GlowController.setState(if (SettingsStore.bool("enabled")) "blocked" else "off")
        if (SettingsStore.bool("enabled")) GlowController.sync(this)
        super.onDestroy()
    }
}
