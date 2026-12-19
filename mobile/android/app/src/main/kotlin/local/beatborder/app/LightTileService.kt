package local.beatborder.app

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.provider.Settings
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile: the Mac's menu bar icon. A tap turns the light on or off; long-press opens
 * BeatBorder (Android's default for tiles), like the Mac's right-click menu leading to Settings.
 */
class LightTileService : TileService() {
    private val listener = SettingsStore.Listener { changes, _ -> if ("enabled" in changes) refresh() }

    override fun onStartListening() {
        super.onStartListening()
        SettingsStore.addListener(listener)
        refresh()
    }

    override fun onStopListening() {
        SettingsStore.removeListener(listener)
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        if (!Settings.canDrawOverlays(this)) {
            open(Intent(this, MainActivity::class.java))
            return
        }
        val on = !SettingsStore.bool("enabled")
        SettingsStore.set("enabled", on)
        // Turning on starts the service; Android may refuse that from a tile in the background,
        // and then a momentary invisible activity starts it from the foreground instead.
        if (on && !GlowController.sync(this)) {
            open(Intent(this, ToggleActivity::class.java).setAction(ToggleActivity.ACTION_SYNC))
        }
        refresh()
    }

    private fun open(intent: Intent) {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun refresh() {
        val tile = qsTile ?: return
        val on = SettingsStore.bool("enabled")
        val allowed = Settings.canDrawOverlays(this)
        tile.state = if (on && allowed) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(this, if (on && allowed) R.drawable.ic_light_on else R.drawable.ic_light_off)
        tile.label = getString(R.string.app_name)
        tile.subtitle = getString(when {
            !allowed -> R.string.tile_needs_permission
            on -> R.string.tile_on
            else -> R.string.tile_off
        })
        tile.contentDescription = getString(R.string.app_name)
        tile.updateTile()
    }
}
