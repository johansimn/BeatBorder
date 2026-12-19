package local.beatborder.app

import android.content.Context
import android.graphics.Point
import android.graphics.RectF
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Choreographer
import android.view.Display
import android.view.RoundedCorner
import android.view.WindowManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The display's geometry for the shader, the Android counterpart of what the Mac's GlowView reads
 * from NSScreen: size, scale, the screen's own rounded corners (the Mac uses 11 pt on built-in
 * displays), the camera cut-out (the Mac's notch rect), refresh rate and rotation. All in physical
 * pixels of the display as currently rotated, top-left origin; `devicePixelRatio` converts to
 * Flutter's logical pixels (the overlay covers the display exactly, so they line up 1:1).
 *
 * Frame pacing: the Mac measures when frames really reach the screen (Metal presented handlers).
 * On Android 13+ `presentDelayNs` is the median of Choreographer's expected-presentation minus
 * frame time (how long after a vsync a frame started then is shown); null before 13. Dart adds it
 * to a frame's vsync time to animate for the moment the frame is seen.
 */
object DisplayInfo {
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private var watching = false
    private var presentDelayNs: Long? = null
    private var measuring = false
    private var last: Map<String, Any?>? = null

    fun install(context: Context) {
        app = context.applicationContext
        Hub.snapshots[Stream.DISPLAY] = { snapshot().also { last = it } }
        Hub.watch(Stream.DISPLAY) { n -> if (n > 0) start() else stop() }
    }

    private val listener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            if (displayId != Display.DEFAULT_DISPLAY) return
            changed()
            measurePresentDelay()
        }
    }

    private fun start() {
        if (watching) return
        watching = true
        app.getSystemService(DisplayManager::class.java).registerDisplayListener(listener, main)
        measurePresentDelay()
        changed()
    }

    private fun stop() {
        if (!watching) return
        watching = false
        app.getSystemService(DisplayManager::class.java).unregisterDisplayListener(listener)
    }

    private fun changed() {
        val now = snapshot()
        if (now == last) return
        last = now
        Hub.emit(Stream.DISPLAY, now)
    }

    private fun display(): Display = app.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)

    fun snapshot(): Map<String, Any?> {
        val d = display()
        val ctx = app.createDisplayContext(d)
        val size = Point()
        if (Build.VERSION.SDK_INT >= 30) {
            val b = OverlayWindow.windowContext(app).getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
            size.set(b.width(), b.height())
        } else {
            @Suppress("DEPRECATION")
            d.getRealSize(size)
        }
        val density = ctx.resources.displayMetrics.density
        val corners = mutableMapOf<String, Any?>()
        var cornerSource = "none"
        if (Build.VERSION.SDK_INT >= 31) {
            val names = mapOf(
                RoundedCorner.POSITION_TOP_LEFT to "topLeft", RoundedCorner.POSITION_TOP_RIGHT to "topRight",
                RoundedCorner.POSITION_BOTTOM_RIGHT to "bottomRight", RoundedCorner.POSITION_BOTTOM_LEFT to "bottomLeft",
            )
            for ((pos, name) in names) {
                val c = d.getRoundedCorner(pos)
                corners[name] = (c?.radius ?: 0).toDouble()
                if (c != null && c.radius > 0) cornerSource = "system"
            }
        } else {
            for (name in listOf("topLeft", "topRight", "bottomRight", "bottomLeft")) corners[name] = 0.0
        }
        val cutout = d.cutout
        fun rectMap(l: Float, t: Float, r: Float, b: Float) =
            mapOf("left" to l.toDouble(), "top" to t.toDouble(), "right" to r.toDouble(), "bottom" to b.toDouble())
        val bounding = cutout?.boundingRects?.filter { !it.isEmpty }?.map {
            rectMap(it.left.toFloat(), it.top.toFloat(), it.right.toFloat(), it.bottom.toFloat())
        } ?: emptyList()
        // The bounding rects are padded out to the whole status-bar height; the cut-out's own
        // path (Android 12+) is the real camera hole or notch, which is what the light wraps.
        var shapes = bounding
        var kind = if (bounding.isEmpty()) "none" else "cutout"
        if (Build.VERSION.SDK_INT >= 31) {
            val path = cutout?.cutoutPath
            if (path != null && !path.isEmpty) {
                val b = RectF()
                path.computeBounds(b, true)
                if (b.width() > 0 && b.height() > 0) {
                    shapes = listOf(rectMap(b.left, b.top, b.right, b.bottom))
                    val touchesEdge = b.top <= 1f || b.left <= 1f || b.right >= size.x - 1 || b.bottom >= size.y - 1
                    kind = when {
                        touchesEdge -> "notch"
                        kotlin.math.abs(b.width() - b.height()) <= 0.15f * b.height() -> "hole"
                        else -> "pill"
                    }
                }
            }
        }
        val safe = cutout?.let {
            mapOf("left" to it.safeInsetLeft.toDouble(), "top" to it.safeInsetTop.toDouble(),
                "right" to it.safeInsetRight.toDouble(), "bottom" to it.safeInsetBottom.toDouble())
        } ?: mapOf("left" to 0.0, "top" to 0.0, "right" to 0.0, "bottom" to 0.0)
        val mode = d.mode
        val rates = d.supportedModes
            .filter { it.physicalWidth == mode.physicalWidth && it.physicalHeight == mode.physicalHeight }
            .map { it.refreshRate.toDouble() }.distinct().sorted()
        return mapOf(
            "widthPx" to size.x.toDouble(),
            "heightPx" to size.y.toDouble(),
            "devicePixelRatio" to density.toDouble(),
            "rotation" to d.rotation * 90,
            "refreshRate" to d.refreshRate.toDouble(),
            "maxRefreshRate" to (rates.maxOrNull() ?: d.refreshRate.toDouble()),
            "supportedRefreshRates" to rates,
            "cornerRadii" to corners,
            "cornerSource" to cornerSource,
            "cornerCurve" to "circular",
            "cutouts" to shapes,
            "cutoutBoundingRects" to bounding,
            "cutoutKind" to kind,
            "safeInsets" to safe,
            "hdr" to d.isHdr,
            "wideColorGamut" to d.isWideColorGamut,
            "appVsyncOffsetNs" to d.appVsyncOffsetNanos,
            "presentationDeadlineNs" to d.presentationDeadlineNanos,
            "presentDelayNs" to presentDelayNs,
            "windowAlpha" to OverlayWindow.touchPassThroughAlpha(app).toDouble(),
            // The overlay window always covers the whole display.
            "fullScreen" to true,
        )
    }

    /** Samples a dozen vsyncs (Android 13+) for the vsync → on-screen delay. */
    private fun measurePresentDelay() {
        if (Build.VERSION.SDK_INT < 33 || measuring) return
        measuring = true
        val samples = mutableListOf<Long>()
        val chor = Choreographer.getInstance()
        val cb = object : Choreographer.VsyncCallback {
            override fun onVsync(data: Choreographer.FrameData) {
                val delay = data.preferredFrameTimeline.expectedPresentationTimeNanos - data.frameTimeNanos
                if (delay in 1..200_000_000) samples += delay
                if (samples.size < 12 && watching) {
                    chor.postVsyncCallback(this)
                    return
                }
                measuring = false
                if (samples.isNotEmpty()) {
                    presentDelayNs = samples.sorted()[samples.size / 2]
                    changed()
                }
            }
        }
        chor.postVsyncCallback(cb)
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "get" -> result.success(snapshot().also { last = it })
            else -> return false
        }
        return true
    }
}
