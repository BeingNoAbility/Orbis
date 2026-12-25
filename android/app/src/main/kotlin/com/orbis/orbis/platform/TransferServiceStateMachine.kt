package com.orbis.orbis.platform

/**
 * Immutable foreground transfer notification snapshot passed from Dart or queued on startup.
 */
data class TransferNotificationSpec(
    val title: String,
    val subtitle: String?,
    val activeCount: Int,
    val progress: Int,
)

/**
 * Action returned by [TransferServiceStateMachine.onUpdate].
 */
sealed class TransferUpdateAction {
    data class NotifyInPlace(val spec: TransferNotificationSpec) : TransferUpdateAction()
    data class StartService(val spec: TransferNotificationSpec, val generation: Long) : TransferUpdateAction()
    object BufferedPendingStart : TransferUpdateAction()
}

/**
 * Action returned by [TransferServiceStateMachine.onStop].
 */
sealed class TransferStopAction {
    data class StopRunning(val generation: Long) : TransferStopAction()
    object DeferredUntilStartCommand : TransferStopAction()
    object NoOp : TransferStopAction()
}

/**
 * Outcome returned by [TransferServiceStateMachine.onStartCommand].
 */
sealed class TransferStartCommandOutcome {
    data class StayRunning(
        val spec: TransferNotificationSpec,
        val generation: Long,
    ) : TransferStartCommandOutcome()

    data class StopImmediately(val spec: TransferNotificationSpec) : TransferStartCommandOutcome()
}

/**
 * Pure Kotlin state machine for [com.orbis.orbis.TransferForegroundService].
 *
 * Prevents three classic Android 8-16 foreground-service races:
 * 1. `<200ms` stop before `onStartCommand`: defers stop until `startForeground()` succeeds.
 * 2. Progress updates arriving during startup window: buffers the latest [TransferNotificationSpec]
 *    so `onStartCommand` renders fresh progress instead of stale initial extras.
 * 3. Rapid `stop()` -> `update()` turnaround: isolates each start via a monotonic [generation]
 *    so an async teardown of an older instance never clobbers a newer transfer session.
 */
class TransferServiceStateMachine {
    private var serviceRunning: Boolean = false
    private var startRequested: Boolean = false
    private var pendingStop: Boolean = false
    private var generation: Long = 0L
    private var runningGeneration: Long = 0L
    private var latestSpec: TransferNotificationSpec? = null

    fun isRunning(): Boolean = serviceRunning
    fun currentGeneration(): Long = generation

    fun onUpdate(spec: TransferNotificationSpec): TransferUpdateAction {
        latestSpec = spec
        pendingStop = false
        if (serviceRunning) {
            return TransferUpdateAction.NotifyInPlace(spec)
        }
        if (startRequested) {
            return TransferUpdateAction.BufferedPendingStart
        }
        generation += 1L
        startRequested = true
        return TransferUpdateAction.StartService(spec, generation)
    }

    fun onStartServiceFailed(failedGeneration: Long) {
        if (generation == failedGeneration) {
            startRequested = false
            pendingStop = false
        }
    }

    fun onStartForegroundFailed(failedGeneration: Long) {
        if (generation == failedGeneration || runningGeneration == failedGeneration) {
            serviceRunning = false
            startRequested = false
            pendingStop = false
            runningGeneration = 0L
        }
    }

    fun onStartCommand(
        incomingSpec: TransferNotificationSpec,
        incomingGeneration: Long,
        isStopAction: Boolean,
    ): TransferStartCommandOutcome {
        val effectiveSpec = latestSpec ?: incomingSpec
        val effectiveGen = if (incomingGeneration > 0L) incomingGeneration else generation
        val isSuperseded = incomingGeneration > 0L && incomingGeneration < generation
        if (pendingStop || isStopAction) {
            if (!isSuperseded) {
                serviceRunning = false
                startRequested = false
                pendingStop = false
                runningGeneration = 0L
                return TransferStartCommandOutcome.StopImmediately(effectiveSpec)
            }
        }
        serviceRunning = true
        startRequested = false
        runningGeneration = effectiveGen
        return TransferStartCommandOutcome.StayRunning(effectiveSpec, effectiveGen)
    }

    fun onStop(): TransferStopAction {
        if (serviceRunning) {
            val stopGen = runningGeneration
            serviceRunning = false
            pendingStop = false
            runningGeneration = 0L
            return TransferStopAction.StopRunning(stopGen)
        }
        if (startRequested) {
            pendingStop = true
            return TransferStopAction.DeferredUntilStartCommand
        }
        pendingStop = false
        return TransferStopAction.NoOp
    }

    fun onTimeout(timedOutGeneration: Long) {
        if (timedOutGeneration == 0L || timedOutGeneration == runningGeneration || timedOutGeneration == generation) {
            serviceRunning = false
            startRequested = false
            pendingStop = false
            runningGeneration = 0L
        }
    }

    fun onDestroy(destroyedGeneration: Long) {
        if (destroyedGeneration == 0L || destroyedGeneration == runningGeneration) {
            serviceRunning = false
            runningGeneration = 0L
        }
        if (!startRequested) {
            pendingStop = false
        }
    }

    fun reset() {
        serviceRunning = false
        startRequested = false
        pendingStop = false
        generation = 0L
        runningGeneration = 0L
        latestSpec = null
    }

    companion object {
        fun formatFallbackSubtitle(activeCount: Int, progress: Int): String =
            if (progress in 0..100) "$activeCount · $progress%" else "$activeCount"
    }
}
