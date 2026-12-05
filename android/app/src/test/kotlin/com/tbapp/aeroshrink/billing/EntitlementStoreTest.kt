package com.tbapp.aeroshrink.billing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EntitlementStoreTest {
    @Test
    fun roundTrip_andTamperFailsClosed() {
        val persistence = MemoryPersistence()
        val store = EntitlementStore(persistence, FakeHmacSigner())
        assertFalse(store.isLifetimeUnlocked())

        store.saveUnlocked(tokenHash = "abc123", purchaseEpochMs = 1_700_000_000_000L)
        val loaded = store.loadVerified()
        assertEquals(LifetimeEntitlementPolicy.PRODUCT_ID, loaded?.productId)
        assertEquals(1_700_000_000_000L, loaded?.purchaseEpochMs)
        assertTrue(store.isLifetimeUnlocked())

        val tampered = persistence.readText()!!.replace("abc123", "deadbeef")
        persistence.writeText(tampered)
        assertNull(store.loadVerified())
        assertFalse(store.isLifetimeUnlocked())
    }

    @Test
    fun clear_removesPro() {
        val store = EntitlementStore(MemoryPersistence(), FakeHmacSigner())
        store.saveUnlocked("hash", 10L)
        store.clear()
        assertFalse(store.isLifetimeUnlocked())
    }

    @Test
    fun coordinator_doesNotWriteProUntilAcknowledgeSucceeds_andKeepsCacheWhenStoreOffline() {
        val persistence = MemoryPersistence()
        val store = EntitlementStore(persistence, FakeHmacSigner())
        store.saveUnlocked("existing", 50L)
        val port = FakeStorePort()
        val host = BillingActivityHost()
        val coordinator = LifetimeEntitlementCoordinator(store, port, host)

        port.nextQuery = StoreEvent.Unavailable
        val offline = coordinator.refresh(restoring = false)
        assertTrue(offline.isLifetimeUnlocked)
        assertTrue(offline.isOfflineCache)
        assertTrue(store.isLifetimeUnlocked())

        port.nextQuery = StoreEvent.OwnedNeedsAck("token-raw", 99L)
        port.ack = AckOutcome.UNAVAILABLE
        val ackOffline = coordinator.refresh(restoring = false)
        assertTrue(ackOffline.isLifetimeUnlocked)
        assertEquals("existing", store.loadVerified()?.tokenHash)

        port.ack = AckOutcome.SUCCESS
        port.nextQuery = StoreEvent.OwnedNeedsAck("token-raw", 99L)
        val unlocked = coordinator.refresh(restoring = false)
        assertTrue(unlocked.isLifetimeUnlocked)
        assertEquals(EntitlementStore.tokenHash("token-raw"), store.loadVerified()?.tokenHash)
        assertFalse(store.loadVerified()!!.tokenHash.contains("token-raw"))

        port.nextQuery = StoreEvent.NotOwned
        val revoked = coordinator.refresh(restoring = false)
        assertFalse(revoked.isLifetimeUnlocked)
        assertFalse(store.isLifetimeUnlocked())
    }

    @Test
    fun purchase_detachedActivity_returnsErrorWithoutClearing() {
        val store = EntitlementStore(MemoryPersistence(), FakeHmacSigner())
        store.saveUnlocked("keep", 7L)
        val coordinator = LifetimeEntitlementCoordinator(
            store,
            FakeStorePort(),
            BillingActivityHost(),
        )
        val snapshot = coordinator.purchase()
        assertTrue(snapshot.isLifetimeUnlocked)
        assertEquals("Purchase screen is no longer available.", snapshot.errorMessage)
        assertTrue(store.isLifetimeUnlocked())
    }

    private class MemoryPersistence : EntitlementPersistence {
        private var text: String? = null
        override fun readText(): String? = text
        override fun writeText(value: String) {
            text = value
        }
        override fun clear() {
            text = null
        }
    }

    private class FakeStorePort : StoreBillingPort {
        var nextQuery: StoreEvent = StoreEvent.Unavailable
        var ack: AckOutcome = AckOutcome.SUCCESS
        override fun queryProduct(): StoreProduct? = StoreProduct(
            productId = LifetimeEntitlementPolicy.PRODUCT_ID,
            title = "Lifetime",
            description = "Pay once",
            formattedPrice = "₫199.000",
            currencyCode = "VND",
        )
        override fun queryOwnership(): StoreEvent = nextQuery
        override fun launchPurchase(activity: android.app.Activity): StoreEvent = nextQuery
        override fun acknowledge(purchaseToken: String): AckOutcome = ack
    }
}
