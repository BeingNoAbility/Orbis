package com.orbis.orbis

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Foreground service (`dataSync`) that keeps Orbis's Rust transfer workers alive
 * while the screen is locked or the app moves to the background on Android 10–16.
 */
class TransferForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val activeCount = intent?.getIntExtra(EXTRA_ACTIVE_COUNT, 1) ?: 1
        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "Orbis Transfers"
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1

        ensureChannel(this)
        val notification = buildNotification(this, title, activeCount, progress)

        // Android 8-12 requires every `startForegroundService()` call to be matched by
        // `startForeground()` before stopping the service, even if the transfer already
        // finished in <200ms while `onStartCommand` was still queued.
        val startedForeground = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (_: Throwable) {
            false
        }

        if (!startedForeground) {
            synchronized(stateLock) {
                serviceRunning = false
                startRequested = false
                pendingStop = false
            }
            stopSelf(startId)
            return START_NOT_STICKY
        }

        val shouldStopImmediately = synchronized(stateLock) {
            serviceRunning = true
            startRequested = false
            val stopNow = pendingStop || intent?.action == actionStop(this)
            if (stopNow) {
                serviceRunning = false
                pendingStop = false
            }
            stopNow
        }

        if (shouldStopImmediately) {
            stopForegroundCompat()
            stopSelf(startId)
        }

        return START_NOT_STICKY
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {
            // Non-fatal.
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15/16 enforces a 6-hour rolling quota on `dataSync` foreground services.
        // Gracefully stop the service before the OS throws RemoteServiceException.
        synchronized(stateLock) {
            serviceRunning = false
            startRequested = false
            pendingStop = false
        }
        stopForegroundCompat()
        stopSelf(startId)
    }

    override fun onDestroy() {
        synchronized(stateLock) {
            serviceRunning = false
            // Only clear `startRequested` / `pendingStop` if no newer
            // `startForegroundService()` request is currently in-flight;
            // otherwise an async teardown of the prior instance would clobber
            // the new request and drop a rapid `<200ms` stop().
            if (!startRequested) {
                pendingStop = false
            }
        }
        super.onDestroy()
    }

    companion object {
        const val CHANNEL_ID = "orbis_transfer_channel"
        const val NOTIFICATION_ID = 4102
        const val EXTRA_ACTIVE_COUNT = "activeCount"
        const val EXTRA_TITLE = "title"
        const val EXTRA_PROGRESS = "progress"

        fun actionUpdate(context: Context): String = "${context.packageName}.ACTION_TRANSFER_UPDATE"
        fun actionStop(context: Context): String = "${context.packageName}.ACTION_TRANSFER_STOP"

        private val stateLock = Any()

        @Volatile
        private var serviceRunning: Boolean = false

        @Volatile
        private var startRequested: Boolean = false

        @Volatile
        private var pendingStop: Boolean = false

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Orbis File Transfers",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Keeps active downloads and uploads running in the background"
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }

        private fun buildNotification(
            context: Context,
            title: String,
            activeCount: Int,
            progress: Int,
        ): Notification {
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
            val contentIntent = PendingIntent.getActivity(context, 0, launchIntent, pendingFlags)

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            val isZh = context.resources.configuration.locales.let { locales ->
                !locales.isEmpty && locales[0].language.equals("zh", ignoreCase = true)
            }
            val subtitle = if (progress in 0..100) {
                if (isZh) "正在传输 $activeCount 项 · $progress%" else "$activeCount active · $progress%"
            } else {
                if (isZh) "正在进行 $activeCount 项传输" else "$activeCount active transfer(s)"
            }

            builder
                .setContentTitle(title)
                .setContentText(subtitle)
                .setSmallIcon(R.drawable.ic_stat_orbis_transfer)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(contentIntent)

            if (progress in 0..100) {
                builder.setProgress(100, progress, false)
            } else {
                builder.setProgress(0, 0, true)
            }
            return builder.build()
        }

        fun update(context: Context, title: String, activeCount: Int, progress: Int) {
            val alreadyRunning = synchronized(stateLock) {
                pendingStop = false
                serviceRunning
            }
            // Once foreground service is active, update the notification in-place via
            // NotificationManager.notify() instead of invoking startForegroundService()
            // every 500ms (which risks ForegroundServiceStartNotAllowedException on Android 12+).
            if (alreadyRunning) {
                try {
                    val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
                        as? NotificationManager
                    if (manager != null) {
                        ensureChannel(context)
                        manager.notify(
                            NOTIFICATION_ID,
                            buildNotification(context, title, activeCount, progress),
                        )
                        return
                    }
                } catch (_: Throwable) {
                    // Fall through to service start below if notification update fails.
                }
            }
            val shouldStart = synchronized(stateLock) {
                if (startRequested) {
                    false
                } else {
                    startRequested = true
                    true
                }
            }
            if (!shouldStart) {
                // `startForegroundService()` is already queued; avoid stacking duplicate starts.
                return
            }
            val intent = Intent(context, TransferForegroundService::class.java).apply {
                action = actionUpdate(context)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_ACTIVE_COUNT, activeCount)
                putExtra(EXTRA_PROGRESS, progress)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Throwable) {
                synchronized(stateLock) {
                    startRequested = false
                }
            }
        }

        fun stop(context: Context) {
            val stopDirectly = synchronized(stateLock) {
                if (serviceRunning) {
                    serviceRunning = false
                    pendingStop = false
                    true
                } else if (startRequested) {
                    // `startForegroundService()` was called, but `onStartCommand()` has not run yet.
                    // Defer stopping until `onStartCommand()` satisfies `startForeground()` first,
                    // avoiding Android 8-12 `RemoteServiceException`.
                    pendingStop = true
                    false
                } else {
                    pendingStop = false
                    false
                }
            }
            if (stopDirectly) {
                try {
                    context.stopService(Intent(context, TransferForegroundService::class.java))
                } catch (_: Throwable) {
                    // Non-fatal.
                }
            }
        }
    }
}
