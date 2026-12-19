package local.beatborder.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Invisible trampoline that turns the light on, off or over and finishes at once: the launcher
 * shortcut (the Mac's Dock menu), and the Quick Settings tile when Android won't let the tile start
 * the light's service from the background. Being a (briefly) foreground activity is what makes
 * starting the foreground service allowed.
 *
 * Actions: ACTION_TOGGLE, ACTION_ON, ACTION_OFF, ACTION_SYNC (start the service if the light is on).
 */
class ToggleActivity : Activity() {
    companion object {
        const val ACTION_TOGGLE = "local.beatborder.app.action.TOGGLE"
        const val ACTION_ON = "local.beatborder.app.action.ON"
        const val ACTION_OFF = "local.beatborder.app.action.OFF"
        const val ACTION_SYNC = "local.beatborder.app.action.SYNC"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val enabled = SettingsStore.bool("enabled")
        when (intent?.action) {
            ACTION_TOGGLE -> SettingsStore.set("enabled", !enabled)
            ACTION_ON -> SettingsStore.set("enabled", true)
            ACTION_OFF -> SettingsStore.set("enabled", false)
        }
        if (!GlowController.sync(this) && GlowController.state == "needsOverlayPermission") {
            // Nothing can be drawn yet: show the app, which explains and asks.
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        finish()
        overridePendingTransition(0, 0)
    }
}
