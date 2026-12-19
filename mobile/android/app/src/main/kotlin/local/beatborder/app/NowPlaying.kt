package local.beatborder.app

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max

/**
 * The Mac's NowPlayingMonitor on Android: what Spotify or Apple Music is playing, its album art,
 * and play / pause / skip / seek, read from their media sessions (MediaSessionManager, which needs
 * "Notification access" for MediaListenerService). Sessions report changes themselves, so unlike
 * the Mac's Apple Events nothing is polled.
 *
 * Which app drives the light follows the Mac exactly: the one chosen in "Music from", or in
 * Automatic the one playing (the most recently started if both are), else the one played last,
 * else whichever has a session, else Apple Music when only it is installed.
 *
 * Runs only while someone needs it: the light's service, or a Dart engine listening to the
 * now-playing stream. Main thread only.
 */
object NowPlaying {
    class Track(
        val player: Player,
        val id: String,
        val title: String,
        val artist: String,
        val album: String,
        val isPlaying: Boolean,
        val durationMs: Long,
        val positionMs: Long,
        val positionAtNs: Long,
        val speed: Float,
    ) {
        /** Playback position extrapolated to `ns` (System.nanoTime), like TrackInfo.position(at:). */
        fun positionAt(ns: Long): Long {
            if (!isPlaying) return positionMs
            val p = positionMs + ((ns - positionAtNs) / 1_000_000.0 * speed).toLong()
            return if (durationMs > 0) p.coerceAtMost(durationMs) else p
        }

        /** TrackInfo's == : same app, same track, same playing state, same title. */
        fun same(o: Track?) = o != null && player == o.player && id == o.id && isPlaying == o.isPlaying && title == o.title

        fun toMap(): Map<String, Any?> = mapOf(
            "player" to player.id,
            "package" to player.packageName,
            "id" to id,
            "title" to title,
            "artist" to artist,
            "album" to album,
            "isPlaying" to isPlaying,
            "durationMs" to durationMs,
            "positionMs" to positionMs,
            "positionTimeNs" to positionAtNs,
            "speed" to speed.toDouble(),
        )
    }

    private class State {
        var controller: MediaController? = null
        var callback: MediaController.Callback? = null
        var running = false
        var track: Track? = null
        var lastPlaying = -1L      // when it was last seen playing (nanoTime)
        var startedPlaying = -1L   // when it last went from not playing to playing
        var artworkKey: String? = null
        var artworkPng: ByteArray? = null
        var artworkBitmap: Bitmap? = null
    }

