package local.beatborder.app

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.max

/**
 * The Mac's mini player (MiniPlayer.swift): a small floating now-playing card, 320 × 96 dp, shown
 * while the light is on and "Mini player" is enabled. Artwork with an accent glow, title, artist,
 * a progress bar that ticks once a second only while playing, and previous / play-pause / next; when
 * nothing plays, "Open Spotify" (or Apple Music). Drag it anywhere; it remembers where. Long-press
 * for the Mac's context menu (Hide Mini Player, Open …); the × hides it.
 *
 * Native rather than Flutter: an Android FlutterEngine renders into exactly one FlutterView (the
 * embedding has no multi-view support), and that view is the full-screen light. A second engine
 * just for this card would cost tens of MB; the now-playing data lives natively anyway.
 */
@SuppressLint("ViewConstructor")
class MiniPlayerWindow(service: Context) {
    private val context: Context = ContextThemeWrapper(OverlayWindow.windowContext(service), android.R.style.Theme_DeviceDefault)
    private val wm = context.getSystemService(WindowManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Float) = v * density
    private fun dpi(v: Float) = (v * density + 0.5f).toInt()
    private val dark = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    private val primary = if (dark) Color.WHITE else Color.argb(235, 20, 20, 24)
    private val secondary = if (dark) Color.argb(160, 255, 255, 255) else Color.argb(150, 20, 20, 24)
    private val margin = dpi(14f)   // room for the shadow inside the window

    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private var accent = GlowController.miniPlayerAccent
    val isShown get() = root != null

    private lateinit var card: LinearLayout
    private lateinit var art: ImageView
    private lateinit var title: TextView
    private lateinit var artist: TextView
    private lateinit var progressRow: LinearLayout
    private lateinit var elapsed: TextView
    private lateinit var total: TextView
    private lateinit var bar: ProgressBarView
    private lateinit var controls: LinearLayout
    private lateinit var playPause: ImageView
    private lateinit var openButton: TextView
    private lateinit var cardBackground: GradientDrawable

    private val nowPlayingListener: () -> Unit = { update() }
    private val ticker = object : Runnable {
        override fun run() {
            updateProgress()
            if (NowPlaying.activeTrack()?.isPlaying == true) main.postDelayed(this, 1000)
        }
    }

