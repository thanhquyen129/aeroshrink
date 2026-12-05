package com.tbapp.aeroshrink.billing

import com.tbapp.aeroshrink.bridge.BillingErrorCode
import com.tbapp.aeroshrink.bridge.BillingPurchaseState
import com.tbapp.aeroshrink.bridge.BillingProductInfo
import com.tbapp.aeroshrink.bridge.EntitlementSnapshot

sealed class StoreEvent {
    data object Unavailable : StoreEvent()
    data object UserCancelled : StoreEvent()
    data object ProductNotFound : StoreEvent()
    data object NotOwned : StoreEvent()
    data class Pending(val token: String) : StoreEvent()
    data class OwnedNeedsAck(val token: String, val purchaseEpochMs: Long) : StoreEvent()
    data class OwnedAcknowledged(val token: String, val purchaseEpochMs: Long) : StoreEvent()
}

enum class AckOutcome {
    SUCCESS,
    UNAVAILABLE,
    FAILED,
}

data class StoreProduct(
    val productId: String,
    val title: String,
    val description: String,
    val formattedPrice: String,
    val currencyCode: String,
)

interface StoreBillingPort {
    fun queryProduct(): StoreProduct?
    fun queryOwnership(): StoreEvent
    fun launchPurchase(activity: android.app.Activity): StoreEvent
    fun acknowledge(purchaseToken: String): AckOutcome
}

/**
 * Applies store events to the offline cache.
 * A Pro cache is written only after a successful acknowledge.
 */
class LifetimeEntitlementCoordinator(
    private val store: EntitlementStore,
    private val port: StoreBillingPort,
    private val activityHost: BillingActivityHost,
    private val sourceLabel: String = "play",
) {
    fun cachedSnapshot(): EntitlementSnapshot {
        val cached = store.loadVerified()
        return if (cached == null) {
            EntitlementSnapshot(
                isLifetimeUnlocked = false,
                state = BillingPurchaseState.NOT_OWNED,
                purchaseEpochMs = null,
                lastVerifiedSource = null,
                isOfflineCache = false,
                errorCode = BillingErrorCode.NONE,
                errorMessage = null,
            )
        } else {
            EntitlementSnapshot(
                isLifetimeUnlocked = true,
                state = BillingPurchaseState.PURCHASED,
                purchaseEpochMs = cached.purchaseEpochMs,
                lastVerifiedSource = "cache",
                isOfflineCache = true,
                errorCode = BillingErrorCode.NONE,
                errorMessage = null,
            )
        }
    }

    fun queryProduct(): BillingProductInfo? {
        val product = runCatching { port.queryProduct() }.getOrNull() ?: return null
        return BillingProductInfo(
            productId = product.productId,
            title = product.title,
            description = product.description,
            formattedPrice = product.formattedPrice,
            currencyCode = product.currencyCode,
        )
    }

    fun refresh(restoring: Boolean): EntitlementSnapshot {
        val event = runCatching { port.queryOwnership() }.getOrElse { StoreEvent.Unavailable }
        return apply(event, restoring = restoring)
    }

    fun purchase(): EntitlementSnapshot {
        val activity = activityHost.currentActivity()
        if (activity == null) {
            return toSnapshot(
                LifetimeEntitlementPolicy.reconcile(
                    StoreObservation.ACTIVITY_DETACHED,
                    hadVerifiedCache = store.isLifetimeUnlocked(),
                ),
                purchaseEpochMs = store.loadVerified()?.purchaseEpochMs,
            )
        }
        val event = runCatching { port.launchPurchase(activity) }.getOrElse { StoreEvent.Unavailable }
        return apply(event, restoring = false)
    }

    fun restore(): EntitlementSnapshot = refresh(restoring = true)

    private fun apply(event: StoreEvent, restoring: Boolean): EntitlementSnapshot {
        val hadCache = store.isLifetimeUnlocked()
        val resolved = when (event) {
            StoreEvent.Unavailable -> StoreObservation.UNAVAILABLE
            StoreEvent.UserCancelled -> StoreObservation.USER_CANCELLED
            StoreEvent.ProductNotFound -> StoreObservation.PRODUCT_NOT_FOUND
            StoreEvent.NotOwned -> StoreObservation.NOT_OWNED
            is StoreEvent.Pending -> StoreObservation.PENDING
            is StoreEvent.OwnedAcknowledged -> StoreObservation.OWNED_ACKNOWLEDGED
            is StoreEvent.OwnedNeedsAck -> when (port.acknowledge(event.token)) {
                AckOutcome.SUCCESS -> StoreObservation.OWNED_ACKNOWLEDGED
                AckOutcome.UNAVAILABLE -> StoreObservation.UNAVAILABLE
                AckOutcome.FAILED -> StoreObservation.PENDING
            }
        }
        val epoch = when (event) {
            is StoreEvent.OwnedAcknowledged -> event.purchaseEpochMs
            is StoreEvent.OwnedNeedsAck -> event.purchaseEpochMs
            else -> store.loadVerified()?.purchaseEpochMs
        }
        val token = when (event) {
            is StoreEvent.OwnedAcknowledged -> event.token
            is StoreEvent.OwnedNeedsAck -> event.token
            else -> null
        }
        val decision = LifetimeEntitlementPolicy.reconcile(resolved, hadCache)
        when (decision.mutation) {
            CacheMutation.CLEAR -> store.clear()
            CacheMutation.KEEP -> Unit
            CacheMutation.WRITE -> {
                if (token != null && epoch != null) {
                    store.saveUnlocked(
                        tokenHash = EntitlementStore.tokenHash(token),
                        purchaseEpochMs = epoch,
                    )
                }
            }
        }
        val state = if (restoring && decision.isLifetimeUnlocked &&
            decision.state == BillingPurchaseState.PURCHASED
        ) {
            BillingPurchaseState.RESTORED
        } else {
            decision.state
        }
        return toSnapshot(decision.copy(state = state), purchaseEpochMs = epoch)
    }

    private fun toSnapshot(
        decision: EntitlementDecision,
        purchaseEpochMs: Long?,
    ): EntitlementSnapshot {
        val cached = store.loadVerified()
        return EntitlementSnapshot(
            isLifetimeUnlocked = decision.isLifetimeUnlocked &&
                (decision.mutation != CacheMutation.CLEAR),
            state = decision.state,
            purchaseEpochMs = cached?.purchaseEpochMs ?: purchaseEpochMs,
            lastVerifiedSource = when {
                decision.isOfflineCache -> "cache"
                decision.mutation == CacheMutation.WRITE -> sourceLabel
                cached != null -> "cache"
                else -> null
            },
            isOfflineCache = decision.isOfflineCache ||
                (decision.isLifetimeUnlocked && decision.mutation == CacheMutation.KEEP),
            errorCode = decision.errorCode,
            errorMessage = decision.errorMessage,
        )
    }
}
