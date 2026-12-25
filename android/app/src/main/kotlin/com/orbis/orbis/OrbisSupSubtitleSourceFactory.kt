package com.orbis.orbis

import android.net.Uri
import android.util.Log
import androidx.annotation.OptIn
import androidx.annotation.VisibleForTesting
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.Timeline
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.source.ClippingMediaSource
import androidx.media3.exoplayer.source.ForwardingTimeline
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.WrappingMediaSource
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.SeekPoint
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.text.DefaultSubtitleParserFactory
import androidx.media3.extractor.text.SubtitleParser
import androidx.media3.extractor.text.SubtitleTranscodingExtractorOutput
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegLibrary
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.util.TreeMap
import kotlin.math.abs

/**
 * Custom [MediaSource.Factory] wrapping NextLib/Media3's factory to handle external
 * standalone Blu-ray PGS (`.sup`) subtitle tracks as **lazy, streaming, HTTP-Range seekable**
 * [ProgressiveMediaSource]s instead of whole-file [SingleSampleMediaSource] downloads.
 *
 * Why this matters:
 * - Real Blu-ray `.sup` files are 40–90 MB binary streams of `PG` (0x50 0x47) packets.
 * - Stock Media3 does not support external `.sup` files: feeding `.sup` into `SingleSampleMediaSource`
 *   blocks movie startup while downloading the entire 80 MB file into Dalvik RAM (risking OOM on
 *   32-bit Android TVs) and fails to parse the 13-byte `PG` + PTS + DTS packet framing.
 * - [OrbisSupSubtitleSourceFactory] registers each `.sup` track with
 *   `enableLazyLoadingWithSingleTrack` + `setLoadOnlySelectedTracks(true)` (0 ms prepare stall,
 *   0 bytes fetched if unselected) and streams Display Sets on demand (~1–2 MB buffer window)
 *   with ~100 ms bounded-Range interpolation seeking to any timestamp.
 */
