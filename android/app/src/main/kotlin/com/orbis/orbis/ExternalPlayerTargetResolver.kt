package com.orbis.orbis

import android.content.ActivityNotFoundException
import android.util.Log
import java.util.Locale

/**
 * Resolved explicit Android launch target for a user-chosen default external
 * media player (e.g. VLC, MX Player, mpvKt, Nova Video Player, JustPlayer).
 */
data class ExternalPlayerTarget(
    val packageName: String,
    val activityName: String?,
)

/**
 * Candidate external media player discovered via `PackageManager.queryIntentActivities`.
 */
data class ExternalPlayerCandidate(
    val packageName: String,
    val activityName: String,
    val label: String,
)

/**
 * Outcome of launching an external player intent with automatic fallback to the
 * system chooser when a saved package has been uninstalled or revoked.
 */
data class ExternalPlayerLaunchOutcome(
    val launched: Boolean,
    val fallbackToChooser: Boolean,
)

/**
 * Pure Kotlin target resolver and fallback orchestrator for Android external
 * media players, decoupled from `Activity` / `PackageManager` so JVM unit tests
 * can exhaustively verify VLC routing, component fallbacks, and uninstall recovery.
 */
object ExternalPlayerTargetResolver {
    const val VLC_RELEASE_PACKAGE = "org.videolan.vlc"
    const val VLC_DEBUG_PACKAGE = "org.videolan.vlc.debug"
    const val VLC_VIDEO_PLAYER_ACTIVITY = "org.videolan.vlc.gui.video.VideoPlayerActivity"

    fun isVlcPackage(packageName: String): Boolean {
        val pkg = packageName.trim()
        return pkg == VLC_RELEASE_PACKAGE || pkg == VLC_DEBUG_PACKAGE
    }

    /**
     * Resolves the explicit `(packageName, activityName?)` target for an Intent.
     *
     * - Returns `null` when no preferred package is configured (use system chooser).
     * - For VLC playing video MIME types (`video/...`), prefers `VideoPlayerActivity` so Android
     *   delivers `extra_position` / `extra_duration` directly instead of losing results inside
     *   VLC's trampoline launcher activity.
     * - For VLC audio MIME types (`audio/...`) or any other player (MX Player, mpvKt, Nova,
     *   JustPlayer), uses [preferredActivity] when resolvable, otherwise falls back to package-only
     *   targeting (`activityName == null` -> `intent.setPackage(pkg)`).
     */
    fun resolveTarget(
        preferredPackage: String?,
        preferredActivity: String?,
        mimeType: String,
        isComponentResolvable: (packageName: String, activityName: String) -> Boolean,
    ): ExternalPlayerTarget? {
        val pkg = preferredPackage?.trim().orEmpty()
        if (pkg.isEmpty()) return null
        val act = preferredActivity?.trim().orEmpty()
        val isVideo = mimeType.trim().lowercase(Locale.ROOT).startsWith("video/")

        if (isVlcPackage(pkg)) {
            if (isVideo && isComponentResolvable(pkg, VLC_VIDEO_PLAYER_ACTIVITY)) {
                return ExternalPlayerTarget(
                    packageName = pkg,
                    activityName = VLC_VIDEO_PLAYER_ACTIVITY,
                )
            }
            if (act.isNotEmpty() && isComponentResolvable(pkg, act)) {
                return ExternalPlayerTarget(packageName = pkg, activityName = act)
            }
            return ExternalPlayerTarget(packageName = pkg, activityName = null)
        }

        if (act.isNotEmpty() && isComponentResolvable(pkg, act)) {
            return ExternalPlayerTarget(packageName = pkg, activityName = act)
        }
        return ExternalPlayerTarget(packageName = pkg, activityName = null)
    }

