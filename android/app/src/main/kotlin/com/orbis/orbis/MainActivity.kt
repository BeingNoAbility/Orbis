package com.orbis.orbis

import android.Manifest
import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_PICK_FILES = 4101
        private const val REQ_ALL_FILES_ACCESS = 4102
        private const val REQ_LEGACY_STORAGE = 4103
    }

    private var media3Controller: Media3PlayerController? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingStoragePermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Real AndroidX Media3 (ExoPlayer) + SurfaceProducer GPU Texture bridge.
        media3Controller?.destroy()
        media3Controller = Media3PlayerController(
            context = applicationContext,
            textureRegistry = flutterEngine.renderer,
            messenger = messenger,
        )

        // 2. Foreground Service bridge (`dataSync`) + Android TV detection + Full Storage Permission.
        MethodChannel(messenger, "com.orbis.orbis/transfer_service").setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val title = call.argument<String>("title") ?: "Orbis Transfers"
                    val activeCount = call.argument<Int>("activeCount") ?: 1
                    val progress = call.argument<Int>("progress") ?: -1
                    TransferForegroundService.update(applicationContext, title, activeCount, progress)
                    result.success(null)
                }
                "stop" -> {
                    TransferForegroundService.stop(applicationContext)
                    result.success(null)
                }
                "isAndroidTv" -> {
                    val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
                    val isTv = uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature("android.software.leanback")
                    result.success(isTv)
                }
                "hasAllFilesPermission" -> {
                    result.success(hasAllFilesAccess())
                }
                "requestAllFilesPermission" -> {
                    requestAllFilesAccess(result)
                }
                "getScreenBrightness" -> {
                    val attrs = window.attributes
                    var value = attrs.screenBrightness.toDouble()
                    if (value < 0.0) {
                        val sys = try {
                            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS)
                        } catch (_: Exception) {
                            128
                        }
                        value = (sys / 255.0).coerceIn(0.02, 1.0)
                    }
                    result.success(value.coerceIn(0.02, 1.0))
                }
                "setScreenBrightness" -> {
                    val value = call.argument<Double>("value") ?: -1.0
                    runOnUiThread {
                        val attrs = window.attributes
                        attrs.screenBrightness = if (value < 0.0) {
                            android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        } else {
                            value.toFloat().coerceIn(0.02f, 1.0f)
                        }
                        window.attributes = attrs
                    }
                    result.success(null)
                }
                "getMediaVolume" -> {
                    val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    if (audio == null) {
                        result.success(0.5)
                    } else {
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val cur = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                        result.success((cur.toDouble() / max.toDouble()).coerceIn(0.0, 1.0))
                    }
                }
                "setMediaVolume" -> {
                    val value = (call.argument<Double>("value") ?: 0.5).coerceIn(0.0, 1.0)
                    val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    if (audio != null) {
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val target = (value * max).toInt().coerceIn(0, max)
                        audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 3. Native Android File Picker (SAF multi-select) + Native Share Sheet (`ACTION_SEND`).
        MethodChannel(messenger, "com.orbis.orbis/native_file").setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFiles" -> {
                    val allowMultiple = call.argument<Boolean>("allowMultiple") ?: true
                    launchFilePicker(allowMultiple, result)
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val subject = call.argument<String>("subject")
                    result.success(launchShareText(text, subject))
                }
                "shareFile" -> {
                    val path = call.argument<String>("path") ?: ""
                    val mimeType = call.argument<String>("mimeType")
                    result.success(launchShareFile(path, mimeType))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun hasAllFilesAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            val readOk = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
            val writeOk = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
            readOk && writeOk
        }
    }

    private fun requestAllFilesAccess(result: MethodChannel.Result) {
        if (hasAllFilesAccess()) {
            result.success(true)
            return
        }
        pendingStoragePermResult?.success(false)
        pendingStoragePermResult = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName"),
                )
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQ_ALL_FILES_ACCESS)
            } catch (_: Exception) {
                try {
                    val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                    @Suppress("DEPRECATION")
                    startActivityForResult(fallback, REQ_ALL_FILES_ACCESS)
                } catch (_: Exception) {
                    pendingStoragePermResult = null
                    result.success(false)
                }
            }
        } else {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE,
                ),
                REQ_LEGACY_STORAGE,
            )
        }
    }

    private fun launchFilePicker(allowMultiple: Boolean, result: MethodChannel.Result) {
        pendingPickResult?.success(emptyList<String>())
        pendingPickResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, allowMultiple)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_PICK_FILES)
        } catch (_: Exception) {
            pendingPickResult = null
            result.success(emptyList<String>())
        }
    }

    private fun launchShareText(text: String, subject: String?): Boolean {
        if (text.isBlank()) return false
        return try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
                if (!subject.isNullOrBlank()) {
                    putExtra(Intent.EXTRA_SUBJECT, subject)
                }
            }
            startActivity(Intent.createChooser(send, subject ?: "Orbis"))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun launchShareFile(localPath: String, explicitMime: String?): Boolean {
        val file = File(localPath)
        if (!file.exists() || !file.isFile) return false
        return try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file,
            )
            val ext = file.extension.lowercase()
            val mime = explicitMime
                ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "*/*"
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, file.name))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun materializeContentUri(uri: Uri): String? {
        var displayName = "upload_${System.currentTimeMillis()}"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    val candidate = cursor.getString(idx)
                    if (!candidate.isNullOrBlank()) {
                        displayName = candidate.replace(Regex("[\\\\/:*?\"<>|]"), "_")
                    }
                }
            }
        }
        val stageDir = File(cacheDir, "orbis_uploads").apply { mkdirs() }
        val dst = File(stageDir, displayName)
        return try {
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(dst).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: return null
            dst.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_PICK_FILES -> {
                val callback = pendingPickResult ?: return
                pendingPickResult = null
                if (resultCode != Activity.RESULT_OK || data == null) {
                    callback.success(emptyList<String>())
                    return
                }
                val uris = mutableListOf<Uri>()
                val clip = data.clipData
                if (clip != null) {
                    for (i in 0 until clip.itemCount) {
                        clip.getItemAt(i)?.uri?.let(uris::add)
                    }
                } else {
                    data.data?.let(uris::add)
                }
                // Copy picked SAF streams off the main thread so large files never ANR.
                Thread {
                    val paths = uris.mapNotNull(::materializeContentUri)
                    runOnUiThread { callback.success(paths) }
                }.start()
            }
            REQ_ALL_FILES_ACCESS -> {
                val callback = pendingStoragePermResult ?: return
                pendingStoragePermResult = null
                callback.success(hasAllFilesAccess())
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_LEGACY_STORAGE) {
            val callback = pendingStoragePermResult ?: return
            pendingStoragePermResult = null
            callback.success(hasAllFilesAccess())
        }
    }

    override fun onDestroy() {
        media3Controller?.destroy()
        media3Controller = null
        super.onDestroy()
    }
}
