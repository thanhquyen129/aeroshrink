package com.tbapp.aeroshrink.engine.common

import com.tbapp.aeroshrink.bridge.BatchErrorCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class StorageGuardTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun checkPreflight_enforcesExactStrictOneAndHalfThreshold() {
        var available = 1500L
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { available },
            minimumFloorBytes = 0L,
        )

        // Exact 1.5x boundary: available == 1500 must fail strictly (> 1500 required)
        val atBoundary = guard.checkPreflight(1000L)
        assertFalse(atBoundary.hasEnoughSpace)
        assertEquals(1500L, atBoundary.requiredBytes)
        assertEquals(1500L, atBoundary.availableBytes)

        available = 1499L
        assertFalse(guard.checkPreflight(1000L).hasEnoughSpace)

        available = 1501L
        val aboveBoundary = guard.checkPreflight(1000L)
        assertTrue(aboveBoundary.hasEnoughSpace)
        assertEquals(1500L, aboveBoundary.requiredBytes)
    }

    @Test
    fun checkPreflight_handlesOddByteCountsZeroNegativeAndOverflow() {
        var available = 4L
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { available },
            minimumFloorBytes = 0L,
        )

        // For 3 bytes: 1.5 * 3 = 4.5 -> 4 is insufficient, 5 is sufficient, ceil = 5.
        val oddTooLow = guard.checkPreflight(3L)
        assertFalse(oddTooLow.hasEnoughSpace)
        assertEquals(5L, oddTooLow.requiredBytes)

        available = 5L
        val oddPass = guard.checkPreflight(3L)
        assertTrue(oddPass.hasEnoughSpace)
        assertEquals(5L, oddPass.requiredBytes)

        // Zero bytes requires > 0 available bytes
        available = 0L
        assertFalse(guard.checkPreflight(0L).hasEnoughSpace)
        available = 1L
        assertTrue(guard.checkPreflight(0L).hasEnoughSpace)

        // Negative input always fails cleanly
        available = Long.MAX_VALUE
        val negative = guard.checkPreflight(-10L)
        assertFalse(negative.hasEnoughSpace)
        assertEquals(0L, negative.requiredBytes)

        // Overflow input clamps cleanly without wrapping negative
        val overflow = guard.checkPreflight(Long.MAX_VALUE)
        assertFalse(overflow.hasEnoughSpace)
        assertEquals(Long.MAX_VALUE, overflow.requiredBytes)
    }

    @Test
    fun createTempOutputFile_preventsPathTraversalOnTaskIdAndExtension() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 10_000L },
        )

        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("../escape", "jpg")
        }
        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("task/sub", "jpg")
        }
        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("task_1", "../evil")
        }
        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("task_1", "jpg\\evil")
        }
        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("task_1", "..jpg")
        }
        assertThrows(IllegalArgumentException::class.java) {
            guard.createTempOutputFile("", "mp4")
        }

        val created = guard.createTempOutputFile("task_valid-01", ".JPG")
        assertTrue(created.exists())
        assertTrue(created.name.endsWith(".jpg"))
        assertTrue(
            created.canonicalFile.toPath().startsWith(guard.workDirectory.canonicalFile.toPath()),
        )
    }

    @Test
    fun checkPreflight_enforcesTwoHundredMebibyteAbsoluteFloor() {
        val floor = StorageGuard.DEFAULT_MINIMUM_FLOOR_BYTES
        var available = floor
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { available },
        )

        val tiny = guard.checkPreflight(1_024L)
        assertFalse(tiny.hasEnoughSpace)
        assertEquals(floor, tiny.requiredBytes)

        available = floor + 1L
        assertTrue(guard.checkPreflight(1_024L).hasEnoughSpace)

        available = floor
        assertFalse(guard.checkPreflight(0L).hasEnoughSpace)
        available = floor + 1L
        assertTrue(guard.checkPreflight(0L).hasEnoughSpace)

        // Large file: 1.5x exceeds absolute floor.
        val largeInput = 300L * 1024L * 1024L
        val scaled = largeInput + largeInput / 2L
        available = scaled
        assertFalse(guard.checkPreflight(largeInput).hasEnoughSpace)
        available = scaled + 1L
        val largePass = guard.checkPreflight(largeInput)
        assertTrue(largePass.hasEnoughSpace)
        assertEquals(scaled, largePass.requiredBytes)
    }

    @Test
    fun cleanupTaskFilesAndAllTempFiles_reclaimsExactBytesWithZeroLeaks() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000L },
            minimumFloorBytes = 0L,
        )

        val fileA = guard.createTempOutputFile("taskA", "jpg")
        fileA.writeBytes(ByteArray(128))
        val fileB = guard.createTempOutputFile("taskB", "mp4")
        fileB.writeBytes(ByteArray(256))

        val reclaimedA = guard.cleanupTaskFiles("taskA")
        assertEquals(128L, reclaimedA)
        assertFalse(fileA.exists())
        assertTrue(fileB.exists())

        val reclaimedAll = guard.cleanupAllTempFiles()
        assertEquals(256L, reclaimedAll)
        assertFalse(fileB.exists())
        assertEquals(0, guard.workDirectory.listFiles()?.size ?: 0)
    }

    @Test
    fun sweepOrphanedTempFiles_deletesOnlyOlderThan24hAndNotActive() {
        var nowMs = 10_000_000_000L
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000L },
            nowMillisProvider = { nowMs },
            minimumFloorBytes = 0L,
        )

        val orphanOld = guard.createTempOutputFile("old_orphan", "jpg")
        orphanOld.writeBytes(ByteArray(100))
        orphanOld.setLastModified(nowMs - StorageGuard.DEFAULT_ORPHAN_MAX_AGE_MS - 1_000L)
        orphanOld.parentFile!!.setLastModified(nowMs - StorageGuard.DEFAULT_ORPHAN_MAX_AGE_MS - 1_000L)

        val activeOld = guard.createTempOutputFile("active_task", "mp4")
        activeOld.writeBytes(ByteArray(200))
        activeOld.setLastModified(nowMs - StorageGuard.DEFAULT_ORPHAN_MAX_AGE_MS - 5_000L)
        activeOld.parentFile!!.setLastModified(nowMs - StorageGuard.DEFAULT_ORPHAN_MAX_AGE_MS - 5_000L)

        val fresh = guard.createTempOutputFile("fresh_task", "heic")
        fresh.writeBytes(ByteArray(300))
        fresh.setLastModified(nowMs - 60_000L)
        fresh.parentFile!!.setLastModified(nowMs - 60_000L)

        val reclaimed = guard.sweepOrphanedTempFiles(activeTaskIds = setOf("active_task"))
        assertEquals(100L, reclaimed)
        assertFalse(orphanOld.exists())
        assertTrue(activeOld.exists())
        assertTrue(fresh.exists())

        // Verify outside sandbox root has untouched sibling file
        val outsideFile = File(tempFolder.root, "keep_me.txt").apply { writeText("safe") }
        guard.cleanupAllTempFiles()
        assertTrue(outsideFile.exists())
    }

    @Test
    fun enospcCommitMessage_mapsToInsufficientStorage() {
        assertEquals(
            BatchErrorCode.INSUFFICIENT_STORAGE,
            StorageFailureSignals.batchCodeForCommit("No space left on device"),
        )
        assertEquals(
            BatchErrorCode.INSUFFICIENT_STORAGE,
            StorageFailureSignals.batchCodeForCommit("write failed: ENOSPC"),
        )
        assertEquals(
            BatchErrorCode.GALLERY_COMMIT_FAILED,
            StorageFailureSignals.batchCodeForCommit("MediaStore insert returned null URI."),
        )
        assertFalse(StorageFailureSignals.isOutOfSpace("Permission denied"))
    }
}
