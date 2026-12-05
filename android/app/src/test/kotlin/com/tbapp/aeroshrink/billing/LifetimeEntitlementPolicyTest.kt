package com.tbapp.aeroshrink.billing

import com.tbapp.aeroshrink.bridge.BillingErrorCode
import com.tbapp.aeroshrink.bridge.BillingPurchaseState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LifetimeEntitlementPolicyTest {
    @Test
    fun unavailable_keepsProCacheAndDoesNotClear() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.UNAVAILABLE,
            hadVerifiedCache = true,
        )
        assertTrue(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, decision.mutation)
        assertTrue(decision.isOfflineCache)
        assertEquals(BillingPurchaseState.PURCHASED, decision.state)
        assertEquals(BillingErrorCode.NONE, decision.errorCode)
    }

    @Test
    fun unavailable_withoutCache_staysLocked() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.UNAVAILABLE,
            hadVerifiedCache = false,
        )
        assertFalse(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, decision.mutation)
        assertEquals(BillingErrorCode.STORE_UNAVAILABLE, decision.errorCode)
    }

    @Test
    fun confirmedNotOwned_clearsPro() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.NOT_OWNED,
            hadVerifiedCache = true,
        )
        assertFalse(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.CLEAR, decision.mutation)
        assertEquals(BillingPurchaseState.REFUNDED, decision.state)
    }

    @Test
    fun confirmedNotOwned_withoutCache_isNotOwned() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.NOT_OWNED,
            hadVerifiedCache = false,
        )
        assertEquals(BillingPurchaseState.NOT_OWNED, decision.state)
        assertEquals(CacheMutation.CLEAR, decision.mutation)
    }

    @Test
    fun revoked_clearsPro() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.REVOKED,
            hadVerifiedCache = true,
        )
        assertFalse(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.CLEAR, decision.mutation)
        assertEquals(BillingPurchaseState.REFUNDED, decision.state)
    }

    @Test
    fun pending_doesNotUnlockAndDoesNotClearExistingPro() {
        val fresh = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.PENDING,
            hadVerifiedCache = false,
        )
        assertFalse(fresh.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, fresh.mutation)
        assertEquals(BillingPurchaseState.PENDING, fresh.state)

        val existing = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.PENDING,
            hadVerifiedCache = true,
        )
        assertTrue(existing.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, existing.mutation)
    }

    @Test
    fun ownedAcknowledged_writesPro() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.OWNED_ACKNOWLEDGED,
            hadVerifiedCache = false,
        )
        assertTrue(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.WRITE, decision.mutation)
        assertEquals(BillingPurchaseState.PURCHASED, decision.state)
    }

    @Test
    fun userCancelled_keepsExistingPro() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.USER_CANCELLED,
            hadVerifiedCache = true,
        )
        assertTrue(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, decision.mutation)
        assertEquals(BillingPurchaseState.CANCELLED, decision.state)
    }

    @Test
    fun activityDetached_doesNotClearPro() {
        val decision = LifetimeEntitlementPolicy.reconcile(
            StoreObservation.ACTIVITY_DETACHED,
            hadVerifiedCache = true,
        )
        assertTrue(decision.isLifetimeUnlocked)
        assertEquals(CacheMutation.KEEP, decision.mutation)
        assertEquals(BillingErrorCode.UNKNOWN, decision.errorCode)
    }
}
