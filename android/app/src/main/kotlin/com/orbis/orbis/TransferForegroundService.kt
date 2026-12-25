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
import android.util.Log
import com.orbis.orbis.platform.TransferNotificationSpec
import com.orbis.orbis.platform.TransferServiceStateMachine
import com.orbis.orbis.platform.TransferStartCommandOutcome
import com.orbis.orbis.platform.TransferStopAction
import com.orbis.orbis.platform.TransferUpdateAction
import java.lang.ref.WeakReference

/**
 * Foreground service (`dataSync`) keeping Orbis's Rust transfer workers alive while
 * the screen is locked or the app moves to the background on Android 7-16.
 */
class TransferForegroundService : Service() {
    private var activeGeneration: Long = 0L
    private var lastStartId: Int = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        val incomingGen = intent?.getLongExtra(EXTRA_GENERATION, 0L) ?: 0L
        val incomingSpec = TransferNotificationSpec(
            title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: DEFAULT_TITLE,
            subtitle = intent?.getStringExtra(EXTRA_SUBTITLE)?.takeIf { it.isNotBlank() },
            activeCount = intent?.getIntExtra(EXTRA_ACTIVE_COUNT, 1) ?: 1,
            progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1,
        )
        val isStopAction = intent?.action == actionStop(this)

        val outcome = synchronized(stateLock) {
            stateMachine.onStartCommand(
                incomingSpec = incomingSpec,
                incomingGeneration = incomingGen,
                isStopAction = isStopAction,
            )
        }
        val spec = when (outcome) {
            is TransferStartCommandOutcome.StayRunning -> outcome.spec
            is TransferStartCommandOutcome.StopImmediately -> outcome.spec
        }

