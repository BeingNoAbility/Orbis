package com.orbis.orbis

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException

@OptIn(UnstableApi::class)
class OrbisSupSubtitleSourceFactoryTest {

    private val unusedDataSourceFactory = DataSource.Factory {
        throw AssertionError("probeDataSourceFactory should not be called when probeRangeOverride is provided")
    }

    private fun writePgSegment(out: ByteArrayOutputStream, ptsUs: Long, segType: Int, payload: ByteArray) {
        val rawPts = (ptsUs * 90L) / 1_000L
        out.write(0x50) // 'P'
        out.write(0x47) // 'G'
        out.write(((rawPts ushr 24) and 0xFFL).toInt())
        out.write(((rawPts ushr 16) and 0xFFL).toInt())
        out.write(((rawPts ushr 8) and 0xFFL).toInt())
        out.write((rawPts and 0xFFL).toInt())
        // DTS = 0
        out.write(0); out.write(0); out.write(0); out.write(0)
        out.write(segType and 0xFF)
        out.write((payload.size ushr 8) and 0xFF)
        out.write(payload.size and 0xFF)
        out.write(payload)
    }

    private fun writeDisplaySet(
        out: ByteArrayOutputStream,
        ptsUs: Long,
        odsPayloads: List<ByteArray> = listOf(byteArrayOf(1, 2, 3, 4)),
    ): Long {
        val startOffset = out.size().toLong()
        writePgSegment(out, ptsUs, 0x16, byteArrayOf(0x07, 0x80.toByte(), 0x04, 0x38)) // PCS
        for (ods in odsPayloads) {
            writePgSegment(out, ptsUs, 0x15, ods) // ODS
        }
        writePgSegment(out, ptsUs, 0x80, ByteArray(0)) // END
        return startOffset
    }

    private data class EmittedSample(val ptsUs: Long, val data: ByteArray)

    private class CapturingOutput : ExtractorOutput {
        val samples = mutableListOf<EmittedSample>()
        private val currentSample = ByteArrayOutputStream()

        private val trackOutput = object : TrackOutput {
            override fun format(format: Format) {}

            override fun sampleData(
                input: DataReader,
                length: Int,
                allowEndOfInput: Boolean,
                sampleDataPart: Int,
            ): Int = 0

            override fun sampleData(data: ParsableByteArray, length: Int, sampleDataPart: Int) {
                currentSample.write(data.data, data.position, length)
                data.position = data.position + length
            }

            override fun sampleMetadata(
                timeUs: Long,
                flags: Int,
                size: Int,
                offset: Int,
                cryptoData: TrackOutput.CryptoData?,
            ) {
                val bytes = currentSample.toByteArray()
                currentSample.reset()
                samples.add(EmittedSample(timeUs, bytes))
            }
        }

        override fun track(id: Int, type: Int): TrackOutput = trackOutput
        override fun endTracks() {}
        override fun seekMap(seekMap: SeekMap) {}
    }

    private class MemoryExtractorInput(private val data: ByteArray) : ExtractorInput {
        private var pos = 0
        private var peekPos = 0

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            val avail = data.size - pos
            if (avail <= 0) return C.RESULT_END_OF_INPUT
            val n = minOf(avail, length)
            System.arraycopy(data, pos, buffer, offset, n)
            pos += n
            peekPos = pos
            return n
        }

        override fun readFully(target: ByteArray, offset: Int, length: Int, allowEndOfInput: Boolean): Boolean {
            if (pos + length > data.size) {
                if (allowEndOfInput) return false
                throw EOFException()
            }
            System.arraycopy(data, pos, target, offset, length)
            pos += length
            peekPos = pos
            return true
        }

        override fun readFully(target: ByteArray, offset: Int, length: Int) {
            readFully(target, offset, length, allowEndOfInput = false)
        }

        override fun skip(length: Int): Int {
            val avail = data.size - pos
            if (avail <= 0) return C.RESULT_END_OF_INPUT
            val n = minOf(avail, length)
            pos += n
            peekPos = pos
            return n
        }

        override fun skipFully(length: Int, allowEndOfInput: Boolean): Boolean {
            if (pos + length > data.size) {
                if (allowEndOfInput) return false
                throw EOFException()
            }
            pos += length
            peekPos = pos
            return true
        }

        override fun skipFully(length: Int) {
            skipFully(length, allowEndOfInput = false)
        }

