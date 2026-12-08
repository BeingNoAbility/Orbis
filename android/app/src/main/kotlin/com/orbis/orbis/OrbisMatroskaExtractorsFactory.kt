package com.orbis.orbis

import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.Metadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.ForwardingTrackOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.metadata.id3.BinaryFrame
import androidx.media3.extractor.mkv.EbmlProcessor
import androidx.media3.extractor.mkv.MatroskaExtractor
import androidx.media3.extractor.text.DefaultSubtitleParserFactory
import androidx.media3.extractor.text.SubtitleParser
import androidx.media3.extractor.text.SubtitleTranscodingExtractorOutput
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.util.zip.Inflater

/**
 * Custom [ExtractorsFactory] extending AndroidX Media3's [MatroskaExtractor] with two
 * critical capabilities for real-world anime & Blu-ray MKV libraries:
 *
 * 1. **Matroska zlib decompression (`ContentCompAlgo = 0`)**:
 *    `mkvmerge` (used by LoliHouse, VCB-Studio, ANi, Nekomoe, etc.) compresses embedded
 *    `S_TEXT/UTF8` (SRT), `S_TEXT/ASS` (ASS), `S_HDMV/PGS`, and `S_VOBSUB` blocks with
 *    zlib by default, often omitting `ContentCompAlgo` because `0` is the Matroska spec
 *    default. Stock Media3 `MatroskaExtractor` only supports `ContentCompAlgo = 3`
 *    (header stripping), causing omitted-default zlib tracks to render raw `0x78 0x9C`
 *    garbage (`x'`) and explicit `ContentCompAlgo = 0` tracks to throw `ParserException`.
 *    [OrbisZlibSubtitleMatroskaExtractor] transparently inflates zlib-compressed blocks
 *    (and `CodecPrivate`) inside `binaryElement` BEFORE `MatroskaExtractor` truncates on
 *    NUL bytes or parses cues, with a zero-copy fast path for all uncompressed video/audio.
 *
 * 2. **MKV embedded font extraction (`nextlib/matroska-font`)**:
 *    Extracts `Attachments -> AttachedFile -> FileData` font blobs and attaches them as
 *    `BinaryFrame("nextlib/matroska-font", bytes)` on every `text/x-ssa` track so NextLib's
 *    `FfmpegTextRenderer` (`libass 0.17.5`) renders anime fansub fonts accurately.
 */
@OptIn(UnstableApi::class)
internal class OrbisMatroskaExtractorsFactory(
    private val delegate: DefaultExtractorsFactory = DefaultExtractorsFactory(),
    private val matroskaFlags: Int = 0,
) : ExtractorsFactory {

    private var parsers: SubtitleParser.Factory = DefaultSubtitleParserFactory()
    private var transcode: Boolean = true

    override fun setSubtitleParserFactory(
        subtitleParserFactory: SubtitleParser.Factory,
    ): ExtractorsFactory {
        delegate.setSubtitleParserFactory(subtitleParserFactory)
        parsers = subtitleParserFactory
        return this
    }

    override fun experimentalSetTextTrackTranscodingEnabled(
        textTrackTranscodingEnabled: Boolean,
    ): ExtractorsFactory {
        delegate.experimentalSetTextTrackTranscodingEnabled(textTrackTranscodingEnabled)
        transcode = textTrackTranscodingEnabled
        return this
    }

    override fun createExtractors(): Array<Extractor> =
        wrapAll(delegate.createExtractors())

    override fun createExtractors(
        uri: Uri,
        responseHeaders: MutableMap<String, MutableList<String>>,
    ): Array<Extractor> =
        wrapAll(delegate.createExtractors(uri, responseHeaders))

    private fun wrapAll(extractors: Array<Extractor>): Array<Extractor> =
        Array(extractors.size) { idx ->
            val extractor = extractors[idx]
            if (extractor is MatroskaExtractor) {
                val matroska = OrbisZlibSubtitleMatroskaExtractor(parsers, matroskaFlags)
                object : Extractor by matroska {
                    override fun init(output: ExtractorOutput) {
                        val target: ExtractorOutput = if (transcode) {
                            SubtitleTranscodingExtractorOutput(output, parsers)
                        } else {
                            output
                        }
                        matroska.init(
                            object : ExtractorOutput {
                                override fun track(id: Int, type: Int): TrackOutput =
                                    matroska.wrap(target.track(id, type))

                                override fun endTracks() = target.endTracks()

                                override fun seekMap(seekMap: SeekMap) = target.seekMap(seekMap)
                            },
                        )
                    }

                    override fun read(input: ExtractorInput, seekPosition: PositionHolder): Int =
                        matroska.read(input, seekPosition)
                }
            } else {
                extractor
            }
        }
}

