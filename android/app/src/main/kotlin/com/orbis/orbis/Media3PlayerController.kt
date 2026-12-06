package com.orbis.orbis

import android.app.ActivityManager
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/**
 * Production AndroidX Media3 (ExoPlayer) engine rendered directly onto a Flutter
 * GPU `TextureRegistry.SurfaceProducer` (Impeller Vulkan + OpenGL ES compatible).
 *
 * Bridges commands via `com.orbis.orbis/media3_player` and real-time playback state,
 * video dimensions, audio/subtitle tracks, and subtitle cues via `com.orbis.orbis/media3_events`.
 */
@OptIn(UnstableApi::class)
class Media3PlayerController(
    private val context: Context,
    private val textureRegistry: TextureRegistry,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var exoPlayer: ExoPlayer? = null

    private var currentUrl: String? = null
    private var currentExternalSubs: MutableList<MediaItem.SubtitleConfiguration> = mutableListOf()
    private var hardwareDecode: Boolean = true
    private var bufferMb: Int = 64
    private var lastTracks: Tracks = Tracks.EMPTY
    private var tickerRunning: Boolean = false

    private val positionTicker = object : Runnable {
        override fun run() {
            val player = exoPlayer ?: run {
                tickerRunning = false
                return
            }
            val posMs = player.currentPosition.coerceAtLeast(0L)
            val durMs = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
            emitEvent(
                mapOf(
                    "type" to "position",
                    "positionMs" to posMs,
                    "durationMs" to durMs,
                    "bufferedMs" to player.bufferedPosition.coerceAtLeast(0L),
                ),
            )
            if (tickerRunning) {
                mainHandler.postDelayed(this, 250L)
            }
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> {
                val url = call.argument<String>("url").orEmpty()
                val autoPlay = call.argument<Boolean>("autoPlay") ?: true
                val hwdec = call.argument<Boolean>("hardwareDecode") ?: true
                val reqBufferMb = (call.argument<Int>("bufferMb") ?: 64).coerceIn(16, 256)
                if (url.isBlank()) {
                    result.error("INVALID_ARGS", "url must not be empty", null)
                    return
                }
                try {
                    val textureId = openMedia(url, autoPlay, hwdec, reqBufferMb)
                    result.success(mapOf("textureId" to textureId))
                } catch (e: Throwable) {
                    result.error("MEDIA3_OPEN_ERROR", e.message ?: e.toString(), null)
                }
            }
            "play" -> {
                exoPlayer?.play()
                result.success(null)
            }
            "pause" -> {
                exoPlayer?.pause()
                result.success(null)
            }
            "seek" -> {
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                exoPlayer?.seekTo(positionMs)
                result.success(null)
            }
            "setRate" -> {
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1.0f).coerceIn(0.25f, 4.0f)
                exoPlayer?.playbackParameters = PlaybackParameters(rate)
                result.success(null)
            }
            "setVolume" -> {
                val vol = (call.argument<Number>("volume")?.toFloat() ?: 1.0f).coerceIn(0.0f, 1.0f)
                exoPlayer?.volume = vol
                result.success(null)
            }
            "setHardwareDecode" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                if (enabled != hardwareDecode) {
                    hardwareDecode = enabled
                    val activeUrl = currentUrl
                    val player = exoPlayer
                    if (activeUrl != null && player != null) {
                        val pos = player.currentPosition.coerceAtLeast(0L)
                        val shouldPlay = player.playWhenReady
                        try {
                            val texId = rebuildPlayer(activeUrl, shouldPlay, pos)
                            result.success(mapOf("textureId" to texId))
                            return
                        } catch (e: Throwable) {
                            result.error("MEDIA3_HWDEC_ERROR", e.message ?: e.toString(), null)
                            return
                        }
                    }
                }
                result.success(mapOf("textureId" to surfaceProducer?.id()))
            }
            "setAudioTrack" -> {
                val trackId = call.argument<String>("trackId")
                selectTrack(C.TRACK_TYPE_AUDIO, trackId)
                result.success(null)
            }
            "setSubtitleTrack" -> {
                val trackId = call.argument<String>("trackId")
                selectTrack(C.TRACK_TYPE_TEXT, trackId)
                result.success(null)
            }
            "loadExternalSubtitle" -> {
                val uriStr = call.argument<String>("uri").orEmpty()
                val title = call.argument<String>("title")
                val language = call.argument<String>("language")
                if (uriStr.isNotBlank()) {
                    loadExternalSubtitle(uriStr, title, language)
                }
                result.success(null)
            }
            "setSubtitleDelay" -> {
                // ExoPlayer does not expose arbitrary real-time subtitle offset without custom renderer;
                // accepted cleanly as a no-op to keep PlayerBackend parity.
                result.success(null)
            }
            "dispose" -> {
                releaseInternal()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun openMedia(
        url: String,
        autoPlay: Boolean,
        hwdec: Boolean,
        reqBufferMb: Int,
    ): Long {
        hardwareDecode = hwdec
        bufferMb = reqBufferMb
        currentUrl = url
        currentExternalSubs.clear()
        return rebuildPlayer(url, autoPlay, 0L)
    }

    private fun rebuildPlayer(url: String, autoPlay: Boolean, startPositionMs: Long): Long {
        stopTicker()
        exoPlayer?.release()
        exoPlayer = null
        lastTracks = Tracks.EMPTY

        val producer = surfaceProducer ?: textureRegistry.createSurfaceProducer().also {
            surfaceProducer = it
        }

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setUserAgent("Orbis-Media3/2.1.1")

        val mediaSourceFactory = DefaultMediaSourceFactory(context)
            .setDataSourceFactory(httpFactory)

        val renderersFactory = DefaultRenderersFactory(context)
            .setEnableDecoderFallback(true)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)

        if (!hardwareDecode) {
            // Prefer software codecs when user explicitly disables hardware decoding.
            renderersFactory.setMediaCodecSelector { mimeType, requiresSecureDecoder, requiresTunnelingDecoder ->
                val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
                    mimeType,
                    requiresSecureDecoder,
                    requiresTunnelingDecoder,
                )
                val sw = all.filter { it.softwareOnly }
                if (sw.isNotEmpty()) sw else all
            }
        }

        // Guard the Java/Dalvik heap against 4K UHD BluRay OOMs on 32-bit Android TVs:
        // ExoPlayer's DefaultAllocator allocates buffers on the Dalvik heap, so cap
        // targetBufferBytes to at most 1/4 of ActivityManager.memoryClass (16..48 MiB)
        // and enforce the byte cap strictly (`prioritizeTimeOverSizeThresholds = false`).
        val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val memoryClassMb = activityManager?.memoryClass ?: 128
        val maxSafeBufferMb = (memoryClassMb / 4).coerceIn(16, 48)
        val safeBufferMb = bufferMb.coerceIn(16, maxSafeBufferMb)
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(8_000, 25_000, 1_500, 3_000)
            .setTargetBufferBytes(safeBufferMb * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(false)
            .build()

        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()

        val player = ExoPlayer.Builder(context, renderersFactory)
            .setMediaSourceFactory(mediaSourceFactory)
            .setLoadControl(loadControl)
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .build()

        exoPlayer = player

        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                exoPlayer?.setVideoSurface(producer.surface)
            }

            override fun onSurfaceCleanup() {
                exoPlayer?.setVideoSurface(null)
            }
        })
        player.setVideoSurface(producer.surface)

        player.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    producer.setSize(videoSize.width, videoSize.height)
                    emitEvent(
                        mapOf(
                            "type" to "videoSize",
                            "width" to videoSize.width,
                            "height" to videoSize.height,
                        ),
                    )
                }
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> emitState("opening")
                    Player.STATE_READY -> emitState(if (player.isPlaying) "playing" else "paused")
                    Player.STATE_ENDED -> emitState("completed")
                    Player.STATE_IDLE -> emitState("idle")
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (player.playbackState == Player.STATE_READY) {
                    emitState(if (isPlaying) "playing" else "paused")
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                lastTracks = tracks
                emitTracks(tracks)
            }

            override fun onCues(cueGroup: CueGroup) {
                val text = cueGroup.cues
                    .mapNotNull { it.text?.toString()?.trim() }
                    .filter { it.isNotEmpty() }
                    .joinToString("\n")
                emitEvent(mapOf("type" to "subtitleCue", "text" to text))
            }

            override fun onPlayerError(error: PlaybackException) {
                val detail = error.message ?: error.errorCodeName
                emitEvent(
                    mapOf(
                        "type" to "error",
                        "message" to "Media3 (${error.errorCodeName}): $detail",
                    ),
                )
            }
        })

        val itemBuilder = MediaItem.Builder().setUri(Uri.parse(url))
        if (currentExternalSubs.isNotEmpty()) {
            itemBuilder.setSubtitleConfigurations(currentExternalSubs.toList())
        }
        player.setMediaItem(itemBuilder.build(), startPositionMs)
        player.playWhenReady = autoPlay
        player.prepare()
        startTicker()

        return producer.id()
    }

    private fun loadExternalSubtitle(uriStr: String, title: String?, language: String?) {
        val url = currentUrl ?: return
        val player = exoPlayer ?: return
        val mime = guessSubtitleMime(uriStr, title)
        val subCfg = MediaItem.SubtitleConfiguration.Builder(Uri.parse(uriStr))
            .setMimeType(mime)
            .setLanguage(language)
            .setLabel(title ?: "External subtitle")
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .build()
        currentExternalSubs.removeAll { it.uri.toString() == uriStr }
        currentExternalSubs.add(subCfg)

        val pos = player.currentPosition.coerceAtLeast(0L)
        val shouldPlay = player.playWhenReady
        val item = MediaItem.Builder()
            .setUri(Uri.parse(url))
            .setSubtitleConfigurations(currentExternalSubs.toList())
            .build()
        player.setMediaItem(item, pos)
        player.playWhenReady = shouldPlay
        player.prepare()
    }

    private fun guessSubtitleMime(uriStr: String, title: String?): String {
        val hint = (title ?: uriStr).lowercase()
        return when {
            hint.endsWith(".vtt") -> MimeTypes.TEXT_VTT
            hint.endsWith(".ass") || hint.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            hint.endsWith(".ttml") || hint.endsWith(".xml") -> MimeTypes.APPLICATION_TTML
            else -> MimeTypes.APPLICATION_SUBRIP
        }
    }

    private fun selectTrack(trackType: Int, trackId: String?) {
        val player = exoPlayer ?: return
        val builder = player.trackSelectionParameters.buildUpon()
        if (trackType == C.TRACK_TYPE_TEXT && (trackId == null || trackId == "no")) {
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            builder.clearOverridesOfType(C.TRACK_TYPE_TEXT)
            player.trackSelectionParameters = builder.build()
            emitEvent(mapOf("type" to "subtitleCue", "text" to ""))
            return
        }
        if (trackId == null) return

        val parts = trackId.split(":")
        val targetGroupIdx = parts.getOrNull(0)?.toIntOrNull()
        val targetTrackIdx = parts.getOrNull(1)?.toIntOrNull()
        if (targetGroupIdx != null && targetTrackIdx != null) {
            val groups = lastTracks.groups
            if (targetGroupIdx in groups.indices) {
                val group = groups[targetGroupIdx]
                if (group.type == trackType && targetTrackIdx in 0 until group.length) {
                    builder.setTrackTypeDisabled(trackType, false)
                    builder.clearOverridesOfType(trackType)
                    builder.addOverride(
                        TrackSelectionOverride(group.mediaTrackGroup, listOf(targetTrackIdx)),
                    )
                    player.trackSelectionParameters = builder.build()
                }
            }
        }
    }

    private fun emitTracks(tracks: Tracks) {
        val audioList = mutableListOf<Map<String, Any?>>()
        val subList = mutableListOf<Map<String, Any?>>()
        var activeAudioId: String? = null
        var activeSubId: String? = null

        for ((gIdx, group) in tracks.groups.withIndex()) {
            if (group.type != C.TRACK_TYPE_AUDIO && group.type != C.TRACK_TYPE_TEXT) continue
            for (tIdx in 0 until group.length) {
                val format = group.getTrackFormat(tIdx)
                val id = "$gIdx:$tIdx"
                val selected = group.isTrackSelected(tIdx)
                val info = mapOf<String, Any?>(
                    "id" to id,
                    "title" to format.label,
                    "language" to format.language,
                    "codec" to (format.codecs ?: format.sampleMimeType),
                    "isExternal" to false,
                )
                if (group.type == C.TRACK_TYPE_AUDIO) {
                    audioList.add(info)
                    if (selected) activeAudioId = id
                } else if (group.type == C.TRACK_TYPE_TEXT) {
                    subList.add(info)
                    if (selected) activeSubId = id
                }
            }
        }

        emitEvent(
            mapOf(
                "type" to "tracks",
                "audioTracks" to audioList,
                "subtitleTracks" to subList,
                "activeAudioTrackId" to activeAudioId,
                "activeSubtitleTrackId" to activeSubId,
            ),
        )
    }

    private fun emitState(state: String) {
        emitEvent(mapOf("type" to "state", "state" to state))
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(payload)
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
        stopTicker()
        exoPlayer?.setVideoSurface(null)
        exoPlayer?.release()
        exoPlayer = null
        lastTracks = Tracks.EMPTY
        currentUrl = null
        currentExternalSubs.clear()
        surfaceProducer?.setCallback(null)
        surfaceProducer?.release()
        surfaceProducer = null
    }

    fun destroy() {
        releaseInternal()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    companion object {
        const val METHOD_CHANNEL = "com.orbis.orbis/media3_player"
        const val EVENT_CHANNEL = "com.orbis.orbis/media3_events"
    }
}
