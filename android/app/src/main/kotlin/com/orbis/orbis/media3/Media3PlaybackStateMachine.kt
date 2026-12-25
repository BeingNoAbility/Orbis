package com.orbis.orbis.media3

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import java.util.Locale
import kotlin.math.abs

/**
 * Shared method/event names, payload keys, and error/warning discriminants
 * between Kotlin Media3 host and Dart `Media3Backend`.
 */
object Media3ChannelContract {
    const val METHOD_CHANNEL = "com.orbis.orbis/media3_player"
    const val EVENT_CHANNEL = "com.orbis.orbis/media3_events"
    const val SURFACE_VIEW_TYPE = "com.orbis.orbis/media3_surface"

    const val EVENT_POSITION = "position"
    const val EVENT_VIDEO_SIZE = "videoSize"
    const val EVENT_STATE = "state"
    const val EVENT_TRACKS = "tracks"
    const val EVENT_SUBTITLE_CUE = "subtitleCue"
    const val EVENT_WARNING = "warning"
    const val EVENT_CLEAR_WARNING = "clearWarning"
    const val EVENT_ERROR = "error"

    const val STATE_IDLE = "idle"
    const val STATE_OPENING = "opening"
    const val STATE_PLAYING = "playing"
    const val STATE_PAUSED = "paused"
    const val STATE_COMPLETED = "completed"

    const val WARNING_VIDEO_UNSUPPORTED = "video_unsupported"
    const val WARNING_AUDIO_UNSUPPORTED = "audio_unsupported"
    const val WARNING_VIDEO_NO_FIRST_FRAME = "video_no_first_frame"
    const val WARNING_DECODER_FALLBACK = "decoder_fallback"

    const val ERROR_CATEGORY_FORMAT_UNSUPPORTED = "format_unsupported"
    const val ERROR_CATEGORY_NETWORK_OR_IO = "network_or_io"
    const val ERROR_CATEGORY_UNKNOWN = "unknown"

    const val EXTERNAL_SUB_ID_PREFIX = "orbis-ext-"
}

/**
 * Pure Kotlin state machine and helper contract for Media3 playback:
 * - Double-lock resume position guard preventing 00:00 regressions across HW/SW toggles
 *   and FFmpeg fallback rebuilds.
 * - First-frame black-screen watchdog & non-fatal warning deduplication.
 * - Typed error categorization, Locale.ROOT MIME resolution (preserving query URLs),
 *   external subtitle metadata tagging, and Dalvik heap memory budgets.
 *
 * Kept strictly free of Android framework runtime dependencies so JVM unit tests
 * verify every transition directly.
 */
@OptIn(UnstableApi::class)
internal class Media3PlaybackStateMachine {
    var lastKnownGoodPositionMs: Long = 0L
        private set
    var pendingResumePositionMs: Long = 0L
        private set
    var awaitingResumeReady: Boolean = false
        private set

    private var lastEmittedPosMs: Long = -1L
    private var lastEmittedDurMs: Long = -1L

    var renderedFirstFrame: Boolean = false
        private set
    var hasSelectedVideoTrack: Boolean = false
    private var firstFrameWatchdogStartWallMs: Long = -1L
    private var firstFrameWatchdogStartPosMs: Long = -1L
    private val emittedWarningCodes: MutableSet<String> = mutableSetOf()

    fun resetForOpen(startPositionMs: Long) {
        val safeStart = startPositionMs.coerceAtLeast(0L)
        lastKnownGoodPositionMs = safeStart
        pendingResumePositionMs = safeStart
        awaitingResumeReady = safeStart > 0L
        lastEmittedPosMs = -1L
        lastEmittedDurMs = -1L
        resetAnomalyGuards()
    }

    fun resetForRelease() {
        lastKnownGoodPositionMs = 0L
        pendingResumePositionMs = 0L
        awaitingResumeReady = false
        lastEmittedPosMs = -1L
        lastEmittedDurMs = -1L
        resetAnomalyGuards()
    }

    fun resetAnomalyGuards() {
        renderedFirstFrame = false
        hasSelectedVideoTrack = false
        firstFrameWatchdogStartWallMs = -1L
        firstFrameWatchdogStartPosMs = -1L
        emittedWarningCodes.clear()
    }

    fun onSeekRequested(positionMs: Long) {
        val safePos = positionMs.coerceAtLeast(0L)
        lastKnownGoodPositionMs = safePos
        if (awaitingResumeReady) {
            pendingResumePositionMs = safePos
        }
    }

    fun captureResumePosition(rawPositionMs: Long, isReady: Boolean): Long {
        val rawPos = if (isReady && !awaitingResumeReady) {
            rawPositionMs.coerceAtLeast(0L)
        } else {
            0L
        }
        val chosen = when {
            rawPos > 0L -> rawPos
            pendingResumePositionMs > 0L -> pendingResumePositionMs
            else -> lastKnownGoodPositionMs
        }
        if (chosen > 0L) {
            lastKnownGoodPositionMs = chosen
        }
        return chosen
    }

