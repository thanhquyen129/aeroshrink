package com.tbapp.aeroshrink.share

import com.tbapp.aeroshrink.engine.common.StorageGuard
import java.io.File
import java.util.Collections
import java.util.concurrent.atomic.AtomicReference

/**
 * Sweeps aged share staging/output sessions without deleting actively registered sessions.
 */
object ShareTempSweeper {
    const val SHARE_STAGING_DIR = "share_staging"
    const val SHARE_OUT_DIR = "share_out"
    const val SHARE_SESSION_MAX_AGE_MS: Long = 30L * 60L * 1000L

    private val activeSessionIds =
        Collections.synchronizedSet(mutableSetOf<String>())

    private val activeSessionHolder = AtomicReference<String?>(null)

    fun registerActiveSession(sessionId: String) {
        activeSessionIds.add(sessionId)
        activeSessionHolder.set(sessionId)
    }

    fun unregisterActiveSession(sessionId: String) {
        activeSessionIds.remove(sessionId)
        activeSessionHolder.compareAndSet(sessionId, null)
    }

    fun currentActiveSessionId(): String? = activeSessionHolder.get()

    fun sweep(cacheDir: File, storageGuard: StorageGuard) {
        val workDir = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        val stagingRoot = File(workDir, SHARE_STAGING_DIR)
        val outRoot = File(workDir, SHARE_OUT_DIR)
        val nowMs = System.currentTimeMillis()
        val protected = synchronized(activeSessionIds) { activeSessionIds.toSet() }

        sweepSessionTree(stagingRoot, protected, nowMs)
        sweepSessionTree(outRoot, protected, nowMs)

        val orphanGuardIds = protected + setOf(SHARE_STAGING_DIR, SHARE_OUT_DIR)
        storageGuard.sweepOrphanedTempFiles(
            activeTaskIds = orphanGuardIds,
            maxAgeMillis = StorageGuard.DEFAULT_ORPHAN_MAX_AGE_MS,
        )
    }

    fun deleteSessionImmediately(cacheDir: File, sessionId: String) {
        val workDir = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        File(workDir, "$SHARE_STAGING_DIR/$sessionId").deleteRecursively()
        File(workDir, "$SHARE_OUT_DIR/$sessionId").deleteRecursively()
    }

    private fun sweepSessionTree(root: File, protectedSessionIds: Set<String>, nowMs: Long) {
        if (!root.isDirectory) {
            return
        }
        val children = root.listFiles() ?: return
        for (child in children) {
            if (!child.isDirectory) {
                runCatching { child.delete() }
                continue
            }
            if (child.name in protectedSessionIds) {
                continue
            }
            val newest = newestModifiedMillis(child)
            if (nowMs - newest > SHARE_SESSION_MAX_AGE_MS) {
                child.deleteRecursively()
            }
        }
    }

    private fun newestModifiedMillis(entry: File): Long {
        if (!entry.isDirectory) {
            return entry.lastModified()
        }
        var newest = entry.lastModified()
        val children = entry.listFiles() ?: return newest
        for (child in children) {
            val childModified = newestModifiedMillis(child)
            if (childModified > newest) {
                newest = childModified
            }
        }
        return newest
    }
}