    private const val ARTWORK_MAX_PX = 600

    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "bb-artwork").apply { priority = Thread.MIN_PRIORITY } }
    private val consumers = mutableSetOf<Any>()
    private val listeners = mutableListOf<() -> Unit>()
    private val states = Player.entries.associateWith { State() }
    private var monitoring = false
    private var access = false
    private var sessionsListener: MediaSessionManager.OnActiveSessionsChangedListener? = null
    private var lastPublishedTrackKey: String? = null
    private var lastSentArtworkKey: String? = null
    private val dartToken = Any()

    var activePlayer = Player.SPOTIFY
        private set

    fun install(context: Context) {
        app = context.applicationContext
        Hub.snapshots[Stream.NOW_PLAYING] = { snapshot(includeArtwork = true, seek = false, trackChanged = false) }
        Hub.watch(Stream.NOW_PLAYING) { n -> if (n > 0) acquire(dartToken) else release(dartToken) }
        SettingsStore.addListener { changes, _ ->
            if ("musicSource" in changes) {
                val before = activePlayer
                chooseActive()
                if (before != activePlayer) publish(false)
            }
        }
    }

    fun addListener(l: () -> Unit) { listeners += l }
    fun removeListener(l: () -> Unit) { listeners -= l }

    fun acquire(token: Any) {
        consumers += token
        if (!monitoring) start()
    }

    fun release(token: Any) {
        consumers -= token
        if (consumers.isEmpty() && monitoring) stop()
    }

    private val component get() = ComponentName(app, MediaListenerService::class.java)

    fun hasAccess(context: Context): Boolean =
        context.getSystemService(NotificationManager::class.java).isNotificationListenerAccessGranted(
            ComponentName(context, MediaListenerService::class.java))

    /** Notification access was granted or withdrawn (or might have been). */
    fun accessChanged() {
        if (!::app.isInitialized) return
        main.post {
            val now = hasAccess(app)
            if (now == access) return@post
            if (monitoring) { stop(); start() } else access = now
            publish(false)
        }
    }

    private fun start() {
        monitoring = true
        access = hasAccess(app)
        if (!access) { publish(false); return }
        val msm = app.getSystemService(MediaSessionManager::class.java)
        val l = MediaSessionManager.OnActiveSessionsChangedListener { sessionsChanged(it) }
        try {
            msm.addOnActiveSessionsChangedListener(l, component, main)
            sessionsListener = l
            sessionsChanged(msm.getActiveSessions(component))
        } catch (_: SecurityException) {
            access = false
            publish(false)
        }
    }

    private fun stop() {
        monitoring = false
        sessionsListener?.let { app.getSystemService(MediaSessionManager::class.java).removeOnActiveSessionsChangedListener(it) }
        sessionsListener = null
        for (st in states.values) {
            st.callback?.let { st.controller?.unregisterCallback(it) }
            st.controller = null
            st.callback = null
            st.running = false
            st.track = null
        }
        publish(false)
    }

    private fun sessionsChanged(controllers: List<MediaController>?) {
        for (p in Player.entries) {
            val st = states.getValue(p)
            val c = controllers?.firstOrNull { it.packageName == p.packageName }
            if (c?.sessionToken != st.controller?.sessionToken) {
                st.callback?.let { st.controller?.unregisterCallback(it) }
                st.controller = c
                st.callback = c?.let {
                    val cb = object : MediaController.Callback() {
                        override fun onPlaybackStateChanged(state: PlaybackState?) = update(p)
                        override fun onMetadataChanged(metadata: MediaMetadata?) = update(p)
                        override fun onSessionDestroyed() {
                            st.callback?.let { st.controller?.unregisterCallback(it) }
                            st.controller = null
                            st.callback = null
                            update(p)
                        }
                    }
                    it.registerCallback(cb, main)
                    cb
                }
            }
            update(p)
        }
    }

    private fun isPlayingState(s: Int) = s == PlaybackState.STATE_PLAYING || s == PlaybackState.STATE_FAST_FORWARDING ||
        s == PlaybackState.STATE_REWINDING || s == PlaybackState.STATE_BUFFERING

    private fun read(p: Player, c: MediaController): Track? {
        val md = c.metadata ?: return null
        val title = md.getString(MediaMetadata.METADATA_KEY_TITLE) ?: md.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE) ?: return null
        if (title.isEmpty()) return null
        val artist = md.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: md.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
            ?: md.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE) ?: ""
        val album = md.getString(MediaMetadata.METADATA_KEY_ALBUM) ?: ""
        val duration = max(md.getLong(MediaMetadata.METADATA_KEY_DURATION), 0)
        val id = md.getString(MediaMetadata.METADATA_KEY_MEDIA_ID)?.takeIf { it.isNotEmpty() } ?: "$title|$artist|$album"
        val ps = c.playbackState
        val playing = ps != null && isPlayingState(ps.state)
        var pos = ps?.position ?: 0
        val speed = ps?.playbackSpeed?.takeIf { it > 0f } ?: 1f
        if (ps != null && playing && ps.lastPositionUpdateTime > 0) {
            pos += ((SystemClock.elapsedRealtime() - ps.lastPositionUpdateTime) * speed).toLong()
        }
        pos = if (duration > 0) pos.coerceIn(0, duration) else max(pos, 0)
        return Track(p, id, title, artist, album, playing, duration, pos, System.nanoTime(), speed)
    }

    private fun update(p: Player) {
        val st = states.getValue(p)
        val old = st.track
        val c = st.controller
        val running = c != null
        val newTrack = c?.let { read(p, it) }
        val now = System.nanoTime()
        if (newTrack?.isPlaying == true) {
            if (old?.isPlaying != true) st.startedPlaying = now
            st.lastPlaying = now
        }
        // A jump in position the clock can't explain is a seek; resuming is a jump too.
        var seek = false
        if (old != null && newTrack != null && old.id == newTrack.id && p == activePlayer) {
            val expected = old.positionAt(now)
            seek = (newTrack.isPlaying && !old.isPlaying) || (newTrack.isPlaying && abs(newTrack.positionMs - expected) > 1000)
        }
        val sameTrack = if (newTrack == null) old == null else newTrack.same(old)
        val changed = running != st.running || !sameTrack || newTrack?.positionMs != old?.positionMs
        st.running = running
        st.track = newTrack
        if (c != null && newTrack != null) loadArtwork(p, st, c, newTrack) else if (newTrack == null) {
            st.artworkKey = null
            st.artworkPng = null
            st.artworkBitmap = null
        }
        val before = activePlayer
        chooseActive()
        if (changed || before != activePlayer || seek) publish(seek)
    }

    /** NowPlayingMonitor.chooseActive. */
    private fun chooseActive() {
        when (SettingsStore.musicSource()) {
            "spotify" -> activePlayer = Player.SPOTIFY
            "appleMusic" -> activePlayer = Player.MUSIC
            else -> {
                val s = states.getValue(Player.SPOTIFY)
                val m = states.getValue(Player.MUSIC)
                val sp = s.track?.isPlaying == true
                val mp = m.track?.isPlaying == true
                activePlayer = when {
                    sp != mp -> if (sp) Player.SPOTIFY else Player.MUSIC
                    sp && mp -> if (s.startedPlaying >= m.startedPlaying) Player.SPOTIFY else Player.MUSIC
                    s.lastPlaying != m.lastPlaying -> if (s.lastPlaying > m.lastPlaying) Player.SPOTIFY else Player.MUSIC
                    s.running != m.running -> if (s.running) Player.SPOTIFY else Player.MUSIC
                    !Player.SPOTIFY.isInstalled(app) && Player.MUSIC.isInstalled(app) -> Player.MUSIC
                    else -> activePlayer
                }
            }
        }
    }

    /** NowPlayingMonitor.preferredPlayer: the app to open when nothing is running. */
    fun preferredPlayer(): Player? = when (SettingsStore.musicSource()) {
        "spotify" -> Player.SPOTIFY.takeIf { it.isInstalled(app) }
        "appleMusic" -> Player.MUSIC.takeIf { it.isInstalled(app) }
        else -> when {
            states.getValue(activePlayer).lastPlaying > 0 && activePlayer.isInstalled(app) -> activePlayer
            Player.SPOTIFY.isInstalled(app) -> Player.SPOTIFY
            Player.MUSIC.isInstalled(app) -> Player.MUSIC
            else -> null
        }
    }

    fun activeTrack(): Track? = if (::app.isInitialized) states.getValue(activePlayer).track else null
    fun activeArtwork(): Bitmap? = states.getValue(activePlayer).artworkBitmap
    fun activeRunning(): Boolean = states.getValue(activePlayer).running
    val knowsPlayback get() = monitoring && access

    /** Whether an app allowed by "Music from" says it's playing (for starting audio capture). */
    fun allowedPlayerPlaying(): Boolean = Player.allowed().any { states.getValue(it).track?.isPlaying == true }

    // MARK: Artwork

    private fun loadArtwork(p: Player, st: State, c: MediaController, t: Track) {
        val md = c.metadata ?: return
        val bitmap = md.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART) ?: md.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: md.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
        val uri = md.getString(MediaMetadata.METADATA_KEY_ALBUM_ART_URI) ?: md.getString(MediaMetadata.METADATA_KEY_ART_URI)
            ?: md.getString(MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI)
        // Apps often send a small bitmap first and a larger one a moment later: the size is in the key.
        val key = "${p.id}:${t.id}:" + (bitmap?.let { "${it.width}x${it.height}" } ?: uri ?: "none")
        if (key == st.artworkKey) return
        st.artworkKey = key
        if (bitmap == null && uri == null) {
            st.artworkPng = null
            st.artworkBitmap = null
            return
        }
        worker.execute {
            val source = bitmap ?: uri?.let { loadUri(it) }
            val scaled = source?.let { scale(it) }
            val png = scaled?.let { b -> ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray() }
            main.post {
                if (st.artworkKey != key) return@post
                st.artworkBitmap = scaled
                st.artworkPng = png
                if (p == activePlayer) publish(false)
            }
        }
    }

    private fun scale(b: Bitmap): Bitmap {
        val soft = if (b.config == Bitmap.Config.HARDWARE) b.copy(Bitmap.Config.ARGB_8888, false) else b
        val longest = max(soft.width, soft.height)
        if (longest <= ARTWORK_MAX_PX) return soft
        val f = ARTWORK_MAX_PX.toFloat() / longest
        return Bitmap.createScaledBitmap(soft, (soft.width * f).toInt().coerceAtLeast(1), (soft.height * f).toInt().coerceAtLeast(1), true)
    }

    private fun loadUri(s: String): Bitmap? = try {
        val uri = Uri.parse(s)
        when (uri.scheme) {
            "content", "android.resource", "file" -> app.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) }
            "https", "http" -> {
                // Same rule as the Mac's Spotify artwork: upgrade http to https.
                val url = URL(if (s.startsWith("http://")) "https://" + s.removePrefix("http://") else s)
                (url.openConnection() as HttpURLConnection).run {
                    connectTimeout = 8000
                    readTimeout = 8000
                    try { inputStream.use { BitmapFactory.decodeStream(it) } } finally { disconnect() }
                }
            }
            else -> null
        }
    } catch (_: Exception) {
        null
    }

    // MARK: Publishing

    private fun publish(seek: Boolean) {
        val t = states.getValue(activePlayer).track
        val key = t?.let { "${it.player.id}:${it.id}" }
        val trackChanged = key != lastPublishedTrackKey
        lastPublishedTrackKey = key
        Hub.emit(Stream.NOW_PLAYING, snapshot(includeArtwork = false, seek = seek, trackChanged = trackChanged))
        for (l in listeners.toList()) l()
    }

    private fun snapshot(includeArtwork: Boolean, seek: Boolean, trackChanged: Boolean): Map<String, Any?> {
        val st = states.getValue(activePlayer)
        val artKey = st.artworkKey?.takeIf { st.artworkPng != null }
        // Album art travels only when it changed (or to a new listener): it's up to a few hundred KB.
        val sendArt = includeArtwork || artKey != lastSentArtworkKey
        if (!includeArtwork) lastSentArtworkKey = artKey
        return mapOf(
            "access" to if (access) "granted" else "notGranted",
            "monitoring" to monitoring,
            "activePlayer" to activePlayer.id,
            "running" to st.running,
            "anythingPlaying" to states.values.any { it.track?.isPlaying == true },
            "preferredPlayer" to preferredPlayer()?.id,
            "installed" to Player.entries.filter { it.isInstalled(app) }.map { it.id },
            "players" to Player.entries.associate { p ->
                val s = states.getValue(p)
                p.id to mapOf("running" to s.running, "playing" to (s.track?.isPlaying == true))
            },
            "track" to st.track?.toMap(),
            "artworkKey" to artKey,
            "artwork" to if (sendArt) st.artworkPng else null,
            "artworkIncluded" to sendArt,
            "seek" to seek,
            "trackChanged" to trackChanged,
        )
    }

    // MARK: Controls

    fun command(action: String, positionMs: Long?): String {
        val st = states.getValue(activePlayer)
        val c = st.controller
        if (c == null) {
            // NowPlayingMonitor.command: nothing running → open the player instead.
            return if (openPlayer()) "opened" else "unavailable"
        }
        val tc = c.transportControls
        when (action) {
            "playPause" -> if (st.track?.isPlaying == true) tc.pause() else tc.play()
            "play" -> tc.play()
            "pause" -> tc.pause()
            "next" -> tc.skipToNext()
            "previous" -> tc.skipToPrevious()
            "seek" -> tc.seekTo(positionMs ?: throw IllegalArgumentException("positionMs missing"))
            else -> throw IllegalArgumentException("Unknown command $action")
        }
        // Apps update their state a beat after the command.
        main.postDelayed({ if (monitoring) update(activePlayer) }, 350)
        return "sent"
    }

    fun openPlayer(): Boolean {
        val p = preferredPlayer() ?: return false
        val i = p.launchIntent(app) ?: return false
        return PlatformMethods.launch(app, i)
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "getState" -> result.success(snapshot(includeArtwork = true, seek = false, trackChanged = false))
            "command" -> result.success(command(call.argument<String>("action") ?: "", call.argument<Number>("positionMs")?.toLong()))
            "openPlayer" -> result.success(openPlayer())
            "refresh" -> {
                if (monitoring && access) {
                    val msm = app.getSystemService(MediaSessionManager::class.java)
                    try { sessionsChanged(msm.getActiveSessions(component)) } catch (_: SecurityException) { accessChanged() }
                }
                result.success(null)
            }
            else -> return false
        }
        return true
    }
}
