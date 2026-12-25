package com.orbis.orbis.platform

import android.app.Activity
import android.content.ClipData
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import androidx.core.net.toUri
import com.orbis.orbis.ExternalPlayerCandidate
import com.orbis.orbis.ExternalPlayerLaunchOutcome
import com.orbis.orbis.ExternalPlayerTargetResolver
import com.orbis.orbis.PendingExternalPlayTracker
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Handles `com.orbis.orbis/native_file`:
 * - SAF multi-file picker with cancellable background staging & cache cleanup
 * - Native Share Sheet (`ACTION_SEND` with `ClipData` URI read grant)
 * - External media player discovery and targeted / chooser launches with `ActivityResult` resume
 */
internal class ExternalPlayerAndShareBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val inboundShareBridge: InboundShareBridge? = null,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val cancelled = AtomicBoolean(false)
    private var pendingPickResult: MethodChannel.Result? = null
    private val pendingExternalPlayTracker = PendingExternalPlayTracker<MethodChannel.Result>()

    init {
        channel.setMethodCallHandler(this)
        inboundShareBridge?.attachChannel(::pushSharedFilesToDart, ::pushShareNoticeToDart)
        val appCacheDir = activity.applicationContext.cacheDir
        executeIoSafely { SafUploadStager.pruneStaleStagedUploads(appCacheDir) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFiles" -> launchFilePicker(call.argument<Boolean>("allowMultiple") ?: true, result)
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
            "openExternalUrlForResult" -> handleOpenExternalUrlForResult(call, result)
            "openLocalFile" -> handleOpenLocalFile(call, result)
            "openLocalFileForResult" -> handleOpenLocalFileForResult(call, result)
            "cleanupStagedUploads" -> {
                val paths = readStringList(call, "paths")
                val appCache = activity.applicationContext.cacheDir
                executeIoSafely { SafUploadStager.deleteStagedUploads(appCache, paths) }
                result.success(null)
            }
            "takePendingSharedFiles" -> {
                result.success(inboundShareBridge?.takePendingSharedFiles() ?: emptyList<String>())
            }
            "takePendingShareNotice" -> {
                result.success(inboundShareBridge?.takePendingShareNotice())
            }
            else -> result.notImplemented()
        }
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQ_PICK_FILES) {
            handlePickFilesResult(resultCode, data)
            return true
        }
        if (pendingExternalPlayTracker.hasActiveRequest(requestCode)) {
            val posMs = extractNonNegativeLongExtra(data, "position", "extra_position")
            val durMs = extractNonNegativeLongExtra(data, "duration", "extra_duration")
            val endBy = data?.getStringExtra("end_by")?.trim()?.takeIf { it.isNotEmpty() }
            pendingExternalPlayTracker.completeActivityResult(
                requestCode = requestCode,
                positionMs = posMs,
                durationMs = durMs,
                endBy = endBy,
            ) { callback, payload -> callback.success(payload) }
            return true
        }
        return false
    }

    fun destroy() {
        cancelled.set(true)
        inboundShareBridge?.detachChannel()
        pendingPickResult?.let { stale ->
            try {
                stale.success(emptyList<String>())
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring stale file picker callback on detached engine", e)
            }
        }
        pendingPickResult = null
        pendingExternalPlayTracker.flushStale { callback, payload -> callback.success(payload) }
        channel.setMethodCallHandler(null)
        mainHandler.removeCallbacksAndMessages(null)
        ioExecutor.shutdownNow()
    }

    private fun pushSharedFilesToDart(paths: List<String>, onDeliveryFailed: () -> Unit) {
        mainHandler.post {
            if (cancelled.get()) {
                onDeliveryFailed()
                return@post
            }
            try {
                channel.invokeMethod(
                    "onSharedFilesReceived",
                    paths,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) = Unit

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            Log.w(TAG, "Dart rejected onSharedFilesReceived ($errorCode): $errorMessage")
                            onDeliveryFailed()
                        }

                        override fun notImplemented() {
                            Log.w(TAG, "Dart handler not registered for onSharedFilesReceived; re-queueing")
                            onDeliveryFailed()
                        }
                    },
                )
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring onSharedFilesReceived on detached engine; re-queueing", e)
                onDeliveryFailed()
            }
        }
    }

    private fun pushShareNoticeToDart(code: String, onDeliveryFailed: () -> Unit) {
        mainHandler.post {
            if (cancelled.get()) {
                onDeliveryFailed()
                return@post
            }
            try {
                channel.invokeMethod(
                    "onInboundShareNotice",
                    code,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) = Unit

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            Log.w(TAG, "Dart rejected onInboundShareNotice ($errorCode): $errorMessage")
                            onDeliveryFailed()
                        }

                        override fun notImplemented() {
                            Log.w(TAG, "Dart handler not registered for onInboundShareNotice; re-queueing")
                            onDeliveryFailed()
                        }
                    },
                )
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring onInboundShareNotice on detached engine; re-queueing", e)
                onDeliveryFailed()
            }
        }
    }

    private fun executeIoSafely(task: () -> Unit) {
        if (cancelled.get() || ioExecutor.isShutdown) return
        try {
            ioExecutor.execute(task)
        } catch (e: RejectedExecutionException) {
            Log.w(TAG, "Skipped background IO task after executor shutdown", e)
        }
    }

    private fun handleOpenExternalUrlForResult(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url") ?: ""
        val mimeType = call.argument<String>("mimeType") ?: "video/*"
        val title = call.argument<String>("title")
        val headers = readStringMap(call, "headers")
        val subtitles = readSubtitleMaps(call, "subtitles")
        val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
        val expectResult = call.argument<Boolean>("expectResult") ?: true
        val preferredPackage = call.argument<String>("preferredPackage")
        val preferredActivity = call.argument<String>("preferredActivity")

        if (url.isBlank()) {
            result.success(mapOf("launched" to false, "fallbackToChooser" to false))
            return
        }
        if (!expectResult) {
            val outcome = launchExternalUrl(
                url, mimeType, title, headers, subtitles, startPositionMs, preferredPackage, preferredActivity,
            )
            result.success(
                mapOf("launched" to outcome.launched, "fallbackToChooser" to outcome.fallbackToChooser),
            )
            return
        }
        val intent = try {
            buildExternalUrlIntent(url, mimeType, title, headers, subtitles, startPositionMs, expectResult = true)
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed constructing external URL intent", e)
            result.success(mapOf("launched" to false, "fallbackToChooser" to false))
            return
        }
        val chooserTitle = title?.takeIf { it.isNotBlank() } ?: "Orbis"
        pendingExternalPlayTracker.beginLaunch(
            callback = result,
            deliver = { callback, payload -> callback.success(payload) },
        ) { requestCode ->
            launchTargetedOrChooser(intent, chooserTitle, mimeType, preferredPackage, preferredActivity) { launchIntent ->
                @Suppress("DEPRECATION")
                activity.startActivityForResult(launchIntent, requestCode)
            }
        }
    }

    private fun handleOpenLocalFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path") ?: ""
        val mimeType = call.argument<String>("mimeType")
        val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
        val preferredPackage = call.argument<String>("preferredPackage")
        val preferredActivity = call.argument<String>("preferredActivity")
        result.success(
            launchOpenLocalFile(path, mimeType, startPositionMs, preferredPackage, preferredActivity).launched,
        )
    }

    private fun handleOpenLocalFileForResult(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path") ?: ""
        val mimeType = call.argument<String>("mimeType")
        val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
        val expectResult = call.argument<Boolean>("expectResult") ?: true
        val preferredPackage = call.argument<String>("preferredPackage")
        val preferredActivity = call.argument<String>("preferredActivity")

        if (!expectResult) {
            val outcome = launchOpenLocalFile(path, mimeType, startPositionMs, preferredPackage, preferredActivity)
            result.success(
                mapOf("launched" to outcome.launched, "fallbackToChooser" to outcome.fallbackToChooser),
            )
            return
        }
        val resolved = resolveLocalFileUriAndMime(path, mimeType)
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
                putExtra("position", startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                putExtra("from_start", false)
            }
        }
        pendingExternalPlayTracker.beginLaunch(
            callback = result,
            deliver = { callback, payload -> callback.success(payload) },
        ) { requestCode ->
            launchTargetedOrChooser(viewIntent, file.name, mime, preferredPackage, preferredActivity) { launchIntent ->
                @Suppress("DEPRECATION")
                activity.startActivityForResult(launchIntent, requestCode)
            }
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
            activity.startActivityForResult(intent, REQ_PICK_FILES)
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed launching SAF file picker", e)
            pendingPickResult = null
            result.success(emptyList<String>())
        }
    }

    private fun handlePickFilesResult(resultCode: Int, data: Intent?) {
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
        val appCtx = activity.applicationContext
        val batchId = System.currentTimeMillis()
        val cancelFlag = cancelled
        executeIoSafely {
            val staged = ArrayList<StagedFileResult>(uris.size)
            var hitSpaceLimit = false
            for ((idx, u) in uris.withIndex()) {
                val res = SafUploadStager.materializeContentUri(appCtx, u, batchId, idx, cancelFlag)
                staged.add(res)
                if (res.status == StageResultStatus.INSUFFICIENT_SPACE) {
                    hitSpaceLimit = true
                    break
                }
                if (res.status == StageResultStatus.CANCELLED) {
                    break
                }
            }
            if (hitSpaceLimit || cancelFlag.get()) {
                val stagedPaths = staged.filter { it.stagedInCache }.mapNotNull { it.path }
                SafUploadStager.deleteStagedUploads(appCtx.cacheDir, stagedPaths)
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
                    } else if (cancelFlag.get()) {
                        callback.success(emptyList<String>())
                    } else {
                        callback.success(paths)
                    }
                } catch (e: IllegalStateException) {
                    Log.w(TAG, "Ignoring SAF picker reply after engine detach", e)
                }
            }
        }
    }

    private fun launchShareText(text: String, subject: String?): Boolean {
        if (text.isBlank()) return false
        return try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
                if (!subject.isNullOrBlank()) putExtra(Intent.EXTRA_SUBJECT, subject)
            }
            activity.startActivity(Intent.createChooser(send, subject ?: "Orbis"))
            true
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed launching shareText chooser", e)
            false
        }
    }

    private fun resolveLocalFileUriAndMime(
        localPath: String,
        explicitMime: String?,
    ): Triple<File, Uri, String>? {
        return try {
            val file = File(localPath).canonicalFile
            if (!file.exists() || !file.isFile) return null
            val appDataDir = activity.applicationContext.filesDir.parentFile?.canonicalFile
            if (appDataDir != null) {
                val databasesRoot = File(appDataDir, "databases").canonicalFile
                if (file.path.startsWith(databasesRoot.path + File.separator)) {
                    Log.w(TAG, "Blocked FileProvider exposure of app-private database path")
                    return null
                }
            }
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
            val ext = file.extension.lowercase(Locale.ROOT)
            val mime = explicitMime?.takeIf { it.isNotBlank() }
                ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "*/*"
            Triple(file, uri, mime)
        } catch (e: IOException) {
            Log.w(TAG, "Failed canonicalizing local file for FileProvider", e)
            null
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "Path is outside FileProvider roots", e)
            null
        }
    }

    private fun launchShareFile(localPath: String, explicitMime: String?): Boolean {
        return try {
            val (file, uri, mime) = resolveLocalFileUriAndMime(localPath, explicitMime) ?: return false
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(send, file.name))
            true
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed launching shareFile chooser", e)
            false
        }
    }

    private fun buildExternalUrlIntent(
        url: String,
        mimeType: String,
        title: String?,
        headers: Map<String, String>?,
        subtitles: List<Map<String, Any?>>?,
        startPositionMs: Long,
        expectResult: Boolean,
    ): Intent {
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(url.toUri(), mimeType.ifBlank { "*/*" })
            if (!expectResult) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (!title.isNullOrBlank()) {
                putExtra("title", title)
                putExtra(Intent.EXTRA_TITLE, title)
            }
            if (startPositionMs > 0L) {
                putExtra("position", startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                putExtra("from_start", false)
            }
            if (expectResult) putExtra("return_result", true)
            attachExternalHeaders(this, headers)
            attachExternalSubtitles(this, subtitles)
        }
    }

    private fun attachExternalHeaders(intent: Intent, headers: Map<String, String>?) {
        if (headers.isNullOrEmpty()) return
        val flat = ArrayList<String>(headers.size * 2)
        headers.forEach { (k, v) ->
            flat.add(k)
            flat.add(v)
        }
        intent.putExtra("headers", flat.toTypedArray())
        headers.entries.firstOrNull { it.key.equals("user-agent", ignoreCase = true) }?.let {
            intent.putExtra("user_agent", it.value)
        }
    }

    private fun attachExternalSubtitles(intent: Intent, subtitles: List<Map<String, Any?>>?) {
        if (subtitles.isNullOrEmpty()) return
        val subUris = ArrayList<Uri>(subtitles.size)
        val subTitles = ArrayList<String>(subtitles.size)
        val localGrantUris = ArrayList<Uri>()
        for (sub in subtitles) {
            val raw = (sub["uri"] as? String)?.trim().orEmpty()
            if (raw.isEmpty()) continue
            val subTitle = (sub["title"] as? String)?.trim().orEmpty()
            val isLocal = sub["isLocalFile"] as? Boolean ?: false
            val uri = if (isLocal) {
                val resolved = resolveLocalFileUriAndMime(raw, null)?.second ?: continue
                localGrantUris.add(resolved)
                resolved
            } else {
                raw.toUri()
            }
            subUris.add(uri)
            subTitles.add(subTitle.ifEmpty { "Subtitle ${subUris.size}" })
        }
        if (subUris.isEmpty()) return
        if (localGrantUris.isNotEmpty()) {
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val clip = ClipData.newRawUri("subtitles", localGrantUris.first())
            for (i in 1 until localGrantUris.size) {
                clip.addItem(ClipData.Item(localGrantUris[i]))
            }
            intent.clipData = clip
        }
        intent.putExtra("subs", subUris.toTypedArray())
        intent.putExtra("subs.name", subTitles.toTypedArray())
        intent.putExtra("subs.enable", arrayOf(subUris.first()))
        intent.putExtra("subtitles_location", subUris.first().toString())
    }

    private fun listExternalMediaPlayers(mimePrefix: String): List<Map<String, String>> {
        val prefix = if (mimePrefix.trim().lowercase(Locale.ROOT) == "audio") "audio" else "video"
        val isVideo = prefix == "video"
        val probeIntents = listOf(
            Intent(Intent.ACTION_VIEW).apply { setDataAndType("http://example.com/media".toUri(), "$prefix/*") },
            Intent(Intent.ACTION_VIEW).apply { type = "$prefix/*" },
        )
        val rawCandidates = ArrayList<ExternalPlayerCandidate>()
        for (probe in probeIntents) {
            for (info in queryIntentActivitiesCompat(probe)) {
                val actInfo = info.activityInfo ?: continue
                if (!actInfo.exported) continue
                val pkg = actInfo.packageName?.trim().orEmpty()
                val act = actInfo.name?.trim().orEmpty()
                if (pkg.isEmpty()) continue
                val label = loadActivityLabel(info, pkg)
                rawCandidates.add(ExternalPlayerCandidate(packageName = pkg, activityName = act, label = label))
            }
        }
        return ExternalPlayerTargetResolver.dedupeAndSortPlayers(
            candidates = rawCandidates,
            ownPackageName = activity.packageName,
            isVideoQuery = isVideo,
        ).map { c ->
            mapOf("packageName" to c.packageName, "activityName" to c.activityName, "label" to c.label)
        }
    }

    private fun loadActivityLabel(info: ResolveInfo, fallbackPkg: String): String {
        val direct = try {
            info.loadLabel(activity.packageManager).toString().trim()
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed loading activity label for $fallbackPkg", e)
            ""
        }
        if (direct.isNotEmpty()) return direct
        val appLabel = try {
            info.activityInfo?.applicationInfo?.loadLabel(activity.packageManager)?.toString()?.trim().orEmpty()
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed loading application label for $fallbackPkg", e)
            ""
        }
        return appLabel.ifEmpty { fallbackPkg }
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
            val probe = Intent(intent).apply { component = ComponentName(pkg, act) }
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
        subtitles: List<Map<String, Any?>>?,
        startPositionMs: Long,
        preferredPackage: String?,
        preferredActivity: String?,
    ): ExternalPlayerLaunchOutcome {
        return try {
            val intent = buildExternalUrlIntent(
                url, mimeType, title, headers, subtitles, startPositionMs, expectResult = false,
            )
            val chooserTitle = title?.takeIf { it.isNotBlank() } ?: "Orbis"
            launchTargetedOrChooser(
                intent, chooserTitle, mimeType, preferredPackage, preferredActivity, activity::startActivity,
            )
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed launching external URL intent", e)
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
    }

    private fun launchOpenLocalFile(
        localPath: String,
        explicitMime: String?,
        startPositionMs: Long,
        preferredPackage: String?,
        preferredActivity: String?,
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
                    putExtra("position", startPositionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                    putExtra("from_start", false)
                }
            }
            launchTargetedOrChooser(
                viewIntent, file.name, mime, preferredPackage, preferredActivity, activity::startActivity,
            )
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed launching local file intent", e)
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
    }

    private fun queryIntentActivitiesCompat(intent: Intent): List<ResolveInfo> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activity.packageManager.queryIntentActivities(
                    intent,
                    PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                activity.packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed querying external media player activities", e)
            emptyList()
        }
    }

    private fun resolveExplicitActivityCompat(intent: Intent): ResolveInfo? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activity.packageManager.resolveActivity(intent, PackageManager.ResolveInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                activity.packageManager.resolveActivity(intent, 0)
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed resolving explicit external player component", e)
            null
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
            if (value != null && value >= 0L) return value
        }
        return null
    }

    private fun readStringMap(call: MethodCall, key: String): Map<String, String>? {
        val raw = call.argument<Any>(key) as? Map<*, *> ?: return null
        val out = LinkedHashMap<String, String>(raw.size)
        for ((k, v) in raw) {
            if (k is String && v is String) out[k] = v
        }
        return out
    }

    private fun readSubtitleMaps(call: MethodCall, key: String): List<Map<String, Any?>>? {
        val raw = call.argument<Any>(key) as? List<*> ?: return null
        val out = ArrayList<Map<String, Any?>>(raw.size)
        for (item in raw) {
            val map = item as? Map<*, *> ?: continue
            val entry = LinkedHashMap<String, Any?>(map.size)
            for ((k, v) in map) {
                if (k is String) entry[k] = v
            }
            out.add(entry)
        }
        return out
    }

    private fun readStringList(call: MethodCall, key: String): List<String> {
        val raw = call.argument<Any>(key) as? List<*> ?: return emptyList()
        return raw.mapNotNull { it as? String }
    }

    companion object {
        private const val TAG = "ExternalPlayerBridge"
        const val CHANNEL_NAME = "com.orbis.orbis/native_file"
        private const val REQ_PICK_FILES = 4101
    }
}