        override fun peek(target: ByteArray, offset: Int, length: Int): Int {
            val avail = data.size - peekPos
            if (avail <= 0) return C.RESULT_END_OF_INPUT
            val n = minOf(avail, length)
            System.arraycopy(data, peekPos, target, offset, n)
            peekPos += n
            return n
        }

        override fun peekFully(target: ByteArray, offset: Int, length: Int, allowEndOfInput: Boolean): Boolean {
            if (peekPos + length > data.size) {
                if (allowEndOfInput) return false
                throw EOFException()
            }
            System.arraycopy(data, peekPos, target, offset, length)
            peekPos += length
            return true
        }

        override fun peekFully(target: ByteArray, offset: Int, length: Int) {
            peekFully(target, offset, length, allowEndOfInput = false)
        }

        override fun advancePeekPosition(length: Int, allowEndOfInput: Boolean): Boolean {
            if (peekPos + length > data.size) {
                if (allowEndOfInput) return false
                throw EOFException()
            }
            peekPos += length
            return true
        }

        override fun advancePeekPosition(length: Int) {
            advancePeekPosition(length, allowEndOfInput = false)
        }

        override fun resetPeekPosition() {
            peekPos = pos
        }

        override fun getPeekPosition(): Long = peekPos.toLong()
        override fun getPosition(): Long = pos.toLong()
        override fun getLength(): Long = data.size.toLong()
        override fun <E : Throwable> setRetryPosition(position: Long, e: E) {
            throw e
        }
    }

    @Test
    fun pgSegmentHelpers_validateSyncWraparoundAndPcsScanning() {
        assertTrue(OrbisSupPgsExtractor.isValidSegmentType(0x14))
        assertTrue(OrbisSupPgsExtractor.isValidSegmentType(0x15))
        assertTrue(OrbisSupPgsExtractor.isValidSegmentType(0x16))
        assertTrue(OrbisSupPgsExtractor.isValidSegmentType(0x17))
        assertTrue(OrbisSupPgsExtractor.isValidSegmentType(0x80))
        assertFalse(OrbisSupPgsExtractor.isValidSegmentType(0x00))
        assertFalse(OrbisSupPgsExtractor.isValidSegmentType(0x99))

        // Pre-zero wraparound raw PTS (> 0xF000_0000) clamps to 0 us in rawPtsToUs
        assertEquals(0L, OrbisSupPgsExtractor.rawPtsToUs(0xFFFF_FFF0L))
        assertEquals(1_000_000L, OrbisSupPgsExtractor.rawPtsToUs(90_000L))

        val stream = ByteArrayOutputStream()
        // Garbage prefix + single false "PG" magic that does not chain into a valid 2nd segment
        stream.write(byteArrayOf(0x01, 0x02, 0x50, 0x47, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x16, 0x00, 0x01, 0xAA.toByte()))
        val validStart = stream.size()
        writeDisplaySet(stream, ptsUs = 10_000_000L)
        writeDisplaySet(stream, ptsUs = 20_000_000L)
        val bytes = stream.toByteArray()

        assertEquals(validStart, OrbisSupPgsExtractor.findFirstValidatedPgOffset(bytes, bytes.size))
        assertEquals(10_000_000L, OrbisSupPgsExtractor.findFirstValidSegmentPts(bytes, bytes.size))

        val pcs = OrbisSupPgsExtractor.scanAllPcsInBuffer(bytes, bytes.size, baseOffset = 1_000L)
        assertEquals(2, pcs.size)
        assertEquals(1_000L + validStart, pcs[0].first)
        assertEquals(10_000_000L, pcs[0].second)
        assertEquals(20_000_000L, pcs[1].second)

        // Pure garbage buffer returns -1 / TIME_UNSET / emptyList
        val garbage = ByteArray(1024) { 0x33 }
        assertEquals(-1, OrbisSupPgsExtractor.findFirstValidatedPgOffset(garbage, garbage.size))
        assertEquals(C.TIME_UNSET, OrbisSupPgsExtractor.findFirstValidSegmentPts(garbage, garbage.size))
        assertTrue(OrbisSupPgsExtractor.scanAllPcsInBuffer(garbage, garbage.size, 0L).isEmpty())
    }

    @Test
    fun read_discardsOversizedDisplaySetCleanlyAndRecoversOnNextValidDisplaySet() {
        val stream = ByteArrayOutputStream()
        // Display Set #1: normal cue at 1.0s
        writeDisplaySet(stream, ptsUs = 1_000_000L, odsPayloads = listOf(byteArrayOf(0x11, 0x22)))

        // Display Set #2: oversized (> 2 MiB) -> 36 ODS segments x 60,000 bytes (~2.16 MiB)
        val oversizedChunks = List(36) { ByteArray(60_000) { 0x5A } }
        writeDisplaySet(stream, ptsUs = 5_000_000L, odsPayloads = oversizedChunks)

        // Display Set #3: normal cue at 9.0s right after oversized Display Set
        writeDisplaySet(stream, ptsUs = 9_000_000L, odsPayloads = listOf(byteArrayOf(0x33, 0x44, 0x55)))

        val bytes = stream.toByteArray()
        val format = Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_PGS).build()
        val extractor = OrbisSupPgsExtractor(format, uri = null, probeDataSourceFactory = unusedDataSourceFactory)
        val output = CapturingOutput()
        extractor.init(output)

        val input = MemoryExtractorInput(bytes)
        val posHolder = PositionHolder()
        var iterations = 0
        while (iterations < 100) {
            iterations += 1
            val res = extractor.read(input, posHolder)
            if (res == Extractor.RESULT_END_OF_INPUT) break
        }

        // Only Display Set #1 (1.0s) and Display Set #3 (9.0s) must be emitted; #2 (5.0s) is dropped intact!
        assertEquals(2, output.samples.size)
        assertEquals(1_000_000L, output.samples[0].ptsUs)
        assertEquals(9_000_000L, output.samples[1].ptsUs)

        // Verify Display Set #3 ends with stripped TYPE_END (0x80 0x00 0x00) and contains ODS payload 0x33 0x44 0x55.
        val sample3 = output.samples[1].data
        assertArrayEquals(byteArrayOf(0x80.toByte(), 0x00, 0x00), sample3.copyOfRange(sample3.size - 3, sample3.size))
        assertTrue(sample3.size == (3 + 4) + (3 + 3) + 3)
    }

    @Test
    fun resolveSeekByteOffset_convergesInNormalStreamAndStopsSafelyOnUnreadableNoPcsRegion() {
        val format = Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_PGS).build()

        // Case 1: Large (~1.4 MiB) valid .sup stream with regular Display Sets every 10 seconds
        val validOut = ByteArrayOutputStream()
        val cueOffsets = mutableMapOf<Long, Long>()
        val fillerOds = ByteArray(48_000) { 0x10 }
        for (i in 0 until 30) {
            val ptsUs = i * 10_000_000L
            cueOffsets[ptsUs] = writeDisplaySet(validOut, ptsUs = ptsUs, odsPayloads = listOf(fillerOds))
        }
        val validFile = validOut.toByteArray()
        assertTrue(validFile.size > OrbisSupPgsExtractor.PROBE_WINDOW_BYTES * 5)

        val extractor1 = OrbisSupPgsExtractor(
            format = format,
            uri = null,
            probeDataSourceFactory = unusedDataSourceFactory,
            probeRangeOverride = { off, len ->
                val start = off.toInt().coerceIn(0, validFile.size)
                val end = (off + len).toInt().coerceIn(start, validFile.size)
                validFile.copyOfRange(start, end)
            },
        )
        val resolvedMid = extractor1.resolveSeekByteOffset(targetUs = 145_000_000L, fileLen = validFile.size.toLong())
        // Must land at or just before 140s cue (not overshoot to 150s!)
        assertEquals(cueOffsets[140_000_000L], resolvedMid)

        // Case 2: Large file whose middle contains >192 KB corrupt/garbage bytes (no PCS, no valid PTS -> TIME_UNSET).
        // Must break cleanly and keep bestPos (0L) instead of blindly advancing loPos past target!
        val corruptFile = ByteArray(2 * 1024 * 1024) { 0x00 }
        // Place valid tail PCS at 200s so hiPts is initialized cleanly.
        val tailStream = ByteArrayOutputStream()
        writeDisplaySet(tailStream, ptsUs = 200_000_000L)
        val tailBytes = tailStream.toByteArray()
        System.arraycopy(tailBytes, 0, corruptFile, corruptFile.size - tailBytes.size, tailBytes.size)

        var corruptProbes = 0
        val extractor2 = OrbisSupPgsExtractor(
            format = format,
            uri = null,
            probeDataSourceFactory = unusedDataSourceFactory,
            probeRangeOverride = { off, len ->
                corruptProbes += 1
                val start = off.toInt().coerceIn(0, corruptFile.size)
                val end = (off + len).toInt().coerceIn(start, corruptFile.size)
                corruptFile.copyOfRange(start, end)
            },
        )
        val resolvedCorrupt = extractor2.resolveSeekByteOffset(targetUs = 100_000_000L, fileLen = corruptFile.size.toLong())
        assertEquals(0L, resolvedCorrupt)
        // 1 tail probe + 1 middle probe (which sees TIME_UNSET and breaks immediately!).
        assertEquals(2, corruptProbes)
    }

    @Test
    fun resolveSeekByteOffset_bisectsSafelyAcrossLargeOdsSpanWithoutPcs() {
        val format = Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_PGS).build()

        // Build a ~1.5 MiB stream with:
        // - Early PCS at 10s (offset 0)
        // - Huge ~500 KB span of valid ODS segments timestamped at 150s (no PCS inside any 192 KB middle probe!)
        // - Late PCS at 300s near the tail
        val out = ByteArrayOutputStream()
        val earlyOffset = writeDisplaySet(out, ptsUs = 10_000_000L, odsPayloads = listOf(ByteArray(32_000)))
        val secondOffset = writeDisplaySet(out, ptsUs = 20_000_000L, odsPayloads = listOf(ByteArray(32_000)))
        // Write 10 consecutive 60 KB ODS segments (600 KB) all timestamped 150s, with no PCS between them.
        val midOds = ByteArray(60_000) { 0x2A }
        repeat(10) {
            writePgSegment(out, ptsUs = 150_000_000L, segType = 0x15, payload = midOds)
        }
        writePgSegment(out, ptsUs = 150_000_000L, segType = 0x80, payload = ByteArray(0))
        val lateOffset = writeDisplaySet(out, ptsUs = 250_000_000L, odsPayloads = listOf(ByteArray(60_000)))
        repeat(6) {
            writeDisplaySet(out, ptsUs = 260_000_000L + it * 10_000_000L, odsPayloads = listOf(ByteArray(60_000)))
        }
        val file = out.toByteArray()

        val extractor = OrbisSupPgsExtractor(
            format = format,
            uri = null,
            probeDataSourceFactory = unusedDataSourceFactory,
            probeRangeOverride = { off, len ->
                val start = off.toInt().coerceIn(0, file.size)
                val end = (off + len).toInt().coerceIn(start, file.size)
                file.copyOfRange(start, end)
            },
        )

        // Seeking to 50s (< 150s ODS span): fallbackPts (150s) > targetUs (50s) narrows hiPos and lands at secondOffset (20s), never overshooting!
        val resEarly = extractor.resolveSeekByteOffset(targetUs = 50_000_000L, fileLen = file.size.toLong())
        assertTrue("Expected offset <= secondOffset ($secondOffset) and >= earlyOffset ($earlyOffset), got $resEarly", resEarly in earlyOffset..secondOffset)

        // Seeking to 255s (> 150s ODS span): fallbackPts (150s) <= targetUs (255s) advances loPos clamped to hiPos and lands at lateOffset (250s)!
        val resLate = extractor.resolveSeekByteOffset(targetUs = 255_000_000L, fileLen = file.size.toLong())
        assertEquals(lateOffset, resLate)
    }

    @Test
    fun resolveSeekByteOffset_neverStallsOrExpandsHiPosWhenProbeWindowCrossesUpperBound() {
        val format = Format.Builder().setSampleMimeType(MimeTypes.APPLICATION_PGS).build()

        // Stream layout:
        // - Regular cues every 10s from 10s..90s (~30 KB each, ~270 KB total).
        // - 100s cue at ~270 KB with a ~250 KB body of ODS segments (no PCS between ~270 KB and ~520 KB).
        // - Late cues at 200s (~520 KB) through 240s (~770 KB).
        // Seeking to 150s initially probes around ~480 KB, whose 192 KB window crosses 520 KB
        // and sees firstPcs = (520 KB, 200s). Previously setting hiPos = firstPcs.first (520 KB)
        // caused the next 3 probes (frac = 150/200 = 0.75) to stall repeatedly at the exact same
        // offset ~390 KB because [390 KB, 582 KB) kept seeing the same 520 KB PCS!
        // Setting hiPos = probeStart shrinks the bracket strictly on every probe with 0 duplicates.
        val out = ByteArrayOutputStream()
        for (i in 1..9) {
            writeDisplaySet(out, ptsUs = i * 10_000_000L, odsPayloads = listOf(ByteArray(30_000)))
        }
        val hundredSecOffset = out.size().toLong()
        writePgSegment(out, ptsUs = 100_000_000L, segType = 0x16, payload = byteArrayOf(0x07, 0x80.toByte(), 0x04, 0x38))
        repeat(5) {
            writePgSegment(out, ptsUs = 100_000_000L, segType = 0x15, payload = ByteArray(50_000) { 0x42 })
        }
        writePgSegment(out, ptsUs = 100_000_000L, segType = 0x80, payload = ByteArray(0))
        val twoHundredSecOffset = writeDisplaySet(out, ptsUs = 200_000_000L, odsPayloads = listOf(ByteArray(50_000)))
        for (i in 1..4) {
            writeDisplaySet(out, ptsUs = 200_000_000L + i * 10_000_000L, odsPayloads = listOf(ByteArray(50_000)))
        }
        val file = out.toByteArray()

        val probedStarts = mutableListOf<Long>()
        val extractor = OrbisSupPgsExtractor(
            format = format,
            uri = null,
            probeDataSourceFactory = unusedDataSourceFactory,
            probeRangeOverride = { off, len ->
                probedStarts.add(off)
                val start = off.toInt().coerceIn(0, file.size)
                val end = (off + len).toInt().coerceIn(start, file.size)
                file.copyOfRange(start, end)
            },
        )

        val resolved = extractor.resolveSeekByteOffset(targetUs = 150_000_000L, fileLen = file.size.toLong())
        assertTrue("Resolved offset ($resolved) must never overshoot 200s PCS ($twoHundredSecOffset)", resolved < twoHundredSecOffset)
        assertTrue("Expected resolved offset <= hundredSecOffset ($hundredSecOffset), got $resolved", resolved <= hundredSecOffset)
        val bisectionStarts = probedStarts.drop(1)
        assertEquals("No duplicate probe offsets should occur; got $probedStarts", bisectionStarts.size, bisectionStarts.toSet().size)
        assertTrue("Expected fast convergence (<= 5 total probes), got ${probedStarts.size}: $probedStarts", probedStarts.size <= 5)
    }

    @Test
    fun faultIsolatingSupDataSource_convertsOpenAndReadFailuresIntoGracefulEmptyEof() {
        val openFailingUpstream = object : DataSource {
            override fun addTransferListener(transferListener: TransferListener) {}
            override fun open(dataSpec: DataSpec): Long = throw IOException("HTTP 404 Not Found")
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
                throw AssertionError("read must not be invoked after failed open")
            override fun getUri() = null
            override fun close() {}
        }
        val isolatedOpen = OrbisSupSubtitleSourceFactory.FaultIsolatingSupDataSource(openFailingUpstream)
        assertEquals(0L, isolatedOpen.openSafely(null) { throw IOException("HTTP 404 Not Found") })
        assertEquals(C.RESULT_END_OF_INPUT, isolatedOpen.read(ByteArray(16), 0, 16))
        isolatedOpen.close()

        var closeCount = 0
        val readFailingUpstream = object : DataSource {
            override fun addTransferListener(transferListener: TransferListener) {}
            override fun open(dataSpec: DataSpec): Long = 1024L
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
                throw IOException("Connection reset by peer")
            override fun getUri() = null
            override fun close() {
                closeCount += 1
                throw IOException("close error")
            }
        }
        val isolatedRead = OrbisSupSubtitleSourceFactory.FaultIsolatingSupDataSource(readFailingUpstream)
        assertEquals(1024L, isolatedRead.openSafely(null) { 1024L })
        assertEquals(C.RESULT_END_OF_INPUT, isolatedRead.read(ByteArray(16), 0, 16))
        assertEquals(C.RESULT_END_OF_INPUT, isolatedRead.read(ByteArray(16), 0, 16))
        isolatedRead.close()
        assertEquals(1, closeCount)
    }
}
