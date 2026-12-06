package com.orbis.orbis

import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var media3Controller: Media3PlayerController? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Real AndroidX Media3 (ExoPlayer) + SurfaceProducer GPU Texture bridge.
        media3Controller?.destroy()
        media3Controller = Media3PlayerController(
            context = applicationContext,
            textureRegistry = flutterEngine.renderer,
            messenger = messenger,
        )

        // 2. Foreground Service bridge (`dataSync`) for screen-off background transfers
        //    plus native Android TV Leanback detection.
        MethodChannel(messenger, "com.orbis.orbis/transfer_service").setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val title = call.argument<String>("title") ?: "Orbis Transfers"
                    val activeCount = call.argument<Int>("activeCount") ?: 1
                    val progress = call.argument<Int>("progress") ?: -1
                    TransferForegroundService.update(applicationContext, title, activeCount, progress)
                    result.success(null)
                }
                "stop" -> {
                    TransferForegroundService.stop(applicationContext)
                    result.success(null)
                }
                "isAndroidTv" -> {
                    val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
                    val isTv = uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                        packageManager.hasSystemFeature("android.software.leanback")
                    result.success(isTv)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        media3Controller?.destroy()
        media3Controller = null
        super.onDestroy()
    }
}
