import Foundation

enum StoreObservation: Equatable {
    case unavailable
    case notOwned
    case revoked
    case pending
    case ownedAcknowledged
    case userCancelled
    case productNotFound
}

enum CacheMutation: Equatable {
    case keep
    case clear
    case write
}

struct EntitlementDecision: Equatable {
    let isLifetimeUnlocked: Bool
    let mutation: CacheMutation
    let stateName: String
    let errorName: String
    let isOfflineCache: Bool
    let errorMessage: String?
}

enum LifetimeEntitlementPolicy {
    static let productId = "com.tbapp.aeroshrink.lifetime"

    static func reconcile(
        observation: StoreObservation,
        hadVerifiedCache: Bool
    ) -> EntitlementDecision {
        switch observation {
        case .unavailable:
            return EntitlementDecision(
                isLifetimeUnlocked: hadVerifiedCache,
                mutation: .keep,
                stateName: hadVerifiedCache ? "purchased" : "error",
                errorName: hadVerifiedCache ? "none" : "storeUnavailable",
                isOfflineCache: hadVerifiedCache,
                errorMessage: hadVerifiedCache ? nil : "Store is unreachable. Lifetime status was not changed."
            )
        case .notOwned:
            return EntitlementDecision(
                isLifetimeUnlocked: false,
                mutation: .clear,
                stateName: hadVerifiedCache ? "refunded" : "notOwned",
                errorName: "none",
                isOfflineCache: false,
                errorMessage: hadVerifiedCache ? "Store confirmed the Lifetime purchase is no longer owned." : nil
            )
        case .revoked:
            return EntitlementDecision(
                isLifetimeUnlocked: false,
                mutation: .clear,
                stateName: "refunded",
                errorName: "none",
                isOfflineCache: false,
                errorMessage: "Lifetime purchase was revoked or refunded."
            )
        case .pending:
            return EntitlementDecision(
                isLifetimeUnlocked: hadVerifiedCache,
                mutation: .keep,
                stateName: "pending",
                errorName: "pending",
                isOfflineCache: false,
                errorMessage: "Payment is pending. Lifetime stays locked until the store acknowledges it."
            )
        case .ownedAcknowledged:
            return EntitlementDecision(
                isLifetimeUnlocked: true,
                mutation: .write,
                stateName: "purchased",
                errorName: "none",
                isOfflineCache: false,
                errorMessage: nil
            )
        case .userCancelled:
            return EntitlementDecision(
                isLifetimeUnlocked: hadVerifiedCache,
                mutation: .keep,
                stateName: "cancelled",
                errorName: "userCancelled",
                isOfflineCache: hadVerifiedCache,
                errorMessage: "Purchase cancelled."
            )
        case .productNotFound:
            return EntitlementDecision(
                isLifetimeUnlocked: hadVerifiedCache,
                mutation: .keep,
                stateName: hadVerifiedCache ? "purchased" : "error",
                errorName: "productNotFound",
                isOfflineCache: hadVerifiedCache,
                errorMessage: "Lifetime product is not available from the store."
            )
        }
    }
}
