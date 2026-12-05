package com.tbapp.aeroshrink.share

import com.tbapp.aeroshrink.engine.common.StorageGuard
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class ShareTempSweeperTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private lateinit var cacheDir: File
    private lateinit var storageGuard: StorageGuard

    @Before
    fun setUp() {
        cacheDir = tempFolder.newFolder("cache")
        storageGuard = StorageGuard(cacheDir)
        ShareTempSweeper.unregisterActiveSession("active")
    }

    @Test
    fun sweep_deletesOldSessionsButKeepsActiveSession() {
        val work = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        val activeId = "active"
        val oldId = "old"
        val activeStaging = File(work, "${ShareTempSweeper.SHARE_STAGING_DIR}/$activeId").apply { mkdirs() }
        val oldStaging = File(work, "${ShareTempSweeper.SHARE_STAGING_DIR}/$oldId").apply { mkdirs() }
        File(activeStaging, "keep.txt").writeText("active")
        File(oldStaging, "drop.txt").writeText("old")

        val oldTime = System.currentTimeMillis() - ShareTempSweeper.SHARE_SESSION_MAX_AGE_MS - 5_000L
        oldStaging.setLastModified(oldTime)
        File(oldStaging, "drop.txt").setLastModified(oldTime)

        ShareTempSweeper.registerActiveSession(activeId)
        try {
            ShareTempSweeper.sweep(cacheDir, storageGuard)
            assertTrue(activeStaging.exists())
            assertFalse(oldStaging.exists())
        } finally {
            ShareTempSweeper.unregisterActiveSession(activeId)
        }
    }

    @Test
    fun sweep_shareOut_deletesAgedSessionsOnly() {
        val work = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        val activeId = "active_out"
        val oldId = "old_out"
        val activeOut = File(work, "${ShareTempSweeper.SHARE_OUT_DIR}/$activeId").apply { mkdirs() }
        val oldOut = File(work, "${ShareTempSweeper.SHARE_OUT_DIR}/$oldId").apply { mkdirs() }
        File(activeOut, "keep.bin").writeBytes(byteArrayOf(1))
        File(oldOut, "drop.bin").writeBytes(byteArrayOf(2))

        val oldTime = System.currentTimeMillis() - ShareTempSweeper.SHARE_SESSION_MAX_AGE_MS - 10_000L
        oldOut.setLastModified(oldTime)
        File(oldOut, "drop.bin").setLastModified(oldTime)

        ShareTempSweeper.registerActiveSession(activeId)
        try {
            ShareTempSweeper.sweep(cacheDir, storageGuard)
            assertTrue(activeOut.exists())
            assertFalse(oldOut.exists())
            assertEquals(30L * 60L * 1000L, ShareTempSweeper.SHARE_SESSION_MAX_AGE_MS)
        } finally {
            ShareTempSweeper.unregisterActiveSession(activeId)
        }
    }

    @Test
    fun deleteSessionImmediately_removesStagingAndOut() {
        val work = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        val sessionId = "cancel_session"
        File(work, "${ShareTempSweeper.SHARE_STAGING_DIR}/$sessionId").apply {
            mkdirs()
            File(this, "a.jpg").writeBytes(byteArrayOf(1))
        }
        File(work, "${ShareTempSweeper.SHARE_OUT_DIR}/$sessionId").apply {
            mkdirs()
            File(this, "b.jpg").writeBytes(byteArrayOf(2))
        }
        ShareTempSweeper.deleteSessionImmediately(cacheDir, sessionId)
        assertFalse(File(work, "${ShareTempSweeper.SHARE_STAGING_DIR}/$sessionId").exists())
        assertFalse(File(work, "${ShareTempSweeper.SHARE_OUT_DIR}/$sessionId").exists())
    }
}