    fun show() {
        if (root != null) return
        val r = build()
        val p = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            title = "BeatBorder Mini Player"
            windowAnimations = android.R.style.Animation_Toast
        }
        val (x, y) = savedPosition()
        p.x = x
        p.y = y
        wm.addView(r, p)
        root = r
        params = p
        NowPlaying.addListener(nowPlayingListener)
        update()
        keepOnScreen()
    }

    fun hide() {
        val r = root ?: return
        NowPlaying.removeListener(nowPlayingListener)
        main.removeCallbacks(ticker)
        try { wm.removeViewImmediate(r) } catch (_: IllegalArgumentException) {}
        root = null
        params = null
    }

    fun setAccent(color: Int) {
        accent = color or 0xFF000000.toInt()
        if (root == null) return
        applyAccent()
    }

    /** After rotation or a display change, bring the card back onto the screen. */
    fun keepOnScreen() {
        val r = root ?: return
        val p = params ?: return
        val b = screenBounds()
        val w = max(r.width, dpi(320f) + 2 * margin)
        val h = max(r.height, dpi(96f) + 2 * margin)
        val nx = p.x.coerceIn(0, max(0, b.first - w))
        val ny = p.y.coerceIn(0, max(0, b.second - h))
        if (nx != p.x || ny != p.y) {
            p.x = nx
            p.y = ny
            wm.updateViewLayout(r, p)
        }
    }

    // MARK: Building

    @SuppressLint("ClickableViewAccessibility")
    private fun build(): FrameLayout {
        val r = FrameLayout(context)
        r.setPadding(margin, margin, margin, margin)
        r.clipToPadding = false
        r.contentDescription = context.getString(R.string.mini_player)

        card = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dpi(12f), dpi(12f), dpi(12f), dpi(12f))
            cardBackground = GradientDrawable().apply {
                cornerRadius = dp(22f)
                // Nearly opaque: Android can't blur what's behind an overlay window's rounded card
                // (the Mac's Liquid Glass), and text behind it must not show through.
                setColor(if (dark) Color.argb(246, 30, 30, 36) else Color.argb(250, 246, 246, 250))
            }
            background = cardBackground
            elevation = dp(10f)
            outlineProvider = ViewOutlineProvider.BACKGROUND
        }
        r.addView(card, FrameLayout.LayoutParams(dpi(320f), dpi(96f)))

        art = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            clipToOutline = true
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, dp(12f))
            }
            elevation = dp(8f)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        card.addView(art, LinearLayout.LayoutParams(dpi(70f), dpi(70f)))

        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dpi(12f), 0, 0, 0)
        }
        card.addView(column, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        title = text(13f, primary, bold = true)
        artist = text(11f, secondary)
        column.addView(title)
        column.addView(artist, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dpi(2f) })

        progressRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        }
        elapsed = text(9f, secondary, mono = true)
        total = text(9f, secondary, mono = true)
        bar = ProgressBarView(context)
        progressRow.addView(elapsed)
        progressRow.addView(bar, LinearLayout.LayoutParams(0, dpi(4f), 1f).apply { leftMargin = dpi(6f); rightMargin = dpi(6f) })
        progressRow.addView(total)
        column.addView(progressRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dpi(4f) })

        controls = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        controls.addView(iconButton(R.drawable.ic_mp_previous, R.string.previous_track, 14f) { NowPlaying.command("previous", null) })
        playPause = iconButton(R.drawable.ic_mp_play, R.string.play, 18f) { NowPlaying.command("playPause", null) }
        controls.addView(playPause)
        controls.addView(iconButton(R.drawable.ic_mp_next, R.string.next_track, 14f) { NowPlaying.command("next", null) })
        column.addView(controls, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dpi(26f)).apply { topMargin = dpi(1f) })

        openButton = text(12f, primary, bold = true).apply {
            setPadding(dpi(10f), dpi(3f), dpi(10f), dpi(3f))
            background = GradientDrawable().apply { cornerRadius = dp(8f); setColor(Color.argb(40, 128, 128, 128)) }
            isClickable = true
            setOnClickListener { NowPlaying.openPlayer() }
        }
        column.addView(openButton, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dpi(4f) })

        val close = ImageView(context).apply {
            setImageResource(R.drawable.ic_mp_close)
            contentDescription = context.getString(R.string.mini_player_hide)
            setOnClickListener { SettingsStore.set("miniPlayer", false) }
            elevation = dp(12f)
        }
        r.addView(close, FrameLayout.LayoutParams(dpi(22f), dpi(22f)).apply { leftMargin = margin - dpi(6f); topMargin = margin - dpi(6f) })

        // Drag anywhere on the card; long-press for the menu.
        val slop = ViewConfiguration.get(context).scaledTouchSlop
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var dragging = false
        val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
            override fun onLongPress(e: MotionEvent) { if (!dragging) showMenu() }
        })
        card.setOnTouchListener { _, e ->
            gestures.onTouchEvent(e)
            val p = params ?: return@setOnTouchListener false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY; startX = p.x; startY = p.y; dragging = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && (abs(dx) > slop || abs(dy) > slop)) dragging = true
                    if (dragging) {
                        p.x = startX + dx.toInt()
                        p.y = startY + dy.toInt()
                        root?.let { wm.updateViewLayout(it, p) }
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (dragging) {
                    keepOnScreen()
                    SettingsStore.set(mapOf("miniPlayerX" to (p.x / density).toDouble(), "miniPlayerY" to (p.y / density).toDouble()), SettingsStore.ORIGIN_NATIVE)
                }
            }
            true
        }
        applyAccent()
        return r
    }

    private fun text(sp: Float, color: Int, bold: Boolean = false, mono: Boolean = false) = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sp)
        setTextColor(color)
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        includeFontPadding = false
        typeface = when {
            bold -> Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            else -> Typeface.DEFAULT
        }
        if (mono) fontFeatureSettings = "tnum"
    }

    private fun iconButton(icon: Int, label: Int, sizeDp: Float, action: () -> Unit) = ImageView(context).apply {
        setImageResource(icon)
        imageTintList = ColorStateList.valueOf(primary)
        contentDescription = context.getString(label)
        scaleType = ImageView.ScaleType.CENTER_INSIDE
        val pad = dpi((30f - sizeDp) / 2)
        setPadding(pad, pad, pad, pad)
        layoutParams = LinearLayout.LayoutParams(dpi(30f), dpi(30f)).apply { rightMargin = dpi(10f) }
        background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(Color.TRANSPARENT) }
        isClickable = true
        setOnClickListener { action() }
    }

    private fun showMenu() {
        val anchor = card
        val menu = PopupMenu(context, anchor)
        menu.menu.add(0, 1, 0, context.getString(R.string.mini_player_hide))
        val player = NowPlaying.preferredPlayer()
        if (player != null) menu.menu.add(0, 2, 1, "Open ${player.displayName}")
        menu.setOnMenuItemClickListener {
            when (it.itemId) {
                1 -> SettingsStore.set("miniPlayer", false)
                2 -> NowPlaying.openPlayer()
            }
            true
        }
        try { menu.show() } catch (_: Exception) {}
    }

    private fun applyAccent() {
        cardBackground.setStroke(dpi(1f), Color.argb(51, Color.red(accent), Color.green(accent), Color.blue(accent)))
        art.outlineSpotShadowColor = accent
        art.outlineAmbientShadowColor = accent
        bar.accent = accent
        bar.invalidate()
    }

    // MARK: Content

    private fun update() {
        if (root == null) return
        val t = NowPlaying.activeTrack()
        val running = NowPlaying.activeRunning()
        val player = t?.player ?: NowPlaying.preferredPlayer() ?: NowPlaying.activePlayer
        title.text = t?.title ?: if (running) "Nothing playing" else "${player.displayName} isn't open"
        artist.text = t?.artist ?: "BeatBorder"
        val artwork = NowPlaying.activeArtwork()
        if (artwork != null) {
            art.setImageBitmap(artwork)
            art.imageTintList = null
            art.background = null
            art.scaleType = ImageView.ScaleType.CENTER_CROP
        } else {
            art.setImageResource(R.drawable.ic_mp_note)
            art.imageTintList = ColorStateList.valueOf(secondary)
            art.scaleType = ImageView.ScaleType.CENTER
            art.background = GradientDrawable().apply {
                cornerRadius = dp(12f)
                setColor(if (dark) Color.rgb(58, 58, 66) else Color.rgb(228, 228, 234))
            }
        }
        val hasTrack = t != null
        progressRow.visibility = if (hasTrack) View.VISIBLE else View.GONE
        controls.visibility = if (hasTrack) View.VISIBLE else View.GONE
        val canOpen = !hasTrack && !running && NowPlaying.preferredPlayer() != null
        openButton.visibility = if (canOpen) View.VISIBLE else View.GONE
        openButton.text = "Open ${player.displayName}"
        val playing = t?.isPlaying == true
        playPause.setImageResource(if (playing) R.drawable.ic_mp_pause else R.drawable.ic_mp_play)
        playPause.contentDescription = context.getString(if (playing) R.string.pause else R.string.play)
        main.removeCallbacks(ticker)
        updateProgress()
        if (playing) main.postDelayed(ticker, 1000)
    }

    private fun updateProgress() {
        val t = NowPlaying.activeTrack() ?: return
        val pos = t.positionAt(System.nanoTime())
        elapsed.text = format(pos)
        total.text = format(t.durationMs)
        bar.fraction = if (t.durationMs > 0) (pos.toFloat() / t.durationMs).coerceIn(0f, 1f) else 0f
        bar.invalidate()
        progressRow.contentDescription = "${context.getString(R.string.playback_position)}: ${format(pos)} of ${format(t.durationMs)}"
    }

    private fun format(ms: Long): String {
        val s = max(ms, 0) / 1000
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, (s / 60) % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
    }

    // MARK: Position

    private fun screenBounds(): Pair<Int, Int> {
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val b = wm.maximumWindowMetrics.bounds
            return b.width() to b.height()
        }
        val p = android.graphics.Point()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealSize(p)
        return p.x to p.y
    }

    /** Saved position (dp), else the Mac's default: the top-right corner, below the status bar. */
    private fun savedPosition(): Pair<Int, Int> {
        val x = SettingsStore.double("miniPlayerX")
        val y = SettingsStore.double("miniPlayerY")
        if (x != null && y != null) return (x * density).toInt() to (y * density).toInt()
        val (w, _) = screenBounds()
        return (w - dpi(320f) - 2 * margin - dpi(6f)) to dpi(40f)
    }

    /** Capsule track with the accent-coloured elapsed part. */
    private class ProgressBarView(context: Context) : View(context) {
        var fraction = 0f
        var accent = Color.WHITE
        private val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)

        override fun onDraw(canvas: android.graphics.Canvas) {
            val h = height.toFloat()
            val r = h / 2
            paint.color = Color.argb(38, 128, 128, 128)
            canvas.drawRoundRect(0f, 0f, width.toFloat(), h, r, r, paint)
            paint.color = accent
            canvas.drawRoundRect(0f, 0f, width * fraction, h, r, r, paint)
        }
    }
}
