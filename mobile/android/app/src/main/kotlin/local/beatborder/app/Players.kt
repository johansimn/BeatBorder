package local.beatborder.app

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager

/**
 * The music apps BeatBorder follows: the Mac's `PlayerKind` (raw values "spotify" and "music"),
 * with their Android package names. Audio capture is limited to these apps' UIDs, the way the Mac's
 * tap is limited to their processes.
 */
enum class Player(val id: String, val packageName: String, val displayName: String) {
    SPOTIFY("spotify", "com.spotify.music", "Spotify"),
    MUSIC("music", "com.apple.android.music", "Apple Music");

    fun isInstalled(context: Context): Boolean = try {
        context.packageManager.getApplicationInfo(packageName, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    fun uid(context: Context): Int? = try {
        context.packageManager.getApplicationInfo(packageName, 0).uid
    } catch (_: PackageManager.NameNotFoundException) {
        null
    }

    fun launchIntent(context: Context): Intent? =
        context.packageManager.getLaunchIntentForPackage(packageName)?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    companion object {
        fun forPackage(pkg: String?): Player? = entries.firstOrNull { it.packageName == pkg }
        fun forId(id: String?): Player? = entries.firstOrNull { it.id == id }

        /** The apps the "Music from" setting allows (Automatic = both). */
        fun allowed(): List<Player> = when (SettingsStore.musicSource()) {
            "spotify" -> listOf(SPOTIFY)
            "appleMusic" -> listOf(MUSIC)
            else -> entries.toList()
        }
    }
}
