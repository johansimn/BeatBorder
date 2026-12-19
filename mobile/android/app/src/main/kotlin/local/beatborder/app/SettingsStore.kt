package local.beatborder.app

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper

/**
 * The app's settings, shared by both Flutter engines (the UI's and the overlay's) and the native
 * side (service, tile, boot receiver, mini player). The Android counterpart of the Mac's
 * UserDefaults-backed `Settings`: the same keys, the same defaults, and every change is announced
 * to all listeners (the Mac's `Settings.didChange`) with the keys that changed and who changed them.
 *
 * Values are typed (bool, int, double, string) and stored with a type tag so a double never comes
 * back as an int: a theme's `thickness = 60.0` stays a double. Setting a key to null removes it, so
 * it falls back to its default. Always used on the main thread.
 */
object SettingsStore {
    /** Who changed a value: a Flutter engine's role id, or "native" (tile, notification, boot...). */
    const val ORIGIN_NATIVE = "native"

    fun interface Listener {
        fun onSettingsChanged(changes: Map<String, Any?>, origin: String)
    }

    /**
     * The Mac's registered defaults (Settings.swift), plus the keys only the mobile app has.
     * Platform-only keys: launchAtLogin (the boot receiver), audioInput ("playback" = the music apps'
     * own audio through AudioPlaybackCapture, "microphone" = the room), miniPlayerX/Y (dp).
     */
    val defaults: Map<String, Any> = linkedMapOf(
        "enabled" to true,
        "mode" to "musicSync",
        "colorSource" to "album",
        "colorStyle" to "vibrant",
        "whiteCoverAccents" to false,
        "intensity" to 0.85,
        // Phones default to a thinner rim (Settings.phoneDefaultThickness in lib/core/settings.dart
        // explains the value); the units and range stay the Mac's.
        "thickness" to 26.0,
        "sensitivity" to 0.6,
        "displays" to "all",
        "hdr" to false,
        "customA" to "#FF3CAC",
        "customB" to "#2B86C5",
        "miniPlayer" to false,
        "syncOffset" to 0.0,
        "hideFromCapture" to false,
        "movingLights" to true,
        "equalizer" to true,
        "showInDock" to true,
        "quality" to "extreme",
        "frameRateLimit" to "infinite",
        "resolution" to "native",
        "reduceFlashing" to false,
        "musicSource" to "automatic",
        "onboardingDone" to false,
        "autoCheckUpdates" to true,
        "hideStarPrompt" to false,
        "launchAtLogin" to false,
        "audioInput" to "playback",
    )

    private lateinit var prefs: SharedPreferences
    private val listeners = mutableListOf<Listener>()
    private val main = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        if (::prefs.isInitialized) return
        prefs = context.applicationContext.getSharedPreferences("beatborder_settings", Context.MODE_PRIVATE)
    }

    fun addListener(l: Listener) { if (l !in listeners) listeners += l }
    fun removeListener(l: Listener) { listeners -= l }

    /** Defaults overlaid with everything stored. */
    fun all(): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>(defaults)
        for ((key, raw) in prefs.all) {
            decode(raw)?.let { out[key] = it }
        }
        return out
    }

    fun get(key: String): Any? = prefs.getString(key, null)?.let { decode(it) } ?: defaults[key]

    fun bool(key: String): Boolean = get(key) as? Boolean ?: (defaults[key] as? Boolean ?: false)
    fun string(key: String): String = get(key) as? String ?: (defaults[key] as? String ?: "")
    fun double(key: String): Double? = (get(key) as? Number)?.toDouble()

    /** Whether the user (or an import) ever wrote this key. */
    fun isStored(key: String) = prefs.contains(key)

    /**
     * Writes `values` (null removes a key) and tells every listener which keys really changed.
     * @throws IllegalArgumentException for a value that is not a bool, number or string.
     */
    fun set(values: Map<String, Any?>, origin: String) {
        val before = HashMap<String, Any?>()
        for (k in values.keys) before[k] = get(k)
        val edit = prefs.edit()
        for ((k, v) in values) {
            if (v == null) edit.remove(k) else edit.putString(k, encode(v))
        }
        edit.apply()
        val changes = LinkedHashMap<String, Any?>()
        for (k in values.keys) {
            val now = get(k)
            if (now != before[k]) changes[k] = now
        }
        if (changes.isEmpty()) return
        val notify = Runnable { for (l in listeners.toList()) l.onSettingsChanged(changes, origin) }
        if (Looper.myLooper() == Looper.getMainLooper()) notify.run() else main.post(notify)
    }

    fun set(key: String, value: Any?, origin: String = ORIGIN_NATIVE) = set(mapOf(key to value), origin)

    private fun encode(v: Any): String = when (v) {
        is Boolean -> "b:$v"
        is Int, is Long, is Short, is Byte -> "i:${(v as Number).toLong()}"
        is Double, is Float -> "d:${(v as Number).toDouble()}"
        is String -> "s:$v"
        else -> throw IllegalArgumentException("Settings values must be bool, int, double or string, not ${v.javaClass.simpleName}")
    }

    private fun decode(raw: Any?): Any? {
        val s = raw as? String ?: return null
        if (s.length < 2 || s[1] != ':') return null
        val body = s.substring(2)
        return when (s[0]) {
            'b' -> body == "true"
            'i' -> body.toLongOrNull()
            'd' -> body.toDoubleOrNull()
            's' -> body
            else -> null
        }
    }

    // MARK: Derived values the native side acts on (mirrors of the Mac's rules).

    /** AnimationMode.needsBeat: the modes that listen to the music for beats. */
    fun modeNeedsBeat(): Boolean = string("mode").let { it == "musicSync" || it == "constellation" || it == "lumn" }

    fun musicSource(): String = string("musicSource")
}
