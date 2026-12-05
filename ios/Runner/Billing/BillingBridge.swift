import Foundation

final class BillingBridge: BillingHostApi {
    private let gateway: StoreKitLifetimeGateway

    init(store: LifetimeEntitlementStore = .shared) {
        self.gateway = StoreKitLifetimeGateway(store: store)
        gateway.start()
    }

    deinit {
        gateway.stop()
    }

    func getEntitlement() throws -> EntitlementSnapshot {
        gateway.cachedSnapshot()
    }

    func queryLifetimeProduct(completion: @escaping (Result<BillingProductInfo?, Error>) -> Void) {
        Task {
            let product = await gateway.queryProduct()
            completion(.success(product))
        }
    }

    func purchaseLifetime(completion: @escaping (Result<EntitlementSnapshot, Error>) -> Void) {
        Task {
            let snapshot = await gateway.purchase()
            completion(.success(snapshot))
        }
    }

    func restorePurchases(completion: @escaping (Result<EntitlementSnapshot, Error>) -> Void) {
        Task {
            let snapshot = await gateway.restore()
            completion(.success(snapshot))
        }
    }

    func refreshEntitlement(completion: @escaping (Result<EntitlementSnapshot, Error>) -> Void) {
        Task {
            let snapshot = await gateway.refresh(restoring: false)
            completion(.success(snapshot))
        }
    }

    func stop() {
        gateway.stop()
    }
}
