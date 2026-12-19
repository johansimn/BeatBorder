package local.beatborder.app

import android.content.Context
import android.graphics.PixelFormat
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.input.InputManager
import android.os.Build
import android.view.Display
import android.view.Gravity
import android.view.WindowManager
import android.widget.FrameLayout
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener

/**
 * The Mac's OverlayWindow on Android: one borderless, transparent, click-through window covering
 * the whole display — status bar, navigation bar, the camera cut-out and the rounded corners
 * included — drawn by its own Flutter engine running the Dart entry point `overlayMain`.
 *
 * Window: TYPE_APPLICATION_OVERLAY, not touchable, not focusable, laid out in screen with no limits
 * and into the cut-out (LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS), sized to the display's real size
 * and resized when it rotates. It sits below the status bar and navigation bar windows, so their
 * icons stay readable on top of the light, like the Mac's overlay below the menu bar.
 *
 * Touches: Android 12+ blocks touches that pass through another app's window unless that window's
 * opacity is at most InputManager.getMaximumObscuringOpacityForTouch() (0.8 by default). The
 * window therefore uses that opacity, so taps reach the apps below; the light is drawn at up to
 * 80 % opacity (reported to Dart as `windowAlpha`).
 *
 * Rendering: a transparent FlutterSurfaceView, its own compositor layer, so the light never goes
 * through an extra full-screen texture copy. Only one Flutter view per engine exists on Android,
 * so unlike the Mac's per-edge Metal strips this is one full-screen surface; the renderer draws
 * only the edges and the rest stays transparent.
 */
class OverlayWindow(service: Context) {
    companion object {
        /** The Dart entry point the overlay engine runs (top level in the app's main library). */
        const val ENTRYPOINT = "overlayMain"

        /** A context for TYPE_APPLICATION_OVERLAY windows on the built-in display (Android 11+). */
        fun windowContext(base: Context): Context {
            if (Build.VERSION.SDK_INT < 30) return base
            val display = base.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY) ?: return base
            return base.createDisplayContext(display)
                .createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null)
        }

        /**
         * Android 12+ blocks touches that pass through another app's window more opaque than
         * InputManager.getMaximumObscuringOpacityForTouch() (0.8 by default). The system clamps a
         * non-touchable TYPE_APPLICATION_OVERLAY to that opacity anyway (asking for 1.0 on the
         * API 35 emulator still gave alpha=0.8 in `dumpsys input`), so ask for exactly that and
         * report it to Dart (`windowAlpha`), which can compensate by brightening the light.
         */
        fun touchPassThroughAlpha(context: Context): Float {
            if (Build.VERSION.SDK_INT < 31) return 1f
            val max = context.getSystemService(InputManager::class.java)?.maximumObscuringOpacityForTouch ?: 0.8f
            return max.coerceIn(0f, 1f)
        }
    }

    private val app = service.applicationContext
    private val context = windowContext(service)
    private val wm = context.getSystemService(WindowManager::class.java)
    private var engine: FlutterEngine? = null
    private var bridge: EngineBridge? = null
    private var view: FlutterView? = null
    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    var firstFrameRendered = false
        private set
    val isShown get() = root != null

    private val firstFrame = object : FlutterUiDisplayListener {
        override fun onFlutterUiDisplayed() {
            firstFrameRendered = true
            GlowController.publish()
        }

        override fun onFlutterUiNoLongerDisplayed() {
            firstFrameRendered = false
        }
    }

    fun show() {
        if (root != null) return
        val loader = FlutterInjector.instance().flutterLoader()
        val entry = DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT)
        val e = BeatBorderApp.engines.createAndRunEngine(FlutterEngineGroup.Options(app).setDartEntrypoint(entry))
        engine = e
        bridge = EngineBridge(app, e.dartExecutor.binaryMessenger, Role.OVERLAY).also { it.attach() }

        val v = FlutterView(context, FlutterSurfaceView(context, true))
        v.addOnFirstFrameRenderedListener(firstFrame)
        v.attachToFlutterEngine(e)
        view = v
        val r = FrameLayout(context)
        r.addView(v, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        val p = layoutParams()
        wm.addView(r, p)
        root = r
        params = p
        e.lifecycleChannel.appIsResumed()
    }

    fun hide() {
        val r = root ?: return
        view?.removeOnFirstFrameRenderedListener(firstFrame)
        view?.detachFromFlutterEngine()
        try { wm.removeViewImmediate(r) } catch (_: IllegalArgumentException) {}
        bridge?.detach()
        engine?.destroy()
        engine = null
        bridge = null
        view = null
        root = null
        params = null
        firstFrameRendered = false
    }

    /** Rotation or a display mode change: cover the display again. */
    fun displayChanged() {
        val r = root ?: return
        val p = params ?: return
        val size = realSize()
        if (p.width != size.x || p.height != size.y) {
            p.width = size.x
            p.height = size.y
            wm.updateViewLayout(r, p)
        }
    }

    fun applyFrameRate() {
        val r = root ?: return
        val p = params ?: return
        p.preferredRefreshRate = GlowController.frameRate
        wm.updateViewLayout(r, p)
    }

    /**
     * "Hide glow in screen recordings". FLAG_SECURE is deliberately not used: Android blacks out a
     * secure window in captures instead of leaving it out, and this window covers the whole screen,
     * so every screenshot and recording turns entirely black (verified on an API 35 emulator: a
     * screencap with FLAG_SECURE on this window was all black except the status bar). Instead Dart
     * gets `screenRecording` from the environment stream (Android 15+) and hides the light while
     * the screen is recorded.
     */
    fun applySecure() {}

    private fun layoutParams(): WindowManager.LayoutParams {
        val size = realSize()
        @Suppress("DEPRECATION")
        val flags = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
            WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
        return WindowManager.LayoutParams(
            size.x, size.y, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, flags, PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = 0
            y = 0
            title = "BeatBorder Light"
            windowAnimations = 0
            alpha = touchPassThroughAlpha(context)
            layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= 30)
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            if (Build.VERSION.SDK_INT >= 30) {
                fitInsetsTypes = 0
                fitInsetsSides = 0
                isFitInsetsIgnoringVisibility = true
            }
            preferredRefreshRate = GlowController.frameRate
        }
    }

    private fun realSize(): Point {
        if (Build.VERSION.SDK_INT >= 30) {
            val b = wm.maximumWindowMetrics.bounds
            return Point(b.width(), b.height())
        }
        val p = Point()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealSize(p)
        return p
    }
}
