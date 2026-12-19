package local.beatborder.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel names shared with `lib/platform/channels.dart`. Method channels are request/response;
 * each event stream sends its current state as soon as Dart listens, then every change.
 */
object Channels {
    const val PLATFORM = "beatborder/platform"
    const val SETTINGS = "beatborder/settings"
    const val GLOW = "beatborder/glow"
    const val DISPLAY = "beatborder/display"
    const val ENVIRONMENT = "beatborder/environment"
    const val NOW_PLAYING = "beatborder/nowplaying"
    const val AUDIO = "beatborder/audio"
    const val RELAY = "beatborder/relay"
}

enum class Stream(val channel: String) {
    SETTINGS("beatborder/settings/events"),
    PERMISSIONS("beatborder/platform/permissions"),
    GLOW("beatborder/glow/events"),
    DISPLAY("beatborder/display/events"),
    ENVIRONMENT("beatborder/environment/events"),
    NOW_PLAYING("beatborder/nowplaying/events"),
    AUDIO_STATUS("beatborder/audio/status"),
    PCM("beatborder/audio/pcm"),
    RELAY("beatborder/relay/events"),
}

/** Which Flutter engine a bridge serves: the activity's UI, or the overlay that draws the light. */
enum class Role(val id: String) { UI("ui"), OVERLAY("overlay") }

/**
 * Fans events out to every attached engine and keeps count of who listens to what, so a monitor
 * (now playing, environment, display) runs only while someone wants it. Main thread only.
 */
object Hub {
    private val main = Handler(Looper.getMainLooper())
    private val bridges = mutableListOf<EngineBridge>()
    private val watchers = mutableMapOf<Stream, MutableList<(Int) -> Unit>>()
    /** The state an event stream starts with when Dart listens. */
    val snapshots = mutableMapOf<Stream, () -> Any?>()
    private val relayLatest = mutableMapOf<String, Any?>()

    fun register(b: EngineBridge) { bridges += b }
    fun unregister(b: EngineBridge) {
        val listened = Stream.entries.filter { b.isListening(it) }
        bridges -= b
        for (s in listened) subscriptionsChanged(s)
    }

    val roles: List<Role> get() = bridges.map { it.role }

    fun subscribers(stream: Stream): Int = bridges.count { it.isListening(stream) }

    /** `cb(count)` runs whenever the number of engines listening to `stream` changes. */
    fun watch(stream: Stream, cb: (Int) -> Unit) { watchers.getOrPut(stream) { mutableListOf() } += cb }

    internal fun subscriptionsChanged(stream: Stream) {
        val n = subscribers(stream)
        watchers[stream]?.toList()?.forEach { it(n) }
    }

    /** Sends `payload` on `stream` to every listening engine (except `except`). Any thread. */
    fun emit(stream: Stream, payload: Any?, except: EngineBridge? = null) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { emit(stream, payload, except) }
            return
        }
        for (b in bridges.toList()) if (b !== except) b.send(stream, payload)
    }

    fun relay(from: EngineBridge, topic: String, payload: Any?) {
        relayLatest[topic] = payload
        emit(Stream.RELAY, mapOf("topic" to topic, "payload" to payload, "from" to from.role.id), except = from)
    }

    fun relayLatest(topic: String): Any? = relayLatest[topic]
}

/**
 * All of BeatBorder's channels on one Flutter engine. Created by MainActivity for the UI engine
 * and by GlowService for the overlay engine; both talk to the same native objects.
 */
class EngineBridge(private val context: Context, messenger: BinaryMessenger, val role: Role) {
    private val methodChannels = listOf(
        Channels.PLATFORM, Channels.SETTINGS, Channels.GLOW, Channels.DISPLAY, Channels.ENVIRONMENT,
        Channels.NOW_PLAYING, Channels.AUDIO, Channels.RELAY,
    ).associateWith { MethodChannel(messenger, it) }
    private val eventChannels = Stream.entries.associateWith { EventChannel(messenger, it.channel) }
    private val sinks = mutableMapOf<Stream, EventChannel.EventSink>()

    fun attach() {
        Hub.register(this)
        for ((name, ch) in methodChannels) ch.setMethodCallHandler { call, result -> handle(name, call, result) }
        for ((stream, ch) in eventChannels) {
            ch.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sinks[stream] = events
                    Hub.subscriptionsChanged(stream)
                    Hub.snapshots[stream]?.invoke()?.let { events.success(it) }
                }

                override fun onCancel(arguments: Any?) {
                    sinks.remove(stream)
                    Hub.subscriptionsChanged(stream)
                }
            })
        }
    }

    fun detach() {
        for (ch in methodChannels.values) ch.setMethodCallHandler(null)
        for (ch in eventChannels.values) ch.setStreamHandler(null)
        Hub.unregister(this)
        sinks.clear()
    }

    fun isListening(stream: Stream) = sinks.containsKey(stream)

    fun send(stream: Stream, payload: Any?) {
        sinks[stream]?.success(payload)
    }

    private fun handle(channel: String, call: MethodCall, result: MethodChannel.Result) {
        try {
            val handled = when (channel) {
                Channels.PLATFORM -> PlatformMethods.handle(context, this, call, result)
                Channels.SETTINGS -> settings(call, result)
                Channels.GLOW -> GlowController.handle(context, this, call, result)
                Channels.DISPLAY -> DisplayInfo.handle(context, call, result)
                Channels.ENVIRONMENT -> EnvironmentMonitor.handle(context, call, result)
                Channels.NOW_PLAYING -> NowPlaying.handle(context, call, result)
                Channels.AUDIO -> AudioCapture.handle(context, call, result)
                Channels.RELAY -> relay(call, result)
                else -> false
            }
            if (!handled) result.notImplemented()
        } catch (e: IllegalArgumentException) {
            result.error("bad_args", e.message, null)
        } catch (e: SecurityException) {
            result.error("denied", e.message, null)
        } catch (e: Exception) {
            result.error("failed", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun settings(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "getAll" -> result.success(SettingsStore.all())
            "set" -> {
                val key = call.argument<String>("key") ?: throw IllegalArgumentException("key missing")
                SettingsStore.set(mapOf(key to call.argument<Any?>("value")), role.id)
                result.success(null)
            }
            "setMany" -> {
                val values = call.argument<Map<String, Any?>>("values") ?: throw IllegalArgumentException("values missing")
                SettingsStore.set(values, role.id)
                result.success(null)
            }
            else -> return false
        }
        return true
    }

    private fun relay(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "send" -> {
                val topic = call.argument<String>("topic") ?: throw IllegalArgumentException("topic missing")
                Hub.relay(this, topic, call.argument<Any?>("payload"))
                result.success(null)
            }
            "latest" -> result.success(Hub.relayLatest(call.argument<String>("topic") ?: ""))
            else -> return false
        }
        return true
    }
}
