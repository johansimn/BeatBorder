package local.beatborder.app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioPlaybackConfiguration
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.max

/**
 * The Mac's MusicAudioTap on Android. Hears the music apps' own audio with AudioPlaybackCapture,
 * limited to Spotify's and/or Apple Music's UIDs per "Music from" (the Mac taps their processes),
 * or — if chosen — the microphone. Their playback is untouched and nothing is recorded: PCM is
 * downmixed to mono float, streamed to Dart for beat detection and dropped.
 *
 * Like the Mac it captures only while it's used (light on, a beat mode, onboarding done or the
 * audio step reached) and only while the chosen app is playing: capture stops 5 s after the music
 * stops and starts again when it plays. Playing state comes from the app's media session, or — when
 * notification access is missing — from Android's list of active media players.
 *
 * Status (the Mac's, plus Android's consent states):
 *   off · waiting (nothing playing) · listening (hearing sound) · silent (capturing, quiet) ·
 *   denied (only zeros while the app says it plays: it forbids capture) · failed ·
 *   needsPermission (RECORD_AUDIO) · needsConsent (Android's capture consent, needed again after
 *   the light was off or the user stopped it; or the microphone needs BeatBorder in the foreground)
 *
 * Timing: each PCM chunk carries the System.nanoTime of its first sample, from AudioRecord's
 * monotonic timestamps. That is when the music was mixed; it is heard `outputLatencyMs` later
 * (OutputRoute). For the microphone the timestamp is already when it was heard (latency 0).
 */
object AudioCapture {
    private const val S = 1_000_000_000L
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private var service: GlowService? = null

    var status = "off"
        private set
    private var message: String? = null
    private var projection: MediaProjection? = null
    val hasProjection get() = projection != null
    private var pendingConsent: Pair<Int, Intent>? = null
    /** Android 10-13 let an app reuse its consent while it runs; 14+ asks again every session. */
    private var reusableConsent: Pair<Int, Intent>? = null
    private var accessWanted = false
    private var chunkFrames = 256
    private var route: OutputRoute.Info? = null
    private var mediaActive = false
    private var callbacksRegistered = false

    // Capture (main thread owns setup; the reader thread only reads).
    private class Config(val input: String, val uids: List<Int>, val rate: Int, val chunk: Int) {
        override fun equals(other: Any?) = other is Config && other.input == input && other.uids == uids && other.rate == rate && other.chunk == chunk
        override fun hashCode() = input.hashCode() * 31 + uids.hashCode()
    }
    private var record: AudioRecord? = null
    private var reader: Thread? = null
    @Volatile private var reading = false
    private var config: Config? = null
    private var channels = 2
    private var sampleRate = 48_000

    @Volatile private var lastCallbackNs = 0L
    @Volatile private var lastNonZeroNs = 0L
    @Volatile private var lastSoundNs = 0L
    @Volatile private var pcmListeners = 0
    private var startedAtNs = 0L
    private var builtAtNs = 0L
    private var lastRebuildNs = 0L
    private var zeroRebuilds = 0
    private var lastDeniedRetryNs = 0L
    private var playerPlaying = false
    private var playerChangedNs = 0L
    private var pendingStop: Runnable? = null
    private var seq = 0L

    private val watchdog = object : Runnable {
        override fun run() {
            tick()
            main.removeCallbacks(this)   // a rebuild in tick() may have queued one already
            if (record != null) main.postDelayed(this, 1000)
        }
    }

    fun install(context: Context) {
        app = context.applicationContext
        Hub.snapshots[Stream.AUDIO_STATUS] = { statusMap() }
        Hub.watch(Stream.PCM) { n -> pcmListeners = n }
        SettingsStore.addListener { changes, _ ->
            if (changes.keys.any { it in setOf("enabled", "mode", "onboardingDone", "audioInput", "musicSource") }) reevaluate()
        }
        NowPlaying.addListener { playerStateChanged() }
    }

    fun input(): String = if (SettingsStore.string("audioInput") == "microphone") "microphone" else "playback"

