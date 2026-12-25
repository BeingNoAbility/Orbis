package com.orbis.orbis.media3

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.annotation.OptIn
import androidx.core.net.toUri
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.RgbAdjustment
import androidx.media3.exoplayer.ExoPlayer
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegLibrary
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.setSubtitleViewportSize
import io.github.anilbeesetti.nextlib.media3ext.renderer.subtitleDelayMilliseconds
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.view.TextureRegistry
import java.lang.ref.WeakReference

/**
 * Production AndroidX Media3 (ExoPlayer) bridge exposing `com.orbis.orbis/media3_player`,
 * `com.orbis.orbis/media3_events`, and the native HDR `SurfaceView` PlatformView.
 */
@OptIn(UnstableApi::class)
class Media3PlayerController(
    private val context: Context,
    textureRegistry: TextureRegistry,
    messenger: BinaryMessenger,
    activity: Activity? = null,
    private val surfaceViewSupported: Boolean = false,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val methodChannel = MethodChannel(messenger, Media3ChannelContract.METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, Media3ChannelContract.EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateMachine = Media3PlaybackStateMachine()
    private val surfaceHost = Media3SurfaceHost(
        activityRef = WeakReference(activity),
        textureRegistry = textureRegistry,
        mainHandler = mainHandler,
        surfaceViewSupported = surfaceViewSupported,
        onViewportChanged = ::updateSubtitleViewport,
        currentPlayerProvider = { exoPlayer },
    )

    private var eventSink: EventChannel.EventSink? = null
    private var exoPlayer: ExoPlayer? = null
    private var currentUrl: String? = null
    private val currentExternalSubs: MutableList<MediaItem.SubtitleConfiguration> = mutableListOf()
    private val externalSubsById: LinkedHashMap<String, String> = LinkedHashMap()
    private var externalSubCounter: Int = 0
    private var pendingExternalSubId: String? = null
    private var pendingExternalSubLabel: String? = null
    private var hardwareDecode: Boolean = true
    private var hdrToneMappingMode: String = "auto"
    private var bufferMb: Int = 64
    private var playbackRate: Float = 1.0f
    private var playbackVolume: Float = 1.0f
    private var subtitleDelayMs: Long = 0L
    private var subtitleViewportW: Int = 0
    private var subtitleViewportH: Int = 0
    private var retriedWithFfmpegDemuxer: Boolean = false
    private var lastTracks: Tracks = Tracks.EMPTY
    private var tickerRunning: Boolean = false
    private var sessionGeneration: Long = 0L
    private var pendingFfmpegFallbackRunnable: Runnable? = null

    private val positionTicker = object : Runnable {
        override fun run() {
            val player = exoPlayer ?: run {
                tickerRunning = false
                return
            }
            emitPositionSnapshot(player)
            stateMachine.evaluateFirstFrameWatchdog(
                isReadyAndPlaying = player.playbackState == Player.STATE_READY && player.isPlaying,
                nowWallMs = SystemClock.elapsedRealtime(),
                currentPosMs = player.currentPosition,
            )?.let(::emitEvent)
            if (tickerRunning && player.isPlaying) {
                mainHandler.postDelayed(this, 250L)
            } else {
                tickerRunning = false
            }
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    fun createSurfaceViewFactory(): PlatformViewFactory {
        return object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
            override fun create(ctx: Context, viewId: Int, args: Any?): PlatformView {
                return Media3SurfacePlatformView(ctx, surfaceHost, ::updateSubtitleViewport)
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> handleOpenCall(call, result)
            "play" -> {
                exoPlayer?.let { p ->
                    if (p.playbackState == Player.STATE_ENDED) {
                        p.seekTo(0L)
                    }
                    p.play()
                    surfaceHost.updateKeepScreenOn(true)
                }
                result.success(null)
            }
            "pause" -> {
                exoPlayer?.pause()
                surfaceHost.updateKeepScreenOn(false)
                result.success(null)
            }
            "seek" -> {
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                stateMachine.onSeekRequested(positionMs)
                exoPlayer?.let { p ->
                    p.seekTo(positionMs)
                    emitPositionSnapshot(p, force = true)
                }
                result.success(null)
            }
            "setRate" -> {
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1.0f).coerceIn(0.25f, 4.0f)
                playbackRate = rate
                exoPlayer?.playbackParameters = PlaybackParameters(rate)
                result.success(null)
            }
            "setVolume" -> {
                val vol = (call.argument<Number>("volume")?.toFloat() ?: 1.0f).coerceIn(0.0f, 1.0f)
                playbackVolume = vol
                exoPlayer?.volume = vol
                result.success(null)
            }
            "setFitMode" -> {
                surfaceHost.updateFitMode(call.argument<String>("mode") ?: "contain")
                result.success(null)
            }
            "setHardwareDecode" -> handleSetHardwareDecodeCall(call, result)
            "setAudioTrack" -> {
                selectTrack(C.TRACK_TYPE_AUDIO, call.argument<String>("trackId"))
                result.success(null)
            }
            "setSubtitleTrack" -> {
                selectTrack(C.TRACK_TYPE_TEXT, call.argument<String>("trackId"))
                result.success(null)
            }
            "loadExternalSubtitle" -> {
                val uriStr = call.argument<String>("uri").orEmpty()
                if (uriStr.isNotBlank()) {
                    loadExternalSubtitle(
                        uriStr = uriStr,
                        title = call.argument<String>("title"),
                        language = call.argument<String>("language"),
                    )
                }
                result.success(null)
            }
            "setSubtitleDelay" -> {
                val delayMs = call.argument<Number>("delayMs")?.toLong() ?: 0L
                subtitleDelayMs = delayMs
                applySubtitleDelay(exoPlayer, delayMs)
                result.success(true)
            }
            "dispose" -> {
                releaseInternal()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleOpenCall(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url").orEmpty()
        if (url.isBlank()) {
            result.error("INVALID_ARGS", "url must not be empty", null)
            return
        }
        try {
            val textureId = openMedia(
                url = url,
                autoPlay = call.argument<Boolean>("autoPlay") ?: true,
                hwdec = call.argument<Boolean>("hardwareDecode") ?: true,
                reqBufferMb = (call.argument<Int>("bufferMb") ?: 64).coerceIn(16, 256),
                startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L).coerceAtLeast(0L),
                hdrToneMap = call.argument<String>("hdrToneMapping"),
                initialSubUri = call.argument<String>("initialSubUri"),
                initialSubTitle = call.argument<String>("initialSubTitle"),
                initialSubLang = call.argument<String>("initialSubLanguage"),
            )
            result.success(
                mapOf(
                    "textureId" to textureId,
                    "useSurfaceView" to surfaceViewSupported,
                ),
            )
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed to open Media3 source", e)
            result.error("MEDIA3_OPEN_ERROR", e.message ?: e.toString(), null)
        }
    }

    private fun handleSetHardwareDecodeCall(call: MethodCall, result: MethodChannel.Result) {
        val enabled = call.argument<Boolean>("enabled") ?: true
        if (enabled != hardwareDecode) {
            hardwareDecode = enabled
            val activeUrl = currentUrl
            val player = exoPlayer
            if (activeUrl != null && player != null) {
                val pos = stateMachine.prepareRebuildResume(
                    rawPositionMs = player.currentPosition,
                    isReady = player.playbackState == Player.STATE_READY,
                )
                val shouldPlay = player.playWhenReady
                try {
                    val texId = rebuildPlayer(activeUrl, shouldPlay, pos)
                    result.success(
                        mapOf(
                            "textureId" to texId,
                            "useSurfaceView" to surfaceViewSupported,
                        ),
                    )
                    return
                } catch (e: RuntimeException) {
                    Log.w(TAG, "Failed to toggle hardwareDecode=$enabled", e)
                    result.error("MEDIA3_HWDEC_ERROR", e.message ?: e.toString(), null)
                    return
                }
            }
        }
        result.success(
            mapOf(
                "textureId" to surfaceHost.currentTextureId(),
                "useSurfaceView" to surfaceViewSupported,
            ),
        )
    }

    private fun openMedia(
        url: String,
        autoPlay: Boolean,
        hwdec: Boolean,
        reqBufferMb: Int,
        startPositionMs: Long,
        hdrToneMap: String?,
        initialSubUri: String?,
        initialSubTitle: String?,
        initialSubLang: String?,
    ): Long? {
        sessionGeneration += 1
        pendingFfmpegFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingFfmpegFallbackRunnable = null
        hardwareDecode = hwdec
        hdrToneMappingMode = Media3PlaybackStateMachine.normalizeHdrToneMappingMode(hdrToneMap)
        bufferMb = reqBufferMb
        currentUrl = url
        currentExternalSubs.clear()
        externalSubsById.clear()
        pendingExternalSubId = null
        pendingExternalSubLabel = null
        if (!initialSubUri.isNullOrBlank()) {
            addExternalSubtitleConfig(initialSubUri, initialSubTitle, initialSubLang)
        }
        subtitleDelayMs = 0L
        retriedWithFfmpegDemuxer = false
        stateMachine.resetForOpen(startPositionMs)
        return rebuildPlayer(url, autoPlay, startPositionMs, useFfmpegDemuxer = false)
    }

    private fun rebuildPlayer(
        url: String,
        autoPlay: Boolean,
        startPositionMs: Long,
        useFfmpegDemuxer: Boolean = false,
    ): Long? {
        stopTicker()
        exoPlayer?.release()
        exoPlayer = null
        lastTracks = Tracks.EMPTY
        stateMachine.resetAnomalyGuards()

        val producer = surfaceHost.ensureFallbackProducer()
        val userAgent = Media3RenderersAndSources.buildUserAgent()
        val httpFactory = Media3RenderersAndSources.createHttpDataSourceFactory(userAgent, 15_000, 20_000)
        val supProbeHttpFactory = Media3RenderersAndSources.createHttpDataSourceFactory(userAgent, 3_000, 4_000)
        val mediaSourceFactory = Media3RenderersAndSources.createMediaSourceFactory(
            context = context,
            httpFactory = httpFactory,
            supProbeHttpFactory = supProbeHttpFactory,
        )

        val displayHdr = surfaceViewSupported && surfaceHost.displaySupportsHdr()
        val requestCodecSdrToneMap = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            (hdrToneMappingMode == "force" || (hdrToneMappingMode == "auto" && !displayHdr))
        val requestGlSdrToneMap = Build.VERSION.SDK_INT in Build.VERSION_CODES.Q..Build.VERSION_CODES.R &&
            hdrToneMappingMode == "force"

        val renderersFactory = Media3RenderersAndSources.createRenderersFactory(
            context = context,
            hardwareDecode = hardwareDecode,
            requestCodecSdrToneMap = requestCodecSdrToneMap,
        )
        val player = ExoPlayer.Builder(context, renderersFactory)
            .setMediaSourceFactory(mediaSourceFactory)
            .setLoadControl(Media3RenderersAndSources.createLoadControl(context, bufferMb))
            .setAudioAttributes(Media3RenderersAndSources.createAudioAttributes(), true)
            .setHandleAudioBecomingNoisy(true)
            .build()

        exoPlayer = player
        player.playbackParameters = PlaybackParameters(playbackRate)
        player.volume = playbackVolume
        if (subtitleDelayMs != 0L) applySubtitleDelay(player, subtitleDelayMs)
        if (subtitleViewportW > 0 && subtitleViewportH > 0) {
            applySubtitleViewport(player, subtitleViewportW, subtitleViewportH)
        }
        if (requestGlSdrToneMap) {
            try {
                player.setVideoEffects(listOf(RgbAdjustment.Builder().build()))
            } catch (e: RuntimeException) {
                Log.w(TAG, "OpenGL HDR->SDR tone mapping unavailable; using direct surface", e)
            }
        }
        surfaceHost.bindPlayer(player, producer)
        player.addListener(createPlayerListener(player))

        val itemBuilder = MediaItem.Builder().setUri(url.toUri())
        if (currentExternalSubs.isNotEmpty()) {
            itemBuilder.setSubtitleConfigurations(currentExternalSubs.toList())
        }
        val mediaItem = itemBuilder.build()
        if (useFfmpegDemuxer) {
            val ffSource = Media3RenderersAndSources.createFfmpegFallbackMediaSource(
                mediaItem = mediaItem,
                httpFactory = httpFactory,
                supSubtitleSourceFactory = mediaSourceFactory,
            )
            player.setMediaSource(ffSource, startPositionMs)
        } else {
            player.setMediaItem(mediaItem, startPositionMs)
        }
        player.playWhenReady = autoPlay
        player.prepare()
        if (autoPlay) startTicker()
        return producer?.id()
    }

    private fun createPlayerListener(player: ExoPlayer): Player.Listener {
        return object : Player.Listener {
            override fun onVideoSizeChanged(size: VideoSize) {
                if (exoPlayer !== player || size.width <= 0 || size.height <= 0) return
                surfaceHost.updateVideoSize(size.width, size.height)
                emitEvent(
                    mapOf(
                        "type" to Media3ChannelContract.EVENT_VIDEO_SIZE,
                        "width" to size.width,
                        "height" to size.height,
                    ),
                )
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (exoPlayer !== player) return
                handlePlaybackStateChanged(player, playbackState)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (exoPlayer !== player) return
                surfaceHost.updateKeepScreenOn(isPlaying)
                if (isPlaying) startTicker() else stopTicker()
                if (player.playbackState == Player.STATE_READY) {
                    emitPositionSnapshot(player, force = true)
                    emitState(
                        if (isPlaying) Media3ChannelContract.STATE_PLAYING else Media3ChannelContract.STATE_PAUSED,
                    )
                }
            }

            override fun onRenderedFirstFrame() {
                if (exoPlayer !== player) return
                stateMachine.onRenderedFirstFrame().forEach(::emitEvent)
            }

            override fun onTracksChanged(tracks: Tracks) {
                if (exoPlayer !== player) return
                handleTracksChanged(player, tracks)
            }

            override fun onCues(cueGroup: CueGroup) {
                if (exoPlayer !== player) return
                val bitmapCues = cueGroup.cues.filter { it.bitmap != null }
                surfaceHost.updateBitmapCues(bitmapCues)
                val text = cueGroup.cues
                    .mapNotNull { it.text?.toString()?.trim() }
                    .filter { it.isNotEmpty() }
                    .joinToString("\n")
                emitEvent(mapOf("type" to Media3ChannelContract.EVENT_SUBTITLE_CUE, "text" to text))
            }

            override fun onPlayerError(error: PlaybackException) {
                if (exoPlayer !== player) return
                handlePlayerError(player, error)
            }
        }
    }

    private fun handlePlaybackStateChanged(player: ExoPlayer, playbackState: Int) {
        when (playbackState) {
            Player.STATE_BUFFERING -> {
                surfaceHost.updateKeepScreenOn(player.playWhenReady)
                emitState(Media3ChannelContract.STATE_OPENING)
            }
            Player.STATE_READY -> {
                stateMachine.onPlaybackReady(player.currentPosition)?.let { target ->
                    player.seekTo(target)
                }
                surfaceHost.updateKeepScreenOn(player.isPlaying || player.playWhenReady)
                emitPositionSnapshot(player, force = true)
                emitState(
                    if (player.isPlaying) Media3ChannelContract.STATE_PLAYING else Media3ChannelContract.STATE_PAUSED,
                )
                if (player.isPlaying) startTicker() else stopTicker()
            }
            Player.STATE_ENDED -> {
                stopTicker()
                surfaceHost.updateKeepScreenOn(false)
                emitPositionSnapshot(player, force = true)
                emitState(Media3ChannelContract.STATE_COMPLETED)
            }
            Player.STATE_IDLE -> {
                stopTicker()
                surfaceHost.updateKeepScreenOn(false)
                if (player.playerError == null) {
                    emitState(Media3ChannelContract.STATE_IDLE)
                }
            }
        }
    }

    private fun handleTracksChanged(player: ExoPlayer, tracks: Tracks) {
        lastTracks = tracks
        var streamIsHdr = false
        var hasVideoGroup = false
        var anyVideoSelected = false
        var anyVideoSupported = false
        var firstVideoCodec: String? = null
        var hasAudioGroup = false
        var anyAudioSelected = false
        var anyAudioSupported = false
        var firstAudioCodec: String? = null

        for (group in tracks.groups) {
            when (group.type) {
                C.TRACK_TYPE_VIDEO -> {
                    if (group.length > 0) hasVideoGroup = true
                    for (i in 0 until group.length) {
                        val fmt = group.getTrackFormat(i)
                        if (firstVideoCodec == null) firstVideoCodec = fmt.codecs ?: fmt.sampleMimeType
                        if (group.isTrackSupported(i, false)) anyVideoSupported = true
                        if (group.isTrackSelected(i)) {
                            anyVideoSelected = true
                            if (ColorInfo.isTransferHdr(fmt.colorInfo)) streamIsHdr = true
                        }
                    }
                }
                C.TRACK_TYPE_AUDIO -> {
                    if (group.length > 0) hasAudioGroup = true
                    for (i in 0 until group.length) {
                        val fmt = group.getTrackFormat(i)
                        if (firstAudioCodec == null) firstAudioCodec = fmt.codecs ?: fmt.sampleMimeType
                        if (group.isTrackSupported(i, false)) anyAudioSupported = true
                        if (group.isTrackSelected(i)) anyAudioSelected = true
                    }
                }
            }
        }

        stateMachine.hasSelectedVideoTrack = anyVideoSelected
        if (anyVideoSelected) {
            stateMachine.clearWarning(Media3ChannelContract.WARNING_VIDEO_UNSUPPORTED)?.let(::emitEvent)
        } else if (hasVideoGroup && !anyVideoSupported) {
            stateMachine.recordWarning(
                code = Media3ChannelContract.WARNING_VIDEO_UNSUPPORTED,
                codec = firstVideoCodec,
                message = "Video codec (${firstVideoCodec ?: "unknown"}) is not supported by built-in decoder",
            )?.let(::emitEvent)
        }

        val audioDisabled = player.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_AUDIO)
        if (anyAudioSelected || audioDisabled) {
            stateMachine.clearWarning(Media3ChannelContract.WARNING_AUDIO_UNSUPPORTED)?.let(::emitEvent)
        } else if (hasAudioGroup && !anyAudioSupported) {
            stateMachine.recordWarning(
                code = Media3ChannelContract.WARNING_AUDIO_UNSUPPORTED,
                codec = firstAudioCodec,
                message = "Audio codec (${firstAudioCodec ?: "unknown"}) is not supported by built-in decoder",
            )?.let(::emitEvent)
        }

        surfaceHost.setWindowHdrMode(streamIsHdr && hdrToneMappingMode != "force")
        applyPendingExternalSubtitleSelection(player, tracks)
        emitTracks(tracks)
    }

    private fun applyPendingExternalSubtitleSelection(player: ExoPlayer, tracks: Tracks) {
        val wantExtId = pendingExternalSubId
        val wantExtLabel = pendingExternalSubLabel
        if (wantExtId == null && wantExtLabel == null) return
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_TEXT) continue
            for (i in 0 until group.length) {
                val fmt = group.getTrackFormat(i)
                val idMatch = wantExtId != null &&
                    (fmt.id == wantExtId || fmt.id?.endsWith(":$wantExtId") == true)
                val labelMatch = wantExtLabel != null && fmt.label == wantExtLabel
                if (idMatch || labelMatch) {
                    pendingExternalSubId = null
                    pendingExternalSubLabel = null
                    if (!group.isTrackSelected(i)) {
                        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                            .addOverride(TrackSelectionOverride(group.mediaTrackGroup, listOf(i)))
                            .build()
                    }
                    return
                }
            }
        }
    }

    private fun handlePlayerError(player: ExoPlayer, error: PlaybackException) {
        val activeUrl = currentUrl
        if (
            !retriedWithFfmpegDemuxer &&
            error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED &&
            activeUrl != null &&
            FfmpegLibrary.isAvailable()
        ) {
            retriedWithFfmpegDemuxer = true
            val resumeMs = stateMachine.prepareRebuildResume(
                rawPositionMs = player.currentPosition,
                isReady = player.playbackState == Player.STATE_READY,
            )
            val shouldPlay = player.playWhenReady
            val expectedSessionGen = sessionGeneration
            pendingFfmpegFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
            val fallbackRunnable = Runnable {
                pendingFfmpegFallbackRunnable = null
                if (sessionGeneration != expectedSessionGen || currentUrl != activeUrl) {
                    return@Runnable
                }
                try {
                    rebuildPlayer(activeUrl, shouldPlay, resumeMs, useFfmpegDemuxer = true)
                } catch (fallbackErr: RuntimeException) {
                    Log.w(TAG, "FFmpeg demuxer fallback failed", fallbackErr)
                    surfaceHost.updateKeepScreenOn(false)
                    emitEvent(
                        Media3PlaybackStateMachine.buildErrorEvent(
                            errorCode = error.errorCode,
                            errorCodeName = error.errorCodeName,
                            detail = fallbackErr.message ?: error.message ?: error.errorCodeName,
                        ),
                    )
                }
            }
            pendingFfmpegFallbackRunnable = fallbackRunnable
            mainHandler.post(fallbackRunnable)
            return
        }
        surfaceHost.updateKeepScreenOn(false)
        surfaceHost.setFlutterSurfaceHidden(false)
        emitEvent(
            Media3PlaybackStateMachine.buildErrorEvent(
                errorCode = error.errorCode,
                errorCodeName = error.errorCodeName,
                detail = error.message ?: error.errorCodeName,
            ),
        )
    }

    private fun addExternalSubtitleConfig(uriStr: String, title: String?, language: String?) {
        val mime = Media3PlaybackStateMachine.guessSubtitleMime(uriStr, title)
        externalSubCounter += 1
        val extId = "${Media3ChannelContract.EXTERNAL_SUB_ID_PREFIX}$externalSubCounter"
        val extLabel = title?.takeIf { it.isNotBlank() } ?: "External subtitle"
        val subCfg = MediaItem.SubtitleConfiguration.Builder(uriStr.toUri())
            .setId(extId)
            .setMimeType(mime)
            .setLanguage(language)
            .setLabel(extLabel)
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .build()
        currentExternalSubs.removeAll { it.uri.toString() == uriStr }
        externalSubsById.entries.removeAll { it.value == uriStr }
        currentExternalSubs.add(subCfg)
        externalSubsById[extId] = uriStr
        pendingExternalSubId = extId
        pendingExternalSubLabel = extLabel
    }

    private fun loadExternalSubtitle(uriStr: String, title: String?, language: String?) {
        val url = currentUrl ?: return
        val player = exoPlayer ?: return
        addExternalSubtitleConfig(uriStr, title, language)
        subtitleDelayMs = 0L
        applySubtitleDelay(player, 0L)
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .build()

        val pos = stateMachine.prepareRebuildResume(
            rawPositionMs = player.currentPosition,
            isReady = player.playbackState == Player.STATE_READY,
        )
        val shouldPlay = player.playWhenReady
        stateMachine.resetAnomalyGuards()
        if (retriedWithFfmpegDemuxer) {
            rebuildPlayer(url, shouldPlay, pos, useFfmpegDemuxer = true)
            return
        }
        val item = MediaItem.Builder()
            .setUri(url.toUri())
            .setSubtitleConfigurations(currentExternalSubs.toList())
            .build()
        player.setMediaItem(item, pos)
        player.playWhenReady = shouldPlay
        player.prepare()
    }

    private fun selectTrack(trackType: Int, trackId: String?) {
        val player = exoPlayer ?: return
        val builder = player.trackSelectionParameters.buildUpon()
        if (trackType == C.TRACK_TYPE_TEXT && (trackId == null || trackId == "no")) {
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            builder.clearOverridesOfType(C.TRACK_TYPE_TEXT)
            player.trackSelectionParameters = builder.build()
            surfaceHost.updateBitmapCues(emptyList())
            emitEvent(mapOf("type" to Media3ChannelContract.EVENT_SUBTITLE_CUE, "text" to ""))
            return
        }
        if (trackId == null) return
        val parts = trackId.split(":")
        val targetGroupIdx = parts.getOrNull(0)?.toIntOrNull() ?: return
        val targetTrackIdx = parts.getOrNull(1)?.toIntOrNull() ?: return
        val groups = lastTracks.groups
        if (targetGroupIdx in groups.indices) {
            val group = groups[targetGroupIdx]
            if (group.type == trackType && targetTrackIdx in 0 until group.length) {
                builder.setTrackTypeDisabled(trackType, false)
                builder.clearOverridesOfType(trackType)
                builder.addOverride(TrackSelectionOverride(group.mediaTrackGroup, listOf(targetTrackIdx)))
                player.trackSelectionParameters = builder.build()
            }
        }
    }

    private fun emitTracks(tracks: Tracks) {
        val audioList = mutableListOf<Map<String, Any?>>()
        val subList = mutableListOf<Map<String, Any?>>()
        var activeAudioId: String? = null
        var activeSubId: String? = null
        val extSnapshot = externalSubsById.toMap()

        for ((gIdx, group) in tracks.groups.withIndex()) {
            if (group.type != C.TRACK_TYPE_AUDIO && group.type != C.TRACK_TYPE_TEXT) continue
            for (tIdx in 0 until group.length) {
                val format = group.getTrackFormat(tIdx)
                val id = "$gIdx:$tIdx"
                val info = Media3PlaybackStateMachine.buildTrackMap(
                    id = id,
                    formatId = format.id,
                    title = format.label,
                    language = format.language,
                    codec = format.codecs ?: format.sampleMimeType,
                    externalSubsById = extSnapshot,
                )
                if (group.type == C.TRACK_TYPE_AUDIO) {
                    audioList.add(info)
                    if (group.isTrackSelected(tIdx)) activeAudioId = id
                } else {
                    subList.add(info)
                    if (group.isTrackSelected(tIdx)) activeSubId = id
                }
            }
        }
        emitEvent(
            mapOf(
                "type" to Media3ChannelContract.EVENT_TRACKS,
                "audioTracks" to audioList,
                "subtitleTracks" to subList,
                "activeAudioTrackId" to activeAudioId,
                "activeSubtitleTrackId" to activeSubId,
            ),
        )
    }

    private fun updateSubtitleViewport(width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        if (subtitleViewportW == width && subtitleViewportH == height) return
        subtitleViewportW = width
        subtitleViewportH = height
        applySubtitleViewport(exoPlayer, width, height)
    }

    private fun applySubtitleDelay(player: ExoPlayer?, delayMs: Long) {
        player ?: return
        try {
            player.subtitleDelayMilliseconds = delayMs
        } catch (e: RuntimeException) {
            Log.w(TAG, "Deferred subtitleDelayMilliseconds=$delayMs until renderer init", e)
        }
    }

    private fun applySubtitleViewport(player: ExoPlayer?, width: Int, height: Int) {
        player ?: return
        try {
            player.setSubtitleViewportSize(width, height)
        } catch (e: RuntimeException) {
            Log.w(TAG, "Deferred setSubtitleViewportSize(${width}x$height)", e)
        }
    }

    private fun emitPositionSnapshot(player: ExoPlayer, force: Boolean = false) {
        stateMachine.computePositionEvent(
            rawPositionMs = player.currentPosition,
            rawDurationMs = player.duration,
            rawBufferedMs = player.bufferedPosition,
            isReady = player.playbackState == Player.STATE_READY,
            force = force,
        )?.let(::emitEvent)
    }

    private fun emitState(state: String) {
        emitEvent(mapOf("type" to Media3ChannelContract.EVENT_STATE, "state" to state))
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        val expectedGen = sessionGeneration
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(payload)
        } else {
            mainHandler.post {
                if (sessionGeneration == expectedGen) {
                    eventSink?.success(payload)
                }
            }
        }
    }

    private fun startTicker() {
        if (!tickerRunning) {
            tickerRunning = true
            mainHandler.postDelayed(positionTicker, 250L)
        }
    }

    private fun stopTicker() {
        tickerRunning = false
        mainHandler.removeCallbacks(positionTicker)
    }

    private fun releaseInternal() {
        sessionGeneration += 1
        pendingFfmpegFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingFfmpegFallbackRunnable = null
        stopTicker()
        val player = exoPlayer
        exoPlayer = null
        surfaceHost.unbindPlayer(player)
        player?.release()
        lastTracks = Tracks.EMPTY
        currentUrl = null
        currentExternalSubs.clear()
        externalSubsById.clear()
        pendingExternalSubId = null
        pendingExternalSubLabel = null
        subtitleDelayMs = 0L
        subtitleViewportW = 0
        subtitleViewportH = 0
        retriedWithFfmpegDemuxer = false
        stateMachine.resetForRelease()
    }

    fun destroy() {
        val player = exoPlayer
        releaseInternal()
        surfaceHost.destroy(player)
        mainHandler.removeCallbacksAndMessages(null)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    companion object {
        private const val TAG = "Media3PlayerController"
        const val SURFACE_VIEW_TYPE = Media3ChannelContract.SURFACE_VIEW_TYPE
    }
}
