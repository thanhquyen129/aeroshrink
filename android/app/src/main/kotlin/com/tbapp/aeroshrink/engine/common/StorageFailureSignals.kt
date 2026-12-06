package com.tbapp.aeroshrink.engine.common

import com.tbapp.aeroshrink.bridge.BatchErrorCode
import java.util.Locale

/**
 * Maps disk-full failures from copy/commit onto [BatchErrorCode.INSUFFICIENT_STORAGE]
 * so the UI does not collapse them into a generic error.
 */
object StorageFailureSignals {
    fun isOutOfSpace(message: String?): Boolean {
        if (message.isNullOrBlank()) return false
        val lower = message.lowercase(Locale.US)
        return lower.contains("enospc") ||
            lower.contains("no space left") ||
            lower.contains("not enough space") ||
            lower.contains("no space")
    }

    fun batchCodeForCommit(message: String?): BatchErrorCode {
        return if (isOutOfSpace(message)) {
            BatchErrorCode.INSUFFICIENT_STORAGE
        } else {
            BatchErrorCode.GALLERY_COMMIT_FAILED
        }
    }
}
