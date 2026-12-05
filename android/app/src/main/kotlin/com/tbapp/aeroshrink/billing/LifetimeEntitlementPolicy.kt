package com.tbapp.aeroshrink.billing

import com.tbapp.aeroshrink.bridge.BillingErrorCode
import com.tbapp.aeroshrink.bridge.BillingPurchaseState

/**
 * Pure decision table for Lifetime entitlement.
 * Store-unavailable / network failures never clear a verified Pro cache.
 * Pro is cleared only when the store answers OK that the user does not own
 * the product, or when a revocation is confirmed.
 */
enum class StoreObservation {
    UNAVAILABLE,
    NOT_OWNED,
    REVOKED,
    PENDING,
    OWNED_ACKNOWLEDGED,
    USER_CANCELLED,
    PRODUCT_NOT_FOUND,
    ACTIVITY_DETACHED,
}

enum class CacheMutation {
    KEEP,
    CLEAR,
    WRITE,
}

data class EntitlementDecision(
    val isLifetimeUnlocked: Boolean,
    val mutation: CacheMutation,
    val state: BillingPurchaseState,
    val errorCode: BillingErrorCode,
    val isOfflineCache: Boolean,
    val errorMessage: String?,
)

object LifetimeEntitlementPolicy {
    const val PRODUCT_ID: String = "com.tbapp.aeroshrink.lifetime"

    fun reconcile(
        observation: StoreObservation,
        hadVerifiedCache: Boolean,
    ): EntitlementDecision {
        return when (observation) {
            StoreObservation.UNAVAILABLE -> EntitlementDecision(
                isLifetimeUnlocked = hadVerifiedCache,
                mutation = CacheMutation.KEEP,
                state = if (hadVerifiedCache) {
                    BillingPurchaseState.PURCHASED
                } else {
                    BillingPurchaseState.ERROR
                },
                errorCode = if (hadVerifiedCache) {
                    BillingErrorCode.NONE
                } else {
                    BillingErrorCode.STORE_UNAVAILABLE
                },
                isOfflineCache = hadVerifiedCache,
                errorMessage = if (hadVerifiedCache) {
                    null
                } else {
                    "Store is unreachable. Lifetime status was not changed."
                },
            )

            StoreObservation.NOT_OWNED -> EntitlementDecision(
                isLifetimeUnlocked = false,
                mutation = CacheMutation.CLEAR,
                state = if (hadVerifiedCache) {
                    BillingPurchaseState.REFUNDED
                } else {
                    BillingPurchaseState.NOT_OWNED
                },
                errorCode = BillingErrorCode.NONE,
                isOfflineCache = false,
                errorMessage = if (hadVerifiedCache) {
                    "Store confirmed the Lifetime purchase is no longer owned."
                } else {
                    null
                },
            )

            StoreObservation.REVOKED -> EntitlementDecision(
                isLifetimeUnlocked = false,
                mutation = CacheMutation.CLEAR,
                state = BillingPurchaseState.REFUNDED,
                errorCode = BillingErrorCode.NONE,
                isOfflineCache = false,
                errorMessage = "Lifetime purchase was revoked or refunded.",
            )

            StoreObservation.PENDING -> EntitlementDecision(
                isLifetimeUnlocked = hadVerifiedCache,
                mutation = CacheMutation.KEEP,
                state = BillingPurchaseState.PENDING,
                errorCode = BillingErrorCode.PENDING,
                isOfflineCache = false,
                errorMessage = "Payment is pending. Lifetime stays locked until the store acknowledges it.",
            )

            StoreObservation.OWNED_ACKNOWLEDGED -> EntitlementDecision(
                isLifetimeUnlocked = true,
                mutation = CacheMutation.WRITE,
                state = BillingPurchaseState.PURCHASED,
                errorCode = BillingErrorCode.NONE,
                isOfflineCache = false,
                errorMessage = null,
            )

            StoreObservation.USER_CANCELLED -> EntitlementDecision(
                isLifetimeUnlocked = hadVerifiedCache,
                mutation = CacheMutation.KEEP,
                state = BillingPurchaseState.CANCELLED,
                errorCode = BillingErrorCode.USER_CANCELLED,
                isOfflineCache = hadVerifiedCache,
                errorMessage = "Purchase cancelled.",
            )

            StoreObservation.PRODUCT_NOT_FOUND -> EntitlementDecision(
                isLifetimeUnlocked = hadVerifiedCache,
                mutation = CacheMutation.KEEP,
                state = if (hadVerifiedCache) {
                    BillingPurchaseState.PURCHASED
                } else {
                    BillingPurchaseState.ERROR
                },
                errorCode = BillingErrorCode.PRODUCT_NOT_FOUND,
                isOfflineCache = hadVerifiedCache,
                errorMessage = "Lifetime product is not available from the store.",
            )

            StoreObservation.ACTIVITY_DETACHED -> EntitlementDecision(
                isLifetimeUnlocked = hadVerifiedCache,
                mutation = CacheMutation.KEEP,
                state = BillingPurchaseState.ERROR,
                errorCode = BillingErrorCode.UNKNOWN,
                isOfflineCache = hadVerifiedCache,
                errorMessage = "Purchase screen is no longer available.",
            )
        }
    }
}
