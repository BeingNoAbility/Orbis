package com.orbis.orbis

import android.Manifest
import android.app.Activity
import android.app.UiModeManager
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.content.res.Configuration
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQ_PICK_FILES = 4101
        private const val REQ_ALL_FILES_ACCESS = 4102
        private const val REQ_LEGACY_STORAGE = 4103
        private const val REQ_POST_NOTIFICATIONS = 4105
        private const val STALE_UPLOAD_MAX_AGE_MS = 12L * 60L * 60L * 1000L
        private const val MIN_FREE_SPACE_BYTES = 16L * 1024L * 1024L
        private const val SPACE_RECHECK_INTERVAL_BYTES = 4L * 1024L * 1024L

        private enum class StageResultStatus { OK, INSUFFICIENT_SPACE, FAILED }

        private data class StagedFileResult(
            val status: StageResultStatus,
            val path: String? = null,
            val stagedInCache: Boolean = false,
        )

        /**
         * Resolves a SAF `content://` URI to a direct local filesystem path when the
         * URI points to primary external storage and is directly readable by Rust.
         * Defined in `companion object` so background `ioExecutor` lambdas never capture
         * a reference to `MainActivity`.
         */
        private fun resolveDirectFilePathIfReadable(appContext: Context, uri: Uri): String? {
            return try {
                if ("file".equals(uri.scheme, ignoreCase = true)) {
                    val f = uri.path?.let(::File)
                    if (f != null && f.exists() && f.isFile && f.canRead()) {
                        return f.absolutePath
                    }
                }
                if (DocumentsContract.isDocumentUri(appContext, uri) &&
                    uri.authority == "com.android.externalstorage.documents"
                ) {
                    val docId = DocumentsContract.getDocumentId(uri)
                    val parts = docId.split(":", limit = 2)
                    if (parts.size == 2 && "primary".equals(parts[0], ignoreCase = true)) {
                        val candidate = File(Environment.getExternalStorageDirectory(), parts[1])
                        if (candidate.exists() && candidate.isFile && candidate.canRead()) {
                            return candidate.absolutePath
                        }
                    }
                }
                null
            } catch (_: Throwable) {
                null
            }
        }

        private fun materializeContentUri(
            appContext: Context,
            uri: Uri,
            batchId: Long,
            index: Int,
        ): StagedFileResult {
            resolveDirectFilePathIfReadable(appContext, uri)?.let {
                return StagedFileResult(StageResultStatus.OK, it, stagedInCache = false)
            }

            var displayName = "upload_${batchId}_$index"
            var declaredSize = -1L
            appContext.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val candidate = cursor.getString(idx)
                        if (!candidate.isNullOrBlank()) {
                            displayName = candidate.replace(Regex("[\\\\/:*?\"<>|]"), "_")
                        }
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        declaredSize = cursor.getLong(sizeIdx)
                    }
                }
            }
            val stageDir = File(File(appContext.cacheDir, "orbis_uploads"), "${batchId}_$index").apply {
                mkdirs()
            }
            if (declaredSize > 0) {
                if (stageDir.usableSpace < declaredSize + MIN_FREE_SPACE_BYTES) {
                    return StagedFileResult(StageResultStatus.INSUFFICIENT_SPACE)
                }
            } else if (stageDir.usableSpace < MIN_FREE_SPACE_BYTES * 2L) {
                // Unknown size (e.g. cloud SAF provider): require headroom before starting.
                return StagedFileResult(StageResultStatus.INSUFFICIENT_SPACE)
            }
            val dst = File(stageDir, displayName)
            return try {
                var bytesSinceCheck = 0L
                var insufficientSpace = false
                val stream = appContext.contentResolver.openInputStream(uri)
                    ?: return StagedFileResult(StageResultStatus.FAILED)
                stream.use { input ->
                    FileOutputStream(dst).use { output ->
                        val buffer = ByteArray(256 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            bytesSinceCheck += read.toLong()
                            if (declaredSize <= 0 && bytesSinceCheck >= SPACE_RECHECK_INTERVAL_BYTES) {
                                bytesSinceCheck = 0L
                                if (stageDir.usableSpace < MIN_FREE_SPACE_BYTES) {
                                    insufficientSpace = true
                                    break
                                }
                            }
                            output.write(buffer, 0, read)
                        }
                        if (!insufficientSpace) {
                            output.flush()
                        }
                    }
                }
                if (insufficientSpace) {
                    dst.delete()
                    return StagedFileResult(StageResultStatus.INSUFFICIENT_SPACE)
                }
                StagedFileResult(StageResultStatus.OK, dst.absolutePath, stagedInCache = true)
            } catch (_: Exception) {
                dst.delete()
                StagedFileResult(StageResultStatus.FAILED)
            }
        }
    }

    private var media3Controller: Media3PlayerController? = null
    private var transferChannel: MethodChannel? = null
    private var nativeFileChannel: MethodChannel? = null
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingStoragePermResult: MethodChannel.Result? = null
    private val pendingExternalPlayTracker = PendingExternalPlayTracker<MethodChannel.Result>()
    private var notificationPermRequested: Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Real AndroidX Media3 (ExoPlayer) + native SurfaceView HDR passthrough
        //    (with SurfaceProducer GPU Texture fallback).
        media3Controller?.destroy()
        val controller = Media3PlayerController(
            context = applicationContext,
            textureRegistry = flutterEngine.renderer,
            messenger = messenger,
            activity = this,
            surfaceViewSupported = true,
        )
        media3Controller = controller
        flutterEngine.platformViewsController.registry.registerViewFactory(
            Media3PlayerController.SURFACE_VIEW_TYPE,
            controller.createSurfaceViewFactory(),
        )

        // Prune stale SAF upload staging copies (>12h) in background so cache never balloons.
        val appCacheDir = applicationContext.cacheDir
        ioExecutor.execute { pruneStaleStagedUploads(appCacheDir) }

        // 2. Foreground Service bridge (`dataSync`) + Android TV detection + Full Storage Permission.
        transferChannel?.setMethodCallHandler(null)
        transferChannel = MethodChannel(messenger, "com.orbis.orbis/transfer_service").also { ch ->
            ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val title = call.argument<String>("title") ?: "Orbis Transfers"
                    val activeCount = call.argument<Int>("activeCount") ?: 1
                    val progress = call.argument<Int>("progress") ?: -1
                    ensureNotificationPermissionRequested()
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
        }

        // 3. Native Android File Picker (SAF multi-select) + Native Share Sheet (`ACTION_SEND`).
        nativeFileChannel?.setMethodCallHandler(null)
        nativeFileChannel = MethodChannel(messenger, "com.orbis.orbis/native_file").also { ch ->
            ch.setMethodCallHandler { call, result ->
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
                "listExternalMediaPlayers" -> {
                    val mimePrefix = call.argument<String>("mimePrefix") ?: "video"
                    result.success(listExternalMediaPlayers(mimePrefix))
                }
                "openExternalUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: "video/*"
                    val title = call.argument<String>("title")
                    @Suppress("UNCHECKED_CAST")
                    val headers = call.argument<Map<String, String>>("headers")
                    @Suppress("UNCHECKED_CAST")
                    val subtitles = call.argument<List<Map<String, Any?>>>("subtitles")
                    val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                        .coerceAtLeast(0L)
                    val preferredPackage = call.argument<String>("preferredPackage")
                    val preferredActivity = call.argument<String>("preferredActivity")
                    result.success(
                        launchExternalUrl(
                            url = url,
                            mimeType = mimeType,
                            title = title,
                            headers = headers,
                            subtitles = subtitles,
                            startPositionMs = startPositionMs,
                            preferredPackage = preferredPackage,
                            preferredActivity = preferredActivity,
                        ).launched,
                    )
                }
                "openExternalUrlForResult" -> {
                    val url = call.argument<String>("url") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: "video/*"
                    val title = call.argument<String>("title")
                    @Suppress("UNCHECKED_CAST")
                    val headers = call.argument<Map<String, String>>("headers")
                    @Suppress("UNCHECKED_CAST")
                    val subtitles = call.argument<List<Map<String, Any?>>>("subtitles")
                    val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                        .coerceAtLeast(0L)
                    val expectResult = call.argument<Boolean>("expectResult") ?: true
                    val preferredPackage = call.argument<String>("preferredPackage")
                    val preferredActivity = call.argument<String>("preferredActivity")
                    launchExternalUrlForResult(
                        url = url,
                        mimeType = mimeType,
                        title = title,
                        headers = headers,
                        subtitles = subtitles,
                        startPositionMs = startPositionMs,
                        expectResult = expectResult,
                        preferredPackage = preferredPackage,
                        preferredActivity = preferredActivity,
                        result = result,
                    )
                }
                "openLocalFile" -> {
                    val path = call.argument<String>("path") ?: ""
                    val mimeType = call.argument<String>("mimeType")
                    val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                        .coerceAtLeast(0L)
                    val preferredPackage = call.argument<String>("preferredPackage")
                    val preferredActivity = call.argument<String>("preferredActivity")
                    result.success(
                        launchOpenLocalFile(
                            localPath = path,
                            explicitMime = mimeType,
                            startPositionMs = startPositionMs,
                            preferredPackage = preferredPackage,
                            preferredActivity = preferredActivity,
                        ).launched,
                    )
                }
                "openLocalFileForResult" -> {
                    val path = call.argument<String>("path") ?: ""
                    val mimeType = call.argument<String>("mimeType")
                    val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                        .coerceAtLeast(0L)
                    val expectResult = call.argument<Boolean>("expectResult") ?: true
                    val preferredPackage = call.argument<String>("preferredPackage")
                    val preferredActivity = call.argument<String>("preferredActivity")
                    launchOpenLocalFileForResult(
                        localPath = path,
                        explicitMime = mimeType,
                        startPositionMs = startPositionMs,
                        expectResult = expectResult,
                        preferredPackage = preferredPackage,
                        preferredActivity = preferredActivity,
                        result = result,
                    )
                }
                "cleanupStagedUploads" -> {
                    @Suppress("UNCHECKED_CAST")
                    val paths = call.argument<List<String>>("paths").orEmpty()
                    val appCache = applicationContext.cacheDir
                    ioExecutor.execute { deleteStagedUploads(appCache, paths) }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
            }
        }
    }

    private fun ensureNotificationPermissionRequested() {
        if (notificationPermRequested || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return
        }
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        val isTv = uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature("android.software.leanback")
        if (isTv) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermRequested = true
            return
        }
        notificationPermRequested = true
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_POST_NOTIFICATIONS,
            )
        } catch (_: Throwable) {
            // Non-fatal if activity cannot prompt right now.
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

    private fun resolveLocalFileUriAndMime(
        localPath: String,
        explicitMime: String?,
    ): Triple<File, Uri, String>? {
        val file = File(localPath)
        if (!file.exists() || !file.isFile) return null
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val ext = file.extension.lowercase()
        val mime = explicitMime?.takeIf { it.isNotBlank() }
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            ?: "*/*"
        return Triple(file, uri, mime)
    }

    private fun launchShareFile(localPath: String, explicitMime: String?): Boolean {
        return try {
            val (file, uri, mime) = resolveLocalFileUriAndMime(localPath, explicitMime)
                ?: return false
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

    private fun buildExternalUrlIntent(
        url: String,
        mimeType: String,
        title: String?,
        headers: Map<String, String>?,
        subtitles: List<Map<String, Any?>>? = null,
        startPositionMs: Long = 0L,
        expectResult: Boolean = false,
    ): Intent {
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(Uri.parse(url), mimeType.ifBlank { "*/*" })
            // Never set FLAG_ACTIVITY_NEW_TASK when expecting ActivityResult back,
            // otherwise Android delivers RESULT_CANCELED immediately before the player opens.
            if (!expectResult) {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (!title.isNullOrBlank()) {
                putExtra("title", title)
                putExtra(Intent.EXTRA_TITLE, title)
            }
            if (startPositionMs > 0L) {
                val posInt = startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
                // MX Player / Nova / mpv-android / mpvKt / JustPlayer / VimU standard resume extra.
                putExtra("position", posInt)
                // VLC Android hint to honor resume position.
                putExtra("from_start", false)
            }
            if (expectResult) {
                putExtra("return_result", true)
            }
            if (!headers.isNullOrEmpty()) {
                // Standard MX Player / Nova / Kodi / VLC compatible header array `[k1, v1, k2, v2]`.
                val flat = ArrayList<String>(headers.size * 2)
                headers.forEach { (k, v) ->
                    flat.add(k)
                    flat.add(v)
                }
                putExtra("headers", flat.toTypedArray())
                headers.entries.firstOrNull { it.key.equals("user-agent", ignoreCase = true) }?.let {
                    putExtra("user_agent", it.value)
                }
            }
            if (!subtitles.isNullOrEmpty()) {
                val subUris = ArrayList<Uri>(subtitles.size)
                val subTitles = ArrayList<String>(subtitles.size)
                val localGrantUris = ArrayList<Uri>()
                for (sub in subtitles) {
                    val raw = (sub["uri"] as? String)?.trim().orEmpty()
                    if (raw.isEmpty()) continue
                    val subTitle = (sub["title"] as? String)?.trim().orEmpty()
                    val isLocal = sub["isLocalFile"] as? Boolean ?: false
                    val uri = if (isLocal) {
                        val f = File(raw)
                        if (!f.exists() || !f.isFile) continue
                        val contentUri = try {
                            FileProvider.getUriForFile(
                                this@MainActivity,
                                "$packageName.fileprovider",
                                f,
                            )
                        } catch (_: IllegalArgumentException) {
                            // Never let an unshareable subtitle path abort launching the video.
                            continue
                        }
                        localGrantUris.add(contentUri)
                        contentUri
                    } else {
                        Uri.parse(raw)
                    }
                    subUris.add(uri)
                    subTitles.add(subTitle.ifEmpty { "Subtitle ${subUris.size}" })
                }
                if (subUris.isNotEmpty()) {
                    if (localGrantUris.isNotEmpty()) {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        // Android only propagates FLAG_GRANT_READ_URI_PERMISSION for `data`
                        // and `clipData`, NOT custom extras (`subs`, `subtitles_location`).
                        val clip = ClipData.newRawUri("subtitles", localGrantUris.first())
                        for (i in 1 until localGrantUris.size) {
                            clip.addItem(ClipData.Item(localGrantUris[i]))
                        }
                        clipData = clip
                    }
                    // MX Player / Nova Video Player / JustPlayer / mpv-android standard extras.
                    putExtra("subs", subUris.toTypedArray())
                    putExtra("subs.name", subTitles.toTypedArray())
                    putExtra("subs.enable", arrayOf(subUris.first()))
                    // VLC Android compatible primary external subtitle extra.
                    putExtra("subtitles_location", subUris.first().toString())
                }
            }
        }
    }

    private fun queryIntentActivitiesCompat(intent: Intent): List<ResolveInfo> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.queryIntentActivities(
                    intent,
                    PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun resolveExplicitActivityCompat(intent: Intent): ResolveInfo? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.resolveActivity(
                    intent,
                    PackageManager.ResolveInfoFlags.of(0L),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.resolveActivity(intent, 0)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun listExternalMediaPlayers(mimePrefix: String): List<Map<String, String>> {
        val prefix = if (mimePrefix.trim().lowercase() == "audio") "audio" else "video"
        val isVideo = prefix == "video"
        val probeIntents = listOf(
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(Uri.parse("http://example.com/media"), "$prefix/*")
            },
            Intent(Intent.ACTION_VIEW).apply {
                type = "$prefix/*"
            },
        )
        val rawCandidates = ArrayList<ExternalPlayerCandidate>()
        for (probe in probeIntents) {
            for (info in queryIntentActivitiesCompat(probe)) {
                val actInfo = info.activityInfo ?: continue
                if (!actInfo.exported) continue
                val pkg = actInfo.packageName?.trim().orEmpty()
                val act = actInfo.name?.trim().orEmpty()
                if (pkg.isEmpty()) continue
                val label = try {
                    info.loadLabel(packageManager).toString().trim()
                } catch (_: Throwable) {
                    ""
                }.ifEmpty {
                    try {
                        actInfo.applicationInfo?.loadLabel(packageManager)?.toString()?.trim().orEmpty()
                    } catch (_: Throwable) {
                        ""
                    }
                }.ifEmpty { pkg }
                rawCandidates.add(
                    ExternalPlayerCandidate(
                        packageName = pkg,
                        activityName = act,
                        label = label,
                    ),
                )
            }
        }
        val sorted = ExternalPlayerTargetResolver.dedupeAndSortPlayers(
            candidates = rawCandidates,
            ownPackageName = packageName,
            isVideoQuery = isVideo,
        )
        return sorted.map { c ->
            mapOf(
                "packageName" to c.packageName,
                "activityName" to c.activityName,
                "label" to c.label,
            )
        }
    }

    private fun launchTargetedOrChooser(
        intent: Intent,
        chooserTitle: String,
        mimeType: String,
        preferredPackage: String?,
        preferredActivity: String?,
        starter: (Intent) -> Unit,
    ): ExternalPlayerLaunchOutcome {
        val target = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = preferredPackage,
            preferredActivity = preferredActivity,
            mimeType = mimeType,
        ) { pkg, act ->
            val probe = Intent(intent).apply {
                component = ComponentName(pkg, act)
            }
            resolveExplicitActivityCompat(probe)?.activityInfo?.exported == true
        }
        return ExternalPlayerTargetResolver.launchWithChooserFallback(
            target = target,
            launchDirect = { resolved ->
                if (resolved.activityName != null) {
                    intent.setPackage(null)
                    intent.component = ComponentName(resolved.packageName, resolved.activityName)
                } else {
                    intent.component = null
                    intent.setPackage(resolved.packageName)
                }
                starter(intent)
            },
            clearTargetAndLaunchChooser = {
                intent.component = null
                intent.setPackage(null)
                starter(Intent.createChooser(intent, chooserTitle))
            },
        )
    }

    private fun launchExternalUrl(
        url: String,
        mimeType: String,
        title: String?,
        headers: Map<String, String>?,
        subtitles: List<Map<String, Any?>>? = null,
        startPositionMs: Long = 0L,
        preferredPackage: String? = null,
        preferredActivity: String? = null,
    ): ExternalPlayerLaunchOutcome {
        if (url.isBlank()) {
            return ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
        return try {
            val intent = buildExternalUrlIntent(
                url = url,
                mimeType = mimeType,
                title = title,
                headers = headers,
                subtitles = subtitles,
                startPositionMs = startPositionMs,
                expectResult = false,
            )
            val chooserTitle = title?.takeIf { it.isNotBlank() } ?: "Orbis"
            launchTargetedOrChooser(
                intent = intent,
                chooserTitle = chooserTitle,
                mimeType = mimeType,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
                starter = ::startActivity,
            )
        } catch (_: Exception) {
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
    }

    private fun launchExternalUrlForResult(
        url: String,
        mimeType: String,
        title: String?,
        headers: Map<String, String>?,
        subtitles: List<Map<String, Any?>>? = null,
        startPositionMs: Long = 0L,
        expectResult: Boolean = true,
        preferredPackage: String? = null,
        preferredActivity: String? = null,
        result: MethodChannel.Result,
    ) {
        if (url.isBlank()) {
            result.success(mapOf("launched" to false, "fallbackToChooser" to false))
            return
        }
        if (!expectResult) {
            val outcome = launchExternalUrl(
                url = url,
                mimeType = mimeType,
                title = title,
                headers = headers,
                subtitles = subtitles,
                startPositionMs = startPositionMs,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
            )
            result.success(
                mapOf(
                    "launched" to outcome.launched,
                    "fallbackToChooser" to outcome.fallbackToChooser,
                ),
            )
            return
        }
        val intent = try {
            buildExternalUrlIntent(
                url = url,
                mimeType = mimeType,
                title = title,
                headers = headers,
                subtitles = subtitles,
                startPositionMs = startPositionMs,
                expectResult = true,
            )
        } catch (_: Exception) {
            result.success(mapOf("launched" to false, "fallbackToChooser" to false))
            return
        }
        val chooserTitle = title?.takeIf { it.isNotBlank() } ?: "Orbis"
        pendingExternalPlayTracker.beginLaunch(
            callback = result,
            deliver = { callback, payload -> callback.success(payload) },
        ) { requestCode ->
            launchTargetedOrChooser(
                intent = intent,
                chooserTitle = chooserTitle,
                mimeType = mimeType,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
            ) { launchIntent ->
                @Suppress("DEPRECATION")
                startActivityForResult(launchIntent, requestCode)
            }
        }
    }

    private fun launchOpenLocalFile(
        localPath: String,
        explicitMime: String?,
        startPositionMs: Long = 0L,
        preferredPackage: String? = null,
        preferredActivity: String? = null,
    ): ExternalPlayerLaunchOutcome {
        return try {
            val (file, uri, mime) = resolveLocalFileUriAndMime(localPath, explicitMime)
                ?: return ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra("title", file.name)
                if (startPositionMs > 0L) {
                    val posInt = startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
                    putExtra("position", posInt)
                    putExtra("from_start", false)
                }
            }
            launchTargetedOrChooser(
                intent = viewIntent,
                chooserTitle = file.name,
                mimeType = mime,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
                starter = ::startActivity,
            )
        } catch (_: Exception) {
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
    }

    private fun launchOpenLocalFileForResult(
        localPath: String,
        explicitMime: String?,
        startPositionMs: Long = 0L,
        expectResult: Boolean = true,
        preferredPackage: String? = null,
        preferredActivity: String? = null,
        result: MethodChannel.Result,
    ) {
        if (!expectResult) {
            val outcome = launchOpenLocalFile(
                localPath = localPath,
                explicitMime = explicitMime,
                startPositionMs = startPositionMs,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
            )
            result.success(
                mapOf(
                    "launched" to outcome.launched,
                    "fallbackToChooser" to outcome.fallbackToChooser,
                ),
            )
            return
        }
        val resolved = try {
            resolveLocalFileUriAndMime(localPath, explicitMime)
        } catch (_: Exception) {
            null
        }
        if (resolved == null) {
            result.success(mapOf("launched" to false, "fallbackToChooser" to false))
            return
        }
        val (file, uri, mime) = resolved
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra("title", file.name)
            putExtra("return_result", true)
            if (startPositionMs > 0L) {
                val posInt = startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
                putExtra("position", posInt)
                putExtra("from_start", false)
            }
        }
        pendingExternalPlayTracker.beginLaunch(
            callback = result,
            deliver = { callback, payload -> callback.success(payload) },
        ) { requestCode ->
            launchTargetedOrChooser(
                intent = viewIntent,
                chooserTitle = file.name,
                mimeType = mime,
                preferredPackage = preferredPackage,
                preferredActivity = preferredActivity,
            ) { launchIntent ->
                @Suppress("DEPRECATION")
                startActivityForResult(launchIntent, requestCode)
            }
        }
    }

    private fun extractNonNegativeLongExtra(data: Intent?, vararg keys: String): Long? {
        val extras = data?.extras ?: return null
        for (key in keys) {
            if (!extras.containsKey(key)) continue
            @Suppress("DEPRECATION")
            val raw = extras.get(key)
            val value = when (raw) {
                is Number -> raw.toLong()
                is String -> raw.trim().toLongOrNull()
                else -> null
            }
            if (value != null && value >= 0L) {
                return value
            }
        }
        return null
    }

    private fun pruneStaleStagedUploads(baseCacheDir: File) {
        val stageDir = File(baseCacheDir, "orbis_uploads")
        if (!stageDir.exists() || !stageDir.isDirectory) return
        val cutoff = System.currentTimeMillis() - STALE_UPLOAD_MAX_AGE_MS
        stageDir.listFiles()?.forEach { child ->
            try {
                if (child.lastModified() < cutoff) {
                    child.deleteRecursively()
                }
            } catch (_: Throwable) {
                // Ignore best-effort cleanup errors.
            }
        }
    }

    private fun deleteStagedUploads(baseCacheDir: File, paths: List<String>) {
        val stageRoot = try {
            File(baseCacheDir, "orbis_uploads").canonicalFile
        } catch (_: Throwable) {
            return
        }
        for (raw in paths) {
            try {
                val target = File(raw).canonicalFile
                if (target.path.startsWith(stageRoot.path + File.separator)) {
                    target.delete()
                    val parent = target.parentFile
                    if (parent != null && parent != stageRoot && parent.list()?.isEmpty() == true) {
                        parent.delete()
                    }
                }
            } catch (_: Throwable) {
                // Ignore best-effort cleanup errors.
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when {
            requestCode == REQ_PICK_FILES -> {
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
                // Copy/resolve SAF URIs off the main thread without capturing `MainActivity`.
                val appCtx = applicationContext
                val mainHandler = Handler(Looper.getMainLooper())
                val batchId = System.currentTimeMillis()
                ioExecutor.execute {
                    val staged = ArrayList<StagedFileResult>(uris.size)
                    var hitSpaceLimit = false
                    for ((idx, u) in uris.withIndex()) {
                        val res = materializeContentUri(appCtx, u, batchId, idx)
                        staged.add(res)
                        if (res.status == StageResultStatus.INSUFFICIENT_SPACE) {
                            hitSpaceLimit = true
                            break
                        }
                    }
                    if (hitSpaceLimit) {
                        // Clean up any partial staged copies from this batch rather than
                        // silently dropping failed files from the user's multi-selection.
                        for (item in staged) {
                            if (item.stagedInCache && item.path != null) {
                                try {
                                    File(item.path).delete()
                                } catch (_: Throwable) {
                                }
                            }
                        }
                    }
                    val paths = staged.mapNotNull { it.path }
                    mainHandler.post {
                        try {
                            if (hitSpaceLimit) {
                                callback.error(
                                    "INSUFFICIENT_STORAGE",
                                    "Not enough free storage space to stage selected file(s)",
                                    null,
                                )
                            } else {
                                callback.success(paths)
                            }
                        } catch (_: Throwable) {
                            // Engine already detached; staged files will be cleaned on next launch.
                        }
                    }
                }
            }
            requestCode == REQ_ALL_FILES_ACCESS -> {
                val callback = pendingStoragePermResult ?: return
                pendingStoragePermResult = null
                callback.success(hasAllFilesAccess())
            }
            pendingExternalPlayTracker.hasActiveRequest(requestCode) -> {
                val posMs = extractNonNegativeLongExtra(data, "position", "extra_position")
                val durMs = extractNonNegativeLongExtra(data, "duration", "extra_duration")
                val endBy = data?.getStringExtra("end_by")?.trim()?.takeIf { it.isNotEmpty() }
                pendingExternalPlayTracker.completeActivityResult(
                    requestCode = requestCode,
                    positionMs = posMs,
                    durationMs = durMs,
                    endBy = endBy,
                ) { callback, payload ->
                    callback.success(payload)
                }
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
        pendingPickResult?.let { stale ->
            try {
                stale.success(emptyList<String>())
            } catch (_: Throwable) {
            }
        }
        pendingPickResult = null
        pendingStoragePermResult?.let { stale ->
            try {
                stale.success(false)
            } catch (_: Throwable) {
            }
        }
        pendingStoragePermResult = null
        pendingExternalPlayTracker.flushStale { callback, payload ->
            callback.success(payload)
        }
        transferChannel?.setMethodCallHandler(null)
        transferChannel = null
        nativeFileChannel?.setMethodCallHandler(null)
        nativeFileChannel = null
        ioExecutor.shutdown()
        media3Controller?.destroy()
        media3Controller = null
        super.onDestroy()
    }
}