    fun prepareRebuildResume(rawPositionMs: Long, isReady: Boolean): Long {
        val pos = captureResumePosition(rawPositionMs, isReady)
        pendingResumePositionMs = pos
        awaitingResumeReady = pos > 0L
        return pos
    }

    /**
     * Called when ExoPlayer enters `STATE_READY`.
     * Returns a target seek position in ms if a pending resume position drifted by > 1.5s,
     * otherwise returns `null`.
     */
    fun onPlaybackReady(actualPositionMs: Long): Long? {
        if (!awaitingResumeReady) {
            return null
        }
        val target = pendingResumePositionMs
        val actual = actualPositionMs.coerceAtLeast(0L)
        awaitingResumeReady = false
        pendingResumePositionMs = 0L
        if (target > RESUME_DRIFT_TOLERANCE_MS && abs(actual - target) > RESUME_DRIFT_TOLERANCE_MS) {
            return target
        }
        if (actual > 0L) {
            lastKnownGoodPositionMs = actual
        }
        return null
    }

    fun computePositionEvent(
        rawPositionMs: Long,
        rawDurationMs: Long,
        rawBufferedMs: Long,
        isReady: Boolean,
        force: Boolean = false,
    ): Map<String, Any>? {
        val safeRawPos = rawPositionMs.coerceAtLeast(0L)
        val posMs = if (awaitingResumeReady && pendingResumePositionMs > 0L && !isReady) {
            pendingResumePositionMs
        } else {
            if (isReady && !awaitingResumeReady && safeRawPos > 0L) {
                lastKnownGoodPositionMs = safeRawPos
            }
            safeRawPos
        }
        val durMs = if (rawDurationMs == C.TIME_UNSET || rawDurationMs < 0L) 0L else rawDurationMs
        if (!force && posMs == lastEmittedPosMs && durMs == lastEmittedDurMs) {
            return null
        }
        lastEmittedPosMs = posMs
        lastEmittedDurMs = durMs
        return mapOf(
            "type" to Media3ChannelContract.EVENT_POSITION,
            "positionMs" to posMs,
            "durationMs" to durMs,
            "bufferedMs" to rawBufferedMs.coerceAtLeast(0L),
        )
    }

    fun recordWarning(code: String, codec: String?, message: String): Map<String, Any?>? {
        if (!emittedWarningCodes.add(code)) return null
        return mapOf(
            "type" to Media3ChannelContract.EVENT_WARNING,
            "code" to code,
            "codec" to codec,
            "message" to message,
        )
    }

    fun clearWarning(code: String): Map<String, Any?>? {
        if (!emittedWarningCodes.remove(code)) return null
        return mapOf(
            "type" to Media3ChannelContract.EVENT_CLEAR_WARNING,
            "code" to code,
        )
    }

    fun onRenderedFirstFrame(): List<Map<String, Any?>> {
        renderedFirstFrame = true
        firstFrameWatchdogStartWallMs = -1L
        firstFrameWatchdogStartPosMs = -1L
        val cleared = mutableListOf<Map<String, Any?>>()
        clearWarning(Media3ChannelContract.WARNING_VIDEO_NO_FIRST_FRAME)?.let(cleared::add)
        clearWarning(Media3ChannelContract.WARNING_VIDEO_UNSUPPORTED)?.let(cleared::add)
        return cleared
    }

    fun evaluateFirstFrameWatchdog(
        isReadyAndPlaying: Boolean,
        nowWallMs: Long,
        currentPosMs: Long,
    ): Map<String, Any?>? {
        if (renderedFirstFrame || !hasSelectedVideoTrack || !isReadyAndPlaying) {
            firstFrameWatchdogStartWallMs = -1L
            firstFrameWatchdogStartPosMs = -1L
            return null
        }
        val curPos = currentPosMs.coerceAtLeast(0L)
        if (firstFrameWatchdogStartWallMs < 0L) {
            firstFrameWatchdogStartWallMs = nowWallMs
            firstFrameWatchdogStartPosMs = curPos
            return null
        }
        val elapsedWall = nowWallMs - firstFrameWatchdogStartWallMs
        val posDelta = (curPos - firstFrameWatchdogStartPosMs).coerceAtLeast(0L)
        if (elapsedWall >= WATCHDOG_MIN_WALL_MS &&
            (posDelta >= WATCHDOG_MIN_POS_DELTA_MS || elapsedWall >= WATCHDOG_FALLBACK_WALL_MS)
        ) {
            return recordWarning(
                code = Media3ChannelContract.WARNING_VIDEO_NO_FIRST_FRAME,
                codec = null,
                message = "Video playback is running without rendering a first frame",
            )
        }
        return null
    }