    /**
     * Executes a targeted launch when [target] is non-null; if the target raises
     * [ActivityNotFoundException] or [SecurityException] (uninstalled, disabled,
     * or non-exported component), immediately clears the target and launches the
     * system chooser with all original headers/subtitles/resume extras intact.
     */
    fun launchWithChooserFallback(
        target: ExternalPlayerTarget?,
        launchDirect: (ExternalPlayerTarget) -> Unit,
        clearTargetAndLaunchChooser: () -> Unit,
    ): ExternalPlayerLaunchOutcome {
        if (target == null) {
            return try {
                clearTargetAndLaunchChooser()
                ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = false)
            } catch (e: Exception) {
                Log.w(TAG, "Failed launching system media chooser", e)
                ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
            }
        }
        return try {
            launchDirect(target)
            ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = false)
        } catch (_: ActivityNotFoundException) {
            try {
                clearTargetAndLaunchChooser()
                ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = true)
            } catch (e: Exception) {
                Log.w(TAG, "Chooser fallback failed after ActivityNotFoundException", e)
                ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = true)
            }
        } catch (_: SecurityException) {
            try {
                clearTargetAndLaunchChooser()
                ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = true)
            } catch (e: Exception) {
                Log.w(TAG, "Chooser fallback failed after SecurityException", e)
                ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = true)
            }
        }
    }

    /**
     * Excludes Orbis itself, deduplicates candidates by `packageName` (preferring
     * VLC's `VideoPlayerActivity` for video queries and non-blank activities), and
     * sorts alphabetically by display label.
     */
    fun dedupeAndSortPlayers(
        candidates: List<ExternalPlayerCandidate>,
        ownPackageName: String,
        isVideoQuery: Boolean = true,
    ): List<ExternalPlayerCandidate> {
        val byPkg = LinkedHashMap<String, ExternalPlayerCandidate>()
        for (item in candidates) {
            val pkg = item.packageName.trim()
            if (pkg.isEmpty() || pkg == ownPackageName) continue
            val act = item.activityName.trim()
            val lbl = item.label.trim().ifEmpty { pkg }
            val normalized = ExternalPlayerCandidate(
                packageName = pkg,
                activityName = act,
                label = lbl,
            )
            val existing = byPkg[pkg]
            if (existing == null) {
                byPkg[pkg] = normalized
            } else if (isVideoQuery &&
                isVlcPackage(pkg) &&
                act == VLC_VIDEO_PLAYER_ACTIVITY &&
                existing.activityName != VLC_VIDEO_PLAYER_ACTIVITY
            ) {
                byPkg[pkg] = normalized
            } else if (existing.activityName.isEmpty() && act.isNotEmpty()) {
                byPkg[pkg] = normalized
            }
        }
        return byPkg.values.sortedWith(
            compareBy<ExternalPlayerCandidate>(
                { it.label.lowercase(Locale.ROOT) },
                { it.packageName.lowercase(Locale.ROOT) },
            ),
        )
    }

    private const val TAG = "ExternalPlayerResolver"
}

/**
 * Tracks the active `startActivityForResult` external-player callback alongside
 * its `fallbackToChooser` flag and a rotating per-launch request code.
 *
 * Kept independent of `Activity` / `MethodChannel.Result` so JVM unit tests can
 * directly verify superseded launch flushing, late `onActivityResult` isolation,
 * failure rollback, and `onDestroy` teardown.
 */
