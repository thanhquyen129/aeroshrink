import Foundation
import StoreKit

/// StoreKit 2 Lifetime gateway. Runner-only.
/// `transaction.finish()` runs only after the Keychain write.
/// Offline / thrown store errors never clear a verified Pro cache.
/// A cache is cleared only when entitlements enumerate successfully without ownership
/// or when `revocationDate != nil`.
final class StoreKitLifetimeGateway {
    static let productId = LifetimeEntitlementPolicy.productId

    private let store: LifetimeEntitlementStore
    private var updatesTask: Task<Void, Never>?

    init(store: LifetimeEntitlementStore) {
        self.store = store
    }

    func start() {
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
    }

    func stop() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    deinit {
        updatesTask?.cancel()
    }

    func cachedSnapshot() -> EntitlementSnapshot {
        if let cached = store.loadVerified() {
            return EntitlementSnapshot(
                isLifetimeUnlocked: true,
                state: .purchased,
                purchaseEpochMs: cached.purchaseEpochMs,
                lastVerifiedSource: "cache",
                isOfflineCache: true,
                errorCode: .none,
                errorMessage: nil
            )
        }
        return EntitlementSnapshot(
            isLifetimeUnlocked: false,
            state: .notOwned,
            purchaseEpochMs: nil,
            lastVerifiedSource: nil,
            isOfflineCache: false,
            errorCode: .none,
            errorMessage: nil
        )
    }

    func queryProduct() async -> BillingProductInfo? {
        do {
            let products = try await Product.products(for: [Self.productId])
            guard let product = products.first else { return nil }
            return BillingProductInfo(
                productId: product.id,
                title: product.displayName,
                description: product.description,
                formattedPrice: product.displayPrice,
                currencyCode: product.priceFormatStyle.currencyCode
            )
        } catch {
            return nil
        }
    }

    func purchase() async -> EntitlementSnapshot {
        do {
            let products = try await Product.products(for: [Self.productId])
            guard let product = products.first else {
                return apply(.productNotFound, restoring: false, transactionId: nil, epochMs: nil)
            }
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    return apply(.unavailable, restoring: false, transactionId: nil, epochMs: nil)
                }
                if transaction.revocationDate != nil {
                    return apply(.revoked, restoring: false, transactionId: nil, epochMs: nil)
                }
                let epoch = Int64((transaction.purchaseDate.timeIntervalSince1970 * 1000.0).rounded())
                let snapshot = apply(
                    .ownedAcknowledged,
                    restoring: false,
                    transactionId: String(transaction.id),
                    epochMs: epoch
                )
                await transaction.finish()
                return snapshot
            case .userCancelled:
                return apply(.userCancelled, restoring: false, transactionId: nil, epochMs: nil)
            case .pending:
                return apply(.pending, restoring: false, transactionId: nil, epochMs: nil)
            @unknown default:
                return apply(.unavailable, restoring: false, transactionId: nil, epochMs: nil)
            }
        } catch {
            return apply(.unavailable, restoring: false, transactionId: nil, epochMs: nil)
        }
    }

    func restore() async -> EntitlementSnapshot {
        do {
            try await AppStore.sync()
        } catch {
            return apply(.unavailable, restoring: true, transactionId: nil, epochMs: nil)
        }
        return await refresh(restoring: true)
    }

    func refresh(restoring: Bool) async -> EntitlementSnapshot {
        do {
            var owned: (id: String, epoch: Int64, transaction: Transaction)?
            var sawRevoked = false
            for await result in Transaction.currentEntitlements {
                guard case .verified(let transaction) = result else { continue }
                guard transaction.productID == Self.productId else { continue }
                if transaction.revocationDate != nil {
                    sawRevoked = true
                    continue
                }
                let epoch = Int64((transaction.purchaseDate.timeIntervalSince1970 * 1000.0).rounded())
                owned = (String(transaction.id), epoch, transaction)
            }
            if let owned {
                let snapshot = apply(
                    .ownedAcknowledged,
                    restoring: restoring,
                    transactionId: owned.id,
                    epochMs: owned.epoch
                )
                await owned.transaction.finish()
                return snapshot
            }
            if sawRevoked {
                return apply(.revoked, restoring: restoring, transactionId: nil, epochMs: nil)
            }
            return apply(.notOwned, restoring: restoring, transactionId: nil, epochMs: nil)
        } catch {
            return apply(.unavailable, restoring: restoring, transactionId: nil, epochMs: nil)
        }
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        guard transaction.productID == Self.productId else { return }
        if transaction.revocationDate != nil {
            _ = apply(.revoked, restoring: false, transactionId: nil, epochMs: nil)
            await transaction.finish()
            return
        }
        let epoch = Int64((transaction.purchaseDate.timeIntervalSince1970 * 1000.0).rounded())
        _ = apply(
            .ownedAcknowledged,
            restoring: false,
            transactionId: String(transaction.id),
            epochMs: epoch
        )
        await transaction.finish()
    }

    @discardableResult
    private func apply(
        _ observation: StoreObservation,
        restoring: Bool,
        transactionId: String?,
        epochMs: Int64?
    ) -> EntitlementSnapshot {
        let hadCache = store.isLifetimeUnlocked()
        let decision = LifetimeEntitlementPolicy.reconcile(
            observation: observation,
            hadVerifiedCache: hadCache
        )
        switch decision.mutation {
        case .clear:
            store.clear()
        case .keep:
            break
        case .write:
            if let transactionId, let epochMs {
                store.saveUnlocked(transactionId: transactionId, purchaseEpochMs: epochMs)
            }
        }
        let cached = store.loadVerified()
        var state = mapState(decision.stateName)
        if restoring && decision.isLifetimeUnlocked && state == .purchased {
            state = .restored
        }
        return EntitlementSnapshot(
            isLifetimeUnlocked: decision.isLifetimeUnlocked && decision.mutation != .clear,
            state: state,
            purchaseEpochMs: cached?.purchaseEpochMs ?? epochMs,
            lastVerifiedSource: decision.isOfflineCache ? "cache" : (decision.mutation == .write ? "storekit" : (cached == nil ? nil : "cache")),
            isOfflineCache: decision.isOfflineCache,
            errorCode: mapError(decision.errorName),
            errorMessage: decision.errorMessage
        )
    }

    private func mapState(_ name: String) -> BillingPurchaseState {
        switch name {
        case "notOwned": return .notOwned
        case "pending": return .pending
        case "purchased": return .purchased
        case "restored": return .restored
        case "cancelled": return .cancelled
        case "refunded": return .refunded
        case "error": return .error
        default: return .unknown
        }
    }

    private func mapError(_ name: String) -> BillingErrorCode {
        switch name {
        case "none": return .none
        case "storeUnavailable": return .storeUnavailable
        case "productNotFound": return .productNotFound
        case "userCancelled": return .userCancelled
        case "pending": return .pending
        case "networkUnavailable": return .networkUnavailable
        case "verificationFailed": return .verificationFailed
        default: return .unknown
        }
    }
}