    /** Settings.settingsChanged: listen only while it's used (and not before onboarding asks). */
    private fun wanted(): Boolean = service != null && SettingsStore.bool("enabled") && SettingsStore.modeNeedsBeat() &&
        (SettingsStore.bool("onboardingDone") || accessWanted)

    // MARK: Service and consent

    fun serviceStarted(s: GlowService) {
        if (service === s) return
        service = s
        registerCallbacks()
        val consent = pendingConsent ?: if (Build.VERSION.SDK_INT < 34) reusableConsent else null
        pendingConsent = null
        if (consent != null && projection == null && input() == "playback") projectionGranted(s, consent.first, consent.second)
        reevaluate()
    }

    fun serviceStopped() {
        stopCapture()
        projection?.stop()
        projection = null
        unregisterCallbacks()
        service = null
        setStatus("off")
        PlatformMethods.permissionsMayHaveChanged(app)
    }

    /** From BridgeActivity: hand the user's consent to the service (starting it if the light is on). */
    fun deliverConsent(context: Context, code: Int, data: Intent) {
        val s = service
        if (s != null) {
            context.startForegroundService(Intent(context, GlowService::class.java)
                .setAction(GlowService.ACTION_PROJECTION)
                .putExtra(GlowService.EXTRA_RESULT_CODE, code)
                .putExtra(GlowService.EXTRA_RESULT_DATA, data))
        } else {
            pendingConsent = code to data
            GlowController.sync(context)
        }
    }

