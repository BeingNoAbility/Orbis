package com.orbis.orbis.platform

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InboundShareBridgeTest {

    @Test
    fun coldStart_queuesStagedFilesUntilDartCallsTakePendingSharedFiles() {
        val queue = InboundShareQueue(isAndroidTv = false)
        queue.attachChannel()

        // Staging finishes before Dart hydrates Keystore and calls takePendingSharedFiles.
        assertNull(queue.onBatchStaged(listOf("/cache/orbis_uploads/1_0/photo.jpg")))
        assertNull(queue.onBatchStaged(listOf("/cache/orbis_uploads/1_1/clip.mp4")))
        assertEquals(
            listOf("/cache/orbis_uploads/1_0/photo.jpg", "/cache/orbis_uploads/1_1/clip.mp4"),
            queue.pendingSnapshot(),
        )

        // Dart calls takePendingSharedFiles -> receives queued batch and drains queue.
        val drained = queue.takePendingSharedFiles()
        assertEquals(
            listOf("/cache/orbis_uploads/1_0/photo.jpg", "/cache/orbis_uploads/1_1/clip.mp4"),
            drained,
        )
        assertTrue(queue.pendingSnapshot().isEmpty())
        assertTrue(queue.takePendingSharedFiles().isEmpty())
    }

    @Test
    fun warmPush_deliversImmediatelyWhenReadyAndFallsBackToQueueWhenChannelDetached() {
        val queue = InboundShareQueue(isAndroidTv = false)
        queue.attachChannel()

        // Cold-start slow staging race: Dart marks ready before staging finishes.
        assertTrue(queue.takePendingSharedFiles().isEmpty())

        // Warm onNewIntent (or late cold-start batch) pushes immediately.
        val warmBatch = queue.onBatchStaged(listOf("/cache/orbis_uploads/2_0/doc.pdf"))
        assertEquals(listOf("/cache/orbis_uploads/2_0/doc.pdf"), warmBatch)
        assertTrue(queue.pendingSnapshot().isEmpty())

        // Engine detaches -> incoming batches fall back to pending queue.
        queue.detachChannel()
        assertNull(queue.onBatchStaged(listOf("/cache/orbis_uploads/3_0/notes.txt")))
        assertEquals(listOf("/cache/orbis_uploads/3_0/notes.txt"), queue.pendingSnapshot())

        // Re-attaching channel does not push prematurely until Dart drains again.
        queue.attachChannel()
        assertNull(queue.onBatchStaged(listOf("/cache/orbis_uploads/3_1/archive.zip")))
        assertEquals(
            listOf("/cache/orbis_uploads/3_0/notes.txt", "/cache/orbis_uploads/3_1/archive.zip"),
            queue.takePendingSharedFiles(),
        )

        // Failed Dart push re-queues ahead of newer items and resets readiness cleanly.
        queue.requeueFailedPush(listOf("/cache/orbis_uploads/4_0/retry.bin"))
        assertNull(queue.onBatchStaged(listOf("/cache/orbis_uploads/4_1/newer.bin")))
        assertEquals(
            listOf("/cache/orbis_uploads/4_0/retry.bin", "/cache/orbis_uploads/4_1/newer.bin"),
            queue.takePendingSharedFiles(),
        )
    }

    @Test
    fun batchFiltering_dropsEmptyBlankAndDuplicatePathsPreservingOrder() {
        val queue = InboundShareQueue(isAndroidTv = false)
        queue.attachChannel()

        assertNull(queue.onBatchStaged(emptyList()))
        assertNull(queue.onBatchStaged(listOf("", "   ", "\t\n")))
        assertTrue(queue.pendingSnapshot().isEmpty())

        assertNull(
            queue.onBatchStaged(
                listOf(
                    "  /tmp/a.jpg  ",
                    "",
                    "/tmp/b.jpg",
                    "/tmp/a.jpg",
                ),
            ),
        )
        assertNull(queue.onBatchStaged(listOf("/tmp/b.jpg", "/tmp/c.jpg")))
        assertEquals(
            listOf("/tmp/a.jpg", "/tmp/b.jpg", "/tmp/c.jpg"),
            queue.takePendingSharedFiles(),
        )
    }

    @Test
    fun androidTv_ignoresInboundSharePolicyAndQueueOperations() {
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND,
                intentFlags = 0,
                isAndroidTv = true,
            ),
        )
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND_MULTIPLE,
                intentFlags = 0,
                isAndroidTv = true,
            ),
        )

        val tvQueue = InboundShareQueue(isAndroidTv = true)
        tvQueue.attachChannel()
        assertTrue(tvQueue.takePendingSharedFiles().isEmpty())
        assertNull(tvQueue.onBatchStaged(listOf("/tmp/tv_ignored.mkv")))
        tvQueue.requeueFailedPush(listOf("/tmp/tv_ignored.mkv"))
        assertTrue(tvQueue.pendingSnapshot().isEmpty())
        assertTrue(tvQueue.takePendingSharedFiles().isEmpty())
    }

    @Test
    fun sharePolicy_acceptsFreshSendActionsAndRejectsHistoryOrRestoredIntents() {
        assertTrue(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND,
                intentFlags = 0,
                isAndroidTv = false,
            ),
        )
        assertTrue(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND_MULTIPLE,
                intentFlags = 0,
                isAndroidTv = false,
            ),
        )
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_MAIN,
                intentFlags = 0,
                isAndroidTv = false,
            ),
        )
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = null,
                intentFlags = 0,
                isAndroidTv = false,
            ),
        )
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND,
                intentFlags = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY,
                isAndroidTv = false,
            ),
        )
        assertFalse(
            InboundSharePolicy.shouldAcceptShareAction(
                action = Intent.ACTION_SEND,
                intentFlags = 0,
                isAndroidTv = false,
                isStateRestored = true,
            ),
        )
    }

    @Test
    fun monotonicBatchIds_neverCollideWithinSameMillisecond() {
        val counter = java.util.concurrent.atomic.AtomicLong(0L)
        val b1 = InboundSharePolicy.nextMonotonicBatchId(counter, nowMs = 1700000000000L)
        val b2 = InboundSharePolicy.nextMonotonicBatchId(counter, nowMs = 1700000000000L)
        val b3 = InboundSharePolicy.nextMonotonicBatchId(counter, nowMs = 1699999999000L)
        val b4 = InboundSharePolicy.nextMonotonicBatchId(counter, nowMs = 1700000000500L)
        assertEquals(1700000000000L, b1)
        assertEquals(1700000000001L, b2)
        assertEquals(1700000000002L, b3)
        assertEquals(1700000000500L, b4)
    }

    @Test
    fun shareNotices_queueOnColdStartPushOnWarmStartAndNoOpOnTv() {
        val queue = InboundShareQueue(isAndroidTv = false)
        queue.attachChannel()

        assertNull(queue.onNotice(InboundSharePolicy.NOTICE_INSUFFICIENT_STORAGE))
        assertEquals(
            InboundSharePolicy.NOTICE_INSUFFICIENT_STORAGE,
            queue.takePendingShareNotice(),
        )
        assertNull(queue.takePendingShareNotice())

        // After Dart drains shared files, notices push immediately.
        assertTrue(queue.takePendingSharedFiles().isEmpty())
        assertEquals(
            InboundSharePolicy.NOTICE_UNSUPPORTED_TEXT_ONLY,
            queue.onNotice(InboundSharePolicy.NOTICE_UNSUPPORTED_TEXT_ONLY),
        )

        // Failed notice push re-queues cleanly.
        queue.requeueFailedNotice(InboundSharePolicy.NOTICE_INSUFFICIENT_STORAGE)
        assertEquals(
            InboundSharePolicy.NOTICE_INSUFFICIENT_STORAGE,
            queue.takePendingShareNotice(),
        )

        // Android TV ignores notices completely.
        val tvQueue = InboundShareQueue(isAndroidTv = true)
        tvQueue.attachChannel()
        assertNull(tvQueue.onNotice(InboundSharePolicy.NOTICE_UNSUPPORTED_TEXT_ONLY))
        assertNull(tvQueue.takePendingShareNotice())
    }
}
