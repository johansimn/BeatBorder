package local.beatborder.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle

/**
 * Invisible activity that runs a system dialog for whichever engine asked (the UI's or the
 * overlay's, which has no activity of its own) and reports the outcome:
 *
 *  - permissions: runtime permissions (RECORD_AUDIO, POST_NOTIFICATIONS) → Map<String, Boolean>
 *  - audioAccess: everything Beat Sync needs for the chosen input — RECORD_AUDIO, then for
 *    "playback" Android's capture consent ("BeatBorder will have access to … audio") → status
 *  - export: ACTION_CREATE_DOCUMENT and write the theme JSON → "saved" | "cancelled"
 *  - import: ACTION_OPEN_DOCUMENT and read the theme JSON → String | null
 */
class BridgeActivity : Activity() {
    companion object {
        private const val EXTRA_KIND = "kind"
        private const val EXTRA_ID = "id"
        private const val EXTRA_PERMISSIONS = "permissions"
        private const val EXTRA_FILE_NAME = "fileName"
        private const val EXTRA_JSON = "json"
        const val KIND_PERMISSIONS = "permissions"
        const val KIND_AUDIO_ACCESS = "audioAccess"
        const val KIND_EXPORT = "export"
        const val KIND_IMPORT = "import"
        private const val REQ_PERMISSIONS = 1
        private const val REQ_PROJECTION = 2
        private const val REQ_EXPORT = 3
        private const val REQ_IMPORT = 4
        private const val MAX_THEME_BYTES = 1 shl 20

        private val pending = mutableMapOf<Int, (Any?) -> Unit>()
        private var nextId = 1

        fun start(context: Context, kind: String, extras: (Intent) -> Unit = {}, done: (Any?) -> Unit) {
            val id = nextId++
            pending[id] = done
            val i = Intent(context, BridgeActivity::class.java)
                .putExtra(EXTRA_KIND, kind)
                .putExtra(EXTRA_ID, id)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            extras(i)
            context.startActivity(i)
        }

        fun requestPermissions(context: Context, permissions: List<String>, done: (Any?) -> Unit) =
            start(context, KIND_PERMISSIONS, { it.putExtra(EXTRA_PERMISSIONS, permissions.toTypedArray()) }, done)

        fun exportTheme(context: Context, fileName: String, json: String, done: (Any?) -> Unit) =
            start(context, KIND_EXPORT, { it.putExtra(EXTRA_FILE_NAME, fileName).putExtra(EXTRA_JSON, json) }, done)

        /** For the notification's "Allow Beat Sync" action (nobody waits for the answer). */
        fun audioAccessIntent(context: Context): Intent = Intent(context, BridgeActivity::class.java)
            .putExtra(EXTRA_KIND, KIND_AUDIO_ACCESS)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    private var id = 0
    private var kind = ""
    private var answered = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        id = intent.getIntExtra(EXTRA_ID, 0)
        kind = intent.getStringExtra(EXTRA_KIND) ?: ""
        if (savedInstanceState != null) return   // recreated while a dialog is up: wait for it
        when (kind) {
            KIND_PERMISSIONS -> {
                val wanted = intent.getStringArrayExtra(EXTRA_PERMISSIONS) ?: emptyArray()
                val missing = wanted.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
                if (missing.isEmpty()) finishWith(wanted.associateWith { true }) else requestPermissions(missing.toTypedArray(), REQ_PERMISSIONS)
            }
            KIND_AUDIO_ACCESS -> audioAccess()
            KIND_EXPORT -> startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/json"
                putExtra(Intent.EXTRA_TITLE, intent.getStringExtra(EXTRA_FILE_NAME) ?: "BeatBorder Theme.beatborder.json")
            }, REQ_EXPORT)
            KIND_IMPORT -> startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                // .beatborder.json files can arrive typed as JSON, text or plain bytes.
                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/plain", "text/json", "application/octet-stream"))
            }, REQ_IMPORT)
            else -> finishWith(null)
        }
    }

    private fun audioAccess() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERMISSIONS)
            return
        }
        AudioCapture.accessRequested()
        if (AudioCapture.input() == "microphone" || AudioCapture.hasProjection) {
            // We're in the foreground now, which Android requires to start listening to the microphone.
            AudioCapture.reevaluate()
            finishWith(AudioCapture.status)
            return
        }
        val mpm = getSystemService(MediaProjectionManager::class.java)
        // Whole-screen consent: the single-app choice would limit capture to that app's audio and
        // confuse the purpose (BeatBorder never looks at the screen).
        val consent = if (Build.VERSION.SDK_INT >= 34)
            mpm.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
        else mpm.createScreenCaptureIntent()
        startActivityForResult(consent, REQ_PROJECTION)
    }

    @Deprecated("Activity result API without AndroidX")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        PlatformMethods.permissionsMayHaveChanged(this)
        if (kind == KIND_AUDIO_ACCESS) {
            if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) audioAccess()
            else {
                AudioCapture.reevaluate()
                finishWith(AudioCapture.status)
            }
            return
        }
        val wanted = intent.getStringArrayExtra(EXTRA_PERMISSIONS) ?: emptyArray()
        finishWith(wanted.associateWith { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED })
    }

    @Deprecated("Activity result API without AndroidX")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_PROJECTION -> {
                if (resultCode == RESULT_OK && data != null) {
                    // The service must add its mediaProjection type before using the consent.
                    AudioCapture.deliverConsent(this, resultCode, data)
                    finishWith("granted")
                } else {
                    AudioCapture.consentDeclined()
                    finishWith("denied")
                }
            }
            REQ_EXPORT -> {
                val uri = data?.data
                if (resultCode != RESULT_OK || uri == null) { finishWith("cancelled"); return }
                try {
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write((intent.getStringExtra(EXTRA_JSON) ?: "").toByteArray()) }
                        ?: throw IllegalStateException("The file couldn't be opened for writing.")
                    finishWith("saved")
                } catch (e: Exception) {
                    finishWith(Failure(e.message ?: "The theme couldn't be saved."))
                }
            }
            REQ_IMPORT -> {
                val uri = data?.data
                if (resultCode != RESULT_OK || uri == null) { finishWith(null); return }
                try {
                    val bytes = contentResolver.openInputStream(uri)?.use { s ->
                        val out = java.io.ByteArrayOutputStream()
                        val chunk = ByteArray(16 * 1024)
                        while (true) {
                            val n = s.read(chunk)
                            if (n < 0) break
                            out.write(chunk, 0, n)
                            if (out.size() > MAX_THEME_BYTES) throw IllegalStateException("That file is too large to be a BeatBorder theme.")
                        }
                        out.toByteArray()
                    } ?: throw IllegalStateException("The file couldn't be opened.")
                    finishWith(String(bytes, Charsets.UTF_8))
                } catch (e: Exception) {
                    finishWith(Failure(e.message ?: "The theme couldn't be read."))
                }
            }
        }
    }

    /** An error to hand back to Dart as a PlatformException. */
    class Failure(val message: String)

    private fun finishWith(value: Any?) {
        if (!answered) {
            answered = true
            pending.remove(id)?.invoke(value)
        }
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    override fun onDestroy() {
        if (isFinishing && !answered) {
            answered = true
            pending.remove(id)?.invoke(null)
        }
        super.onDestroy()
    }
}
