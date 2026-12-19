package local.beatborder.app

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * BeatBorder's window: the Settings and Welcome UI (Dart `main`). Like the Mac app, opening it from
 * the launcher always means "light on" (never off); the Quick Settings tile, the notification and
 * the launcher shortcut are the toggles.
 */
class MainActivity : FlutterActivity() {
    private var bridge: EngineBridge? = null

    /** The engine comes from the app's engine group, shared with the overlay engine. */
    override fun getCachedEngineGroupId(): String = BeatBorderApp.ENGINE_GROUP

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bridge = EngineBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger, Role.UI).also { it.attach() }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        bridge?.detach()
        bridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) openedFromLauncher(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openedFromLauncher(intent)
    }

    override fun onResume() {
        super.onResume()
        EnvironmentMonitor.setAppVisible(true)
        // Back from Settings (overlay, notification access...): re-check and start what's now allowed.
        PlatformMethods.permissionsMayHaveChanged(this)
        GlowController.sync(this)
    }

    override fun onPause() {
        EnvironmentMonitor.setAppVisible(false)
        super.onPause()
    }

    private fun openedFromLauncher(intent: Intent?) {
        if (intent?.action == Intent.ACTION_MAIN && intent.hasCategory(Intent.CATEGORY_LAUNCHER)) {
            if (!SettingsStore.bool("enabled")) SettingsStore.set("enabled", true)
        }
    }
}
