import XCTest
@testable import Runner

final class LifetimeEntitlementPolicyTests: XCTestCase {
    func testUnavailableKeepsProCache() {
        let decision = LifetimeEntitlementPolicy.reconcile(observation: .unavailable, hadVerifiedCache: true)
        XCTAssertTrue(decision.isLifetimeUnlocked)
        XCTAssertEqual(decision.mutation, .keep)
        XCTAssertTrue(decision.isOfflineCache)
        XCTAssertEqual(decision.stateName, "purchased")
    }

    func testConfirmedNotOwnedClearsPro() {
        let decision = LifetimeEntitlementPolicy.reconcile(observation: .notOwned, hadVerifiedCache: true)
        XCTAssertFalse(decision.isLifetimeUnlocked)
        XCTAssertEqual(decision.mutation, .clear)
        XCTAssertEqual(decision.stateName, "refunded")
    }

    func testRevokedClearsPro() {
        let decision = LifetimeEntitlementPolicy.reconcile(observation: .revoked, hadVerifiedCache: true)
        XCTAssertEqual(decision.mutation, .clear)
        XCTAssertEqual(decision.stateName, "refunded")
    }

    func testPendingDoesNotGrantOrClear() {
        let fresh = LifetimeEntitlementPolicy.reconcile(observation: .pending, hadVerifiedCache: false)
        XCTAssertFalse(fresh.isLifetimeUnlocked)
        XCTAssertEqual(fresh.mutation, .keep)
        let existing = LifetimeEntitlementPolicy.reconcile(observation: .pending, hadVerifiedCache: true)
        XCTAssertTrue(existing.isLifetimeUnlocked)
        XCTAssertEqual(existing.mutation, .keep)
    }

    func testOwnedWritesCacheAndTamperFails() {
        let memory = MemoryEntitlementPersistence()
        let store = LifetimeEntitlementStore(
            persistence: memory,
            signer: FixedKeyHmacSigner(key: Data([7, 3, 9, 1]))
        )
        XCTAssertFalse(store.isLifetimeUnlocked())
        store.saveUnlocked(transactionId: "tx-1", purchaseEpochMs: 42)
        XCTAssertEqual(store.loadVerified()?.transactionId, "tx-1")
        if var text = String(data: memory.read() ?? Data(), encoding: .utf8) {
            text = text.replacingOccurrences(of: "tx-1", with: "tx-2")
            try? memory.write(Data(text.utf8))
        }
        XCTAssertNil(store.loadVerified())
    }

    func testStoreOfflineDoesNotClearExistingPro() {
        let store = LifetimeEntitlementStore(
            persistence: MemoryEntitlementPersistence(),
            signer: FixedKeyHmacSigner(key: Data([1, 2, 3, 4]))
        )
        store.saveUnlocked(transactionId: "keep", purchaseEpochMs: 9)
        let decision = LifetimeEntitlementPolicy.reconcile(observation: .unavailable, hadVerifiedCache: store.isLifetimeUnlocked())
        XCTAssertEqual(decision.mutation, .keep)
        XCTAssertTrue(store.isLifetimeUnlocked())
        if decision.mutation == .clear {
            store.clear()
        }
        XCTAssertTrue(store.isLifetimeUnlocked())
    }
}
