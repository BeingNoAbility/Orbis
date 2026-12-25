package com.orbis.orbis.media3

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

@OptIn(UnstableApi::class)
class Media3PlaybackStateMachineTest {

    @Test
    fun doubleLockResumeGuard_preventsZeroRegressionAcrossRepeatedRebuilds() {
        val sm = Media3PlaybackStateMachine()
        sm.resetForOpen(startPositionMs = 120_000L)
        assertTrue(sm.awaitingResumeReady)
        assertEquals(120_000L, sm.pendingResumePositionMs)

        // While still buffering, position snapshot holds pendingResumePositionMs (never 0).
        val bufferingPos = sm.computePositionEvent(
            rawPositionMs = 0L,
            rawDurationMs = 3_600_000L,
            rawBufferedMs = 5_000L,
            isReady = false,
            force = true,
        )
        assertNotNull(bufferingPos)
        assertEquals(120_000L, bufferingPos!!["positionMs"])

        // Mid-buffer HW/SW toggle BEFORE STATE_READY must retain 120_000L, not 0L.
        val rebuild1 = sm.prepareRebuildResume(rawPositionMs = 0L, isReady = false)
        assertEquals(120_000L, rebuild1)
        assertTrue(sm.awaitingResumeReady)

        // ExoPlayer reaches READY at 0ms -> state machine instructs seek to 120_000L.
        assertEquals(120_000L, sm.onPlaybackReady(actualPositionMs = 0L))
        assertFalse(sm.awaitingResumeReady)

        // Normal playback advances to 245_000L, then another toggle captures 245_000L.
        sm.computePositionEvent(245_000L, 3_600_000L, 260_000L, isReady = true)
        val rebuild2 = sm.prepareRebuildResume(rawPositionMs = 245_000L, isReady = true)
        assertEquals(245_000L, rebuild2)

        // Ready within 1.5s tolerance does not trigger redundant seek.
        assertNull(sm.onPlaybackReady(actualPositionMs = 244_200L))
        assertEquals(244_200L, sm.lastKnownGoodPositionMs)
    }

    @Test
    fun seekAndPositionSnapshot_deduplicatesAndHandlesUnsetDuration() {
        val sm = Media3PlaybackStateMachine()
        sm.resetForOpen(startPositionMs = 50_000L)
        sm.onSeekRequested(90_000L)
        assertEquals(90_000L, sm.pendingResumePositionMs)
        assertEquals(90_000L, sm.lastKnownGoodPositionMs)

        val first = sm.computePositionEvent(
            rawPositionMs = 90_000L,
            rawDurationMs = C.TIME_UNSET,
            rawBufferedMs = 95_000L,
            isReady = false,
        )
        assertNotNull(first)
        assertEquals(0L, first!!["durationMs"])

        // Identical pos/dur without force returns null; force emits.
        assertNull(sm.computePositionEvent(90_000L, C.TIME_UNSET, 96_000L, isReady = false, force = false))
        assertNotNull(sm.computePositionEvent(90_000L, C.TIME_UNSET, 96_000L, isReady = false, force = true))
    }

