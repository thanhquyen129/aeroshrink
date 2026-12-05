import Foundation
import CommonCrypto
import Security

protocol EntitlementPersistence: AnyObject {
    func read() -> Data?
    func write(_ data: Data) throws
    func clear()
}

final class MemoryEntitlementPersistence: EntitlementPersistence {
    private var data: Data?
    func read() -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
    func clear() { data = nil }
}

final class KeychainEntitlementPersistence: EntitlementPersistence {
    private let service: String
    private let account: String

    init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    func read() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    func write(_ data: Data) throws {
        clear()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            throw KeychainEntitlementError.status(status)
        }
    }

    func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum KeychainEntitlementError: Error {
    case status(OSStatus)
}

protocol HmacSigning {
    func sign(_ payload: Data) -> Data
}

struct FixedKeyHmacSigner: HmacSigning {
    let key: Data
    func sign(_ payload: Data) -> Data {
        var mac = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
        mac.withUnsafeMutableBytes { macBytes in
            key.withUnsafeBytes { keyBytes in
                payload.withUnsafeBytes { payloadBytes in
                    CCHmac(
                        CCHmacAlgorithm(kCCHmacAlgSHA256),
                        keyBytes.baseAddress,
                        key.count,
                        payloadBytes.baseAddress,
                        payload.count,
                        macBytes.baseAddress
                    )
                }
            }
        }
        return mac
    }
}

struct StoredEntitlement: Equatable {
    let productId: String
    let transactionId: String
    let purchaseEpochMs: Int64
}

final class LifetimeEntitlementStore {
    static let shared: LifetimeEntitlementStore = {
        let persistence = KeychainEntitlementPersistence(
            service: "com.tbapp.aeroshrink.lifetime",
            account: "entitlement"
        )
        let keyPersistence = KeychainEntitlementPersistence(
            service: "com.tbapp.aeroshrink.lifetime",
            account: "hmac-key"
        )
        let signer = KeychainHmacSigner(keyPersistence: keyPersistence)
        return LifetimeEntitlementStore(persistence: persistence, signer: signer)
    }()

    private let persistence: EntitlementPersistence
    private let signer: HmacSigning
    private let lock = NSLock()

    init(persistence: EntitlementPersistence, signer: HmacSigning) {
        self.persistence = persistence
        self.signer = signer
    }

    func isLifetimeUnlocked() -> Bool {
        loadVerified() != nil
    }

    func loadVerified() -> StoredEntitlement? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = persistence.read(),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 5,
              lines[0] == "1",
              lines[1] == LifetimeEntitlementPolicy.productId,
              !lines[2].isEmpty,
              let epoch = Int64(lines[3]),
              let mac = Data(base64Encoded: lines[4]) else {
            return nil
        }
        let payload = Data("1\n\(lines[1])\n\(lines[2])\n\(lines[3])".utf8)
        let expected = signer.sign(payload)
        guard expected.count == mac.count, expected == mac else { return nil }
        return StoredEntitlement(productId: lines[1], transactionId: lines[2], purchaseEpochMs: epoch)
    }

    func saveUnlocked(transactionId: String, purchaseEpochMs: Int64) {
        lock.lock()
        defer { lock.unlock() }
        let payload = Data("1\n\(LifetimeEntitlementPolicy.productId)\n\(transactionId)\n\(purchaseEpochMs)".utf8)
        let mac = signer.sign(payload).base64EncodedString()
        let body = "1\n\(LifetimeEntitlementPolicy.productId)\n\(transactionId)\n\(purchaseEpochMs)\n\(mac)"
        try? persistence.write(Data(body.utf8))
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        persistence.clear()
    }
}

final class KeychainHmacSigner: HmacSigning {
    private let keyPersistence: EntitlementPersistence

    init(keyPersistence: EntitlementPersistence) {
        self.keyPersistence = keyPersistence
    }

    func sign(_ payload: Data) -> Data {
        let key = loadOrCreateKey()
        return FixedKeyHmacSigner(key: key).sign(payload)
    }

    private func loadOrCreateKey() -> Data {
        if let existing = keyPersistence.read(), existing.count == 32 {
            return existing
        }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
        }
        if status != errSecSuccess {
            key = Data("aeroshrink-lifetime-hmac-fallback".utf8)
        }
        try? keyPersistence.write(key)
        return key
    }
}