@OptIn(UnstableApi::class)
internal class OrbisSupSubtitleSourceFactory(
    private val delegate: MediaSource.Factory,
    private val dataSourceFactory: DataSource.Factory,
    private val probeDataSourceFactory: DataSource.Factory = dataSourceFactory,
) : MediaSource.Factory {

    private var loadErrorPolicy: LoadErrorHandlingPolicy? = null

    override fun setDrmSessionManagerProvider(
        drmSessionManagerProvider: DrmSessionManagerProvider,
    ): MediaSource.Factory {
        delegate.setDrmSessionManagerProvider(drmSessionManagerProvider)
        return this
    }

    override fun setLoadErrorHandlingPolicy(
        loadErrorHandlingPolicy: LoadErrorHandlingPolicy,
    ): MediaSource.Factory {
        loadErrorPolicy = loadErrorHandlingPolicy
        delegate.setLoadErrorHandlingPolicy(loadErrorHandlingPolicy)
        return this
    }

    override fun getSupportedTypes(): IntArray = delegate.supportedTypes

    override fun createMediaSource(mediaItem: MediaItem): MediaSource {
        val allSubs = mediaItem.localConfiguration?.subtitleConfigurations.orEmpty()
        val pgsSubs = allSubs.filter { it.mimeType == MimeTypes.APPLICATION_PGS }
        if (pgsSubs.isEmpty()) {
            return delegate.createMediaSource(mediaItem)
        }

        val remainingSubs = allSubs.filter { it.mimeType != MimeTypes.APPLICATION_PGS }
        val baseItem = mediaItem.buildUpon()
            .setSubtitleConfigurations(remainingSubs)
            .setClippingConfiguration(MediaItem.ClippingConfiguration.UNSET)
            .build()

        val sources = ArrayList<MediaSource>(1 + pgsSubs.size)
        sources.add(delegate.createMediaSource(baseItem))

        val useNativePgs = FfmpegLibrary.isAvailable() &&
            FfmpegLibrary.supportsFormat(MimeTypes.APPLICATION_PGS)
        val fallbackParsers: SubtitleParser.Factory? =
            if (useNativePgs) null else DefaultSubtitleParserFactory()

        for (subCfg in pgsSubs) {
            sources.add(createSupMediaSource(subCfg, fallbackParsers))
        }

        val merged: MediaSource = MergingMediaSource(*sources.toTypedArray())
        val clipped: MediaSource = if (mediaItem.clippingConfiguration == MediaItem.ClippingConfiguration.UNSET) {
            merged
        } else {
            ClippingMediaSource.Builder(merged)
                .setClippingConfiguration(mediaItem.clippingConfiguration)
                .build()
        }
        return PublicMediaItemWrapper(clipped, mediaItem)
    }

    internal fun createSupMediaSource(
        subCfg: MediaItem.SubtitleConfiguration,
        fallbackParsers: SubtitleParser.Factory? = defaultFallbackParsers(),
    ): MediaSource {
        val rawFormat = Format.Builder()
            .setId(subCfg.id)
            .setSampleMimeType(MimeTypes.APPLICATION_PGS)
            .setLanguage(subCfg.language)
            .setLabel(subCfg.label)
            .setSelectionFlags(subCfg.selectionFlags)
            .setRoleFlags(subCfg.roleFlags)
            .setSubsampleOffsetUs(0L)
            .build()

        val extractorsFactory = ExtractorsFactory {
            val inner = OrbisSupPgsExtractor(
                format = rawFormat,
                uri = subCfg.uri,
                probeDataSourceFactory = probeDataSourceFactory,
            )
            if (fallbackParsers == null) {
                arrayOf(inner)
            } else {
                arrayOf(TranscodingSupExtractor(inner, fallbackParsers))
            }
        }

        val isolatedDataSourceFactory = DataSource.Factory {
            FaultIsolatingSupDataSource(dataSourceFactory.createDataSource())
        }
        val supFactory = ProgressiveMediaSource.Factory(isolatedDataSourceFactory, extractorsFactory)
            .setLoadOnlySelectedTracks(true)
            .setContinueLoadingCheckIntervalBytes(CONTINUE_LOADING_CHECK_BYTES)
        loadErrorPolicy?.let { supFactory.setLoadErrorHandlingPolicy(it) }
        return supFactory.createMediaSource(MediaItem.fromUri(subCfg.uri))
    }

    private fun defaultFallbackParsers(): SubtitleParser.Factory? {
        val useNativePgs = FfmpegLibrary.isAvailable() &&
            FfmpegLibrary.supportsFormat(MimeTypes.APPLICATION_PGS)
        return if (useNativePgs) null else DefaultSubtitleParserFactory()
    }

    private class PublicMediaItemWrapper(
        mediaSource: MediaSource,
        private var currentItem: MediaItem,
    ) : WrappingMediaSource(mediaSource) {

        private var lastTimeline: Timeline? = null

        override fun getMediaItem(): MediaItem = currentItem

        override fun canUpdateMediaItem(mediaItem: MediaItem): Boolean =
            super.canUpdateMediaItem(mediaItem)

        override fun updateMediaItem(mediaItem: MediaItem) {
            currentItem = mediaItem
            super.updateMediaItem(mediaItem)
            lastTimeline?.let { publishTimeline(it) }
        }

        override fun onChildSourceInfoRefreshed(newTimeline: Timeline) {
            lastTimeline = newTimeline
            publishTimeline(newTimeline)
        }

        private fun publishTimeline(timeline: Timeline) {
            refreshSourceInfo(
                object : ForwardingTimeline(timeline) {
                    override fun getWindow(
                        windowIndex: Int,
                        window: Window,
                        defaultPositionProjectionUs: Long,
                    ): Window {
                        super.getWindow(windowIndex, window, defaultPositionProjectionUs)
                        window.mediaItem = currentItem
                        return window
                    }
                },
            )
        }
    }

    private class TranscodingSupExtractor(
        private val inner: Extractor,
        private val parsers: SubtitleParser.Factory,
    ) : Extractor by inner {
        override fun init(output: ExtractorOutput) {
            inner.init(SubtitleTranscodingExtractorOutput(output, parsers))
        }
    }

    /**
     * Wraps an upstream [DataSource] for external `.sup` subtitle tracks so HTTP 404/5xx
     * or network timeouts degrade gracefully to an empty subtitle stream instead of propagating
     * an [IOException] through [MergingMediaSource] and aborting main video playback.
     */
    @VisibleForTesting
    internal class FaultIsolatingSupDataSource(
        private val upstream: DataSource,
    ) : DataSource {
        private var failed: Boolean = false
        private var lastUri: Uri? = null

        override fun addTransferListener(transferListener: TransferListener) {
            upstream.addTransferListener(transferListener)
        }

        override fun open(dataSpec: DataSpec): Long =
            openSafely(dataSpec.uri) { upstream.open(dataSpec) }

        @VisibleForTesting
        internal fun openSafely(uri: Uri?, opener: () -> Long): Long {
            failed = false
            lastUri = uri
            return try {
                opener()
            } catch (e: IOException) {
                Log.w(TAG, "Isolating external .sup subtitle open failure; video continues", e)
                failed = true
                0L
            } catch (e: RuntimeException) {
                Log.w(TAG, "Isolating unexpected external .sup open error; video continues", e)
                failed = true
                0L
            }
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (failed) return C.RESULT_END_OF_INPUT
            return try {
                upstream.read(buffer, offset, length)
            } catch (e: IOException) {
                Log.w(TAG, "Isolating external .sup subtitle read failure; ending subtitle track", e)
                failed = true
                C.RESULT_END_OF_INPUT
            }
        }

        override fun getUri(): Uri? = if (failed) lastUri else upstream.uri

        override fun close() {
            try {
                upstream.close()
            } catch (e: IOException) {
                Log.w(TAG, "Ignoring error while closing isolated .sup DataSource", e)
            }
        }
    }

    companion object {
        private const val TAG = "OrbisSupSourceFactory"
        // Check LoadControl every 64 KB so ExoPlayer pauses buffering ~25 s (~1-2 MB) ahead.
        private const val CONTINUE_LOADING_CHECK_BYTES = 64 * 1024
    }
}

