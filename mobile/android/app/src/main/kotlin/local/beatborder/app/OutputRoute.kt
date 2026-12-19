package local.beatborder.app

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build

/**
 * Where the music plays and how long it takes to be heard: the Android stand-in for the Mac's
 * output latency, which Core Audio reports exactly (device + safety offset + buffer + stream).
 * Android has no public latency API (AudioTrack.getLatency is hidden and deliberately not used), so
 * this is an estimate: the mixer's burst size from AudioManager (PROPERTY_OUTPUT_FRAMES_PER_BUFFER)
 * times the usual four bursts of buffering, plus a typical delay for the kind of output. Bluetooth
 * dominates (≈ 200 ms for A2DP codecs). "Beat timing" in Settings corrects the rest, exactly as on
 * the Mac for outputs that under-report.
 *
 * The route is the device media is actually routed to (Android 13+: getAudioDevicesForAttributes),
 * else the device of an active media player (Android 12+), else the usual media routing priority.
 */
object OutputRoute {
    class Info(val route: String, val name: String, val latencyMs: Double, val deviceType: Int) {
        fun toMap() = mapOf("route" to route, "routeName" to name, "outputLatencyMs" to latencyMs)
    }

    private val media: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()

    fun current(context: Context): Info {
        val am = context.getSystemService(AudioManager::class.java)
        val device = mediaDevice(am)
        val (route, extraMs) = classify(device?.type)
        val rate = am.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toIntOrNull()?.takeIf { it > 0 } ?: 48_000
        val burst = am.getProperty(AudioManager.PROPERTY_OUTPUT_FRAMES_PER_BUFFER)?.toIntOrNull()?.takeIf { it > 0 } ?: 256
        val mixerMs = (4.0 * burst / rate * 1000).coerceIn(10.0, 40.0)
        val name = device?.productName?.toString()?.takeIf { it.isNotBlank() && it != Build.MODEL } ?: label(route)
        return Info(route, name, mixerMs + extraMs, device?.type ?: AudioDeviceInfo.TYPE_UNKNOWN)
    }

    private fun mediaDevice(am: AudioManager): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT >= 33) {
            try {
                am.getAudioDevicesForAttributes(media).firstOrNull()?.let { return it }
            } catch (_: Exception) {}
        }
        if (Build.VERSION.SDK_INT >= 31) {
            @Suppress("DEPRECATION")
            am.activePlaybackConfigurations.firstOrNull { it.audioAttributes.usage == AudioAttributes.USAGE_MEDIA }
                ?.audioDeviceInfo?.let { return it }
        }
        val outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return outputs.minByOrNull { priority(it.type) }
    }

    private fun priority(type: Int): Int = when (type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER,
        AudioDeviceInfo.TYPE_HEARING_AID -> 0
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> 1
        AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_ACCESSORY -> 2
        AudioDeviceInfo.TYPE_LINE_ANALOG, AudioDeviceInfo.TYPE_LINE_DIGITAL, AudioDeviceInfo.TYPE_AUX_LINE,
        AudioDeviceInfo.TYPE_DOCK -> 3
        AudioDeviceInfo.TYPE_HDMI, AudioDeviceInfo.TYPE_HDMI_ARC, AudioDeviceInfo.TYPE_HDMI_EARC -> 4
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> 5
        else -> 9
    }

    /** Route id and its typical extra delay after the mixer (DSP, converters, radio link) in ms. */
    private fun classify(type: Int?): Pair<String, Double> = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE -> "speaker" to 30.0
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "speaker" to 25.0
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired" to 20.0
        AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_ACCESSORY -> "usb" to 25.0
        AudioDeviceInfo.TYPE_LINE_ANALOG, AudioDeviceInfo.TYPE_LINE_DIGITAL, AudioDeviceInfo.TYPE_AUX_LINE,
        AudioDeviceInfo.TYPE_DOCK -> "line" to 20.0
        AudioDeviceInfo.TYPE_HDMI, AudioDeviceInfo.TYPE_HDMI_ARC, AudioDeviceInfo.TYPE_HDMI_EARC -> "hdmi" to 60.0
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "bluetooth" to 200.0
        AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER, AudioDeviceInfo.TYPE_BLE_BROADCAST -> "bluetoothLE" to 100.0
        AudioDeviceInfo.TYPE_HEARING_AID -> "hearingAid" to 80.0
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "cast" to 150.0
        null -> "unknown" to 30.0
        else -> "other" to 30.0
    }

    private fun label(route: String) = when (route) {
        "speaker" -> "Phone speaker"
        "wired" -> "Headphones"
        "usb" -> "USB audio"
        "line" -> "Line out"
        "hdmi" -> "HDMI"
        "bluetooth", "bluetoothLE" -> "Bluetooth"
        "hearingAid" -> "Hearing aid"
        "cast" -> "Cast"
        else -> "Speaker"
    }
}
