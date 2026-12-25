package com.orbis.orbis.platform

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.atomic.AtomicBoolean

class SafUploadStagerTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun sanitizeDisplayName_rejectsDotSegmentsControlCharsAndEnforces255Utf8ByteLimit() {
        assertEquals("fallback_0", SafUploadStager.sanitizeDisplayName(null, "fallback_0"))
        assertEquals("fallback_0", SafUploadStager.sanitizeDisplayName("   ", "fallback_0"))
        assertEquals("fallback_0", SafUploadStager.sanitizeDisplayName(".", "fallback_0"))
        assertEquals("fallback_0", SafUploadStager.sanitizeDisplayName("..", "fallback_0"))
        assertEquals("a_b_c_d.mkv", SafUploadStager.sanitizeDisplayName("a/b\\c\u0000d.mkv", "fallback_0"))

        val longAscii = "a".repeat(300) + ".mkv"
        val sanitizedAscii = SafUploadStager.sanitizeDisplayName(longAscii, "fallback_0")
        assertTrue(sanitizedAscii.endsWith(".mkv"))
        assertTrue(sanitizedAscii.toByteArray(Charsets.UTF_8).size <= SafUploadStager.MAX_FILENAME_UTF8_BYTES)

        val longMultibyte = "\u4E2D".repeat(120) + ".mp4"
        val sanitizedMulti = SafUploadStager.sanitizeDisplayName(longMultibyte, "fallback_0")
        assertTrue(sanitizedMulti.endsWith(".mp4"))
        assertTrue(sanitizedMulti.toByteArray(Charsets.UTF_8).size <= SafUploadStager.MAX_FILENAME_UTF8_BYTES)
        assertFalse(sanitizedMulti.contains('\uFFFD'))
    }

    @Test
    fun stageStreamToCache_copiesCleanlyAndRemovesEmptyBatchDirOnSpaceCancelOrIoFailure() {
        val cacheDir = tempFolder.newFolder("cache")
        val payload = "hello-orbis-staged-payload".toByteArray()

        // 1. Happy path
        val ok = SafUploadStager.stageStreamToCache(
            baseCacheDir = cacheDir,
            batchId = 100L,
            index = 0,
            rawDisplayName = "clip.mkv",
            declaredSize = payload.size.toLong(),
            openStream = { ByteArrayInputStream(payload) },
            usableSpaceProvider = { 512L * 1024L * 1024L },
        )
        assertEquals(StageResultStatus.OK, ok.status)
        assertTrue(ok.stagedInCache)
        val stagedFile = File(ok.path!!)
        assertTrue(stagedFile.exists())
        assertArrayEquals(payload, stagedFile.readBytes())

        // 2. Insufficient space leaves zero empty batch directory
        val lowSpace = SafUploadStager.stageStreamToCache(
            baseCacheDir = cacheDir,
            batchId = 101L,
            index = 0,
            rawDisplayName = "huge.iso",
            declaredSize = 100L * 1024L * 1024L,
            openStream = { ByteArrayInputStream(payload) },
            usableSpaceProvider = { 10L * 1024L * 1024L },
        )
        assertEquals(StageResultStatus.INSUFFICIENT_SPACE, lowSpace.status)
        assertNull(lowSpace.path)
        assertFalse(File(File(cacheDir, SafUploadStager.STAGE_SUBDIR_NAME), "101_0").exists())

        // 3. Mid-copy cancellation removes partial file and batch directory
        val cancelFlag = AtomicBoolean(false)
        val cancellingStream = object : InputStream() {
            private var reads = 0
            override fun read(): Int = -1
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                reads += 1
                if (reads == 1) {
                    b[off] = 42
                    cancelFlag.set(true)
                    return 1
                }
                return 1
            }
        }
        val cancelled = SafUploadStager.stageStreamToCache(
            baseCacheDir = cacheDir,
            batchId = 102L,
            index = 0,
            rawDisplayName = "cancelled.bin",
            declaredSize = -1L,
            openStream = { cancellingStream },
            usableSpaceProvider = { 512L * 1024L * 1024L },
            cancelled = cancelFlag,
        )
        assertEquals(StageResultStatus.CANCELLED, cancelled.status)
        assertFalse(File(File(cacheDir, SafUploadStager.STAGE_SUBDIR_NAME), "102_0").exists())

        // 4. IOException during copy removes partial file and batch directory
        val throwingStream = object : InputStream() {
            override fun read(): Int = throw IOException("disk read error")
            override fun read(b: ByteArray, off: Int, len: Int): Int = throw IOException("disk read error")
        }
        val failed = SafUploadStager.stageStreamToCache(
            baseCacheDir = cacheDir,
            batchId = 103L,
            index = 0,
            rawDisplayName = "broken.bin",
            declaredSize = -1L,
            openStream = { throwingStream },
            usableSpaceProvider = { 512L * 1024L * 1024L },
        )
        assertEquals(StageResultStatus.FAILED, failed.status)
        assertFalse(File(File(cacheDir, SafUploadStager.STAGE_SUBDIR_NAME), "103_0").exists())
    }

    @Test
    fun deleteStagedUploads_enforcesCanonicalBoundaryAndCleansEmptyParentDir() {
        val cacheDir = tempFolder.newFolder("cache_boundary")
        val stageRoot = File(cacheDir, SafUploadStager.STAGE_SUBDIR_NAME)
        val batchDir = File(stageRoot, "200_0").apply { mkdirs() }
        val insideFile = File(batchDir, "safe.bin").apply { writeText("ok") }

        val outsideFile = File(cacheDir, "outside.txt").apply { writeText("keep") }
        val siblingPrefixDir = File(cacheDir, "${SafUploadStager.STAGE_SUBDIR_NAME}_evil").apply { mkdirs() }
        val siblingPrefixFile = File(siblingPrefixDir, "secret.txt").apply { writeText("keep") }

        val traversalPath = File(stageRoot, "../outside.txt").path
        val deleted = SafUploadStager.deleteStagedUploads(
            baseCacheDir = cacheDir,
            paths = listOf(insideFile.path, traversalPath, siblingPrefixFile.path),
        )
        assertEquals(1, deleted)
        assertFalse(insideFile.exists())
        assertFalse(batchDir.exists())
        assertTrue(outsideFile.exists())
        assertTrue(siblingPrefixFile.exists())
    }

    @Test
    fun pruneStaleStagedUploads_removesOnlyEntriesOlderThanMaxAge() {
        val cacheDir = tempFolder.newFolder("cache_prune")
        val stageRoot = File(cacheDir, SafUploadStager.STAGE_SUBDIR_NAME)
        val oldDir = File(stageRoot, "old_0").apply { mkdirs() }
        File(oldDir, "stale.bin").writeText("old")
        val freshDir = File(stageRoot, "fresh_0").apply { mkdirs() }
        File(freshDir, "new.bin").writeText("fresh")

        val nowMs = 1_700_000_000_000L
        assertTrue(oldDir.setLastModified(nowMs - SafUploadStager.STALE_UPLOAD_MAX_AGE_MS - 60_000L))
        assertTrue(freshDir.setLastModified(nowMs - 60_000L))

        val pruned = SafUploadStager.pruneStaleStagedUploads(cacheDir, nowMs = nowMs)
        assertEquals(1, pruned)
        assertFalse(oldDir.exists())
        assertTrue(freshDir.exists())
    }
}