@OptIn(UnstableApi::class)
internal class OrbisZlibSubtitleMatroskaExtractor(
    parsers: SubtitleParser.Factory,
    flags: Int = 0,
) : MatroskaExtractor(parsers, flags or FLAG_EMIT_RAW_SUBTITLE_DATA) {

    // Embedded MKV font attachment state (matches NextLib's MATROSKA_FONT_ID contract).
    private val fonts = LinkedHashMap<Long, ByteArray>()
    private val ssaOutputs = mutableListOf<Pair<TrackOutput, Format>>()
    private var attachmentPosition: Long = -1L
    private var currentAttachment: ByteArray? = null
    private var totalFontBytes: Int = 0

    // Per-track ContentCompression (zlib) tracking state.
    private var currentTrackNumber: Int = -1
    private var currentCodecId: String? = null
    private var contentEncodingScope: Long = 1L
    private var inContentCompression: Boolean = false
    private var contentCompAlgo: Long = 0L
    private var pendingZlibComp: Boolean = false
    private var currentTrackZlibFrames: Boolean = false
    private var currentTrackZlibPrivate: Boolean = false
    private val zlibFrameTracks = HashSet<Int>()

    // Reusable 8-byte peek buffer for zero-allocation track-number inspection on video/audio.
    private val peekHeader = ByteArray(8)

    fun wrap(output: TrackOutput): TrackOutput =
        object : ForwardingTrackOutput(output) {
            override fun format(format: Format) {
                if (format.sampleMimeType == MimeTypes.TEXT_SSA) {
                    ssaOutputs.removeAll { it.first === output }
                    ssaOutputs.add(output to format)
                    output.format(attachFonts(format))
                } else {
                    output.format(format)
                }
            }
        }

    private fun attachFonts(format: Format): Format {
        if (fonts.isEmpty()) return format
        val entries: Array<Metadata.Entry> = fonts.values
            .map { BinaryFrame(NEXTLIB_MATROSKA_FONT_ID, it) }
            .toTypedArray()
        val existing = format.metadata ?: Metadata()
        return format.buildUpon()
            .setMetadata(existing.copyWithAppendedEntries(*entries))
            .build()
    }

    override fun getElementType(id: Int): Int = when (id) {
        ID_ATTACHMENTS, ID_ATTACHED_FILE -> EbmlProcessor.ELEMENT_TYPE_MASTER
        ID_FILE_DATA -> EbmlProcessor.ELEMENT_TYPE_BINARY
        else -> super.getElementType(id)
    }

    override fun isLevel1Element(id: Int): Boolean =
        id == ID_ATTACHMENTS || super.isLevel1Element(id)

    override fun startMasterElement(id: Int, contentPosition: Long, contentSize: Long) {
        super.startMasterElement(id, contentPosition, contentSize)
        when (id) {
            ID_TRACK_ENTRY -> {
                currentTrackNumber = -1
                currentCodecId = null
                currentTrackZlibFrames = false
                currentTrackZlibPrivate = false
                pendingZlibComp = false
                inContentCompression = false
                contentEncodingScope = 1L
                contentCompAlgo = 0L
            }
            ID_CONTENT_ENCODING -> {
                contentEncodingScope = 1L
                pendingZlibComp = false
            }
            ID_CONTENT_COMPRESSION -> {
                // Per Matroska spec, omitted ContentCompAlgo defaults to 0 (zlib).
                inContentCompression = true
                contentCompAlgo = 0L
            }
            ID_ATTACHED_FILE -> {
                attachmentPosition = contentPosition
                currentAttachment = null
            }
        }
    }

    override fun integerElement(id: Int, value: Long) {
        when (id) {
            ID_TRACK_NUMBER -> {
                currentTrackNumber = value.toInt()
                super.integerElement(id, value)
            }
            ID_CONTENT_ENCODING_SCOPE -> {
                contentEncodingScope = value
                // Stock MatroskaExtractor throws on scope != 1; accept scope 1..3 (frames/private).
                if (value == 1L) {
                    super.integerElement(id, value)
                } else if (value != 2L && value != 3L) {
                    super.integerElement(id, value)
                }
            }
            ID_CONTENT_COMP_ALGO -> {
                contentCompAlgo = value
                // Swallow explicit ContentCompAlgo=0 (zlib) so stock MatroskaExtractor doesn't throw.
                if (value != 0L) {
                    super.integerElement(id, value)
                }
            }
            else -> super.integerElement(id, value)
        }
    }

    override fun stringElement(id: Int, value: String) {
        if (id == ID_CODEC_ID) {
            currentCodecId = value
            if (value == "D_WEBVTT/SUBTITLES" || value == "D_WEBVTT/CAPTIONS") {
                super.stringElement(id, "S_TEXT/WEBVTT")
                return
            }
        }
        super.stringElement(id, value)
    }

    override fun binaryElement(id: Int, contentSize: Int, input: ExtractorInput) {
        when (id) {
            ID_FILE_DATA -> {
                if (
                    contentSize in 1..MAX_FONT_BYTES &&
                    !fonts.containsKey(attachmentPosition) &&
                    totalFontBytes + contentSize <= MAX_TOTAL_FONT_BYTES
                ) {
                    val data = ByteArray(contentSize)
                    input.readFully(data, 0, contentSize)
                    currentAttachment = data
                } else {
                    input.skipFully(contentSize)
                }
                return
            }

            ID_CODEC_PRIVATE -> {
                val isTextHeaderSubtitle =
                    currentCodecId == "S_TEXT/ASS" ||
                        currentCodecId == "S_TEXT/SSA" ||
                        currentCodecId == "S_VOBSUB"
                if (contentSize in 2..MAX_INFLATED_BLOCK_BYTES && (currentTrackZlibPrivate || isTextHeaderSubtitle)) {
                    val raw = ByteArray(contentSize)
                    val basePos = input.position
                    input.readFully(raw, 0, contentSize)
                    val effective = if (currentTrackZlibPrivate || looksLikeZlib(raw)) {
                        inflateZlib(raw) ?: raw
                    } else {
                        raw
                    }
                    super.binaryElement(
                        id,
                        effective.size,
                        ByteArrayExtractorInput(effective, basePos, input.length),
                    )
                    return
                }
                super.binaryElement(id, contentSize, input)
                return
            }

            ID_BLOCK, ID_SIMPLE_BLOCK -> {
                if (zlibFrameTracks.isEmpty() || contentSize < 5) {
                    super.binaryElement(id, contentSize, input)
                    return
                }
                val peekLen = minOf(contentSize, peekHeader.size)
                input.peekFully(peekHeader, 0, peekLen)
                input.resetPeekPosition()
                val (trackNum, vintLen) = readEbmlVint(peekHeader, 0, peekLen)
                if (vintLen <= 0 || !zlibFrameTracks.contains(trackNum)) {
                    // Uncompressed video/audio track — zero-copy pass straight to MatroskaExtractor.
                    super.binaryElement(id, contentSize, input)
                    return
                }
                val basePos = input.position
                val rawBlock = ByteArray(contentSize)
                input.readFully(rawBlock, 0, contentSize)
                val decompressed = decompressBlockPayload(rawBlock, vintLen) ?: rawBlock
                super.binaryElement(
                    id,
                    decompressed.size,
                    ByteArrayExtractorInput(decompressed, basePos, input.length),
                )
                return
            }

            else -> super.binaryElement(id, contentSize, input)
        }
    }

    override fun endMasterElement(id: Int) {
        when (id) {
            ID_CONTENT_COMPRESSION -> {
                if (inContentCompression && contentCompAlgo == 0L) {
                    pendingZlibComp = true
                }
                inContentCompression = false
            }
            ID_CONTENT_ENCODING -> {
                if (pendingZlibComp) {
                    if ((contentEncodingScope and 1L) != 0L) {
                        currentTrackZlibFrames = true
                    }
                    if ((contentEncodingScope and 2L) != 0L) {
                        currentTrackZlibPrivate = true
                    }
                    pendingZlibComp = false
                }
            }
            ID_TRACK_ENTRY -> {
                if (currentTrackNumber >= 0 && currentTrackZlibFrames) {
                    zlibFrameTracks.add(currentTrackNumber)
                }
            }
        }

        super.endMasterElement(id)

        when (id) {
            ID_ATTACHED_FILE -> {
                currentAttachment?.let { data ->
                    fonts[attachmentPosition] = data
                    totalFontBytes += data.size
                }
                currentAttachment = null
            }
            ID_ATTACHMENTS -> {
                if (fonts.isNotEmpty()) {
                    for ((trackOutput, format) in ssaOutputs) {
                        trackOutput.format(attachFonts(format))
                    }
                }
            }
        }
    }

    override fun seek(position: Long, timeUs: Long) {
        super.seek(position, timeUs)
        currentAttachment = null
    }

    companion object {
        private const val NEXTLIB_MATROSKA_FONT_ID = "nextlib/matroska-font"

        private const val ID_BLOCK = 0xA1
        private const val ID_SIMPLE_BLOCK = 0xA3
        private const val ID_TRACK_ENTRY = 0xAE
        private const val ID_CODEC_ID = 0x86
        private const val ID_TRACK_NUMBER = 0xD7
        private const val ID_CODEC_PRIVATE = 0x63A2
        private const val ID_CONTENT_ENCODING = 0x6240
        private const val ID_CONTENT_ENCODING_SCOPE = 0x5032
        private const val ID_CONTENT_COMPRESSION = 0x5034
        private const val ID_CONTENT_COMP_ALGO = 0x4254

        private const val ID_ATTACHMENTS = 0x1941A469
        private const val ID_ATTACHED_FILE = 0x61A7
        private const val ID_FILE_DATA = 0x465C

        private const val MAX_FONT_BYTES = 32 * 1024 * 1024
        private const val MAX_TOTAL_FONT_BYTES = 128 * 1024 * 1024
        private const val MAX_INFLATED_BLOCK_BYTES = 4 * 1024 * 1024

        private fun looksLikeZlib(bytes: ByteArray): Boolean {
            if (bytes.size < 2) return false
            val cmf = bytes[0].toInt() and 0xFF
            val flg = bytes[1].toInt() and 0xFF
            // Deflate (CM=8), window <= 32K (CINFO<=7), FCHECK divisible by 31.
            return (cmf and 0x0F) == 8 && (cmf ushr 4) <= 7 && (((cmf shl 8) or flg) % 31) == 0
        }

        private fun readEbmlVint(buf: ByteArray, offset: Int, limit: Int): Pair<Int, Int> {
            if (offset >= limit) return -1 to 0
            val first = buf[offset].toInt() and 0xFF
            if (first == 0) return -1 to 0
            var mask = 0x80
            var length = 1
            while (length <= 4 && (first and mask) == 0) {
                mask = mask ushr 1
                length += 1
            }
            if (length > 4 || offset + length > limit) return -1 to 0
            var value = first and (mask - 1)
            for (i in 1 until length) {
                value = (value shl 8) or (buf[offset + i].toInt() and 0xFF)
            }
            return value to length
        }

        private fun inflateZlib(src: ByteArray, offset: Int = 0, len: Int = src.size - offset): ByteArray? {
            if (len <= 0 || offset < 0 || offset + len > src.size) return null
            val inflater = Inflater()
            try {
                inflater.setInput(src, offset, len)
                val out = ByteArrayOutputStream(minOf(len * 4, 4096))
                val tmp = ByteArray(2048)
                var total = 0
                while (!inflater.finished()) {
                    val n = inflater.inflate(tmp)
                    if (n > 0) {
                        total += n
                        if (total > MAX_INFLATED_BLOCK_BYTES) return null
                        out.write(tmp, 0, n)
                    } else {
                        if (inflater.needsInput() || inflater.needsDictionary()) break
                        return null
                    }
                }
                return if (total > 0 || inflater.finished()) out.toByteArray() else null
            } catch (_: Throwable) {
                return null
            } finally {
                inflater.end()
            }
        }

        /**
         * Decompresses a Matroska `Block` / `SimpleBlock` whose payload frames are zlib-compressed.
         * Supports unlaced blocks (`lacing == 0`) as well as Xiph/Fixed/EBML laced blocks.
         */
        private fun decompressBlockPayload(raw: ByteArray, trackVintLen: Int): ByteArray? {
            val headerLen = trackVintLen + 3 // TrackNumber VINT + 2-byte timecode + 1-byte flags
            if (raw.size <= headerLen) return null
            val flags = raw[trackVintLen + 2].toInt() and 0xFF
            val lacing = (flags ushr 1) and 0x03

            if (lacing == 0) {
                val inflated = inflateZlib(raw, headerLen, raw.size - headerLen) ?: return null
                val out = ByteArray(headerLen + inflated.size)
                System.arraycopy(raw, 0, out, 0, headerLen)
                System.arraycopy(inflated, 0, out, headerLen, inflated.size)
                return out
            }

            // Laced block: extract compressed frame sizes, inflate each frame, and re-pack as Xiph lacing.
            if (raw.size <= headerLen + 1) return null
            val frameCount = (raw[headerLen].toInt() and 0xFF) + 1
            var cursor = headerLen + 1
            val compSizes = IntArray(frameCount)
            when (lacing) {
                1 -> {
                    // Xiph lacing
                    var sum = 0
                    for (i in 0 until frameCount - 1) {
                        var sz = 0
                        while (cursor < raw.size) {
                            val b = raw[cursor++].toInt() and 0xFF
                            sz += b
                            if (b != 0xFF) break
                        }
                        compSizes[i] = sz
                        sum += sz
                    }
                    val last = raw.size - cursor - sum
                    if (last < 0) return null
                    compSizes[frameCount - 1] = last
                }
                2 -> {
                    // Fixed-size lacing
                    val remaining = raw.size - cursor
                    if (remaining < 0 || remaining % frameCount != 0) return null
                    val each = remaining / frameCount
                    compSizes.fill(each)
                }
                3 -> {
                    // EBML lacing
                    val (firstSize, firstLen) = readEbmlVint(raw, cursor, raw.size)
                    if (firstLen <= 0) return null
                    cursor += firstLen
                    compSizes[0] = firstSize
                    var prev = firstSize
                    var sum = firstSize
                    for (i in 1 until frameCount - 1) {
                        val (deltaRaw, deltaLen) = readEbmlVint(raw, cursor, raw.size)
                        if (deltaLen <= 0) return null
                        cursor += deltaLen
                        val bias = (1 shl (7 * deltaLen - 1)) - 1
                        val cur = prev + (deltaRaw - bias)
                        if (cur < 0) return null
                        compSizes[i] = cur
                        prev = cur
                        sum += cur
                    }
                    val last = raw.size - cursor - sum
                    if (last < 0) return null
                    compSizes[frameCount - 1] = last
                }
            }

            val frames = ArrayList<ByteArray>(frameCount)
            for (sz in compSizes) {
                if (cursor + sz > raw.size) return null
                val inflated = inflateZlib(raw, cursor, sz) ?: return null
                frames.add(inflated)
                cursor += sz
            }

            val bos = ByteArrayOutputStream(raw.size * 3)
            bos.write(raw, 0, trackVintLen + 2)
            if (frames.size == 1) {
                bos.write(flags and 0xF9) // Clear lacing bits
                bos.write(frames[0])
            } else {
                // Re-encode with Xiph lacing (lacing bits = 01 -> 0x02).
                bos.write((flags and 0xF9) or 0x02)
                bos.write(frames.size - 1)
                for (i in 0 until frames.size - 1) {
                    var rem = frames[i].size
                    while (rem >= 0xFF) {
                        bos.write(0xFF)
                        rem -= 0xFF
                    }
                    bos.write(rem)
                }
                for (f in frames) {
                    bos.write(f)
                }
            }
            return bos.toByteArray()
        }
    }
}