    fun projectionGranted(s: GlowService, code: Int, data: Intent) {
        // Android 14+: the service must be a mediaProjection service before the consent is used.
        if (!s.setCaptureType(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)) {
            setStatus("failed", "Android didn't allow BeatBorder to capture audio.")
            return
        }
        val mp = try {
            app.getSystemService(MediaProjectionManager::class.java).getMediaProjection(code, data)
        } catch (e: Exception) {
            null
        }
        if (mp == null) {
            reusableConsent = null
            s.setCaptureType(0)
            setStatus("needsConsent")
            return
        }
        mp.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                main.post {
                    if (projection !== mp) return@post
                    // Stopped from the status bar, by the lock screen or by another capture.
                    projection = null
                    reusableConsent = null
                    stopCapture()
                    service?.setCaptureType(0)
                    reevaluate()
                    PlatformMethods.permissionsMayHaveChanged(app)
                }
            }
        }, main)
        projection?.stop()
        projection = mp
        if (Build.VERSION.SDK_INT < 34) reusableConsent = code to Intent(data)
        zeroRebuilds = 0
        reevaluate()
        PlatformMethods.permissionsMayHaveChanged(app)
    }

    fun consentDeclined() {
        setStatus("needsConsent", "Beat Sync needs Android's OK to hear the music.")
    }

    /** The welcome flow's "Move with the beat" step was reached (the Mac's wantsAudio). */
    fun accessRequested() {
        accessWanted = true
    }

    /** audio.requestAccess / permission "audioCapture": RECORD_AUDIO, then capture consent. */
    fun requestAccess(context: Context, done: (Any?) -> Unit) {
        accessWanted = true
        reevaluate()
        BridgeActivity.start(context, BridgeActivity.KIND_AUDIO_ACCESS, {}, done)
    }

    // MARK: State machine

    private fun musicOutputting(): Boolean =
        if (NowPlaying.knowsPlayback) NowPlaying.allowedPlayerPlaying() else mediaActive

    private fun playerStateChanged() {
        val playing = NowPlaying.knowsPlayback && NowPlaying.allowedPlayerPlaying()
        if (playing != playerPlaying) playerChangedNs = System.nanoTime()
        playerPlaying = playing
        reevaluate()
        service?.updateNotification()
    }

    /** Re-decides what should run. Main thread; cheap when nothing changes. */
    fun reevaluate() {
        if (!::app.isInitialized) return
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { reevaluate() }; return }
        val s = service
        if (s == null || !wanted()) {
            stopCapture()
            setStatus("off")
            return
        }
        if (app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            stopCapture()
            setStatus("needsPermission")
            return
        }
        if (input() == "microphone") {
            if (projection != null) { projection?.stop(); projection = null }
            if (!s.setCaptureType(if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0)) {
                stopCapture()
                setStatus("needsConsent", "Open BeatBorder to let it listen to the microphone.")
                return
            }
            ensureRecord(Config("microphone", emptyList(), preferredRate(), chunkFrames))
            return
        }
        val mp = projection
        if (mp == null) {
            stopCapture()
            setStatus("needsConsent")
            return
        }
        val uids = Player.allowed().mapNotNull { it.uid(app) }
        if (uids.isEmpty()) {
            stopCapture()
            setStatus("waiting", "Install Spotify or Apple Music to sync with music.")
            return
        }
        val cfg = Config("playback", uids, preferredRate(), chunkFrames)
        if (musicOutputting()) {
            pendingStop?.let { main.removeCallbacks(it) }
            pendingStop = null
            ensureRecord(cfg)
        } else if (record != null) {
            if (config != cfg) { stopCapture(); setStatus("waiting"); return }
            if (pendingStop == null) {
                // Give a track change or a short pause a few seconds before going quiet.
                val work = Runnable {
                    pendingStop = null
                    if (!musicOutputting()) { stopCapture(); setStatus("waiting") }
                }
                pendingStop = work
                main.postDelayed(work, 5000)
            }
        } else {
            setStatus("waiting")
        }
    }

    private fun preferredRate(): Int =
        app.getSystemService(AudioManager::class.java).getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toIntOrNull()
            ?.takeIf { it in 8_000..192_000 } ?: 48_000

    private fun ensureRecord(cfg: Config) {
        if (record != null && config == cfg) return
        build(cfg)
    }

    private fun build(cfg: Config) {
        stopCapture()
        lastRebuildNs = System.nanoTime()
        val mp = projection
        val stereo = cfg.input == "playback"
        channels = if (stereo) 2 else 1
        val mask = if (stereo) AudioFormat.CHANNEL_IN_STEREO else AudioFormat.CHANNEL_IN_MONO
        var rate = cfg.rate
        var rec: AudioRecord? = null
        var error: String? = null
        for (candidate in listOf(cfg.rate, 48_000, 44_100).distinct()) {
            try {
                val format = AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                    .setSampleRate(candidate)
                    .setChannelMask(mask)
                    .build()
                val min = AudioRecord.getMinBufferSize(candidate, mask, AudioFormat.ENCODING_PCM_FLOAT)
                val bytes = max(if (min > 0) min * 2 else 0, cfg.chunk * channels * 4 * 8)
                val b = AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(bytes)
                if (stereo) {
                    val capture = AudioPlaybackCaptureConfiguration.Builder(mp ?: return)
                    for (uid in cfg.uids) capture.addMatchingUid(uid)
                    b.setAudioPlaybackCaptureConfig(capture.build())
                } else {
                    // Unprocessed when the device offers it: no noise suppression or gain riding.
                    val am = app.getSystemService(AudioManager::class.java)
                    val raw = am.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true"
                    b.setAudioSource(if (raw) MediaRecorder.AudioSource.UNPROCESSED else MediaRecorder.AudioSource.MIC)
                }
                val r = b.build()
                if (r.state != AudioRecord.STATE_INITIALIZED) { r.release(); continue }
                r.startRecording()
                if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) { r.release(); continue }
                rec = r
                rate = candidate
                break
            } catch (e: SecurityException) {
                error = e.message ?: "Android didn't allow audio capture."
                break
            } catch (e: Exception) {
                error = e.message ?: e.javaClass.simpleName
            }
        }
        if (rec == null) {
            setStatus("failed", error ?: "Couldn't start listening to the music.")
            main.postDelayed({ if (status == "failed") reevaluate() }, 5000)
            return
        }
        record = rec
        config = cfg
        sampleRate = rate
        val now = System.nanoTime()
        builtAtNs = now
        startedAtNs = now
        lastCallbackNs = 0
        lastNonZeroNs = 0
        route = OutputRoute.current(app)
        startReader(rec, cfg.chunk, channels, rate)
        setStatus(if (cfg.input == "playback" && !musicOutputting()) "waiting" else "silent")
        main.removeCallbacks(watchdog)
        main.postDelayed(watchdog, 1000)
    }

    private fun startReader(rec: AudioRecord, chunk: Int, ch: Int, rate: Int) {
        reading = true
        seq = 0
        val t = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            val buf = FloatArray(chunk * ch)
            val ts = AudioTimestamp()
            var framesRead = 0L
            var first = true
            while (reading) {
                val n = rec.read(buf, 0, buf.size, AudioRecord.READ_BLOCKING)
                if (!reading) break
                if (n < 0) {
                    main.post { if (record === rec) { setStatus("failed", "Audio capture stopped ($n)."); stopCapture(); reevaluate() } }
                    break
                }
                val frames = n / ch
                if (frames == 0) continue
                val now = System.nanoTime()
                val mono = FloatArray(frames)
                var peak = 0f
                var i = 0
                for (f in 0 until frames) {
                    var v = 0f
                    for (c in 0 until ch) v += buf[i++]
                    v /= ch
                    mono[f] = v
                    val a = abs(v)
                    if (a > peak) peak = a
                }
                val start = if (rec.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS && ts.nanoTime > 0)
                    ts.nanoTime + (framesRead - ts.framePosition) * S / rate
                else now - frames.toLong() * S / rate
                framesRead += frames
                lastCallbackNs = now
                if (peak > 0f) lastNonZeroNs = now
                if (peak > 0.001f) lastSoundNs = now   // above -60 dBFS
                if (pcmListeners > 0) {
                    Hub.emit(Stream.PCM, mapOf(
                        "sampleRate" to rate,
                        "timeNs" to start,
                        "frames" to mono,
                        "seq" to seq++,
                        "restart" to first,
                    ))
                    first = false
                }
            }
        }, "bb-audio")
        reader = t
        t.start()
    }

    private fun stopCapture() {
        pendingStop?.let { main.removeCallbacks(it) }
        pendingStop = null
        main.removeCallbacks(watchdog)
        reading = false
        val r = record ?: return
        record = null
        config = null
        try { r.stop() } catch (_: Exception) {}
        reader?.join(300)
        reader = null
        r.release()
    }

    /** MusicAudioTap.tick: runs once a second while capture runs. */
    private fun tick() {
        val rec = record ?: return
        val now = System.nanoTime()
        val latency = (route?.latencyMs ?: 0.0) / 1000
        val heard = now - lastSoundNs < ((1.5 + latency) * S).toLong()
        val outputting = musicOutputting()
        if (now - lastNonZeroNs < 3 * S / 2) zeroRebuilds = 0
        val playback = config?.input == "playback"
        // All zeros although the music app says it's playing, for a while, well after the start
        // and the last play/pause: the app doesn't allow capture (or capture is stuck).
        val zeros = playback && playerPlaying && now - playerChangedNs > 2 * S && now - startedAtNs > 3 * S &&
            now - lastCallbackNs < 3 * S / 2 && now - lastNonZeroNs > 3 * S
        when {
            heard -> setStatus("listening")
            zeros -> {
                val name = NowPlaying.activePlayer.displayName
                val msg = "No sound reaches BeatBorder while $name plays. $name may not let other apps capture its audio; the microphone can listen instead."
                if (zeroRebuilds < 1) {
                    zeroRebuilds++
                    config?.let { build(it) }
                } else if (status != "denied") {
                    setStatus("denied", msg)
                    lastDeniedRetryNs = now
                } else if (now - lastDeniedRetryNs > 10 * S) {
                    lastDeniedRetryNs = now
                    config?.let { build(it) }
                    setStatus("denied", msg)
                }
                return
            }
            else -> setStatus(if (!playback || outputting) "silent" else "waiting")
        }
        // Watchdog: music playing but reads stopped arriving. Rebuild at most every 5 s.
        if (record === rec && outputting && now - lastCallbackNs > 5 * S / 2 && now - builtAtNs > 3 * S && now - lastRebuildNs > 5 * S) {
            config?.let { build(it) }
        }
    }

    // MARK: System callbacks (only while the light's service runs)

    private val playbackCallback = object : AudioManager.AudioPlaybackCallback() {
        override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>) {
            mediaActive = configs.any {
                val u = it.audioAttributes.usage
                u == AudioAttributes.USAGE_MEDIA || u == AudioAttributes.USAGE_GAME || u == AudioAttributes.USAGE_UNKNOWN
            }
            routeChanged()
            reevaluate()
        }
    }

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) = routeChanged()
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) = routeChanged()
    }

    private fun registerCallbacks() {
        if (callbacksRegistered) return
        callbacksRegistered = true
        val am = app.getSystemService(AudioManager::class.java)
        am.registerAudioPlaybackCallback(playbackCallback, main)
        am.registerAudioDeviceCallback(deviceCallback, main)
        playbackCallback.onPlaybackConfigChanged(am.activePlaybackConfigurations)
    }

    private fun unregisterCallbacks() {
        if (!callbacksRegistered) return
        callbacksRegistered = false
        val am = app.getSystemService(AudioManager::class.java)
        am.unregisterAudioPlaybackCallback(playbackCallback)
        am.unregisterAudioDeviceCallback(deviceCallback)
    }

    /** The output changed (e.g. headphones, Bluetooth): new latency, like the Mac's listeners. */
    private fun routeChanged() {
        val now = OutputRoute.current(app)
        val old = route
        route = now
        if (old == null || old.route != now.route || old.latencyMs != now.latencyMs || old.name != now.name) publish()
    }

    // MARK: Status

    private fun setStatus(s: String, msg: String? = null) {
        if (s == status && msg == message) return
        status = s
        message = msg
        publish()
        service?.updateNotification()
    }

    private fun publish() = Hub.emit(Stream.AUDIO_STATUS, statusMap())

    fun statusMap(): Map<String, Any?> {
        val r = route ?: (if (::app.isInitialized) OutputRoute.current(app).also { route = it } else null)
        val input = if (::app.isInitialized) input() else "playback"
        return mapOf(
            "status" to status,
            "message" to message,
            "input" to input,
            "player" to NowPlaying.activePlayer.id,
            // What Dart adds to a chunk's timeNs to know when it's heard.
            "latencyMs" to if (input == "microphone") 0.0 else (r?.latencyMs ?: 0.0),
            "latencyEstimated" to true,
            "outputLatencyMs" to (r?.latencyMs ?: 0.0),
            "route" to (r?.route ?: "unknown"),
            "routeName" to (r?.name ?: ""),
            "sampleRate" to sampleRate,
            "chunkFrames" to chunkFrames,
            "capturing" to (record != null),
        )
    }

    /** The menu's Beat Sync line, for the notification. */
    fun statusLine(context: Context): String {
        val name = NowPlaying.activePlayer.displayName
        return when (status) {
            "listening" -> "Beat Sync: listening to ${if (input() == "microphone") "the room" else name}"
            "waiting" -> if (NowPlaying.activeRunning()) "Beat Sync: press play in $name" else "Beat Sync: waiting for music"
            "silent" -> "Beat Sync: ready"
            "denied" -> "Beat Sync can't hear $name"
            "failed" -> "Beat Sync unavailable: ${message ?: ""}"
            "needsPermission" -> "Beat Sync needs audio access"
            "needsConsent" -> "Beat Sync needs your OK to hear $name"
            else -> if (SettingsStore.modeNeedsBeat()) "Beat Sync: off" else "Beat Sync: off (choose Music Sync, Constellation or Lumn)"
        }
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "getStatus" -> result.success(statusMap())
            "requestAccess" -> requestAccess(context) { result.success(statusMap()) }
            "configure" -> {
                val frames = call.argument<Number>("chunkFrames")?.toInt()
                if (frames != null) {
                    chunkFrames = frames.coerceIn(128, 4096)
                    config?.let { if (it.chunk != chunkFrames) build(Config(it.input, it.uids, it.rate, chunkFrames)) }
                }
                result.success(statusMap())
            }
            else -> return false
        }
        return true
    }
}