        ensureChannel(this)
        val notification = buildNotification(this, spec)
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
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed to enter foreground dataSync state", e)
            false
        }

        if (!startedForeground) {
            synchronized(stateLock) {
                stateMachine.onStartForegroundFailed(incomingGen)
                clearActiveRefIfMatches(this)
            }
            stopSelf(startId)
            return START_NOT_STICKY
        }

        when (outcome) {
            is TransferStartCommandOutcome.StayRunning -> {
                synchronized(stateLock) {
                    activeGeneration = outcome.generation
                    activeInstanceRef = WeakReference(this)
                }
            }
            is TransferStartCommandOutcome.StopImmediately -> {
                synchronized(stateLock) {
                    clearActiveRefIfMatches(this)
                }
                stopForegroundCompat()
                stopSelf(startId)
            }
        }
        return START_NOT_STICKY
    }

    private fun stopSelfForGeneration(expectedGeneration: Long): Boolean {
        if (activeGeneration != expectedGeneration) return false
        stopForegroundCompat()
        stopSelf(lastStartId)
        return true
    }

    private fun stopForegroundCompat() {
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (e: RuntimeException) {
            Log.w(TAG, "Failed to detach foreground notification", e)
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.w(TAG, "dataSync foreground service timeout reached (fgsType=$fgsType); stopping gracefully")
        synchronized(stateLock) {
            stateMachine.onTimeout(activeGeneration)
            clearActiveRefIfMatches(this)
        }
        stopForegroundCompat()
        stopSelf(startId)
    }

    override fun onDestroy() {
        synchronized(stateLock) {
            stateMachine.onDestroy(activeGeneration)
            clearActiveRefIfMatches(this)
        }
        super.onDestroy()
    }

    companion object {
        private const val TAG = "TransferFgService"
        private const val DEFAULT_TITLE = "Orbis"
        const val CHANNEL_ID = "orbis_transfer_channel"
        const val NOTIFICATION_ID = 4102
        const val EXTRA_ACTIVE_COUNT = "activeCount"
        const val EXTRA_TITLE = "title"
        const val EXTRA_SUBTITLE = "subtitle"
        const val EXTRA_PROGRESS = "progress"
        private const val EXTRA_GENERATION = "generation"

        fun actionUpdate(context: Context): String = "${context.packageName}.ACTION_TRANSFER_UPDATE"
        fun actionStop(context: Context): String = "${context.packageName}.ACTION_TRANSFER_STOP"

        private val stateLock = Any()
        private val stateMachine = TransferServiceStateMachine()
        private var activeInstanceRef: WeakReference<TransferForegroundService>? = null

        private fun clearActiveRefIfMatches(service: TransferForegroundService) {
            if (activeInstanceRef?.get() === service) {
                activeInstanceRef = null
            }
        }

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
            spec: TransferNotificationSpec,
        ): Notification {
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val contentIntent = PendingIntent.getActivity(context, 0, launchIntent, pendingFlags)

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            val subtitle = spec.subtitle?.takeIf { it.isNotBlank() }
                ?: TransferServiceStateMachine.formatFallbackSubtitle(spec.activeCount, spec.progress)

            builder
                .setContentTitle(spec.title)
                .setContentText(subtitle)
                .setSmallIcon(R.drawable.ic_stat_orbis_transfer)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(contentIntent)

            if (spec.progress in 0..100) {
                builder.setProgress(100, spec.progress, false)
            } else {
                builder.setProgress(0, 0, true)
            }
            return builder.build()
        }

        fun update(
            context: Context,
            title: String,
            subtitle: String?,
            activeCount: Int,
            progress: Int,
        ) {
            val spec = TransferNotificationSpec(
                title = title.takeIf { it.isNotBlank() } ?: DEFAULT_TITLE,
                subtitle = subtitle?.takeIf { it.isNotBlank() },
                activeCount = activeCount,
                progress = progress,
            )
            when (val action = synchronized(stateLock) { stateMachine.onUpdate(spec) }) {
                is TransferUpdateAction.NotifyInPlace -> {
                    val updated = try {
                        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
                            as? NotificationManager
                        if (manager != null) {
                            ensureChannel(context)
                            manager.notify(NOTIFICATION_ID, buildNotification(context, action.spec))
                            true
                        } else {
                            false
                        }
                    } catch (e: RuntimeException) {
                        Log.w(TAG, "Failed to update transfer notification in place", e)
                        false
                    }
                    if (!updated) {
                        Log.w(TAG, "NotificationManager unavailable while updating active transfer service")
                    }
                }
                is TransferUpdateAction.StartService -> startServiceInternal(context, action.spec, action.generation)
                TransferUpdateAction.BufferedPendingStart -> Unit
            }
        }

        private fun startServiceInternal(
            context: Context,
            spec: TransferNotificationSpec,
            generation: Long,
        ) {
            val intent = Intent(context, TransferForegroundService::class.java).apply {
                action = actionUpdate(context)
                putExtra(EXTRA_TITLE, spec.title)
                if (spec.subtitle != null) {
                    putExtra(EXTRA_SUBTITLE, spec.subtitle)
                }
                putExtra(EXTRA_ACTIVE_COUNT, spec.activeCount)
                putExtra(EXTRA_PROGRESS, spec.progress)
                putExtra(EXTRA_GENERATION, generation)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: RuntimeException) {
                Log.w(TAG, "Failed to start TransferForegroundService (gen=$generation)", e)
                synchronized(stateLock) {
                    stateMachine.onStartServiceFailed(generation)
                }
            }
        }

        fun stop(context: Context) {
            val stopPair = synchronized(stateLock) {
                val action = stateMachine.onStop()
                val instance = activeInstanceRef?.get()
                action to instance
            }
            val action = stopPair.first
            val instance = stopPair.second
            if (action is TransferStopAction.StopRunning) {
                val stoppedViaStartId = instance?.stopSelfForGeneration(action.generation) == true
                if (!stoppedViaStartId) {
                    try {
                        context.stopService(Intent(context, TransferForegroundService::class.java))
                    } catch (e: RuntimeException) {
                        Log.w(TAG, "Failed to stop TransferForegroundService", e)
                    }
                }
            }
        }
    }
}
