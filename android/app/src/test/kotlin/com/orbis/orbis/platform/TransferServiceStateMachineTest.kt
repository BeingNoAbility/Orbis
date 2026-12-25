package com.orbis.orbis.platform

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TransferServiceStateMachineTest {

    @Test
    fun rapidStopBeforeOnStartCommand_defersUntilForegroundSatisfied() {
        val sm = TransferServiceStateMachine()
        val initial = TransferNotificationSpec("movie.mkv", "1 active · 0%", 1, 0)

        val startAction = sm.onUpdate(initial)
        assertTrue(startAction is TransferUpdateAction.StartService)
        val gen1 = (startAction as TransferUpdateAction.StartService).generation
        assertEquals(1L, gen1)
        assertFalse(sm.isRunning())

        // Stop arrives <200ms later before onStartCommand runs.
        assertEquals(TransferStopAction.DeferredUntilStartCommand, sm.onStop())

        // onStartCommand satisfies startForeground() then stops immediately.
        val outcome = sm.onStartCommand(initial, incomingGeneration = gen1, isStopAction = false)
        assertTrue(outcome is TransferStartCommandOutcome.StopImmediately)
        assertFalse(sm.isRunning())
    }

    @Test
    fun updatesDuringStartupWindow_areBufferedAndRenderedOnStartCommand() {
        val sm = TransferServiceStateMachine()
        val initial = TransferNotificationSpec("file.zip", "1 active · 0%", 1, 0)
        val fresher = TransferNotificationSpec("file.zip", "1 active · 65%", 1, 65)

        val startAction = sm.onUpdate(initial) as TransferUpdateAction.StartService
        assertEquals(TransferUpdateAction.BufferedPendingStart, sm.onUpdate(fresher))

        val outcome = sm.onStartCommand(initial, incomingGeneration = startAction.generation, isStopAction = false)
        assertTrue(outcome is TransferStartCommandOutcome.StayRunning)
        val stay = outcome as TransferStartCommandOutcome.StayRunning
        assertEquals(fresher, stay.spec)
        assertTrue(sm.isRunning())

        // Once running, subsequent updates notify in-place.
        val next = TransferNotificationSpec("file.zip", "1 active · 90%", 1, 90)
        val notifyAction = sm.onUpdate(next)
        assertEquals(TransferUpdateAction.NotifyInPlace(next), notifyAction)
    }

    @Test
    fun stopFollowedImmediatelyByUpdate_isolatesGenerationsAgainstStaleDestroy() {
        val sm = TransferServiceStateMachine()
        val spec1 = TransferNotificationSpec("a.bin", "1 active · 50%", 1, 50)
        val spec2 = TransferNotificationSpec("b.bin", "1 active · 10%", 1, 10)

        val start1 = sm.onUpdate(spec1) as TransferUpdateAction.StartService
        sm.onStartCommand(spec1, incomingGeneration = start1.generation, isStopAction = false)
        assertTrue(sm.isRunning())

        val stopAction = sm.onStop()
        assertEquals(TransferStopAction.StopRunning(start1.generation), stopAction)
        assertFalse(sm.isRunning())

        // New transfer starts immediately before old instance finishes onDestroy().
        val start2 = sm.onUpdate(spec2) as TransferUpdateAction.StartService
        assertEquals(2L, start2.generation)

        // Stale onDestroy(gen=1) must NOT clear gen=2's pending start request.
        sm.onDestroy(destroyedGeneration = start1.generation)
        assertEquals(TransferUpdateAction.BufferedPendingStart, sm.onUpdate(spec2.copy(progress = 20)))

        val outcome2 = sm.onStartCommand(spec2, incomingGeneration = start2.generation, isStopAction = false)
        assertTrue(outcome2 is TransferStartCommandOutcome.StayRunning)
        assertTrue(sm.isRunning())

        // Late onDestroy(gen=1) while gen=2 is running must NOT clear gen=2.
        sm.onDestroy(destroyedGeneration = start1.generation)
        assertTrue(sm.isRunning())
    }

    @Test
    fun timeoutAndStartFailure_resetStateCleanlyForNextTransfer() {
        val sm = TransferServiceStateMachine()
        val spec = TransferNotificationSpec("backup.tar", null, 2, -1)

        val failedStart = sm.onUpdate(spec) as TransferUpdateAction.StartService
        sm.onStartServiceFailed(failedStart.generation)

        // Next update can immediately attempt starting again.
        val retryStart = sm.onUpdate(spec) as TransferUpdateAction.StartService
        assertEquals(failedStart.generation + 1L, retryStart.generation)

        sm.onStartCommand(spec, retryStart.generation, isStopAction = false)
        assertTrue(sm.isRunning())

        sm.onTimeout(retryStart.generation)
        assertFalse(sm.isRunning())

        val postTimeout = sm.onUpdate(spec)
        assertTrue(postTimeout is TransferUpdateAction.StartService)
    }

    @Test
    fun fallbackSubtitle_isNeutralWithoutHardcodedLocaleBranches() {
        assertEquals("2 · 45%", TransferServiceStateMachine.formatFallbackSubtitle(2, 45))
        assertEquals("3", TransferServiceStateMachine.formatFallbackSubtitle(3, -1))
        assertEquals("1", TransferServiceStateMachine.formatFallbackSubtitle(1, 101))
    }
}
