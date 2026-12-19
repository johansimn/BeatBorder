package local.beatborder.app

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `beatborder/platform`: app info, the clock, links, permissions and theme files.
 *
 * Permission names: overlay, notificationListener, notifications, microphone, audioCapture,
 * mediaLibrary (iOS only). Statuses: granted, notGranted, denied, unsupported, pending (Android
 * opened a Settings page; the answer arrives on the permissions stream when the user comes back).
 */
object PlatformMethods {
    private lateinit var app: Context
    private var lastPermissions: Map<String, String> = emptyMap()

    fun install(context: Context) {
        app = context.applicationContext
        Hub.snapshots[Stream.PERMISSIONS] = { permissions(app).also { lastPermissions = it } }
    }

    /** Monotonic nanoseconds: System.nanoTime (CLOCK_MONOTONIC), the clock of every timestamp here. */
    fun clockNs(): Long = System.nanoTime()

    fun permissions(context: Context): Map<String, String> {
        fun g(ok: Boolean) = if (ok) "granted" else "notGranted"
        val nm = context.getSystemService(NotificationManager::class.java)
        val notifications = nm.areNotificationsEnabled() && (Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)
        return mapOf(
            "overlay" to g(Settings.canDrawOverlays(context)),
            "notificationListener" to g(NowPlaying.hasAccess(context)),
            "notifications" to g(notifications),
            "microphone" to g(context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
            "audioCapture" to g(AudioCapture.hasProjection),
            "mediaLibrary" to "unsupported",
        )
    }

    /** Called whenever a permission may have changed (back from Settings, after a dialog). */
    fun permissionsMayHaveChanged(context: Context) {
        val now = permissions(context)
        if (now != lastPermissions) {
            lastPermissions = now
            Hub.emit(Stream.PERMISSIONS, now)
        }
        NowPlaying.accessChanged()
        AudioCapture.reevaluate()
    }

    fun handle(context: Context, bridge: EngineBridge, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "getInfo" -> result.success(info(context, bridge))
            "getClock" -> result.success(mapOf("monotonicNs" to clockNs(), "elapsedRealtimeNs" to SystemClock.elapsedRealtimeNanos()))
            "openUrl" -> {
                val url = call.argument<String>("url") ?: throw IllegalArgumentException("url missing")
                val uri = Uri.parse(url)
                if (uri.scheme != "https" && uri.scheme != "http" && uri.scheme != "mailto") throw IllegalArgumentException("Only web links can be opened")
                result.success(launch(context, Intent(Intent.ACTION_VIEW, uri)))
            }
            "openSystemSettings" -> result.success(openSettings(context, call.argument<String>("page") ?: "app"))
            "getPermissions" -> result.success(permissions(context).also { lastPermissions = it })
            "requestPermission" -> requestPermission(context, call.argument<String>("name") ?: "", result)
            "exportTheme" -> {
                val json = call.argument<String>("json") ?: throw IllegalArgumentException("json missing")
                val name = call.argument<String>("fileName") ?: "BeatBorder Theme.beatborder.json"
                BridgeActivity.exportTheme(context, name, json) { answer(result, it ?: "cancelled") }
            }
            "importTheme" -> BridgeActivity.start(context, BridgeActivity.KIND_IMPORT) { answer(result, it) }
            // Android keeps no screen awake for the light (the Mac doesn't either).
            "setKeepScreenOn" -> result.success(false)
            else -> return false
        }
        return true
    }

    private fun answer(result: MethodChannel.Result, value: Any?) {
        if (value is BridgeActivity.Failure) result.error("failed", value.message, null) else result.success(value)
    }

    private fun info(context: Context, bridge: EngineBridge): Map<String, Any?> {
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf(
            "platform" to "android",
            "role" to bridge.role.id,
            "osVersion" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "appVersion" to (pkg.versionName ?: "0"),
            "buildNumber" to pkg.longVersionCode.toString(),
            "packageName" to context.packageName,
            "deviceModel" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "capabilities" to mapOf(
                "overlay" to true,
                "inAppGlow" to false,
                "systemAudioCapture" to true,
                "microphoneCapture" to true,
                "nowPlayingPlayers" to Player.entries.map { it.id },
                "transportControls" to true,
                "seek" to true,
                "quickToggle" to true,
                "launchAtLogin" to true,
                "hideFromCapture" to (Build.VERSION.SDK_INT >= 35),
                "miniPlayerOverlay" to true,
                "themeFiles" to true,
                "multipleDisplays" to false,
                "hdr" to false,
                "selfUpdate" to false,
                "keepScreenOn" to false,
            ),
        )
    }

    private fun requestPermission(context: Context, name: String, result: MethodChannel.Result) {
        when (name) {
            "overlay", "notificationListener" -> {
                launch(context, settingsIntent(context, name))
                result.success("pending")
            }
            "notifications" -> {
                if (Build.VERSION.SDK_INT < 33) {
                    launch(context, settingsIntent(context, "notifications"))
                    result.success("pending")
                } else BridgeActivity.requestPermissions(context, listOf(Manifest.permission.POST_NOTIFICATIONS)) {
                    result.success(permissions(context)["notifications"])
                }
            }
            "microphone" -> BridgeActivity.requestPermissions(context, listOf(Manifest.permission.RECORD_AUDIO)) {
                result.success(permissions(context)["microphone"])
            }
            "audioCapture" -> AudioCapture.requestAccess(context) { result.success(permissions(context)["audioCapture"]) }
            "mediaLibrary" -> result.success("unsupported")
            else -> result.error("bad_args", "Unknown permission $name", null)
        }
    }

    private fun settingsIntent(context: Context, page: String): Intent {
        val pkgUri = Uri.parse("package:${context.packageName}")
        return when (page) {
            "overlay" -> Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, pkgUri)
            "notificationListener" -> if (Build.VERSION.SDK_INT >= 30)
                Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                    Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                    ComponentName(context, MediaListenerService::class.java).flattenToString(),
                )
            else Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
            "notifications" -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            "battery" -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
            "accessibility" -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri)
        }
    }

    private fun openSettings(context: Context, page: String): Boolean {
        if (launch(context, settingsIntent(context, page))) return true
        // Some devices lack the specific page: fall back to the app's own settings page.
        return launch(context, settingsIntent(context, "app"))
    }

    fun launch(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (_: Exception) {
        false
    }
}
