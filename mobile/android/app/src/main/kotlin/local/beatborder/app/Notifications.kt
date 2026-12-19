package local.beatborder.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build

/**
 * The foreground-service notification: Android's stand-in for the Mac's menu bar item while the
 * light is on. It says what the light is doing (the menu's Beat Sync status line, or the song) and
 * offers the toggle ("Turn Light Off") and, when needed, "Allow Beat Sync".
 */
object Notifications {
    const val CHANNEL = "light"

    fun createChannel(context: Context) {
        val ch = NotificationChannel(CHANNEL, context.getString(R.string.channel_light), NotificationManager.IMPORTANCE_LOW).apply {
            description = context.getString(R.string.channel_light_description)
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(ch)
    }

    fun build(context: Context): Notification {
        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val off = PendingIntent.getService(
            context, 1, Intent(context, GlowService::class.java).setAction(GlowService.ACTION_LIGHT_OFF),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val track = NowPlaying.activeTrack()
        val text = track?.let { "${it.title} — ${it.artist}" } ?: AudioCapture.statusLine(context)
        val b = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_light_on)
            .setContentTitle(context.getString(R.string.notification_on))
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(Notification.Action.Builder(Icon.createWithResource(context, R.drawable.ic_light_off),
                context.getString(R.string.action_turn_off), off).build())
        if (AudioCapture.status == "needsConsent" || AudioCapture.status == "needsPermission") {
            val allow = PendingIntent.getActivity(
                context, 2, BridgeActivity.audioAccessIntent(context),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            b.addAction(Notification.Action.Builder(Icon.createWithResource(context, R.drawable.ic_light_on),
                context.getString(R.string.action_allow_beat_sync), allow).build())
        }
        if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return b.build()
    }
}

/**
 * The launcher shortcut (long-press the icon): "Turn Light Off" / "Turn Light On", the Android
 * counterpart of the Mac's Dock menu.
 */
object Shortcuts {
    fun update(context: Context) {
        val sm = context.getSystemService(ShortcutManager::class.java) ?: return
        val on = SettingsStore.bool("enabled")
        val label = context.getString(if (on) R.string.shortcut_turn_off else R.string.shortcut_turn_on)
        val shortcut = ShortcutInfo.Builder(context, "toggle")
            .setShortLabel(label)
            .setLongLabel(label)
            .setIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
            .setIntent(Intent(context, ToggleActivity::class.java).setAction(ToggleActivity.ACTION_TOGGLE))
            .build()
        try {
            sm.dynamicShortcuts = listOf(shortcut)
        } catch (_: Exception) {
            // Rate-limited or launcher without shortcuts: nothing to do.
        }
    }
}