    @Test
    fun firstFrameWatchdog_resetsWhenNotPlayingTriggersAfterThresholdAndClearsOnFirstFrame() {
        val sm = Media3PlaybackStateMachine()
        sm.resetForOpen(0L)
        sm.hasSelectedVideoTrack = true

        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 1_000L, currentPosMs = 0L))
        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 4_000L, currentPosMs = 2_000L))

        // Pause/buffering resets watchdog clock.
        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = false, nowWallMs = 5_000L, currentPosMs = 2_000L))
        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 6_000L, currentPosMs = 2_000L))
        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 9_500L, currentPosMs = 3_000L))

        // >= 4.5s elapsed and >= 1.5s position advance triggers warning once.
        val warning = sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 10_600L, currentPosMs = 3_600L)
        assertNotNull(warning)
        assertEquals(Media3ChannelContract.EVENT_WARNING, warning!!["type"])
        assertEquals(Media3ChannelContract.WARNING_VIDEO_NO_FIRST_FRAME, warning["code"])

        // Deduplicated on subsequent ticks.
        assertNull(sm.evaluateFirstFrameWatchdog(isReadyAndPlaying = true, nowWallMs = 12_000L, currentPosMs = 5_000L))

        // First frame clears active warning.
        val cleared = sm.onRenderedFirstFrame()
        assertEquals(1, cleared.size)
        assertEquals(Media3ChannelContract.EVENT_CLEAR_WARNING, cleared[0]["type"])
        assertEquals(Media3ChannelContract.WARNING_VIDEO_NO_FIRST_FRAME, cleared[0]["code"])
        assertTrue(sm.renderedFirstFrame)
    }

    @Test
    fun guessSubtitleMime_handlesSignedQueryUrlsHumanTitlesAndTurkishLocale() {
        val prevLocale = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("tr-TR"))
            assertEquals(
                MimeTypes.APPLICATION_PGS,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "http://127.0.0.1:18080/stream/tok/sub.SUP?sign=abc123&exp=999#frag",
                    title = "Chinese (Simplified)",
                ),
            )
            assertEquals(
                MimeTypes.TEXT_SSA,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "https://nas.local/anime/ep01.ASS?token=xyz",
                    title = null,
                ),
            )
            assertEquals(
                MimeTypes.TEXT_VTT,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "http://192.168.1.5:5244/d/movie/sub.vtt?sign=1",
                    title = "English Track",
                ),
            )
            assertEquals(
                MimeTypes.APPLICATION_TTML,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "https://cdn.example/subs/caption.TTML?v=2",
                    title = null,
                ),
            )
            assertEquals(
                MimeTypes.TEXT_SSA,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "http://127.0.0.1:9000/stream/opaque-id",
                    title = "Fansub.ASS",
                ),
            )
            assertEquals(
                MimeTypes.APPLICATION_SUBRIP,
                Media3PlaybackStateMachine.guessSubtitleMime(
                    uriStr = "http://127.0.0.1:9000/stream/opaque-id?foo=bar",
                    title = "Unknown",
                ),
            )
        } finally {
            Locale.setDefault(prevLocale)
        }
    }

    @Test
    fun buildTrackMap_marksExternalSubtitlesWithIsExternalTrueAndUri() {
        val extMap = mapOf(
            "orbis-ext-1" to "http://127.0.0.1:12345/stream/abc/sub.ass",
        )
        val externalExact = Media3PlaybackStateMachine.buildTrackMap(
            id = "2:0",
            formatId = "orbis-ext-1",
            title = "CHS",
            language = "zh",
            codec = MimeTypes.TEXT_SSA,
            externalSubsById = extMap,
        )
        assertEquals(true, externalExact["isExternal"])
        assertEquals("http://127.0.0.1:12345/stream/abc/sub.ass", externalExact["uri"])

        val externalPrefixed = Media3PlaybackStateMachine.buildTrackMap(
            id = "2:1",
            formatId = "1:orbis-ext-1",
            title = "CHS",
            language = "zh",
            codec = MimeTypes.TEXT_SSA,
            externalSubsById = extMap,
        )
        assertEquals(true, externalPrefixed["isExternal"])
        assertEquals("http://127.0.0.1:12345/stream/abc/sub.ass", externalPrefixed["uri"])

        val embedded = Media3PlaybackStateMachine.buildTrackMap(
            id = "1:0",
            formatId = "3",
            title = "Embedded SRT",
            language = "en",
            codec = MimeTypes.APPLICATION_SUBRIP,
            externalSubsById = extMap,
        )
        assertEquals(false, embedded["isExternal"])
        assertNull(embedded["uri"])
    }

    @Test
    fun errorClassificationAndResourceBudgets_matchContract() {
        val decoderErr = Media3PlaybackStateMachine.buildErrorEvent(
            errorCode = PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
            errorCodeName = "ERROR_CODE_DECODING_FORMAT_UNSUPPORTED",
            detail = "HEVC 12-bit unsupported",
        )
        assertEquals(Media3ChannelContract.ERROR_CATEGORY_FORMAT_UNSUPPORTED, decoderErr["errorCategory"])
        assertEquals(true, decoderErr["suggestExternal"])

        val ioErr = Media3PlaybackStateMachine.buildErrorEvent(
            errorCode = PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
            errorCodeName = "ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT",
            detail = "Socket timeout",
        )
        assertEquals(Media3ChannelContract.ERROR_CATEGORY_NETWORK_OR_IO, ioErr["errorCategory"])
        assertEquals(false, ioErr["suggestExternal"])

        assertEquals(24 * 1024 * 1024, Media3PlaybackStateMachine.computeMaxFontBudgetBytes(128))
        assertEquals(48 * 1024 * 1024, Media3PlaybackStateMachine.computeMaxFontBudgetBytes(256))
        assertEquals(96 * 1024 * 1024, Media3PlaybackStateMachine.computeMaxFontBudgetBytes(512))

        assertEquals(16, Media3PlaybackStateMachine.computeSafeBufferMb(64, memoryClassMb = 64))
        assertEquals(32, Media3PlaybackStateMachine.computeSafeBufferMb(64, memoryClassMb = 128))
        assertEquals(48, Media3PlaybackStateMachine.computeSafeBufferMb(256, memoryClassMb = 512))
    }
}
