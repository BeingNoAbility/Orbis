package com.orbis.orbis.platform

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.util.Log
import androidx.core.content.IntentCompat
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Pure JVM policy helper deciding whether an incoming Android [Intent] should be
 * processed as an inbound file share (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`).
 */
internal object InboundSharePolicy {
    fun shouldAcceptShareAction(
        action: String?,
        intentFlags: Int,
        isAndroidTv: Boolean,
        isStateRestored: Boolean = false,
    ): Boolean {
        if (isAndroidTv || isStateRestored) return false
        if ((intentFlags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return false
        return action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE
    }
}

/**
 * Pure JVM thread-safe state machine coordinating cold-start queueing and warm-start
 * push delivery for inbound shared files:
 * - Cold start: staged batches wait in [pending] until Dart finishes Keystore hydration
 *   and calls `takePendingSharedFiles`, which drains the queue and marks Dart ready.
 * - Warm start: once Dart is ready and the channel is attached, staged batches are
 *   returned immediately for push delivery (`onSharedFilesReceived`).
 * - Detached engine / failed push: batches remain queued or are re-queued ahead of newer
 *   items so shared files are never dropped across engine detach/recreate cycles.
 * - Android TV: all enqueue and push operations are strict no-ops.
 */
internal class InboundShareQueue(
    private val isAndroidTv: Boolean = false,
) {
    private val pending = ArrayList<String>()
    private var channelAttached = false
    private var dartReady = false

    @Synchronized
    fun attachChannel() {
        channelAttached = true
    }

    @Synchronized
    fun detachChannel() {
        channelAttached = false
        dartReady = false
    }

    @Synchronized
    fun takePendingSharedFiles(): List<String> {
        dartReady = true
        if (isAndroidTv || pending.isEmpty()) {
            pending.clear()
            return emptyList()
        }
        val drained = pending.toList()
        pending.clear()
        return drained
    }

    /**
     * Records a completed staging batch. Returns the sanitized list when the caller
     * should push immediately to Dart (`onSharedFilesReceived`), or `null` when the
     * batch was filtered out or queued for later `takePendingSharedFiles` drain.
     */
    @Synchronized
    fun onBatchStaged(rawPaths: List<String>): List<String>? {
        if (isAndroidTv) return null
        val sanitized = sanitizePaths(rawPaths)
        if (sanitized.isEmpty()) return null
        if (channelAttached && dartReady) {
            return sanitized
        }
        appendUnique(sanitized)
        return null
    }

    @Synchronized
    fun requeueFailedPush(paths: List<String>) {
        if (isAndroidTv) return
        val sanitized = sanitizePaths(paths)
        if (sanitized.isEmpty()) return
        dartReady = false
        val merged = LinkedHashSet<String>(sanitized.size + pending.size)
        merged.addAll(sanitized)
        merged.addAll(pending)
        pending.clear()
        pending.addAll(merged)
    }

    @Synchronized
    fun pendingSnapshot(): List<String> = pending.toList()

    @Synchronized
    fun clear() {
        pending.clear()
        dartReady = false
    }

    private fun sanitizePaths(rawPaths: List<String>): List<String> {
        if (rawPaths.isEmpty()) return emptyList()
        val unique = LinkedHashSet<String>(rawPaths.size)
        for (raw in rawPaths) {
            val trimmed = raw.trim()
            if (trimmed.isNotEmpty()) {
                unique.add(trimmed)
            }
        }
        return unique.toList()
    }

    private fun appendUnique(paths: List<String>) {
        val existing = HashSet(pending)
        for (path in paths) {
            if (existing.add(path)) {
                pending.add(path)
            }
        }
    }
}

/**
 * Handles inbound Android `ACTION_SEND` and `ACTION_SEND_MULTIPLE` intents:
 * - No-ops completely on Android TV / Leanback hosts.
 * - Filters every URI through [SafUploadStager.isSafeInboundShareUri] to prevent
 *   app-private storage and own `FileProvider` self-exfiltration.
 * - Stages URIs asynchronously on a dedicated background executor via [SafUploadStager].
 * - Coordinates cold-start `takePendingSharedFiles` drain and warm `onSharedFilesReceived`
 *   push via [InboundShareQueue].
 */
internal class InboundShareBridge(
    private val activity: Activity,
) {
    private val isTv: Boolean by lazy { TransferAndDeviceBridge.isAndroidTv(activity) }
    private val queue: InboundShareQueue by lazy { InboundShareQueue(isAndroidTv = isTv) }
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val cancelled = AtomicBoolean(false)

    @Volatile
    private var deliverToDart: ((List<String>, () -> Unit) -> Unit)? = null

    fun attachChannel(deliver: (List<String>, () -> Unit) -> Unit) {
        deliverToDart = deliver
        queue.attachChannel()
    }

    fun detachChannel() {
        deliverToDart = null
        queue.detachChannel()
    }

    fun takePendingSharedFiles(): List<String> = queue.takePendingSharedFiles()

    fun handleIntent(intent: Intent?, isStateRestored: Boolean = false): Boolean {
        if (intent == null) return false
        if (!InboundSharePolicy.shouldAcceptShareAction(
                action = intent.action,
                intentFlags = intent.flags,
                isAndroidTv = isTv,
                isStateRestored = isStateRestored,
            )
        ) {
            return false
        }
        val uris = extractStreamUris(intent)
        if (uris.isEmpty()) return false
        val appCtx = activity.applicationContext
        val safeUris = uris.filter { uri -> SafUploadStager.isSafeInboundShareUri(appCtx, uri) }
        if (safeUris.isEmpty()) {
            Log.w(TAG, "Dropped inbound share batch after URI safety filtering")
            return false
        }
        val batchId = System.currentTimeMillis()
        val cancelFlag = cancelled
        executeIoSafely {
            stageAndDispatchBatch(appCtx, safeUris, batchId, cancelFlag)
        }
        return true
    }

    fun destroy() {
        cancelled.set(true)
        deliverToDart = null
        queue.detachChannel()
        queue.clear()
        ioExecutor.shutdownNow()
    }

    private fun stageAndDispatchBatch(
        appCtx: android.content.Context,
        uris: List<Uri>,
        batchId: Long,
        cancelFlag: AtomicBoolean,
    ) {
        val staged = ArrayList<StagedFileResult>(uris.size)
        var hitSpaceLimit = false
        for ((index, uri) in uris.withIndex()) {
            if (cancelFlag.get()) break
            val res = SafUploadStager.materializeContentUri(appCtx, uri, batchId, index, cancelFlag)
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
            val cachedPaths = staged.filter { it.stagedInCache }.mapNotNull { it.path }
            SafUploadStager.deleteStagedUploads(appCtx.cacheDir, cachedPaths)
            return
        }
        val stagedPaths = staged.mapNotNull { it.path }
        val pushNow = queue.onBatchStaged(stagedPaths) ?: return
        val sender = deliverToDart
        if (sender != null) {
            sender(pushNow) { queue.requeueFailedPush(pushNow) }
        } else {
            queue.requeueFailedPush(pushNow)
        }
    }

    private fun extractStreamUris(intent: Intent): List<Uri> {
        val uris = LinkedHashSet<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                    ?.let(uris::add)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                    ?.forEach { uri -> if (uri != null) uris.add(uri) }
            }
        }
        if (uris.isEmpty()) {
            val clip = intent.clipData
            if (clip != null) {
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i)?.uri?.let(uris::add)
                }
            }
        }
        return uris.toList()
    }

    private fun executeIoSafely(task: () -> Unit) {
        if (cancelled.get() || ioExecutor.isShutdown) return
        try {
            ioExecutor.execute(task)
        } catch (e: RejectedExecutionException) {
            Log.w(TAG, "Skipped inbound share staging after executor shutdown", e)
        }
    }

    companion object {
        private const val TAG = "InboundShareBridge"
    }
}
