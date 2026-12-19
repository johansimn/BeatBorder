package local.beatborder.app

import android.app.Application
import android.content.ComponentName
import android.service.quicksettings.TileService
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.FlutterEngineGroupCache

/**
 * Process-wide setup. Both Flutter engines come from one FlutterEngineGroup, so the overlay engine
 * started by GlowService shares the UI engine's code and starts in a fraction of the time and memory
 * of a second standalone engine.
 */
class BeatBorderApp : Application() {
    companion object {
        const val ENGINE_GROUP = "beatborder"
        lateinit var engines: FlutterEngineGroup
            private set
    }

    override fun onCreate() {
        super.onCreate()
        SettingsStore.init(this)
        engines = FlutterEngineGroup(this)
        FlutterEngineGroupCache.getInstance().put(ENGINE_GROUP, engines)
        Notifications.createChannel(this)
        PlatformMethods.install(this)
        GlowController.install(this)
        NowPlaying.install(this)
        AudioCapture.install(this)
        EnvironmentMonitor.install(this)
        DisplayInfo.install(this)

        // Every change reaches both engines (and says who made it), like Settings.didChange.
        SettingsStore.addListener { changes, origin ->
            Hub.emit(Stream.SETTINGS, mapOf("changes" to changes, "origin" to origin))
        }
        SettingsStore.addListener { changes, _ ->
            if ("enabled" in changes) {
                Shortcuts.update(this)
                TileService.requestListeningState(this, ComponentName(this, LightTileService::class.java))
            }
        }
        Shortcuts.update(this)
    }
}
