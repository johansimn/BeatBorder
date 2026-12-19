package local.beatborder.app

import android.service.notification.NotificationListenerService

/**
 * Exists only so the user can grant "Notification access", which is what Android requires before
 * an app may read other apps' media sessions (MediaSessionManager.getActiveSessions). BeatBorder
 * ignores the notifications themselves; NowPlaying reads Spotify's and Apple Music's sessions.
 */
class MediaListenerService : NotificationListenerService() {
    // Granting or withdrawing access in Settings binds or unbinds this service; tell Dart at once.
    override fun onListenerConnected() {
        PlatformMethods.permissionsMayHaveChanged(this)
    }

    override fun onListenerDisconnected() {
        PlatformMethods.permissionsMayHaveChanged(this)
    }
}