    companion object {
        private const val RESUME_DRIFT_TOLERANCE_MS = 1_500L
        private const val WATCHDOG_MIN_WALL_MS = 4_500L
        private const val WATCHDOG_MIN_POS_DELTA_MS = 1_500L
        private const val WATCHDOG_FALLBACK_WALL_MS = 6_000L

        fun normalizeHdrToneMappingMode(raw: String?): String =
            when (raw?.trim()?.lowercase(Locale.ROOT)) {
                "force" -> "force"
                "off" -> "off"
                else -> "auto"
            }

        fun computeMaxFontBudgetBytes(memoryClassMb: Int): Int = when {
            memoryClassMb <= 128 -> 24 * 1024 * 1024
            memoryClassMb <= 256 -> 48 * 1024 * 1024
            else -> 96 * 1024 * 1024
        }

        fun computeSafeBufferMb(requestedBufferMb: Int, memoryClassMb: Int): Int {
            val maxSafeBufferMb = (memoryClassMb / 4).coerceIn(16, 48)
            return requestedBufferMb.coerceIn(16, maxSafeBufferMb)
        }

        fun isFormatOrDecoderError(errorCode: Int): Boolean = when (errorCode) {
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED,
            PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
            PlaybackException.ERROR_CODE_DECODER_QUERY_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
            PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED,
            PlaybackException.ERROR_CODE_DRM_SCHEME_UNSUPPORTED,
            PlaybackException.ERROR_CODE_DRM_PROVISIONING_FAILED,
            PlaybackException.ERROR_CODE_DRM_CONTENT_ERROR,
            PlaybackException.ERROR_CODE_DRM_LICENSE_ACQUISITION_FAILED,
            PlaybackException.ERROR_CODE_DRM_DISALLOWED_OPERATION,
            PlaybackException.ERROR_CODE_DRM_SYSTEM_ERROR,
            PlaybackException.ERROR_CODE_DRM_DEVICE_REVOKED,
            PlaybackException.ERROR_CODE_DRM_LICENSE_EXPIRED -> true
            else -> false
        }

        fun isNetworkOrIoError(errorCode: Int): Boolean =
            errorCode in PlaybackException.ERROR_CODE_IO_UNSPECIFIED..PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE ||
                errorCode == PlaybackException.ERROR_CODE_TIMEOUT

        fun classifyErrorCategory(errorCode: Int): String = when {
            isFormatOrDecoderError(errorCode) -> Media3ChannelContract.ERROR_CATEGORY_FORMAT_UNSUPPORTED
            isNetworkOrIoError(errorCode) -> Media3ChannelContract.ERROR_CATEGORY_NETWORK_OR_IO
            else -> Media3ChannelContract.ERROR_CATEGORY_UNKNOWN
        }

        fun buildErrorEvent(
            errorCode: Int,
            errorCodeName: String,
            detail: String,
        ): Map<String, Any?> = mapOf(
            "type" to Media3ChannelContract.EVENT_ERROR,
            "errorCode" to errorCodeName,
            "errorCategory" to classifyErrorCategory(errorCode),
            "suggestExternal" to isFormatOrDecoderError(errorCode),
            "message" to "Media3 ($errorCodeName): $detail",
        )

        fun stripQueryAndFragment(uriStr: String): String {
            val qIdx = uriStr.indexOf('?')
            val hIdx = uriStr.indexOf('#')
            val cut = when {
                qIdx >= 0 && hIdx >= 0 -> minOf(qIdx, hIdx)
                qIdx >= 0 -> qIdx
                hIdx >= 0 -> hIdx
                else -> uriStr.length
            }
            return uriStr.substring(0, cut)
        }

        private fun mimeFromExtension(candidate: String?): String? {
            val cleaned = candidate?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val lower = stripQueryAndFragment(cleaned).lowercase(Locale.ROOT)
            return when {
                lower.endsWith(".vtt") -> MimeTypes.TEXT_VTT
                lower.endsWith(".ass") || lower.endsWith(".ssa") -> MimeTypes.TEXT_SSA
                lower.endsWith(".ttml") || lower.endsWith(".xml") -> MimeTypes.APPLICATION_TTML
                lower.endsWith(".sup") || lower.endsWith(".pgs") -> MimeTypes.APPLICATION_PGS
                lower.endsWith(".srt") -> MimeTypes.APPLICATION_SUBRIP
                else -> null
            }
        }

        fun guessSubtitleMime(uriStr: String, title: String?): String =
            mimeFromExtension(title)
                ?: mimeFromExtension(uriStr)
                ?: MimeTypes.APPLICATION_SUBRIP

        fun resolveExternalSubtitleUri(
            formatId: String?,
            externalSubsById: Map<String, String>,
        ): String? {
            if (formatId.isNullOrEmpty() || externalSubsById.isEmpty()) return null
            externalSubsById[formatId]?.let { return it }
            for ((extId, uri) in externalSubsById) {
                if (formatId.endsWith(":$extId")) {
                    return uri
                }
            }
            return null
        }

        fun buildTrackMap(
            id: String,
            formatId: String?,
            title: String?,
            language: String?,
            codec: String?,
            externalSubsById: Map<String, String>,
        ): Map<String, Any?> {
            val extUri = resolveExternalSubtitleUri(formatId, externalSubsById)
            val isExternal = extUri != null ||
                (formatId != null && formatId.contains(Media3ChannelContract.EXTERNAL_SUB_ID_PREFIX))
            return mapOf(
                "id" to id,
                "title" to title,
                "language" to language,
                "codec" to codec,
                "isExternal" to isExternal,
                "uri" to extUri,
            )
        }
    }
}
