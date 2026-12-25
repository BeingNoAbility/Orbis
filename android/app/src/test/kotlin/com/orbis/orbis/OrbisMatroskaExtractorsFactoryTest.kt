package com.orbis.orbis

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.common.util.UnstableApi
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.metadata.id3.BinaryFrame
import androidx.media3.extractor.text.SubtitleParser
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.util.Locale
import java.util.zip.Deflater

@OptIn(UnstableApi::class)
class OrbisMatroskaExtractorsFactoryTest {

    private fun deflateZlib(input: ByteArray): ByteArray {
        val deflater = Deflater(Deflater.DEFAULT_COMPRESSION)
        try {
            deflater.setInput(input)
            deflater.finish()
            val out = ByteArrayOutputStream(maxOf(64, input.size / 4))
            val buf = ByteArray(4096)
            while (!deflater.finished()) {
                val n = deflater.deflate(buf)
                if (n > 0) out.write(buf, 0, n)
            }
            return out.toByteArray()
        } finally {
            deflater.end()
        }
    }

    private fun encodeEbmlVint1Or2(value: Int): ByteArray = when {
        value in 0..126 -> byteArrayOf((0x80 or value).toByte())
        value in 127..16382 -> byteArrayOf(
            (0x40 or (value ushr 8)).toByte(),
            (value and 0xFF).toByte(),
        )
        else -> error("Unsupported test VINT value: $value")
    }