class PendingExternalPlayTracker<T>(
    private val minRequestCode: Int = DEFAULT_MIN_REQUEST_CODE,
    private val maxRequestCode: Int = DEFAULT_MAX_REQUEST_CODE,
) {
    companion object {
        const val DEFAULT_MIN_REQUEST_CODE = 4200
        const val DEFAULT_MAX_REQUEST_CODE = 4299
    }

    init {
        require(minRequestCode in 1..0xFFFF && maxRequestCode in minRequestCode..0xFFFF) {
            "Request code range must stay within 1..65535"
        }
    }

    private var nextRequestCode: Int = minRequestCode
    private var activeRequestCode: Int? = null
    private var pendingCallback: T? = null
    private var pendingFallbackToChooser: Boolean = false

    fun hasActiveRequest(requestCode: Int): Boolean =
        activeRequestCode == requestCode && pendingCallback != null

    /**
     * Flushes any stale pending callback while preserving its recorded
     * `fallbackToChooser` flag, and clears the active slot.
     */
    fun flushStale(deliver: (callback: T, payload: Map<String, Any?>) -> Unit) {
        val stale = pendingCallback
        val fallback = pendingFallbackToChooser
        activeRequestCode = null
        pendingCallback = null
        pendingFallbackToChooser = false
        if (stale != null) {
            deliverSafely(
                callback = stale,
                payload = mapOf(
                    "launched" to true,
                    "fallbackToChooser" to fallback,
                ),
                deliver = deliver,
            )
        }
    }

    /**
     * Flushes any superseded pending callback, allocates a fresh request code
     * for [callback], and invokes [launcher]. On launch failure or exception,
     * clears the slot and delivers `{launched: false, fallbackToChooser: ...}`.
     */
    fun beginLaunch(
        callback: T,
        deliver: (callback: T, payload: Map<String, Any?>) -> Unit,
        launcher: (requestCode: Int) -> ExternalPlayerLaunchOutcome,
    ) {
        flushStale(deliver)
        val requestCode = allocateRequestCode()
        activeRequestCode = requestCode
        pendingCallback = callback
        pendingFallbackToChooser = false
        val outcome = try {
            launcher(requestCode)
        } catch (e: Exception) {
            Log.w(TRACKER_TAG, "External player launcher threw unexpectedly", e)
            if (activeRequestCode == requestCode) {
                activeRequestCode = null
                pendingCallback = null
                pendingFallbackToChooser = false
            }
            deliverSafely(
                callback = callback,
                payload = mapOf(
                    "launched" to false,
                    "fallbackToChooser" to false,
                ),
                deliver = deliver,
            )
            return
        }
        if (outcome.launched) {
            if (activeRequestCode == requestCode) {
                pendingFallbackToChooser = outcome.fallbackToChooser
            }
        } else {
            if (activeRequestCode == requestCode) {
                activeRequestCode = null
                pendingCallback = null
                pendingFallbackToChooser = false
            }
            deliverSafely(
                callback = callback,
                payload = mapOf(
                    "launched" to false,
                    "fallbackToChooser" to outcome.fallbackToChooser,
                ),
                deliver = deliver,
            )
        }
    }

    /**
     * Completes the pending callback when [requestCode] matches the active
     * launch. Late `onActivityResult` deliveries from an earlier superseded
     * launch return `false` and leave the active launch untouched.
     */
    fun completeActivityResult(
        requestCode: Int,
        positionMs: Long?,
        durationMs: Long?,
        endBy: String?,
        deliver: (callback: T, payload: Map<String, Any?>) -> Unit,
    ): Boolean {
        if (activeRequestCode != requestCode) return false
        val callback = pendingCallback ?: return false
        val fallback = pendingFallbackToChooser
        activeRequestCode = null
        pendingCallback = null
        pendingFallbackToChooser = false
        val payload = mutableMapOf<String, Any?>(
            "launched" to true,
            "fallbackToChooser" to fallback,
        )
        if (positionMs != null) payload["positionMs"] = positionMs
        if (durationMs != null) payload["durationMs"] = durationMs
        if (endBy != null) payload["endBy"] = endBy
        deliverSafely(callback, payload, deliver)
        return true
    }

    private fun deliverSafely(
        callback: T,
        payload: Map<String, Any?>,
        deliver: (callback: T, payload: Map<String, Any?>) -> Unit,
    ) {
        try {
            deliver(callback, payload)
        } catch (e: Exception) {
            Log.w(TRACKER_TAG, "Ignoring external player callback delivery error", e)
        }
    }

    private fun allocateRequestCode(): Int {
        val code = nextRequestCode
        nextRequestCode = if (code >= maxRequestCode) minRequestCode else code + 1
        return code
    }
}

private const val TRACKER_TAG = "ExternalPlayTracker"
