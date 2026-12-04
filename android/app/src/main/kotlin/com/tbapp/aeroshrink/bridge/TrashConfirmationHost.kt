package com.tbapp.aeroshrink.bridge

import android.content.IntentSender
import java.util.concurrent.atomic.AtomicReference

/**
 * Outcome returned by [TrashConfirmationHost] after launching an Android OS
 * `MediaStore.createTrashRequest` `IntentSender` confirmation dialog.
 */
enum class IntentSenderConfirmationResult {
    ALLOWED,
    DENIED,
    UNAVAILABLE_ACTIVITY,
    FAILED,
}

/**
 * Decoupled UI-layer boundary implemented by `MainActivity` so `engine/` NEVER imports
 * `Activity` or `Fragment` (Iron Rule 2).
 */
interface TrashConfirmationHost {
    fun launchTrashConfirmation(
        intentSender: IntentSender,
        onResult: (IntentSenderConfirmationResult) -> Unit,
    )
}

/**
 * Thread-safe registry holding the currently attached [TrashConfirmationHost].
 * If no Activity is attached (detached/backgrounded), invocations fail fast with
 * [IntentSenderConfirmationResult.UNAVAILABLE_ACTIVITY] and NEVER hang Pigeon `@async` calls.
 */
class TrashConfirmationHostRegistry {
    private val hostRef = AtomicReference<TrashConfirmationHost?>(null)

    fun attach(host: TrashConfirmationHost) {
        hostRef.set(host)
    }

    fun detach(host: TrashConfirmationHost) {
        hostRef.compareAndSet(host, null)
    }

    fun currentHost(): TrashConfirmationHost? = hostRef.get()

    fun launchOrFailFast(
        intentSender: IntentSender,
        onResult: (IntentSenderConfirmationResult) -> Unit,
    ) {
        val host = hostRef.get()
        if (host == null) {
            onResult(IntentSenderConfirmationResult.UNAVAILABLE_ACTIVITY)
            return
        }
        try {
            host.launchTrashConfirmation(intentSender, onResult)
        } catch (_: Throwable) {
            onResult(IntentSenderConfirmationResult.FAILED)
        }
    }
}