    @Test
    fun classifyFontAttachment_acceptsFontMimesAndRejectsExplicitNonFontMimes() {
        val fontMimes = listOf(
            "font/ttf",
            "FONT/OTF",
            "  application/x-truetype-font  ",
            "application/vnd.ms-opentype",
            "application/font-sfnt",
            "application/font-woff",
            "application/font-woff2",
            "application/x-font-ttf",
            "application/x-font-otf",
            "application/x-font-truetype",
            "application/x-font",
        )
        for (mime in fontMimes) {
            assertEquals("Expected true for $mime", true, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment(mime, "blob.bin"))
        }

        val nonFontMimes = listOf(
            "image/jpeg",
            "IMAGE/PNG",
            "text/plain",
            "audio/mpeg",
            "video/mp4",
            "application/pdf",
        )
        for (mime in nonFontMimes) {
            // Explicit non-font MIME must override even a misleading .ttf filename.
            assertEquals("Expected false for $mime", false, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment(mime, "cover.ttf"))
        }

        // Verify Locale.ROOT protects uppercase I/i MIME classification under Turkish locale.
        val prevLocale = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("tr-TR"))
            assertEquals(false, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("IMAGE/JPEG", "cover.ttf"))
            assertEquals(true, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("APPLICATION/X-TRUETYPE-FONT", "blob.bin"))
            assertEquals(false, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("VIDEO/MP4", "x.otf"))
        } finally {
            Locale.setDefault(prevLocale)
        }
    }

    @Test
    fun classifyFontAttachment_usesExtensionFallbackAndReturnsNullForAmbiguousOctetStream() {
        for (ext in listOf(".ttf", ".OTF", ".ttc", ".otc", ".woff", ".woff2")) {
            assertEquals(true, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("application/octet-stream", "NotoSans$ext"))
            assertEquals(true, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment(null, "NotoSans$ext"))
        }
        for (ext in listOf(".jpg", ".jpeg", ".png", ".webp", ".gif", ".pdf", ".txt", ".xml")) {
            assertEquals(false, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("application/octet-stream", "cover$ext"))
            assertEquals(false, OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment(null, "booklet$ext"))
        }
        // Ambiguous MIME + unknown/missing extension returns null so caller inspects font magic bytes.
        assertNull(OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment("application/octet-stream", "attachment_01.bin"))
        assertNull(OrbisZlibSubtitleMatroskaExtractor.classifyFontAttachment(null, null))
    }

    @Test
    fun looksLikeFontMagic_identifiesKnownFontSignaturesAndRejectsOthers() {
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic(byteArrayOf(0x00, 0x01, 0x00, 0x00)))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("OTTO".toByteArray()))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("ttcf".toByteArray()))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("true".toByteArray()))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("wOFF".toByteArray()))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("wOF2".toByteArray()))

        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic(byteArrayOf(0x00, 0x01, 0x00)))
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47))) // PNG
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte()))) // JPEG
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeFontMagic("%PDF".toByteArray()))
    }

    @Test
    fun looksLikeZlib_and_readEbmlVint_handleValidAndMalformedInputs() {
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib(byteArrayOf(0x78, 0x9C.toByte())))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib(byteArrayOf(0x78, 0x01)))
        assertTrue(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib(byteArrayOf(0x78, 0xDA.toByte())))
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib(byteArrayOf(0x78)))
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib("[Script Info]".toByteArray()))
        assertFalse(OrbisZlibSubtitleMatroskaExtractor.looksLikeZlib(byteArrayOf(0x88.toByte(), 0x00))) // CINFO=8 > 7

        assertEquals(3 to 1, OrbisZlibSubtitleMatroskaExtractor.readEbmlVint(byteArrayOf(0x83.toByte()), 0, 1))
        assertEquals(0x0123 to 2, OrbisZlibSubtitleMatroskaExtractor.readEbmlVint(byteArrayOf(0x41, 0x23), 0, 2))
        assertEquals(-1 to 0, OrbisZlibSubtitleMatroskaExtractor.readEbmlVint(byteArrayOf(0x00, 0x01), 0, 2))
        assertEquals(-1 to 0, OrbisZlibSubtitleMatroskaExtractor.readEbmlVint(byteArrayOf(0x41), 0, 1))
        assertEquals(-1 to 0, OrbisZlibSubtitleMatroskaExtractor.readEbmlVint(byteArrayOf(0x08, 0x01, 0x02, 0x03, 0x04), 0, 5)) // 5-byte VINT
    }

    @Test
    fun inflateZlib_enforcesMaxBytesBudgetAndRejectsOffsetLengthOverflow() {
        val payload = "Dialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,Hello Orbis!".toByteArray()
        val compressed = deflateZlib(payload)

        assertArrayEquals(payload, OrbisZlibSubtitleMatroskaExtractor.inflateZlib(compressed))

        // Zip-bomb / budget guard: payload expanding beyond maxBytes must return null.
        val bombPlain = ByteArray(100_000) { 'A'.code.toByte() }
        val bombCompressed = deflateZlib(bombPlain)
        assertNull(OrbisZlibSubtitleMatroskaExtractor.inflateZlib(bombCompressed, maxBytes = 8_192))

        // 32-bit offset + len overflow guard must not throw or wrap negative.
        assertNull(OrbisZlibSubtitleMatroskaExtractor.inflateZlib(compressed, offset = 1, len = Int.MAX_VALUE))
        assertNull(OrbisZlibSubtitleMatroskaExtractor.inflateZlib(compressed, offset = -1, len = 4))
        assertNull(OrbisZlibSubtitleMatroskaExtractor.inflateZlib(compressed, offset = 0, len = 0))
    }

    @Test
    fun decompressBlockPayload_roundTripsUnlacedXiphFixedAndEbmlLacing() {
        // 1. Unlaced (lacing = 0)
        val plain0 = "1,0,Default,,0,0,0,,Line zero".toByteArray()
        val comp0 = deflateZlib(plain0)
        val unlaced = ByteArrayOutputStream().apply {
            write(0x83) // track 3 (1-byte VINT)
            write(0x00); write(0x10) // timecode
            write(0x00) // flags: lacing=0
            write(comp0)
        }.toByteArray()
        val out0 = OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(unlaced, 1)
        assertNotNull(out0)
        assertEquals(4 + plain0.size, out0!!.size)
        assertArrayEquals(plain0, out0.copyOfRange(4, out0.size))

        // 2. Xiph lacing (lacing = 1 -> flags 0x02), with first inflated frame > 255 bytes
        val frameA = ByteArray(300) { ('A'.code + (it % 26)).toByte() }
        val frameB = "Second cue line".toByteArray()
        val compA = deflateZlib(frameA)
        val compB = deflateZlib(frameB)
        val xiph = ByteArrayOutputStream().apply {
            write(0x83); write(0x00); write(0x20); write(0x02) // flags: Xiph lacing
            write(1) // frameCount - 1 = 1 (2 frames)
            var rem = compA.size
            while (rem >= 0xFF) {
                write(0xFF)
                rem -= 0xFF
            }
            write(rem)
            write(compA)
            write(compB)
        }.toByteArray()
        val outXiph = OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(xiph, 1)
        assertNotNull(outXiph)
        // Re-encoded Xiph header: 4-byte block header + 1-byte count(1) + 2 bytes (0xFF, 45) for 300-byte frameA
        assertEquals(0x02, outXiph!![3].toInt() and 0xFF)
        assertEquals(1, outXiph[4].toInt() and 0xFF)
        assertEquals(0xFF, outXiph[5].toInt() and 0xFF)
        assertEquals(45, outXiph[6].toInt() and 0xFF)
        assertArrayEquals(frameA, outXiph.copyOfRange(7, 7 + frameA.size))
        assertArrayEquals(frameB, outXiph.copyOfRange(7 + frameA.size, outXiph.size))

        // 3. Fixed lacing (lacing = 2 -> flags 0x04)
        val fixedPlain = "EqualSized!".toByteArray()
        val compFixed = deflateZlib(fixedPlain)
        val fixed = ByteArrayOutputStream().apply {
            write(0x83); write(0x00); write(0x30); write(0x04) // flags: Fixed lacing
            write(1) // 2 frames
            write(compFixed)
            write(compFixed)
        }.toByteArray()
        val outFixed = OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(fixed, 1)
        assertNotNull(outFixed)
        assertEquals(0x02, outFixed!![3].toInt() and 0xFF) // Re-packed as Xiph
        assertEquals(1, outFixed[4].toInt() and 0xFF)
        assertEquals(fixedPlain.size, outFixed[5].toInt() and 0xFF)
        assertArrayEquals(fixedPlain, outFixed.copyOfRange(6, 6 + fixedPlain.size))
        assertArrayEquals(fixedPlain, outFixed.copyOfRange(6 + fixedPlain.size, outFixed.size))

        // 4. EBML lacing (lacing = 3 -> flags 0x06) with 3 frames (signed delta between frame 0 and frame 1)
        val ebml0 = "First frame payload with more varied text 1234567890".toByteArray()
        val ebml1 = "Short".toByteArray()
        val ebml2 = "Third frame".toByteArray()
        val c0 = deflateZlib(ebml0)
        val c1 = deflateZlib(ebml1)
        val c2 = deflateZlib(ebml2)
        val delta = c1.size - c0.size // negative delta exercises signed EBML bias
        val bias1 = 63 // (1 << (7*1 - 1)) - 1
        assertTrue(delta + bias1 in 0..126)
        val ebml = ByteArrayOutputStream().apply {
            write(0x83); write(0x00); write(0x40); write(0x06) // flags: EBML lacing
            write(2) // 3 frames
            write(encodeEbmlVint1Or2(c0.size))
            write(encodeEbmlVint1Or2(delta + bias1))
            write(c0)
            write(c1)
            write(c2)
        }.toByteArray()
        val outEbml = OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(ebml, 1)
        assertNotNull(outEbml)
        assertEquals(2, outEbml!![4].toInt() and 0xFF)
        assertEquals(ebml0.size, outEbml[5].toInt() and 0xFF)
        assertEquals(ebml1.size, outEbml[6].toInt() and 0xFF)
        val start = 7
        assertArrayEquals(ebml0, outEbml.copyOfRange(start, start + ebml0.size))
        assertArrayEquals(ebml1, outEbml.copyOfRange(start + ebml0.size, start + ebml0.size + ebml1.size))
        assertArrayEquals(ebml2, outEbml.copyOfRange(start + ebml0.size + ebml1.size, outEbml.size))

        // 5. EBML lacing (lacing = 3) with 1 frame (frameCount - 1 = 0 -> 0 coded size VINTs)
        val singleEbmlPlain = "Single EBML-laced zlib frame".toByteArray()
        val singleEbmlComp = deflateZlib(singleEbmlPlain)
        val singleEbmlBlock = ByteArrayOutputStream().apply {
            write(0x83); write(0x00); write(0x50); write(0x06) // flags: EBML lacing
            write(0) // 1 frame -> no coded size VINTs per Matroska spec
            write(singleEbmlComp)
        }.toByteArray()
        val outSingleEbml = OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(singleEbmlBlock, 1)
        assertNotNull(outSingleEbml)
        assertEquals(0x00, outSingleEbml!![3].toInt() and 0x06) // lacing bits cleared for 1 frame
        assertArrayEquals(singleEbmlPlain, outSingleEbml.copyOfRange(4, outSingleEbml.size))
    }

    @Test
    fun decompressBlockPayload_rejectsCumulativeBudgetOverflowAndMalformedLacing() {
        // 1. Cumulative inflated budget overflow across laced frames:
        //    3 frames each expanding to 1.5 MiB -> individually < 4 MiB, combined = 4.5 MiB > MAX_INFLATED_BLOCK_BYTES!
        val bigZeroFrame = ByteArray(1_536 * 1024)
        val compBig = deflateZlib(bigZeroFrame)
        val lacedBomb = ByteArrayOutputStream().apply {
            write(0x83); write(0x00); write(0x01); write(0x04) // Fixed lacing
            write(2) // 3 frames
            write(compBig)
            write(compBig)
            write(compBig)
        }.toByteArray()
        assertNull(OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(lacedBomb, 1))

        // 2. Xiph lacing overflow (0xFF chain exceeding raw.size) and truncated Xiph chain ending in 0xFF
        val xiphOverflow = byteArrayOf(0x83.toByte(), 0x00, 0x01, 0x02, 0x01, 0xFF.toByte(), 0xFF.toByte(), 0x01)
        assertNull(OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(xiphOverflow, 1))
        val xiphTruncated = byteArrayOf(0x83.toByte(), 0x00, 0x01, 0x02, 0x01, 0xFF.toByte())
        assertNull(OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(xiphTruncated, 1))

        // 3. Fixed lacing with non-divisible remaining length
        val fixedBad = byteArrayOf(0x83.toByte(), 0x00, 0x01, 0x04, 0x02, 0x78, 0x9C.toByte(), 0x01, 0x02) // 4 % 3 != 0
        assertNull(OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(fixedBad, 1))

        // 4. EBML lacing producing negative frame size (firstSize=10, delta=-20 -> cur=-10)
        val ebmlNegative = byteArrayOf(
            0x83.toByte(), 0x00, 0x01, 0x06,
            0x02, // 3 frames
            (0x80 or 10).toByte(), // firstSize = 10
            (0x80 or (63 - 20)).toByte(), // delta = -20 -> cur = -10 < 0
            0x00, 0x00, 0x00, 0x00,
        )
        assertNull(OrbisZlibSubtitleMatroskaExtractor.decompressBlockPayload(ebmlNegative, 1))
    }

    private fun writeEbmlElement(out: ByteArrayOutputStream, idBytes: ByteArray, body: ByteArray) {
        out.write(idBytes)
        val len = body.size
        when {
            len < 127 -> out.write(0x80 or len)
            len < 16383 -> {
                out.write(0x40 or (len ushr 8))
                out.write(len and 0xFF)
            }
            else -> error("Test EBML element too large: $len")
        }
        out.write(body)
    }

    private fun ebmlBytes(build: ByteArrayOutputStream.() -> Unit): ByteArray =
        ByteArrayOutputStream().apply(build).toByteArray()

    private class SimpleMemoryExtractorInput(private val data: ByteArray) : ExtractorInput {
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
    fun matroskaExtractor_endToEndEbmlAttachments_filtersLateMetadataCoversAndAttachesValidFont() {
        val fontBytes = byteArrayOf(0x00, 0x01, 0x00, 0x00) + "FAKE_TTF_FONT_PAYLOAD".toByteArray()
        val fakeJpegWithFontMagic = "OTTO_MISLEADING_MAGIC_BUT_JPEG".toByteArray()
        val pngCoverBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)

        val mkv = ebmlBytes {
            // EBML Header (0x1A45DFA3)
            writeEbmlElement(
                this,
                byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte()),
                ebmlBytes {
                    writeEbmlElement(this, byteArrayOf(0x42, 0x82.toByte()), "matroska".toByteArray())
                },
            )
            // Segment (0x18538067) with Info + Attachments exercising DefaultEbmlReader -> OrbisZlibSubtitleMatroskaExtractor
            writeEbmlElement(
                this,
                byteArrayOf(0x18, 0x53, 0x80.toByte(), 0x67),
                ebmlBytes {
                    // Info (0x1549A966): TimecodeScale = 1_000_000 (0x0F4240)
                    writeEbmlElement(
                        this,
                        byteArrayOf(0x15, 0x49, 0xA9.toByte(), 0x66),
                        ebmlBytes {
                            writeEbmlElement(this, byteArrayOf(0x2A, 0xD7.toByte(), 0xB1.toByte()), byteArrayOf(0x0F, 0x42, 0x40))
                        },
                    )
                    // Attachments (0x1941A469)
                    writeEbmlElement(
                        this,
                        byteArrayOf(0x19, 0x41, 0xA4.toByte(), 0x69),
                        ebmlBytes {
                            // AttachedFile #1: FileData arrives BEFORE FileName/FileMimeType (font magic + octet-stream -> ACCEPTED)
                            writeEbmlElement(
                                this,
                                byteArrayOf(0x61, 0xA7.toByte()),
                                ebmlBytes {
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x5C), fontBytes)
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x6E), "AnimeFont.ttf".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x60), "application/octet-stream".toByteArray())
                                },
                            )
                            // AttachedFile #2: FileData arrives BEFORE image/jpeg MIME (even with OTTO magic -> REJECTED at endMasterElement!)
                            writeEbmlElement(
                                this,
                                byteArrayOf(0x61, 0xA7.toByte()),
                                ebmlBytes {
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x5C), fakeJpegWithFontMagic)
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x60), "image/jpeg".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x6E), "cover.jpg".toByteArray())
                                },
                            )
                            // AttachedFile #3: Explicit image/png before FileData -> SKIPPED immediately
                            writeEbmlElement(
                                this,
                                byteArrayOf(0x61, 0xA7.toByte()),
                                ebmlBytes {
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x60), "image/png".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x6E), "poster.png".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x5C), pngCoverBytes)
                                },
                            )
                            // AttachedFile #4: Valid 2nd font exceeding maxTotalFontBytes budget -> SKIPPED cleanly
                            writeEbmlElement(
                                this,
                                byteArrayOf(0x61, 0xA7.toByte()),
                                ebmlBytes {
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x60), "font/ttf".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x6E), "SecondOverBudget.ttf".toByteArray())
                                    writeEbmlElement(this, byteArrayOf(0x46, 0x5C), fontBytes)
                                },
                            )
                        },
                    )
                },
            )
        }

        val extractor = OrbisZlibSubtitleMatroskaExtractor(
            parsers = SubtitleParser.Factory.UNSUPPORTED,
            maxTotalFontBytes = fontBytes.size + 8,
        )
        val emittedFormats = mutableListOf<Format>()
        val rawTrackOutput = object : TrackOutput {
            override fun format(format: Format) {
                emittedFormats.add(format)
            }

            override fun sampleData(
                input: DataReader,
                length: Int,
                allowEndOfInput: Boolean,
                sampleDataPart: Int,
            ): Int = 0

            override fun sampleData(data: ParsableByteArray, length: Int, sampleDataPart: Int) {}

            override fun sampleMetadata(
                timeUs: Long,
                flags: Int,
                size: Int,
                offset: Int,
                cryptoData: TrackOutput.CryptoData?,
            ) {}
        }
        extractor.init(
            object : ExtractorOutput {
                override fun track(id: Int, type: Int): TrackOutput = extractor.wrap(rawTrackOutput)
                override fun endTracks() {}
                override fun seekMap(seekMap: SeekMap) {}
            },
        )
        // Register an SSA track output before parsing Attachments so ID_ATTACHMENTS re-emits fonts onto it.
        // (Avoids MatroskaExtractor's default "eng" language code hitting unmocked Android TextUtils.isEmpty on JVM.)
        val wrappedSsa = extractor.wrap(rawTrackOutput)
        wrappedSsa.format(Format.Builder().setSampleMimeType(MimeTypes.TEXT_SSA).build())

        val input = SimpleMemoryExtractorInput(mkv)
        val posHolder = PositionHolder()
        val readResult = extractor.read(input, posHolder)
        assertEquals(Extractor.RESULT_END_OF_INPUT, readResult)
        assertEquals("Entire EBML attachment stream must be parsed to EOF", mkv.size.toLong(), input.position)
        extractor.clearAttachmentBuffers()
        extractor.release()

        // Format must be emitted twice (initial + re-emitted on endMasterElement(ID_ATTACHMENTS))
        // with ONLY the first valid font attached (fake JPEG, PNG cover, and over-budget font all rejected).
        assertEquals(2, emittedFormats.size)
        val finalFormat = emittedFormats.last()
        assertEquals(MimeTypes.TEXT_SSA, finalFormat.sampleMimeType)
        val metadata = finalFormat.metadata
        assertNotNull("Expected font BinaryFrame metadata", metadata)
        val fontFrames = (0 until metadata!!.length())
            .map { metadata.get(it) }
            .filterIsInstance<BinaryFrame>()
            .filter { it.id == "nextlib/matroska-font" }
        assertEquals("Exactly 1 valid font must be attached; fake JPEG and PNG must be rejected", 1, fontFrames.size)
        assertArrayEquals(fontBytes, fontFrames[0].data)
    }
}
