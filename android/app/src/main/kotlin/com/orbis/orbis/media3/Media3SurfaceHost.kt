package com.orbis.orbis.media3

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.core.view.isVisible
import androidx.media3.common.text.Cue
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.embedding.android.FlutterImageView
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.plugin.platform.PlatformView
import io.flutter.view.TextureRegistry
import java.lang.ref.WeakReference
import kotlin.math.roundToInt

/**
 * Manages the native Android hardware `SurfaceView` PlatformView (or GPU `SurfaceProducer`
 * fallback), HWC2 `FlutterSurfaceView` black-screen workaround, HDR window color mode,
 * `FLAG_KEEP_SCREEN_ON`, and bitmap subtitle cues.
 */
@OptIn(UnstableApi::class)
internal class Media3SurfaceHost(
    private val activityRef: WeakReference<Activity>,
    private val textureRegistry: TextureRegistry,
    private val mainHandler: Handler,
    val surfaceViewSupported: Boolean,
    private val onViewportChanged: (Int, Int) -> Unit,
    private val currentPlayerProvider: () -> ExoPlayer?,
) {
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var activeSurfaceContainer: AspectSurfaceContainer? = null
    private var activeSurfaceView: SurfaceView? = null
    private var fitMode: String = "contain"
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var lastBitmapCues: List<Cue> = emptyList()
    private var hdrModeActive: Boolean = false
    private var keepScreenOnActive: Boolean = false
    private var hiddenFlutterSurfaceRef: WeakReference<FlutterSurfaceView>? = null
    private var hideFlutterSurfaceRetries: Int = 0
    private var hideFlutterSurfaceGeneration: Long = 0L
    private var pendingHideRunnable: Runnable? = null

    fun currentTextureId(): Long? = surfaceProducer?.id()

    fun ensureFallbackProducer(): TextureRegistry.SurfaceProducer? {
        if (surfaceViewSupported) return null
        return surfaceProducer ?: textureRegistry.createSurfaceProducer().also {
            surfaceProducer = it
        }
    }

    fun bindPlayer(player: ExoPlayer, producer: TextureRegistry.SurfaceProducer?) {
        if (producer != null) {
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    if (activeSurfaceView == null) {
                        currentPlayerProvider()?.setVideoSurface(producer.surface)
                    }
                }

                override fun onSurfaceCleanup() {
                    if (activeSurfaceView == null) {
                        currentPlayerProvider()?.setVideoSurface(null)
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
    }

    /**
     * Unbinds the releasing [player] WITHOUT nulling a still-mounted PlatformView surface,
     * so closing and re-opening playback on the same mounted view never renders a black screen.
     */
    fun unbindPlayer(player: ExoPlayer?) {
        activeSurfaceView?.let { sv -> player?.clearVideoSurfaceView(sv) }
        player?.setVideoSurface(null)
        updateBitmapCues(emptyList())
        videoWidth = 0
        videoHeight = 0
        updateKeepScreenOn(false)
        setWindowHdrMode(false)
    }

    fun attachSurfaceContainer(container: AspectSurfaceContainer, surfaceView: SurfaceView) {
        val alreadyAttached = activeSurfaceContainer === container && activeSurfaceView === surfaceView
        activeSurfaceContainer = container
        activeSurfaceView = surfaceView
        surfaceView.keepScreenOn = keepScreenOnActive
        container.onVideoViewportChanged = { w, h -> onViewportChanged(w, h) }
        container.updateVideoMetrics(videoWidth, videoHeight, fitMode)
        container.updateBitmapCues(lastBitmapCues)
        currentPlayerProvider()?.setVideoSurfaceView(surfaceView)
        val measuredW = surfaceView.measuredWidth.takeIf { it > 0 } ?: container.measuredWidth
        val measuredH = surfaceView.measuredHeight.takeIf { it > 0 } ?: container.measuredHeight
        if (measuredW > 0 && measuredH > 0) {
            onViewportChanged(measuredW, measuredH)
        }
        if (!alreadyAttached || hiddenFlutterSurfaceRef?.get()?.isVisible == true) {
            setFlutterSurfaceHidden(true)
        }
    }

    fun detachSurfaceContainer(
        container: AspectSurfaceContainer,
        surfaceView: SurfaceView,
        restoringFlutterSurface: Boolean = false,
    ) {
        container.onVideoViewportChanged = null
        if (activeSurfaceView === surfaceView) {
            currentPlayerProvider()?.clearVideoSurfaceView(surfaceView)
            activeSurfaceView = null
        }
        if (activeSurfaceContainer === container) {
            activeSurfaceContainer = null
        }
        if (restoringFlutterSurface) {
            setFlutterSurfaceHidden(false)
        }
        if (!surfaceViewSupported) {
            surfaceProducer?.let { producer ->
                currentPlayerProvider()?.setVideoSurface(producer.surface)
            }
        }
    }

    fun updateVideoSize(width: Int, height: Int) {
        videoWidth = width
        videoHeight = height
        surfaceProducer?.setSize(width, height)
        runOnMain { activeSurfaceContainer?.updateVideoMetrics(width, height, fitMode) }
    }

    fun updateFitMode(mode: String) {
        fitMode = mode
        runOnMain { activeSurfaceContainer?.updateVideoMetrics(videoWidth, videoHeight, fitMode) }
    }

    fun updateBitmapCues(cues: List<Cue>) {
        lastBitmapCues = cues
        activeSurfaceContainer?.updateBitmapCues(cues)
    }

    fun updateKeepScreenOn(keepOn: Boolean) {
        if (keepOn == keepScreenOnActive) return
        keepScreenOnActive = keepOn
        val act = activityRef.get()
        runOnMain {
            activeSurfaceView?.keepScreenOn = keepOn
            val win = act?.window ?: return@runOnMain
            if (keepOn) {
                win.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                win.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    fun displaySupportsHdr(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val act = activityRef.get() ?: return false
        val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            act.display
        } else {
            @Suppress("DEPRECATION")
            act.windowManager?.defaultDisplay
        } ?: return false
        return try {
            val hasHdrTypes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                display.mode.supportedHdrTypes.isNotEmpty()
            } else {
                @Suppress("DEPRECATION")
                display.hdrCapabilities?.supportedHdrTypes?.isNotEmpty() == true
            }
            display.isHdr && hasHdrTypes
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed to query display HDR capabilities", e)
            false
        }
    }

    fun setWindowHdrMode(enableHdr: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val act = activityRef.get() ?: return
        val wantHdr = enableHdr && surfaceViewSupported && displaySupportsHdr()
        if (wantHdr == hdrModeActive) return
        act.runOnUiThread {
            try {
                val attrs = act.window.attributes
                attrs.colorMode = if (wantHdr) {
                    ActivityInfo.COLOR_MODE_HDR
                } else {
                    ActivityInfo.COLOR_MODE_DEFAULT
                }
                act.window.attributes = attrs
                hdrModeActive = wantHdr
            } catch (e: RuntimeException) {
                Log.w(TAG, "Failed to set window HDR colorMode=$wantHdr", e)
            }
        }
    }

    fun setFlutterSurfaceHidden(hidden: Boolean) {
        val act = activityRef.get() ?: return
        hideFlutterSurfaceGeneration += 1
        pendingHideRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingHideRunnable = null
        if (!hidden) {
            hideFlutterSurfaceRetries = 0
            runOnMain {
                val fsv = hiddenFlutterSurfaceRef?.get()
                    ?: findFlutterSurfaceView(act.window?.decorView)
                hiddenFlutterSurfaceRef = null
                if (fsv != null && !fsv.isVisible) {
                    fsv.visibility = View.VISIBLE
                }
            }
            return
        }
        hideFlutterSurfaceRetries = 0
        val expectedGen = hideFlutterSurfaceGeneration
        lateinit var attemptHide: Runnable
        attemptHide = Runnable {
            if (hideFlutterSurfaceGeneration != expectedGen) return@Runnable
            pendingHideRunnable = null
            if (activeSurfaceView == null) return@Runnable
            val decor = act.window?.decorView ?: return@Runnable
            if (!hasFlutterImageView(decor)) {
                if (hideFlutterSurfaceRetries < 12) {
                    hideFlutterSurfaceRetries += 1
                    pendingHideRunnable = attemptHide
                    mainHandler.postDelayed(attemptHide, 40L)
                }
                return@Runnable
            }
            val fsv = hiddenFlutterSurfaceRef?.get()
                ?: findFlutterSurfaceView(decor)
                ?: return@Runnable
            hiddenFlutterSurfaceRef = WeakReference(fsv)
            if (fsv.isVisible) {
                fsv.visibility = View.INVISIBLE
            }
        }
        pendingHideRunnable = attemptHide
        mainHandler.post(attemptHide)
    }

    fun destroy(player: ExoPlayer?) {
        unbindPlayer(player)
        setFlutterSurfaceHidden(false)
        activeSurfaceContainer?.onVideoViewportChanged = null
        activeSurfaceView = null
        activeSurfaceContainer = null
        surfaceProducer?.setCallback(null)
        surfaceProducer?.release()
        surfaceProducer = null
        activityRef.get()?.runOnUiThread {
            try {
                activityRef.get()?.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } catch (e: RuntimeException) {
                Log.w(TAG, "Failed to clear FLAG_KEEP_SCREEN_ON during destroy", e)
            }
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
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

    companion object {
        private const val TAG = "Media3SurfaceHost"
    }
}

/**
 * Native Canvas overlay rendering Blu-ray PGS and DVD VobSub graphical bitmap cues
 * (`Cue.bitmap`) above the hardware `SurfaceView` with strict viewport clamping.
 */
internal class BitmapSubtitleOverlayView(context: Context) : View(context) {
    private var cues: List<Cue> = emptyList()
    private var referenceVideoWidth: Int = 1920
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

    fun setReferenceVideoWidth(videoWidth: Int) {
        val next = if (videoWidth > 0) videoWidth else 1920
        if (referenceVideoWidth != next) {
            referenceVideoWidth = next
            if (cues.isNotEmpty()) invalidate()
        }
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
                (bmp.width * (parentW / referenceVideoWidth.toFloat())).roundToInt()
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
            val hasExplicitLine =
                cue.line != Cue.DIMEN_UNSET && cue.lineType == Cue.LINE_TYPE_FRACTION
            val maxTop = (height - drawH - if (hasExplicitLine) 0 else safeMargin).coerceAtLeast(0)
            val left = anchoredLeft.coerceIn(0, maxLeft)
            val top = anchoredTop.coerceIn(0, maxTop)
            dstRect.set(left, top, left + drawW, top + drawH)
            canvas.drawBitmap(bmp, null, dstRect, paint)
        }
    }
}

/**
 * Aspect-ratio-aware `FrameLayout` hosting a hardware `SurfaceView` and a sibling
 * [BitmapSubtitleOverlayView]. Reports viewport dimensions from `onLayout` (never `onMeasure`).
 */
internal class AspectSurfaceContainer(context: Context) : FrameLayout(context) {
    val surfaceView: SurfaceView = SurfaceView(context)
    val bitmapSubtitleOverlay: BitmapSubtitleOverlayView = BitmapSubtitleOverlayView(context)
    var onVideoViewportChanged: ((Int, Int) -> Unit)? = null
    private var videoW: Int = 0
    private var videoH: Int = 0
    private var fitMode: String = "contain"
    private var lastReportedW: Int = 0
    private var lastReportedH: Int = 0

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
        bitmapSubtitleOverlay.setReferenceVideoWidth(width)
        requestLayout()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        val containerW = measuredWidth
        val containerH = measuredHeight
        if (containerW <= 0 || containerH <= 0 || videoW <= 0 || videoH <= 0 || fitMode == "fill") {
            val wSpec = MeasureSpec.makeMeasureSpec(containerW, MeasureSpec.EXACTLY)
            val hSpec = MeasureSpec.makeMeasureSpec(containerH, MeasureSpec.EXACTLY)
            surfaceView.measure(wSpec, hSpec)
            bitmapSubtitleOverlay.measure(wSpec, hSpec)
            return
        }
        val videoAspect = videoW.toFloat() / videoH.toFloat()
        val containerAspect = containerW.toFloat() / containerH.toFloat()
        val (targetW, targetH) = if (fitMode == "cover") {
            if (videoAspect > containerAspect) {
                (containerH * videoAspect).roundToInt() to containerH
            } else {
                containerW to (containerW / videoAspect).roundToInt()
            }
        } else {
            if (videoAspect > containerAspect) {
                containerW to (containerW / videoAspect).roundToInt()
            } else {
                (containerH * videoAspect).roundToInt() to containerH
            }
        }
        val wSpec = MeasureSpec.makeMeasureSpec(targetW.coerceAtLeast(1), MeasureSpec.EXACTLY)
        val hSpec = MeasureSpec.makeMeasureSpec(targetH.coerceAtLeast(1), MeasureSpec.EXACTLY)
        surfaceView.measure(wSpec, hSpec)
        bitmapSubtitleOverlay.measure(wSpec, hSpec)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        val w = surfaceView.measuredWidth
        val h = surfaceView.measuredHeight
        if (w > 0 && h > 0 && (w != lastReportedW || h != lastReportedH)) {
            lastReportedW = w
            lastReportedH = h
            onVideoViewportChanged?.invoke(w, h)
        }
    }
}

internal class Media3SurfacePlatformView(
    context: Context,
    private val surfaceHost: Media3SurfaceHost,
    private val onViewportChanged: (Int, Int) -> Unit,
) : PlatformView {
    private val container = AspectSurfaceContainer(context)
    private val holderCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            surfaceHost.attachSurfaceContainer(container, container.surfaceView)
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            if (width > 0 && height > 0) {
                onViewportChanged(width, height)
            }
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            surfaceHost.detachSurfaceContainer(container, container.surfaceView)
        }
    }

    init {
        container.surfaceView.holder.addCallback(holderCallback)
        surfaceHost.attachSurfaceContainer(container, container.surfaceView)
    }

    override fun getView(): View = container

    override fun dispose() {
        container.surfaceView.holder.removeCallback(holderCallback)
        surfaceHost.detachSurfaceContainer(
            container,
            container.surfaceView,
            restoringFlutterSurface = true,
        )
    }
}