/**
 * Streaming, seekable Blu-ray HDMV PGS (`.sup`) [Extractor].
 *
 * Strips the 10-byte `PG + PTS(4) + DTS(4)` framing from each segment, groups segments
 * from `PCS (0x16)` through `END (0x80)` into a standard container-style Display Set,
 * and emits `MimeTypes.APPLICATION_PGS` samples timestamped by the `PCS` PTS.
 *
 * Seeking uses bounded 192 KB HTTP Range probes (`DataSpec.length = 192 KB`) with
 * interpolation search + a live sparse `TreeMap<ptsUs, byteOffset>` index so resuming or
 * scrubbing anywhere in an 80 MB `.sup` file completes in ~100 ms using < 1 MB RAM while
 * keeping upstream HTTP keep-alive connections pooled.
 */
@OptIn(UnstableApi::class)
internal class OrbisSupPgsExtractor(
    private val format: Format,
    private val uri: Uri?,
    private val probeDataSourceFactory: DataSource.Factory,
    private val probeRangeOverride: ((Long, Long) -> ByteArray?)? = null,
) : Extractor {

    private var trackOutput: TrackOutput? = null

    @Volatile
    private var released: Boolean = false

    // Live sparse index mapping PCS presentation timestamp (us) -> file byte offset.
    private val seekIndex = TreeMap<Long, Long>()
    private var knownLastPtsUs: Long = C.TIME_UNSET
    private var lastIndexedPtsUs: Long = Long.MIN_VALUE

    // Pending seek target handed in by ProgressiveMediaPeriod.seek(position, timeUs).
    private var pendingSeekTargetUs: Long = C.TIME_UNSET
    private var resyncNeeded: Boolean = false

    // Display-set assembly state (reused across cues to avoid GC churn).
    private val headerBuf = ByteArray(PG_HEADER_BYTES)
    private val payloadBuf = ByteArray(MAX_SEGMENT_PAYLOAD_BYTES)
    private val displaySetBuf = ByteArrayOutputStream(32 * 1024)
    private val sampleScratch = ParsableByteArray()
    private var hasPcs: Boolean = false
    private var displaySetOverflowed: Boolean = false
    private var currentDisplaySetPtsUs: Long = 0L
    private var currentDisplaySetStartPos: Long = 0L
    private val probeLock = Any()
    private var activeProbeDs: DataSource? = null

    private val dynamicSeekMap = object : SeekMap {
        override fun isSeekable(): Boolean = true

        // Keep duration UNSET so MergingMediaSource always uses the main video timeline.
        override fun getDurationUs(): Long = C.TIME_UNSET

        override fun getSeekPoints(timeUs: Long): SeekMap.SeekPoints {
            val targetUs = (timeUs - SEEK_LOOKBACK_US).coerceAtLeast(0L)
            val entry = synchronized(seekIndex) { seekIndex.floorEntry(targetUs) }
            if (entry != null) {
                return SeekMap.SeekPoints(SeekPoint(entry.key, entry.value))
            }
            return SeekMap.SeekPoints(SeekPoint(0L, 0L))
        }
    }

    override fun sniff(input: ExtractorInput): Boolean = true

    override fun init(output: ExtractorOutput) {
        val track = output.track(0, C.TRACK_TYPE_TEXT)
        track.format(format)
        trackOutput = track
        output.endTracks()
        output.seekMap(dynamicSeekMap)
    }

    override fun seek(position: Long, timeUs: Long) {
        hasPcs = false
        displaySetOverflowed = false
        displaySetBuf.reset()
        currentDisplaySetPtsUs = 0L
        currentDisplaySetStartPos = position
        resyncNeeded = position > 0L
        pendingSeekTargetUs = timeUs
    }

    override fun release() {
        val dsToClose = synchronized(probeLock) {
            released = true
            val ds = activeProbeDs
            activeProbeDs = null
            ds
        }
        if (dsToClose != null) {
            try {
                dsToClose.close()
            } catch (e: IOException) {
                Log.w(TAG, "Ignoring error closing active PGS probe DataSource on release", e)
            }
        }
        displaySetBuf.reset()
    }

    override fun read(input: ExtractorInput, seekPosition: PositionHolder): Int {
        if (released) return Extractor.RESULT_END_OF_INPUT
        val track = trackOutput ?: return Extractor.RESULT_END_OF_INPUT

        val seekAction = handlePendingSeek(input, seekPosition)
        if (seekAction != null) return seekAction

        if (resyncNeeded) {
            val synced = try {
                resyncToPgHeader(input)
            } catch (e: IOException) {
                Log.w(TAG, "Failed resyncing external PGS stream", e)
                false
            }
            if (!synced) return Extractor.RESULT_END_OF_INPUT
            resyncNeeded = false
        }

        var segmentsInCall = 0
        while (!released && segmentsInCall < MAX_SEGMENTS_PER_READ) {
            segmentsInCall += 1
            val segStartPos = input.position
            val ok = try {
                input.readFully(headerBuf, 0, PG_HEADER_BYTES, true)
            } catch (_: EOFException) {
                return Extractor.RESULT_END_OF_INPUT
            } catch (e: IOException) {
                Log.w(TAG, "Ending external PGS track after header IO failure", e)
                return Extractor.RESULT_END_OF_INPUT
            }
            if (!ok) return Extractor.RESULT_END_OF_INPUT

            if (headerBuf[0] != PG_MAGIC_0 || headerBuf[1] != PG_MAGIC_1) {
                resetDisplaySetForResync()
                return Extractor.RESULT_CONTINUE
            }

            val segType = headerBuf[10].toInt() and 0xFF
            val segLen = ((headerBuf[11].toInt() and 0xFF) shl 8) or (headerBuf[12].toInt() and 0xFF)
            if (!isValidSegmentType(segType)) {
                resetDisplaySetForResync()
                return Extractor.RESULT_CONTINUE
            }

            if (segLen > 0) {
                val readPayload = try {
                    input.readFully(payloadBuf, 0, segLen, true)
                } catch (e: IOException) {
                    Log.w(TAG, "Ending external PGS track after payload IO failure", e)
                    return Extractor.RESULT_END_OF_INPUT
                }
                if (!readPayload) return Extractor.RESULT_END_OF_INPUT
            }

            if (processSegment(track, segType, segLen, segStartPos)) {
                return Extractor.RESULT_CONTINUE
            }
        }
        return Extractor.RESULT_CONTINUE
    }

    private fun resetDisplaySetForResync() {
        hasPcs = false
        displaySetOverflowed = false
        displaySetBuf.reset()
        resyncNeeded = true
    }

    private fun handlePendingSeek(input: ExtractorInput, seekPosition: PositionHolder): Int? {
        val wantTimeUs = pendingSeekTargetUs
        if (wantTimeUs == C.TIME_UNSET) return null
        pendingSeekTargetUs = C.TIME_UNSET
        val targetSearchUs = (wantTimeUs - SEEK_LOOKBACK_US).coerceAtLeast(0L)
        val fileLen = input.length
        if (targetSearchUs <= INITIAL_LINEAR_THRESHOLD_US || fileLen <= PROBE_WINDOW_BYTES) return null

        val cachedEntry = synchronized(seekIndex) { seekIndex.floorEntry(targetSearchUs) }
        val alreadyClose = cachedEntry != null &&
            abs(cachedEntry.value - input.position) <= CLOSE_OFFSET_BYTES &&
            (targetSearchUs - cachedEntry.key) <= CLOSE_PTS_GAP_US
        if (alreadyClose) return null

        val resolvedOffset = try {
            resolveSeekByteOffset(targetSearchUs, fileLen)
        } catch (e: IOException) {
            Log.w(TAG, "PGS range seek probe failed; continuing linearly", e)
            -1L
        }
        if (released) return Extractor.RESULT_END_OF_INPUT
        if (resolvedOffset >= 0L && abs(resolvedOffset - input.position) > CLOSE_OFFSET_BYTES) {
            seekPosition.position = resolvedOffset
            resyncNeeded = resolvedOffset > 0L
            hasPcs = false
            displaySetBuf.reset()
            return Extractor.RESULT_SEEK
        }
        return null
    }

    private fun processSegment(
        track: TrackOutput,
        segType: Int,
        segLen: Int,
        segStartPos: Long,
    ): Boolean {
        when (segType) {
            TYPE_PCS -> {
                val rawPts = readUint32Be(headerBuf, 2)
                currentDisplaySetPtsUs = rawPtsToUs(rawPts)
                currentDisplaySetStartPos = segStartPos
                hasPcs = true
                displaySetOverflowed = false
                displaySetBuf.reset()
                appendSegment(segType, segLen)
                return false
            }
            TYPE_END -> {
                if (hasPcs && !displaySetOverflowed) {
                    appendSegment(TYPE_END, 0)
                    val bytes = displaySetBuf.toByteArray()
                    recordSparseIndex(currentDisplaySetPtsUs, currentDisplaySetStartPos)
                    sampleScratch.reset(bytes, bytes.size)
                    track.sampleData(sampleScratch, bytes.size)
                    track.sampleMetadata(
                        currentDisplaySetPtsUs,
                        C.BUFFER_FLAG_KEY_FRAME,
                        bytes.size,
                        0,
                        null,
                    )
                    hasPcs = false
                    displaySetOverflowed = false
                    displaySetBuf.reset()
                    return true
                }
                hasPcs = false
                displaySetOverflowed = false
                displaySetBuf.reset()
                return false
            }
            else -> {
                if (hasPcs && !displaySetOverflowed) {
                    if (displaySetBuf.size() + 3 + segLen <= MAX_DISPLAY_SET_BYTES) {
                        appendSegment(segType, segLen)
                    } else {
                        displaySetOverflowed = true
                        displaySetBuf.reset()
                    }
                }
                return false
            }
        }
    }

    private fun appendSegment(segType: Int, segLen: Int) {
        displaySetBuf.write(segType)
        displaySetBuf.write((segLen ushr 8) and 0xFF)
        displaySetBuf.write(segLen and 0xFF)
        if (segLen > 0) {
            displaySetBuf.write(payloadBuf, 0, segLen)
        }
    }

    private fun recordSparseIndex(ptsUs: Long, offset: Long) {
        if (ptsUs < 0L || offset < 0L) return
        if (ptsUs >= lastIndexedPtsUs + INDEX_SPACING_US || ptsUs < lastIndexedPtsUs) {
            synchronized(seekIndex) {
                seekIndex[ptsUs] = offset
            }
            lastIndexedPtsUs = ptsUs
        }
    }

    /**
     * Resyncs `input` to the next validated 2-segment `PG` chain within [MAX_RESYNC_BYTES].
     */
    private fun resyncToPgHeader(input: ExtractorInput): Boolean {
        input.resetPeekPosition()
        val quick = ByteArray(PG_HEADER_BYTES)
        if (!input.peekFully(quick, 0, PG_HEADER_BYTES, /* allowEndOfInput= */ true)) {
            return false
        }
        input.resetPeekPosition()
        if (quick[0] == PG_MAGIC_0 && quick[1] == PG_MAGIC_1 && isValidSegmentType(quick[10].toInt() and 0xFF)) {
            return true
        }

        val window = ByteArray(MAX_RESYNC_BYTES)
        var filled = 0
        while (filled < window.size) {
            val n = input.peek(window, filled, window.size - filled)
            if (n == C.RESULT_END_OF_INPUT) break
            filled += n
        }
        input.resetPeekPosition()
        if (filled < PG_HEADER_BYTES * 2) return false

        val syncRel = findFirstValidatedPgOffset(window, filled)
        if (syncRel < 0) return false
        if (syncRel > 0) {
            input.skipFully(syncRel)
        }
        return true
    }

    private fun probeTailLastPts(fileLen: Long): Pair<Long, Long>? {
        val tailStart = (fileLen - PROBE_WINDOW_BYTES).coerceAtLeast(0L)
        val tailBytes = probeRange(tailStart, (fileLen - tailStart).coerceAtMost(PROBE_WINDOW_BYTES))
            ?: return null
        if (tailBytes.size < PG_HEADER_BYTES) return null
        val tailPcs = scanAllPcsInBuffer(tailBytes, tailBytes.size, tailStart)
        if (tailPcs.isEmpty()) return null
        val last = tailPcs.last()
        knownLastPtsUs = last.second
        synchronized(seekIndex) {
            seekIndex[last.second] = last.first
        }
        return last
    }

    /**
     * Resolves the nearest `PCS` byte offset at or just before [targetUs] using bounded
     * HTTP Range probes (`DataSpec.length = PROBE_WINDOW_BYTES`) so upstream keep-alive
     * connections stay pooled and only ~0.5-1.2 MB is fetched across an 80 MB `.sup` file.
     */
    @VisibleForTesting
    internal fun resolveSeekByteOffset(targetUs: Long, fileLen: Long): Long {
        var loPos = 0L
        var loPts = 0L
        var hiPos = fileLen
        var hiPts = knownLastPtsUs

        synchronized(seekIndex) {
            seekIndex.floorEntry(targetUs)?.let { floor ->
                loPos = floor.value
                loPts = floor.key
            }
            seekIndex.ceilingEntry(targetUs)?.let { ceil ->
                hiPos = ceil.value
                hiPts = ceil.key
            }
        }

        var bestPos = loPos
        var bestPts = loPts
        if (bestPos > 0L && (targetUs - bestPts) <= CLOSE_PTS_GAP_US) {
            return bestPos
        }

        if (hiPts == C.TIME_UNSET) {
            val tailLast = probeTailLastPts(fileLen)
            if (tailLast != null) {
                hiPts = tailLast.second
                if (targetUs >= tailLast.second) {
                    return tailLast.first
                }
            } else {
                hiPts = 7_200_000_000L
            }
        }

        var probes = 0
        while (!released && !Thread.currentThread().isInterrupted && probes < MAX_SEEK_PROBES && (hiPos - loPos) > PROBE_WINDOW_BYTES) {
            val ptsSpan = (hiPts - loPts).coerceAtLeast(1L)
            val frac = ((targetUs - loPts).toDouble() / ptsSpan.toDouble()).coerceIn(0.05, 0.95)
            val effectiveFrac = if (probes >= 4) (frac * 0.5 + 0.25) else frac
            val probeStart = (loPos + ((hiPos - loPos) * effectiveFrac).toLong())
                .coerceIn(loPos, (fileLen - PG_HEADER_BYTES).coerceAtLeast(0L))
            val probeLen = (fileLen - probeStart).coerceAtMost(PROBE_WINDOW_BYTES)
            val buf = probeRange(probeStart, probeLen) ?: break
            probes += 1

            val pcsList = scanAllPcsInBuffer(buf, buf.size, probeStart)
            if (pcsList.isEmpty()) {
                val fallbackPts = findFirstValidSegmentPts(buf, buf.size)
                if (fallbackPts == C.TIME_UNSET) break
                if (fallbackPts > targetUs) {
                    hiPos = probeStart
                    hiPts = fallbackPts
                } else {
                    loPos = (probeStart + probeLen).coerceAtMost(hiPos)
                    loPts = fallbackPts
                }
                continue
            }

            synchronized(seekIndex) {
                seekIndex[pcsList.first().second] = pcsList.first().first
                seekIndex[pcsList.last().second] = pcsList.last().first
            }

            val firstPcs = pcsList.first()
            if (firstPcs.second > targetUs) {
                hiPos = probeStart
                hiPts = firstPcs.second
                continue
            }

            var bestInBuf = firstPcs
            var firstAfterInBuf: Pair<Long, Long>? = null
            for (p in pcsList) {
                if (p.second <= targetUs) {
                    bestInBuf = p
                } else {
                    firstAfterInBuf = p
                    break
                }
            }
            loPos = bestInBuf.first
            loPts = bestInBuf.second
            bestPos = bestInBuf.first
            bestPts = bestInBuf.second

            if (firstAfterInBuf != null || targetUs - bestPts <= CLOSE_PTS_GAP_US) {
                return bestPos
            }
        }
        return bestPos
    }

    private fun probeRange(offset: Long, length: Long): ByteArray? {
        if (released || Thread.currentThread().isInterrupted || length <= 0L) return null
        probeRangeOverride?.let { return it(offset, length) }
        val targetUri = uri ?: return null
        val ds = synchronized(probeLock) {
            if (released) return null
            probeDataSourceFactory.createDataSource().also { activeProbeDs = it }
        }
        return try {
            val spec = DataSpec.Builder()
                .setUri(targetUri)
                .setPosition(offset)
                .setLength(length)
                .build()
            ds.open(spec)
            if (released || Thread.currentThread().isInterrupted) return null
            if (offset > 0L && ds is HttpDataSource && ds.responseCode != 206) {
                return null
            }
            val cap = length.toInt().coerceAtMost(PROBE_WINDOW_BYTES.toInt())
            val out = ByteArray(cap)
            var total = 0
            while (!released && !Thread.currentThread().isInterrupted && total < cap) {
                val n = ds.read(out, total, cap - total)
                if (n == C.RESULT_END_OF_INPUT) break
                if (n > 0) total += n
            }
            if (released || Thread.currentThread().isInterrupted) {
                null
            } else if (total == cap) {
                out
            } else {
                out.copyOf(total)
            }
        } catch (e: IOException) {
            Log.w(TAG, "PGS HTTP Range probe failed at offset=$offset", e)
            null
        } catch (e: RuntimeException) {
            Log.w(TAG, "Unexpected PGS HTTP Range probe failure at offset=$offset", e)
            null
        } finally {
            val shouldClose = synchronized(probeLock) {
                if (activeProbeDs === ds) {
                    activeProbeDs = null
                    true
                } else {
                    false
                }
            }
            if (shouldClose) {
                try {
                    ds.close()
                } catch (e: IOException) {
                    Log.w(TAG, "Ignoring error closing PGS probe DataSource", e)
                }
            }
        }
    }

    companion object {
        private const val TAG = "OrbisSupPgsExtractor"
        private const val PG_MAGIC_0: Byte = 0x50 // 'P'
        private const val PG_MAGIC_1: Byte = 0x47 // 'G'
        private const val PG_HEADER_BYTES = 13

        private const val TYPE_PDS = 0x14
        private const val TYPE_ODS = 0x15
        private const val TYPE_PCS = 0x16
        private const val TYPE_WDS = 0x17
        private const val TYPE_END = 0x80

        internal const val MAX_SEGMENT_PAYLOAD_BYTES = 65_536
        internal const val MAX_DISPLAY_SET_BYTES = 2 * 1024 * 1024
        private const val MAX_SEGMENTS_PER_READ = 64
        private const val MAX_RESYNC_BYTES = 256 * 1024

        // 192 KB guarantees >= 2 complete PG segments (each <= 65,548 B) in every probe window.
        internal const val PROBE_WINDOW_BYTES = 192L * 1024L
        private const val MAX_SEEK_PROBES = 10
        private const val SEEK_LOOKBACK_US = 3_000_000L
        private const val INITIAL_LINEAR_THRESHOLD_US = 5_000_000L
        private const val CLOSE_PTS_GAP_US = 12_000_000L
        private const val CLOSE_OFFSET_BYTES = 64L * 1024L
        private const val INDEX_SPACING_US = 5_000_000L

        // Raw 90 kHz PTS values above 0xF000_0000 (~12.4 h) are signed pre-zero wraparounds.
        private const val PRE_ZERO_WRAP_THRESHOLD = 0xF000_0000L

        @VisibleForTesting
        internal fun isValidSegmentType(type: Int): Boolean =
            type == TYPE_PDS || type == TYPE_ODS || type == TYPE_PCS ||
                type == TYPE_WDS || type == TYPE_END

        @VisibleForTesting
        internal fun readUint32Be(buf: ByteArray, offset: Int): Long =
            ((buf[offset].toLong() and 0xFFL) shl 24) or
                ((buf[offset + 1].toLong() and 0xFFL) shl 16) or
                ((buf[offset + 2].toLong() and 0xFFL) shl 8) or
                (buf[offset + 3].toLong() and 0xFFL)

        @VisibleForTesting
        internal fun rawPtsToUs(rawPts: Long): Long =
            if (rawPts > PRE_ZERO_WRAP_THRESHOLD) 0L else (rawPts * 1_000L) / 90L

        /**
         * Finds the first offset inside `buf[0..limit)` where at least two consecutive
         * structurally valid `PG` segments chain together (`off + 13 + len` starts with `PG`).
         */
        @VisibleForTesting
        internal fun findFirstValidatedPgOffset(buf: ByteArray, limit: Int): Int {
            val maxStart = limit - PG_HEADER_BYTES * 2
            var i = 0
            while (i <= maxStart) {
                if (buf[i] == PG_MAGIC_0 && buf[i + 1] == PG_MAGIC_1) {
                    val t1 = buf[i + 10].toInt() and 0xFF
                    if (isValidSegmentType(t1)) {
                        val len1 = ((buf[i + 11].toInt() and 0xFF) shl 8) or
                            (buf[i + 12].toInt() and 0xFF)
                        val next = i + PG_HEADER_BYTES + len1
                        if (next + PG_HEADER_BYTES <= limit &&
                            buf[next] == PG_MAGIC_0 &&
                            buf[next + 1] == PG_MAGIC_1 &&
                            isValidSegmentType(buf[next + 10].toInt() and 0xFF)
                        ) {
                            return i
                        }
                    }
                }
                i += 1
            }
            return -1
        }

        @VisibleForTesting
        internal fun findFirstValidSegmentPts(buf: ByteArray, limit: Int): Long {
            val start = findFirstValidatedPgOffset(buf, limit)
            if (start < 0 || start + PG_HEADER_BYTES > limit) return C.TIME_UNSET
            val rawPts = readUint32Be(buf, start + 2)
            return if (rawPts > PRE_ZERO_WRAP_THRESHOLD) C.TIME_UNSET else (rawPts * 1_000L) / 90L
        }

        /**
         * Scans all `PCS (0x16)` segments from the first validated `PG` chain in `buf[0..limit)`.
         * Returns `(absoluteByteOffset, ptsUs)` pairs in stream order.
         */
        @VisibleForTesting
        internal fun scanAllPcsInBuffer(
            buf: ByteArray,
            limit: Int,
            baseOffset: Long,
        ): List<Pair<Long, Long>> {
            val start = findFirstValidatedPgOffset(buf, limit)
            if (start < 0) return emptyList()
            val result = ArrayList<Pair<Long, Long>>()
            var pos = start
            while (pos + PG_HEADER_BYTES <= limit) {
                if (buf[pos] != PG_MAGIC_0 || buf[pos + 1] != PG_MAGIC_1) break
                val t = buf[pos + 10].toInt() and 0xFF
                if (!isValidSegmentType(t)) break
                val len = ((buf[pos + 11].toInt() and 0xFF) shl 8) or
                    (buf[pos + 12].toInt() and 0xFF)
                if (t == TYPE_PCS) {
                    val ptsUs = rawPtsToUs(readUint32Be(buf, pos + 2))
                    result.add((baseOffset + pos) to ptsUs)
                }
                val next = pos + PG_HEADER_BYTES + len
                if (next <= pos) break
                pos = next
            }
            return result
        }
    }
}
