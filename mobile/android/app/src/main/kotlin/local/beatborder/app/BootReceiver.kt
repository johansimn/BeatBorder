package local.beatborder.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Launch at login (the Mac's login item): after a restart, BeatBorder opens and — as opening it
 * always does — turns the light on. After an update the light simply carries on if it was on (the
 * Mac's updater relaunches the app). Both broadcasts allow starting a foreground service from the
 * background; audio capture still needs the user's consent again, which the notification offers.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        SettingsStore.init(context)
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED -> {
                if (!SettingsStore.bool("launchAtLogin")) return
                if (!SettingsStore.bool("enabled")) SettingsStore.set("enabled", true)
                GlowController.sync(context)
            }
            Intent.ACTION_MY_PACKAGE_REPLACED -> GlowController.sync(context)
        }
    }
}
