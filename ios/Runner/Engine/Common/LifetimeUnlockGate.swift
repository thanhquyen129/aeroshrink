import Foundation

/// Process-wide Lifetime probe used by Overnight / Bedside before they schedule or run.
/// Defaults to locked. AppDelegate installs the Keychain-backed provider at launch.
final class LifetimeUnlockGate: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: () -> Bool = { false }

    func isUnlocked() -> Bool {
        lock.lock()
        let current = provider
        lock.unlock()
        return current()
    }

    func setProvider(_ provider: @escaping () -> Bool) {
        lock.lock()
        self.provider = provider
        lock.unlock()
    }
}
