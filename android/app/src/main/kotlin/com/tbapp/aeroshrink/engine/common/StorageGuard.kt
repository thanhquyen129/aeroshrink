package com.tbapp.aeroshrink.engine.common

import android.os.StatFs
import com.tbapp.aeroshrink.bridge.StorageCheckResult
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.util.UUID

fun interface DiskSpaceProvider {
    fun getAvailableBytes(directory: File): Long
}

class StatFsDiskSpaceProvider : DiskSpaceProvider {
    override fun getAvailableBytes(directory: File): Long {
        val probeTarget = resolveExistingDirectory(directory) ?: return 0L
        return try {
            StatFs(probeTarget.absolutePath).availableBytes.coerceAtLeast(0L)
        } catch (_: IllegalArgumentException) {
            0L
        } catch (_: SecurityException) {
            0L
        }
    }

    private fun resolveExistingDirectory(directory: File): File? {
        var current: File? = directory
        while (current != null) {
            if (current.exists()) {
                return current
            }
            current = current.parentFile
        }
        return null
    }
}

/**
 * Enforces isolated scratch space (`cacheDir/aeroshrink_work/`), integer-safe
 * 1.5x preflight storage checks, path-traversal-proof temp files, and zero-leak cleanup.
 */
class StorageGuard(
    workParentDir: File,
    private val diskSpaceProvider: DiskSpaceProvider = StatFsDiskSpaceProvider(),
    private val nowMillisProvider: () -> Long = { System.currentTimeMillis() },
    private val minimumFloorBytes: Long = DEFAULT_MINIMUM_FLOOR_BYTES,
) {
    val workDirectory: File = File(workParentDir, WORK_DIR_NAME)

    fun checkPreflight(inputFileSizeBytes: Long): StorageCheckResult {
        val workDir = ensureWorkDirectory()
        val availableBytes = diskSpaceProvider.getAvailableBytes(workDir).coerceAtLeast(0L)
        if (inputFileSizeBytes < 0L) {
            return StorageCheckResult(
                hasEnoughSpace = false,
                availableBytes = availableBytes,
                requiredBytes = 0L,
            )
        }

        if (inputFileSizeBytes == 0L) {
            val requiredBytes = minimumFloorBytes.coerceAtLeast(0L)
            val hasEnoughSpace = if (requiredBytes <= 0L) {
                availableBytes > 0L
            } else {
                availableBytes > requiredBytes
            }
            return StorageCheckResult(
                hasEnoughSpace = hasEnoughSpace,
                availableBytes = availableBytes,
                requiredBytes = requiredBytes,
            )
        }

        val halfFloor = inputFileSizeBytes / 2L
        val remainder = inputFileSizeBytes % 2L
        if (inputFileSizeBytes > Long.MAX_VALUE - halfFloor - remainder) {
            return StorageCheckResult(
                hasEnoughSpace = false,
                availableBytes = availableBytes,
                requiredBytes = Long.MAX_VALUE,
            )
        }

        val scaledRequired = inputFileSizeBytes + halfFloor + remainder
        val thresholdFloor = inputFileSizeBytes + halfFloor
        val floor = minimumFloorBytes.coerceAtLeast(0L)
        val requiredBytes = maxOf(floor, scaledRequired)
        val compareFloor = maxOf(floor, thresholdFloor)
        val hasEnoughSpace = availableBytes > compareFloor

        return StorageCheckResult(
            hasEnoughSpace = hasEnoughSpace,
            availableBytes = availableBytes,
            requiredBytes = requiredBytes,
        )
    }

    fun createTempOutputFile(taskId: String, extension: String): File {
        val safeTaskId = validateTaskId(taskId)
        val safeExtension = validateExtension(extension)
        val workDir = ensureWorkDirectory()
        val rootCanonical = workDir.canonicalFile.toPath()

        val taskDir = resolveSafeChild(workDir, safeTaskId, rootCanonical)
        if (Files.isSymbolicLink(taskDir.toPath())) {
            throw SecurityException("Refusing symlink inside aeroshrink_work: ${taskDir.name}")
        }
        if (!taskDir.exists() && !taskDir.mkdirs()) {
            if (!taskDir.exists()) {
                throw IllegalStateException("Unable to create task scratch directory: ${taskDir.absolutePath}")
            }
        }
        if (!taskDir.isDirectory) {
            throw IllegalStateException("Task scratch path is not a directory: ${taskDir.absolutePath}")
        }

        val taskCanonical = taskDir.canonicalFile.toPath()
        if (!taskCanonical.startsWith(rootCanonical)) {
            throw SecurityException("Task directory escaped aeroshrink_work sandbox.")
        }

        repeat(MAX_UNIQUE_CREATE_ATTEMPTS) {
            val fileName = "out_${UUID.randomUUID()}.$safeExtension"
            val candidate = resolveSafeChild(taskDir, fileName, rootCanonical)
            if (candidate.createNewFile()) {
                return candidate
            }
        }
        throw IllegalStateException("Unable to create unique temp file after $MAX_UNIQUE_CREATE_ATTEMPTS attempts.")
    }

    fun cleanupTaskFiles(taskId: String): Long {
        val safeTaskId = validateTaskId(taskId)
        if (!workDirectory.exists()) {
            return 0L
        }
        val rootCanonical = workDirectory.canonicalFile.toPath()
        val taskDir = resolveSafeChild(workDirectory, safeTaskId, rootCanonical)
        return deleteSafelyRecursively(taskDir, rootCanonical)
    }

    fun cleanupAllTempFiles(): Long {
        if (!workDirectory.exists()) {
            return 0L
        }
        val rootCanonical = workDirectory.canonicalFile.toPath()
        val children = workDirectory.listFiles() ?: return 0L
        var reclaimed = 0L
        for (child in children) {
            reclaimed += deleteSafelyRecursively(child, rootCanonical)
        }
        return reclaimed
    }

    fun sweepOrphanedTempFiles(
        activeTaskIds: Set<String> = emptySet(),
        maxAgeMillis: Long = DEFAULT_ORPHAN_MAX_AGE_MS,
    ): Long {
        if (!workDirectory.exists()) {
            return 0L
        }
        val effectiveMaxAge = maxAgeMillis.coerceAtLeast(0L)
        val rootCanonical = workDirectory.canonicalFile.toPath()
        val nowMs = nowMillisProvider()
        val entries = workDirectory.listFiles() ?: return 0L
        var reclaimed = 0L

        for (entry in entries) {
            if (entry.name in activeTaskIds) {
                continue
            }
            if (Files.isSymbolicLink(entry.toPath())) {
                if (Files.deleteIfExists(entry.toPath())) {
                    // Symlinks themselves have no payload to account for.
                }
                continue
            }
            val latestModified = computeNewestModifiedMillis(entry)
            if (nowMs - latestModified > effectiveMaxAge) {
                reclaimed += deleteSafelyRecursively(entry, rootCanonical)
            }
        }
        return reclaimed
    }

    private fun ensureWorkDirectory(): File {
        if (Files.isSymbolicLink(workDirectory.toPath())) {
            throw SecurityException("Refusing symlink for aeroshrink_work root.")
        }
        if (!workDirectory.exists()) {
            workDirectory.mkdirs()
        }
        return workDirectory
    }

    private fun validateTaskId(taskId: String): String {
        if (taskId.isEmpty() ||
            taskId.length > MAX_TASK_ID_LENGTH ||
            containsUnsafePathTokens(taskId) ||
            !taskId.all(::isAllowedTaskIdChar)
        ) {
            throw IllegalArgumentException("Invalid taskId for StorageGuard: '$taskId'")
        }
        return taskId
    }

    private fun validateExtension(extension: String): String {
        if (extension.isEmpty() || containsUnsafePathTokens(extension)) {
            throw IllegalArgumentException("Invalid extension for StorageGuard: '$extension'")
        }
        val trimmed = if (extension.startsWith(".")) extension.substring(1) else extension
        if (trimmed.isEmpty() ||
            trimmed.length > MAX_EXTENSION_LENGTH ||
            !trimmed.all(::isAllowedExtensionChar)
        ) {
            throw IllegalArgumentException("Invalid extension for StorageGuard: '$extension'")
        }
        return trimmed.lowercase()
    }

    private fun isAllowedTaskIdChar(ch: Char): Boolean {
        return (ch in 'A'..'Z') || (ch in 'a'..'z') || (ch in '0'..'9') || ch == '_' || ch == '-'
    }

    private fun isAllowedExtensionChar(ch: Char): Boolean {
        return (ch in 'A'..'Z') || (ch in 'a'..'z') || (ch in '0'..'9')
    }

    private fun containsUnsafePathTokens(value: String): Boolean {
        return value == "." ||
            value == ".." ||
            value.contains('/') ||
            value.contains('\\') ||
            value.contains('\u0000') ||
            value.contains("..")
    }

    private fun resolveSafeChild(parent: File, childName: String, rootCanonical: Path): File {
        val candidate = File(parent, childName)
        val candidatePath = candidate.toPath()
        if (Files.isSymbolicLink(candidatePath)) {
            return candidate
        }
        val candidateCanonical = candidate.canonicalFile.toPath()
        if (!candidateCanonical.startsWith(rootCanonical) || candidateCanonical == rootCanonical) {
            throw SecurityException("Resolved path escapes aeroshrink_work sandbox: $childName")
        }
        return candidate
    }

    private fun computeNewestModifiedMillis(entry: File): Long {
        if (!entry.isDirectory || Files.isSymbolicLink(entry.toPath())) {
            return entry.lastModified()
        }
        var newest = entry.lastModified()
        val children = entry.listFiles() ?: return newest
        for (child in children) {
            val childModified = computeNewestModifiedMillis(child)
            if (childModified > newest) {
                newest = childModified
            }
        }
        return newest
    }

    private fun deleteSafelyRecursively(target: File, rootCanonical: Path): Long {
        val targetPath = target.toPath()
        val isSymlink = Files.isSymbolicLink(targetPath)
        if (!target.exists() && !isSymlink) {
            return 0L
        }
        if (isSymlink) {
            val parentCanonical = target.parentFile?.canonicalFile?.toPath()
            if (parentCanonical != null && parentCanonical.startsWith(rootCanonical)) {
                Files.deleteIfExists(targetPath)
            }
            return 0L
        }

        val targetCanonical = target.canonicalFile.toPath()
        if (!targetCanonical.startsWith(rootCanonical) || targetCanonical == rootCanonical) {
            throw SecurityException("Refusing deletion outside aeroshrink_work sandbox.")
        }

        var reclaimed = 0L
        if (target.isDirectory) {
            val children = target.listFiles()
            if (children != null) {
                for (child in children) {
                    reclaimed += deleteSafelyRecursively(child, rootCanonical)
                }
            }
            target.delete()
        } else {
            val length = target.length().coerceAtLeast(0L)
            if (target.delete()) {
                reclaimed += length
            }
        }
        return reclaimed
    }

    companion object {
        const val WORK_DIR_NAME = "aeroshrink_work"
        const val DEFAULT_ORPHAN_MAX_AGE_MS = 24L * 60L * 60L * 1000L
        const val DEFAULT_MINIMUM_FLOOR_BYTES: Long = 200L * 1024L * 1024L
        private const val MAX_UNIQUE_CREATE_ATTEMPTS = 8
        private const val MAX_TASK_ID_LENGTH = 64
        private const val MAX_EXTENSION_LENGTH = 16
    }
}
