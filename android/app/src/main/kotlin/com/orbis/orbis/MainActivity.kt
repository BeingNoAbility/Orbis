package com.orbis.orbis

import android.content.Intent
import android.os.Bundle
import com.orbis.orbis.media3.Media3ChannelContract
import com.orbis.orbis.media3.Media3PlayerController
import com.orbis.orbis.platform.ExternalPlayerAndShareBridge
import com.orbis.orbis.platform.InboundShareBridge
import com.orbis.orbis.platform.TransferAndDeviceBridge
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Thin `FlutterActivity` host wiring Orbis's native Android delegates:
 * - [Media3PlayerController] (ExoPlayer + NextLib FFmpeg/libass + HDR `SurfaceView`)
 * - [TransferAndDeviceBridge] (`com.orbis.orbis/transfer_service`)
 * - [ExternalPlayerAndShareBridge] (`com.orbis.orbis/native_file`)
 * - [InboundShareBridge] (cold/warm `ACTION_SEND` & `ACTION_SEND_MULTIPLE` ingestion)
 */
class MainActivity : FlutterActivity() {
    private var media3Controller: Media3PlayerController? = null
    private var transferDeviceBridge: TransferAndDeviceBridge? = null
    private var externalPlayerShareBridge: ExternalPlayerAndShareBridge? = null
    private var inboundShareBridge: InboundShareBridge? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        inboundShareBridge = InboundShareBridge(this)
        super.onCreate(savedInstanceState)
        inboundShareBridge?.handleIntent(intent, isStateRestored = savedInstanceState != null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        inboundShareBridge?.handleIntent(intent, isStateRestored = false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        tearDownEngineBridges()
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val shareBridge = inboundShareBridge ?: InboundShareBridge(this).also {
            inboundShareBridge = it
        }

        val controller = Media3PlayerController(
            context = applicationContext,
            textureRegistry = flutterEngine.renderer,
            messenger = messenger,
            activity = this,
            surfaceViewSupported = true,
        )
        media3Controller = controller
        flutterEngine.platformViewsController.registry.registerViewFactory(
            Media3ChannelContract.SURFACE_VIEW_TYPE,
            controller.createSurfaceViewFactory(),
        )

        transferDeviceBridge = TransferAndDeviceBridge(this, messenger)
        externalPlayerShareBridge = ExternalPlayerAndShareBridge(this, messenger, shareBridge)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        tearDownEngineBridges()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (transferDeviceBridge?.handleActivityResult(requestCode) == true) return
        externalPlayerShareBridge?.handleActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        transferDeviceBridge?.handleRequestPermissionsResult(requestCode)
    }

    override fun onDestroy() {
        tearDownEngineBridges()
        inboundShareBridge?.destroy()
        inboundShareBridge = null
        super.onDestroy()
    }

    private fun tearDownEngineBridges() {
        externalPlayerShareBridge?.destroy()
        externalPlayerShareBridge = null
        transferDeviceBridge?.destroy()
        transferDeviceBridge = null
        media3Controller?.destroy()
        media3Controller = null
    }
}
