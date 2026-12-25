package com.orbis.orbis.platform

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.edit
import androidx.core.net.toUri
import com.orbis.orbis.BuildConfig
import com.orbis.orbis.TransferForegroundService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Handles `com.orbis.orbis/transfer_service`:
 * - Foreground transfer service updates (with Dart-localized `title` & `subtitle`)
 * - Android TV / Leanback detection
 * - All-Files storage permission checks and requests
 * - Per-window brightness (OEM max-scale aware) & hardware media volume controls
 */
internal class TransferAndDeviceBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private var pendingStoragePermResult: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> {
                val title = call.argument<String>("title") ?: "Orbis"
                val subtitle = call.argument<String>("subtitle")
                val activeCount = call.argument<Int>("activeCount") ?: 1
                val progress = call.argument<Int>("progress") ?: -1
                ensureNotificationPermissionRequested()
                TransferForegroundService.update(
                    context = activity.applicationContext,
                    title = title,
                    subtitle = subtitle,
                    activeCount = activeCount,
                    progress = progress,
                )
                result.success(null)
            }
            "stop" -> {
                TransferForegroundService.stop(activity.applicationContext)
                result.success(null)
            }
            "isAndroidTv" -> result.success(isAndroidTv())
            "allowManualUpdateCheck" -> result.success(BuildConfig.ALLOW_MANUAL_UPDATE_CHECK)
            "getDistributionFlavor" -> result.success(BuildConfig.FLAVOR)
            "hasAllFilesPermission" -> result.success(hasAllFilesAccess())
            "requestAllFilesPermission" -> requestAllFilesAccess(result)
            "getScreenBrightness" -> result.success(readScreenBrightness())
            "setScreenBrightness" -> {
                val value = call.argument<Double>("value") ?: -1.0
                activity.runOnUiThread {
                    val attrs = activity.window.attributes
                    attrs.screenBrightness = if (value < 0.0) {
                        WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    } else {
                        value.toFloat().coerceIn(0.02f, 1.0f)
                    }
                    activity.window.attributes = attrs
                }
                result.success(null)
            }
            "getMediaVolume" -> result.success(readMediaVolume())
            "setMediaVolume" -> {
                val value = (call.argument<Double>("value") ?: 0.5).coerceIn(0.0, 1.0)
                val audio = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                if (audio != null) {
                    val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                    val target = (value * max).toInt().coerceIn(0, max)
                    audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun handleActivityResult(requestCode: Int): Boolean {
        if (requestCode != REQ_ALL_FILES_ACCESS) return false
        val callback = pendingStoragePermResult ?: return true
        pendingStoragePermResult = null
        callback.success(hasAllFilesAccess())
        return true
    }

    fun handleRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQ_LEGACY_STORAGE) return false
        val callback = pendingStoragePermResult ?: return true
        pendingStoragePermResult = null
        callback.success(hasAllFilesAccess())
        return true
    }

    fun destroy() {
        pendingStoragePermResult?.let { stale ->
            try {
                stale.success(false)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring stale storage permission reply on detached engine", e)
            }
        }
        pendingStoragePermResult = null
        channel.setMethodCallHandler(null)
    }

    private fun isAndroidTv(): Boolean = isAndroidTv(activity)

    private fun ensureNotificationPermissionRequested() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || isAndroidTv()) return
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val prefs = activity.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (prefs.getBoolean(KEY_NOTIF_PERM_REQUESTED, false)) {
            return
        }
        prefs.edit { putBoolean(KEY_NOTIF_PERM_REQUESTED, true) }
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_POST_NOTIFICATIONS,
            )
        } catch (e: RuntimeException) {
            Log.w(TAG, "Unable to prompt for POST_NOTIFICATIONS right now", e)
        }
    }

    private fun hasAllFilesAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            android.os.Environment.isExternalStorageManager()
        } else {
            val readOk = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
            val writeOk = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
            readOk && writeOk
        }
    }

    private fun requestAllFilesAccess(result: MethodChannel.Result) {
        if (hasAllFilesAccess()) {
            result.success(true)
            return
        }
        pendingStoragePermResult?.success(false)
        pendingStoragePermResult = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    "package:${activity.packageName}".toUri(),
                )
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQ_ALL_FILES_ACCESS)
            } catch (e: RuntimeException) {
                Log.w(TAG, "Per-app All Files settings unavailable; falling back to global settings", e)
                try {
                    val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(fallback, REQ_ALL_FILES_ACCESS)
                } catch (fallbackErr: RuntimeException) {
                    Log.w(TAG, "All Files Access settings unavailable", fallbackErr)
                    pendingStoragePermResult = null
                    result.success(false)
                }
            }
        } else {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE,
                ),
                REQ_LEGACY_STORAGE,
            )
        }
    }

    private fun readScreenBrightness(): Double {
        val attrs = activity.window.attributes
        var value = attrs.screenBrightness.toDouble()
        if (value < 0.0) {
            val maxScale = resolveSystemMaxBrightness().toDouble()
            val sys = try {
                Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS)
            } catch (e: Settings.SettingNotFoundException) {
                Log.w(TAG, "SCREEN_BRIGHTNESS system setting unavailable", e)
                (maxScale * 0.5).toInt()
            }
            value = (sys / maxScale).coerceIn(0.02, 1.0)
        }
        return value.coerceIn(0.02, 1.0)
    }

    @SuppressLint("DiscouragedApi")
    private fun resolveSystemMaxBrightness(): Int {
        return try {
            val res = activity.resources
            val id = res.getIdentifier("config_screenBrightnessSettingMaximum", "integer", "android")
            if (id != 0) res.getInteger(id).coerceAtLeast(255) else 255
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed reading system max brightness resource", e)
            255
        }
    }

    private fun readMediaVolume(): Double {
        val audio = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return 0.5
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val cur = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        return (cur.toDouble() / max.toDouble()).coerceIn(0.0, 1.0)
    }

    companion object {
        private const val TAG = "TransferDeviceBridge"
        const val CHANNEL_NAME = "com.orbis.orbis/transfer_service"
        private const val PREFS_NAME = "orbis_android_prefs"
        private const val KEY_NOTIF_PERM_REQUESTED = "notif_perm_requested"
        private const val REQ_ALL_FILES_ACCESS = 4102
        private const val REQ_LEGACY_STORAGE = 4103
        private const val REQ_POST_NOTIFICATIONS = 4105

        fun isAndroidTv(context: Context): Boolean {
            val uiModeManager = context.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
            return uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        }
    }
}
