package com.orbis.orbis.media3

import android.app.ActivityManager
import android.content.Context
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import com.orbis.orbis.BuildConfig
import com.orbis.orbis.OrbisMatroskaExtractorsFactory
import com.orbis.orbis.OrbisSupSubtitleSourceFactory
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegLibrary
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegMediaSourceFactory
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegVideoRenderer
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.NextRenderersFactory
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.withFfmpegSubtitles

/**
 * Factory helpers for Media3 HTTP data sources, Matroska/SUP/libass media sources,
 * FFmpeg demuxer fallback (preserving external subtitles), HDR->SDR tone-mapping
 * renderers, software codec selection, and Dalvik-safe load control.
 */
@OptIn(UnstableApi::class)
internal object Media3RenderersAndSources {

    fun buildUserAgent(): String {
        val version = BuildConfig.VERSION_NAME.trim().ifEmpty { "unknown" }
        return "Orbis-Media3/$version"
    }

    fun memoryClassMb(context: Context, fallbackMb: Int): Int {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return am?.memoryClass ?: fallbackMb
    }

    fun createHttpDataSourceFactory(
        userAgent: String,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): DefaultHttpDataSource.Factory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(connectTimeoutMs)
        .setReadTimeoutMs(readTimeoutMs)
        .setUserAgent(userAgent)

    fun createMediaSourceFactory(
        context: Context,
        httpFactory: DefaultHttpDataSource.Factory,
        supProbeHttpFactory: DefaultHttpDataSource.Factory,
    ): OrbisSupSubtitleSourceFactory {
        val maxFontBudgetBytes = Media3PlaybackStateMachine.computeMaxFontBudgetBytes(
            memoryClassMb(context, fallbackMb = 256),
        )
        val baseMediaSourceFactory = DefaultMediaSourceFactory(
            context,
            OrbisMatroskaExtractorsFactory(maxTotalFontBytes = maxFontBudgetBytes),
        )
            .setDataSourceFactory(httpFactory)
            .withFfmpegSubtitles(httpFactory)
        return OrbisSupSubtitleSourceFactory(
            delegate = baseMediaSourceFactory,
            dataSourceFactory = httpFactory,
            probeDataSourceFactory = supProbeHttpFactory,
        )
    }

    /**
     * Builds an FFmpeg progressive media source while preserving any attached
     * external sidecar subtitles: text/ASS sidecars flow through NextLib's
     * [FfmpegMediaSourceFactory] (`AssFileExtractor` / `SubtitleExtractor`),
     * while `.sup` PGS sidecars are merged via [OrbisSupSubtitleSourceFactory].
     */
    fun createFfmpegFallbackMediaSource(
        mediaItem: MediaItem,
        httpFactory: DefaultHttpDataSource.Factory,
        supSubtitleSourceFactory: OrbisSupSubtitleSourceFactory,
    ): MediaSource {
        val subs = mediaItem.localConfiguration?.subtitleConfigurations.orEmpty()
        val pgsSubs = subs.filter { it.mimeType == MimeTypes.APPLICATION_PGS }
        val nonPgsSubs = subs.filter { it.mimeType != MimeTypes.APPLICATION_PGS }
        val baseItem = if (pgsSubs.isEmpty()) {
            mediaItem
        } else {
            mediaItem.buildUpon()
                .setSubtitleConfigurations(nonPgsSubs)
                .build()
        }
        val ffSource = FfmpegMediaSourceFactory(httpFactory).createMediaSource(baseItem)
        if (pgsSubs.isEmpty()) {
            return ffSource
        }

        val sources = ArrayList<MediaSource>(1 + pgsSubs.size)
        sources.add(ffSource)
        for (subCfg in pgsSubs) {
            sources.add(supSubtitleSourceFactory.createSupMediaSource(subCfg))
        }
        return MergingMediaSource(*sources.toTypedArray())
    }

    fun createRenderersFactory(
        context: Context,
        hardwareDecode: Boolean,
        requestCodecSdrToneMap: Boolean,
    ): DefaultRenderersFactory {
        val renderersFactory = if (requestCodecSdrToneMap) {
            createToneMappingRenderersFactory(context)
        } else {
            NextRenderersFactory(context)
        }
            .setEnableDecoderFallback(true)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)

        if (!hardwareDecode) {
            renderersFactory.setMediaCodecSelector { mimeType, requiresSecure, requiresTunneling ->
                val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
                    mimeType,
                    requiresSecure,
                    requiresTunneling,
                )
                val sw = all.filter { it.softwareOnly }
                sw.ifEmpty { all }
            }
        }
        return renderersFactory
    }

    private fun createToneMappingRenderersFactory(factoryContext: Context): NextRenderersFactory {
        return object : NextRenderersFactory(factoryContext) {
            override fun buildVideoRenderers(
                context: Context,
                extensionRendererMode: Int,
                mediaCodecSelector: MediaCodecSelector,
                enableDecoderFallback: Boolean,
                eventHandler: Handler,
                eventListener: VideoRendererEventListener,
                allowedVideoJoiningTimeMs: Long,
                out: ArrayList<Renderer>,
            ) {
                val videoRenderer = object : MediaCodecVideoRenderer(
                    Builder(context)
                        .setCodecAdapterFactory(codecAdapterFactory)
                        .setMediaCodecSelector(mediaCodecSelector)
                        .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
                        .setEnableDecoderFallback(enableDecoderFallback)
                        .setEventHandler(eventHandler)
                        .setEventListener(eventListener)
                        .setMaxDroppedFramesToNotify(MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY),
                ) {
                    override fun getMediaFormat(
                        format: Format,
                        codecMimeType: String,
                        codecMaxValues: CodecMaxValues,
                        codecOperatingRate: Float,
                        deviceNeedsNoPostProcessWorkaround: Boolean,
                        tunnelingAudioSessionId: Int,
                    ): MediaFormat {
                        val mf = super.getMediaFormat(
                            format,
                            codecMimeType,
                            codecMaxValues,
                            codecOperatingRate,
                            deviceNeedsNoPostProcessWorkaround,
                            tunnelingAudioSessionId,
                        )
                        if (
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            ColorInfo.isTransferHdr(format.colorInfo)
                        ) {
                            mf.setInteger(
                                MediaFormat.KEY_COLOR_TRANSFER_REQUEST,
                                MediaFormat.COLOR_TRANSFER_SDR_VIDEO,
                            )
                        }
                        return mf
                    }
                }
                out.add(videoRenderer)
                if (
                    extensionRendererMode != EXTENSION_RENDERER_MODE_OFF &&
                    FfmpegLibrary.isAvailable()
                ) {
                    out.add(
                        FfmpegVideoRenderer(
                            allowedVideoJoiningTimeMs,
                            eventHandler,
                            eventListener,
                            MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY,
                        ),
                    )
                }
            }
        }
    }

    fun createLoadControl(context: Context, requestedBufferMb: Int): DefaultLoadControl {
        val safeBufferMb = Media3PlaybackStateMachine.computeSafeBufferMb(
            requestedBufferMb = requestedBufferMb,
            memoryClassMb = memoryClassMb(context, fallbackMb = 128),
        )
        return DefaultLoadControl.Builder()
            .setBufferDurationsMs(8_000, 25_000, 1_500, 3_000)
            .setTargetBufferBytes(safeBufferMb * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(false)
            .build()
    }

    fun createAudioAttributes(): AudioAttributes = AudioAttributes.Builder()
        .setUsage(C.USAGE_MEDIA)
        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
        .build()
}