/**
 * Lightweight in-memory [ExtractorInput] wrapping a decompressed Matroska block or `CodecPrivate`.
 */
@OptIn(UnstableApi::class)
private class ByteArrayExtractorInput(
    private val data: ByteArray,
    private val basePosition: Long,
    private val totalLength: Long,
) : ExtractorInput {

    private var pos: Int = 0
    private var peekPos: Int = 0

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val available = data.size - pos
        if (available <= 0) return C.RESULT_END_OF_INPUT
        val count = minOf(available, length)
        System.arraycopy(data, pos, buffer, offset, count)
        pos += count
        peekPos = pos
        return count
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
        val available = data.size - pos
        if (available <= 0) return C.RESULT_END_OF_INPUT
        val count = minOf(available, length)
        pos += count
        peekPos = pos
        return count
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
        val available = data.size - peekPos
        if (available <= 0) return C.RESULT_END_OF_INPUT
        val count = minOf(available, length)
        System.arraycopy(data, peekPos, target, offset, count)
        peekPos += count
        return count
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

    override fun getPeekPosition(): Long = basePosition + peekPos

    override fun getPosition(): Long = basePosition + pos

    override fun getLength(): Long = totalLength

    override fun <E : Throwable> setRetryPosition(position: Long, e: E) {
        throw e
    }
}
