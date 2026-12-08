package com.orbis.orbis

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.NextRenderersFactory
import io.flutter.embedding.android.FlutterImageView
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.view.TextureRegistry
import java.lang.ref.WeakReference
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Production AndroidX Media3 (ExoPlayer) engine supporting:
 * - True 10-bit Hardware HDR passthrough (`HDR10` / `HDR10+` / `HLG` / `Dolby Vision`)
 *   via a native Android `SurfaceView` PlatformView + `ActivityInfo.COLOR_MODE_HDR`
 *   (bypassing Flutter's 8-bit SDR GPU texture pipeline).
 * - Automatic Android 12+ hardware HDR->SDR tone mapping (`COLOR_TRANSFER_SDR_VIDEO`)
 *   on SDR-only displays so HDR streams never look flat/washed out.
 * - Automatic fallback to `TextureRegistry.SurfaceProducer` when no PlatformView is mounted.
 * - Rock-solid position, rate, and volume retention across repeated HW/SW decoder toggles.
 */
@OptIn(UnstableApi::class)
class Media3PlayerController(
    private val context: Context,
    private val textureRegistry: TextureRegistry,
    messenger: BinaryMessenger,
    activity: Activity? = null,
    private val surfaceViewSupported: Boolean = false,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val activityRef = WeakReference(activity)
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var activeSurfaceContainer: AspectSurfaceContainer? = null
    private var activeSurfaceView: SurfaceView? = null
    private var exoPlayer: ExoPlayer? = null

    private var currentUrl: String? = null
    private var currentExternalSubs: MutableList<MediaItem.SubtitleConfiguration> = mutableListOf()
    private var hardwareDecode: Boolean = true
    private var bufferMb: Int = 64
    private var playbackRate: Float = 1.0f
    private var playbackVolume: Float = 1.0f
    private var fitMode: String = "contain"
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var lastTracks: Tracks = Tracks.EMPTY
    private var lastBitmapCues: List<Cue> = emptyList()
    private var tickerRunning: Boolean = false
    private var hdrModeActive: Boolean = false
    private var keepScreenOnActive: Boolean = false
    private var hiddenFlutterSurfaceRef: WeakReference<FlutterSurfaceView>? = null
    private var hideFlutterSurfaceRetries: Int = 0

    // Double-lock resume guards so repeated HW/SW toggles or mid-buffer rebuilds
    // NEVER regress playback position back to 00:00.
    private var lastKnownGoodPositionMs: Long = 0L
    private var pendingResumePositionMs: Long = 0L
    private var awaitingResumeReady: Boolean = false
    private var lastEmittedPosMs: Long = -1L
    private var lastEmittedDurMs: Long = -1L

    private fun emitPositionSnapshot(player: ExoPlayer, force: Boolean = false) {
        val rawPosMs = player.currentPosition.coerceAtLeast(0L)
        val isReady = player.playbackState == Player.STATE_READY
        val posMs = if (awaitingResumeReady && pendingResumePositionMs > 0L && !isReady) {
            pendingResumePositionMs
        } else {
            if (isReady && !awaitingResumeReady && rawPosMs > 0L) {
                lastKnownGoodPositionMs = rawPosMs
            }
            rawPosMs
        }
        val durMs = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
        if (!force && posMs == lastEmittedPosMs && durMs == lastEmittedDurMs) {
            return
        }
        lastEmittedPosMs = posMs
        lastEmittedDurMs = durMs
        emitEvent(
            mapOf(
                "type" to "position",
                "positionMs" to posMs,
                "durationMs" to durMs,
                "bufferedMs" to player.bufferedPosition.coerceAtLeast(0L),
            ),
        )
    }

    private val positionTicker = object : Runnable {
        override fun run() {
            val player = exoPlayer ?: run {
                tickerRunning = false
                return
            }
            emitPositionSnapshot(player)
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

    /** Factory registered on `FlutterEngine.platformViewsController` for HDR `SurfaceView`. */
    fun createSurfaceViewFactory(): PlatformViewFactory {
        return object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
            override fun create(ctx: Context, viewId: Int, args: Any?): PlatformView {
                return Media3SurfacePlatformView(ctx, this@Media3PlayerController)
            }
        }
    }

    internal fun attachSurfaceContainer(container: AspectSurfaceContainer, surfaceView: SurfaceView) {
        activeSurfaceContainer = container
        activeSurfaceView = surfaceView
        surfaceView.keepScreenOn = keepScreenOnActive
        container.updateVideoMetrics(videoWidth, videoHeight, fitMode)
        container.updateBitmapCues(lastBitmapCues)
        val player = exoPlayer
        if (player != null) {
            player.setVideoSurfaceView(surfaceView)
        }
        setFlutterSurfaceHidden(true)
    }

    internal fun detachSurfaceContainer(
        container: AspectSurfaceContainer,
        surfaceView: SurfaceView,
        restoringFlutterSurface: Boolean = false,
    ) {
        if (activeSurfaceView === surfaceView) {
            exoPlayer?.clearVideoSurfaceView(surfaceView)
            activeSurfaceView = null
        }
        if (activeSurfaceContainer === container) {
            activeSurfaceContainer = null
        }
        if (restoringFlutterSurface) {
            setFlutterSurfaceHidden(false)
        }
        // Only bind fallback GPU texture when native SurfaceView mode is unsupported.
        // Never silently re-attach decoding to a hidden SurfaceProducer on backgrounding.
        if (!surfaceViewSupported) {
            surfaceProducer?.let { producer ->
                exoPlayer?.setVideoSurface(producer.surface)
            }
        }
    }

    private fun updateKeepScreenOn(keepOn: Boolean) {
        if (keepOn == keepScreenOnActive) return
        keepScreenOnActive = keepOn
        val act = activityRef.get()
        mainHandler.post {
            activeSurfaceView?.keepScreenOn = keepOn
            val win = act?.window ?: return@post
            if (keepOn) {
                win.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                win.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    private fun findFlutterSurfaceView(root: View?): FlutterSurfaceView? {
        if (root is FlutterSurfaceView) return root
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                findFlutterSurfaceView(root.getChildAt(i))?.let { return it }
            }
        }
        return null
    }

    private fun hasFlutterImageView(root: View?): Boolean {
        if (root is FlutterImageView) return true
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                if (hasFlutterImageView(root.getChildAt(i))) return true
            }
        }
        return false
    }

    /**
     * Breaks the Android TV HWC2 `Client(Z=0) -> Device(Z=1) -> Client(Z=2)`
     * black-screen sandwich on letterboxed 4K HDR videos (e.g. 2.39:1 `1917`).
     *
     * During Hybrid Composition, Flutter moves UI drawing to `FlutterImageView`
     * (`Z=2`) and pauses `FlutterSurfaceView` (`Z=0`), but leaves the paused
     * `FlutterSurfaceView` visible with a stale opaque RGBA buffer. When a
     * letterboxed `DEVICE` video layer exposes top/bottom bars, MStar/TCL HWC2
     * merges `Z=0` + `Z=2` into a single top `ClientTarget` framebuffer that
     * blacks out the video until an Activity pause/resume destroys `Z=0`'s
     * buffer. Hiding the paused `FlutterSurfaceView` once `FlutterImageView` is
     * mounted immediately removes the stale buffer, and restoring `View.VISIBLE`
     * on PlatformView disposal / release seamlessly resumes normal UI rendering.
     */
    internal fun setFlutterSurfaceHidden(hidden: Boolean) {
        val act = activityRef.get() ?: return
        if (!hidden) {
            hideFlutterSurfaceRetries = 0
            val restore = Runnable {
                val fsv = hiddenFlutterSurfaceRef?.get()
                    ?: findFlutterSurfaceView(act.window?.decorView)
                hiddenFlutterSurfaceRef = null
                if (fsv != null && fsv.visibility != View.VISIBLE) {
                    fsv.visibility = View.VISIBLE
                }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) {
                restore.run()
            } else {
                mainHandler.post(restore)
            }
            return
        }
        hideFlutterSurfaceRetries = 0
        fun attemptHide() {
            if (activeSurfaceView == null) return
            val decor = act.window?.decorView ?: return
            if (!hasFlutterImageView(decor)) {
                if (hideFlutterSurfaceRetries < 12) {
                    hideFlutterSurfaceRetries += 1
                    mainHandler.postDelayed({ attemptHide() }, 40L)
                }
                return
            }
            val fsv = hiddenFlutterSurfaceRef?.get()
                ?: findFlutterSurfaceView(decor)
                ?: return
            hiddenFlutterSurfaceRef = WeakReference(fsv)
            if (fsv.visibility == View.VISIBLE) {
                fsv.visibility = View.INVISIBLE
            }
        }
        mainHandler.post { attemptHide() }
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
                val startPositionMs = (call.argument<Number>("startPositionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                if (url.isBlank()) {
                    result.error("INVALID_ARGS", "url must not be empty", null)
                    return
                }
                try {
                    val textureId = openMedia(url, autoPlay, hwdec, reqBufferMb, startPositionMs)
                    result.success(
                        mapOf(
                            "textureId" to textureId,
                            "useSurfaceView" to surfaceViewSupported,
                        ),
                    )
                } catch (e: Throwable) {
                    result.error("MEDIA3_OPEN_ERROR", e.message ?: e.toString(), null)
                }
            }
            "play" -> {
                exoPlayer?.play()
                updateKeepScreenOn(true)
                result.success(null)
            }
            "pause" -> {
                exoPlayer?.pause()
                updateKeepScreenOn(false)
                result.success(null)
            }
            "seek" -> {
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                lastKnownGoodPositionMs = positionMs
                if (awaitingResumeReady) {
                    pendingResumePositionMs = positionMs
                }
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
                val mode = call.argument<String>("mode") ?: "contain"
                fitMode = mode
                mainHandler.post {
                    activeSurfaceContainer?.updateVideoMetrics(videoWidth, videoHeight, fitMode)
                }
                result.success(null)
            }
            "setHardwareDecode" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                if (enabled != hardwareDecode) {
                    hardwareDecode = enabled
                    val activeUrl = currentUrl
                    val player = exoPlayer
                    if (activeUrl != null && player != null) {
                        val pos = captureResumePosition(player)
                        val shouldPlay = player.playWhenReady
                        pendingResumePositionMs = pos
                        awaitingResumeReady = pos > 0L
                        try {
                            val texId = rebuildPlayer(activeUrl, shouldPlay, pos)
                            result.success(
                                mapOf(
                                    "textureId" to texId,
                                    "useSurfaceView" to surfaceViewSupported,
                                ),
                            )
                            return
                        } catch (e: Throwable) {
                            result.error("MEDIA3_HWDEC_ERROR", e.message ?: e.toString(), null)
                            return
                        }
                    }
                }
                result.success(
                    mapOf(
                        "textureId" to surfaceProducer?.id(),
                        "useSurfaceView" to surfaceViewSupported,
                    ),
                )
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
                // Media3 ExoPlayer does not support dynamic runtime subtitle timing offsets.
                result.success(false)
            }
            "dispose" -> {
                releaseInternal()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun captureResumePosition(player: ExoPlayer?): Long {
        val rawPos = if (
            player != null &&
            player.playbackState == Player.STATE_READY &&
            !awaitingResumeReady
        ) {
            player.currentPosition.coerceAtLeast(0L)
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

    private fun displaySupportsHdr(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val act = activityRef.get() ?: return false
        val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            act.display
        } else {
            @Suppress("DEPRECATION")
            act.windowManager?.defaultDisplay
        } ?: return false
        return try {
            display.isHdr && (display.hdrCapabilities?.supportedHdrTypes?.isNotEmpty() == true)
        } catch (_: Throwable) {
            false
        }
    }

    private fun setWindowHdrMode(enableHdr: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val act = activityRef.get() ?: return
        val wantHdr = enableHdr && surfaceViewSupported && displaySupportsHdr()
        if (wantHdr == hdrModeActive) return
        hdrModeActive = wantHdr
        act.runOnUiThread {
            try {
                val attrs = act.window.attributes
                attrs.colorMode = if (wantHdr) {
                    ActivityInfo.COLOR_MODE_HDR
                } else {
                    ActivityInfo.COLOR_MODE_DEFAULT
                }
                act.window.attributes = attrs
            } catch (_: Throwable) {
                // Ignore devices that disallow colorMode override.
            }
        }
    }

    private fun openMedia(
        url: String,
        autoPlay: Boolean,
        hwdec: Boolean,
        reqBufferMb: Int,
        startPositionMs: Long = 0L,
    ): Long? {
        hardwareDecode = hwdec
        bufferMb = reqBufferMb
        currentUrl = url
        currentExternalSubs.clear()
        lastKnownGoodPositionMs = startPositionMs
        pendingResumePositionMs = startPositionMs
        awaitingResumeReady = startPositionMs > 0L
        lastEmittedPosMs = -1L
        lastEmittedDurMs = -1L
        videoWidth = 0
        videoHeight = 0
        return rebuildPlayer(url, autoPlay, startPositionMs)
    }

    private fun rebuildPlayer(url: String, autoPlay: Boolean, startPositionMs: Long): Long? {
        stopTicker()
        exoPlayer?.release()
        exoPlayer = null
        lastTracks = Tracks.EMPTY

        // Lazily allocate SurfaceProducer ONLY when native SurfaceView mode is unsupported,
        // avoiding an unused 4K GPU texture allocation during every SurfaceView playback.
        val producer = if (!surfaceViewSupported) {
            surfaceProducer ?: textureRegistry.createSurfaceProducer().also {
                surfaceProducer = it
            }
        } else {
            null
        }

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setUserAgent("Orbis-Media3/3.0.0")

        val mediaSourceFactory = DefaultMediaSourceFactory(context)
            .setDataSourceFactory(httpFactory)

        // Use NextRenderersFactory (FFmpeg audio/video extension) with EXTENSION_RENDERER_MODE_ON
        // so hardware codecs / HDMI passthrough remain preferred, while unsupported lossless audio
        // codecs (Dolby TrueHD, MLP, DTS/DTS-HD, AC3/EAC3) decode natively in FFmpeg with zero fallback.
        // On SDR-only displays (or 8-bit Texture fallback), also request Android 12+ hardware
        // HDR->SDR tone mapping so HDR streams stay vivid instead of washed out.
        val requestSdrToneMap = !(surfaceViewSupported && displaySupportsHdr())
        val renderersFactory = if (requestSdrToneMap) {
            object : NextRenderersFactory(context) {
                override fun buildVideoRenderers(
                    ctx: Context,
                    extensionRendererMode: Int,
                    mediaCodecSelector: MediaCodecSelector,
                    enableDecoderFallback: Boolean,
                    eventHandler: Handler,
                    eventListener: VideoRendererEventListener,
                    allowedVideoJoiningTimeMs: Long,
                    out: ArrayList<Renderer>,
                ) {
                    val videoRenderer = object : MediaCodecVideoRenderer(
                        ctx,
                        codecAdapterFactory,
                        mediaCodecSelector,
                        allowedVideoJoiningTimeMs,
                        enableDecoderFallback,
                        eventHandler,
                        eventListener,
                        MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY,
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
                }
            }
        } else {
            NextRenderersFactory(context)
        }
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

        // Guard Dalvik heap against 4K UHD BluRay OOMs on 32-bit Android TVs.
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
        player.playbackParameters = PlaybackParameters(playbackRate)
        player.volume = playbackVolume

        if (producer != null) {
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    if (activeSurfaceView == null) {
                        exoPlayer?.setVideoSurface(producer.surface)
                    }
                }

                override fun onSurfaceCleanup() {
                    if (activeSurfaceView == null) {
                        exoPlayer?.setVideoSurface(null)
                    }
                }
            })
        }

        val nativeSurfaceView = activeSurfaceView
        if (surfaceViewSupported && nativeSurfaceView != null) {
            player.setVideoSurfaceView(nativeSurfaceView)
        } else if (producer != null) {
            player.setVideoSurface(producer.surface)
        }

        player.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(size: VideoSize) {
                if (size.width > 0 && size.height > 0) {
                    videoWidth = size.width
                    videoHeight = size.height
                    producer?.setSize(size.width, size.height)
                    mainHandler.post {
                        activeSurfaceContainer?.updateVideoMetrics(size.width, size.height, fitMode)
                    }
                    emitEvent(
                        mapOf(
                            "type" to "videoSize",
                            "width" to size.width,
                            "height" to size.height,
                        ),
                    )
                }
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> {
                        updateKeepScreenOn(player.playWhenReady)
                        emitState("opening")
                    }
                    Player.STATE_READY -> {
                        if (awaitingResumeReady) {
                            val target = pendingResumePositionMs
                            val actual = player.currentPosition.coerceAtLeast(0L)
                            awaitingResumeReady = false
                            pendingResumePositionMs = 0L
                            if (target > 1_500L && abs(actual - target) > 1_500L) {
                                player.seekTo(target)
                            } else if (actual > 0L) {
                                lastKnownGoodPositionMs = actual
                            }
                        }
                        updateKeepScreenOn(player.isPlaying || player.playWhenReady)
                        emitPositionSnapshot(player, force = true)
                        emitState(if (player.isPlaying) "playing" else "paused")
                        if (player.isPlaying) startTicker() else stopTicker()
                    }
                    Player.STATE_ENDED -> {
                        stopTicker()
                        updateKeepScreenOn(false)
                        emitPositionSnapshot(player, force = true)
                        emitState("completed")
                    }
                    Player.STATE_IDLE -> {
                        stopTicker()
                        updateKeepScreenOn(false)
                        emitState("idle")
                    }
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                updateKeepScreenOn(isPlaying)
                if (isPlaying) {
                    startTicker()
                } else {
                    stopTicker()
                }
                if (player.playbackState == Player.STATE_READY) {
                    emitPositionSnapshot(player, force = true)
                    emitState(if (isPlaying) "playing" else "paused")
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                lastTracks = tracks
                var streamIsHdr = false
                for (group in tracks.groups) {
                    if (group.type == C.TRACK_TYPE_VIDEO) {
                        for (i in 0 until group.length) {
                            if (group.isTrackSelected(i) &&
                                ColorInfo.isTransferHdr(group.getTrackFormat(i).colorInfo)
                            ) {
                                streamIsHdr = true
                                break
                            }
                        }
                    }
                }
                setWindowHdrMode(streamIsHdr)
                emitTracks(tracks)
            }

            override fun onCues(cueGroup: CueGroup) {
                val bitmapCues = cueGroup.cues.filter { it.bitmap != null }
                lastBitmapCues = bitmapCues
                activeSurfaceContainer?.updateBitmapCues(bitmapCues)
                val text = cueGroup.cues
                    .mapNotNull { it.text?.toString()?.trim() }
                    .filter { it.isNotEmpty() }
                    .joinToString("\n")
                emitEvent(mapOf("type" to "subtitleCue", "text" to text))
            }

            override fun onPlayerError(error: PlaybackException) {
                updateKeepScreenOn(false)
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
        if (autoPlay) {
            startTicker()
        }

        return producer?.id()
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

        val pos = captureResumePosition(player)
        val shouldPlay = player.playWhenReady
        pendingResumePositionMs = pos
        awaitingResumeReady = pos > 0L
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
            lastBitmapCues = emptyList()
            activeSurfaceContainer?.updateBitmapCues(emptyList())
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
        updateKeepScreenOn(false)
        setFlutterSurfaceHidden(false)
        setWindowHdrMode(false)
        activeSurfaceView?.let { exoPlayer?.clearVideoSurfaceView(it) }
        activeSurfaceContainer?.updateBitmapCues(emptyList())
        lastBitmapCues = emptyList()
        activeSurfaceView = null
        activeSurfaceContainer = null
        exoPlayer?.setVideoSurface(null)
        exoPlayer?.release()
        exoPlayer = null
        lastTracks = Tracks.EMPTY
        currentUrl = null
        currentExternalSubs.clear()
        lastKnownGoodPositionMs = 0L
        pendingResumePositionMs = 0L
        awaitingResumeReady = false
        lastEmittedPosMs = -1L
        lastEmittedDurMs = -1L
        surfaceProducer?.setCallback(null)
        surfaceProducer?.release()
        surfaceProducer = null
    }

    fun destroy() {
        releaseInternal()
        mainHandler.removeCallbacksAndMessages(null)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    companion object {
        const val METHOD_CHANNEL = "com.orbis.orbis/media3_player"
        const val EVENT_CHANNEL = "com.orbis.orbis/media3_events"
        const val SURFACE_VIEW_TYPE = "com.orbis.orbis/media3_surface"
    }
}

/**
 * Lightweight native Canvas overlay that renders Blu-ray PGS and DVD VobSub
 * graphical bitmap cues (`Cue.bitmap`) directly above the hardware `SurfaceView`
 * with strict viewport clamping so subtitles never clip off-screen on 1080p TVs.
 */
internal class BitmapSubtitleOverlayView(context: Context) : View(context) {
    private var cues: List<Cue> = emptyList()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val dstRect = Rect()

    init {
        setWillNotDraw(false)
        isClickable = false
        isFocusable = false
    }

    fun setBitmapCues(next: List<Cue>) {
        if (cues.isEmpty() && next.isEmpty()) return
        cues = next
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (cues.isEmpty() || width <= 0 || height <= 0) return
        val parentW = width.toFloat()
        val parentH = height.toFloat()
        val safeMargin = (parentH * 0.02f).roundToInt()

        for (cue in cues) {
            val bmp = cue.bitmap ?: continue
            if (bmp.isRecycled || bmp.width <= 0 || bmp.height <= 0) continue

            val drawW = if (cue.size != Cue.DIMEN_UNSET && cue.size > 0f) {
                (parentW * cue.size).roundToInt()
            } else {
                (bmp.width * (parentW / 1920f)).roundToInt()
            }.coerceIn(1, width)

            val drawH = if (cue.bitmapHeight != Cue.DIMEN_UNSET && cue.bitmapHeight > 0f) {
                (parentH * cue.bitmapHeight).roundToInt()
            } else {
                (drawW * (bmp.height.toFloat() / bmp.width.toFloat())).roundToInt()
            }.coerceIn(1, height)

            val rawX = if (cue.position != Cue.DIMEN_UNSET) {
                (parentW * cue.position).roundToInt()
            } else {
                (width - drawW) / 2
            }
            val anchoredLeft = when (cue.positionAnchor) {
                Cue.ANCHOR_TYPE_END -> rawX - drawW
                Cue.ANCHOR_TYPE_MIDDLE -> rawX - drawW / 2
                else -> rawX
            }

            val rawY = if (cue.line != Cue.DIMEN_UNSET && cue.lineType == Cue.LINE_TYPE_FRACTION) {
                (parentH * cue.line).roundToInt()
            } else {
                (parentH * 0.90f).roundToInt() - drawH
            }
            val anchoredTop = when (cue.lineAnchor) {
                Cue.ANCHOR_TYPE_END -> rawY - drawH
                Cue.ANCHOR_TYPE_MIDDLE -> rawY - drawH / 2
                else -> rawY
            }

            val maxLeft = (width - drawW).coerceAtLeast(0)
            val maxTop = (height - drawH - safeMargin).coerceAtLeast(0)
            val left = anchoredLeft.coerceIn(0, maxLeft)
            val top = anchoredTop.coerceIn(0, maxTop)
            dstRect.set(left, top, left + drawW, top + drawH)
            canvas.drawBitmap(bmp, null, dstRect, paint)
        }
    }
}

/**
 * Aspect-ratio-aware `FrameLayout` holding a hardware `SurfaceView` for true
 * 10-bit HWC HDR video passthrough without Flutter texture-copy washout, plus a
 * sibling [BitmapSubtitleOverlayView] for PGS/VobSub graphical subtitles.
 */
internal class AspectSurfaceContainer(context: Context) : FrameLayout(context) {
    val surfaceView: SurfaceView = SurfaceView(context)
    val bitmapSubtitleOverlay: BitmapSubtitleOverlayView = BitmapSubtitleOverlayView(context)
    private var videoW: Int = 0
    private var videoH: Int = 0
    private var fitMode: String = "contain"

    init {
        setBackgroundColor(Color.BLACK)
        clipChildren = true
        addView(
            surfaceView,
            LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
        addView(
            bitmapSubtitleOverlay,
            LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
    }

    fun updateBitmapCues(cues: List<Cue>) {
        bitmapSubtitleOverlay.setBitmapCues(cues)
    }

    fun updateVideoMetrics(width: Int, height: Int, mode: String) {
        if (videoW == width && videoH == height && fitMode == mode) return
        videoW = width
        videoH = height
        fitMode = mode
        requestLayout()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        val containerW = measuredWidth
        val containerH = measuredHeight
        if (containerW <= 0 || containerH <= 0 || videoW <= 0 || videoH <= 0 || fitMode == "fill") {
            surfaceView.measure(
                MeasureSpec.makeMeasureSpec(containerW, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(containerH, MeasureSpec.EXACTLY),
            )
            return
        }
        val videoAspect = videoW.toFloat() / videoH.toFloat()
        val containerAspect = containerW.toFloat() / containerH.toFloat()
        val targetW: Int
        val targetH: Int
        if (fitMode == "cover") {
            if (videoAspect > containerAspect) {
                targetH = containerH
                targetW = (containerH * videoAspect).roundToInt()
            } else {
                targetW = containerW
                targetH = (containerW / videoAspect).roundToInt()
            }
        } else {
            // contain (default)
            if (videoAspect > containerAspect) {
                targetW = containerW
                targetH = (containerW / videoAspect).roundToInt()
            } else {
                targetH = containerH
                targetW = (containerH * videoAspect).roundToInt()
            }
        }
        surfaceView.measure(
            MeasureSpec.makeMeasureSpec(targetW.coerceAtLeast(1), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(targetH.coerceAtLeast(1), MeasureSpec.EXACTLY),
        )
    }
}

internal class Media3SurfacePlatformView(
    context: Context,
    private val controller: Media3PlayerController,
) : PlatformView {
    private val container = AspectSurfaceContainer(context)
    private val holderCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            controller.attachSurfaceContainer(container, container.surfaceView)
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            // Surface dimensions are managed by AspectSurfaceContainer.onMeasure.
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            controller.detachSurfaceContainer(container, container.surfaceView)
        }
    }

    init {
        container.surfaceView.holder.addCallback(holderCallback)
        controller.attachSurfaceContainer(container, container.surfaceView)
    }

    override fun getView(): View = container

    override fun dispose() {
        container.surfaceView.holder.removeCallback(holderCallback)
        controller.detachSurfaceContainer(
            container,
            container.surfaceView,
            restoringFlutterSurface = true,
        )
    }
}
