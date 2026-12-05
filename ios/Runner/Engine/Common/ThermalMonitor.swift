import Foundation

protocol ThermalStateProviding {
    var currentThermalState: ProcessInfo.ThermalState { get }
}

struct ProcessInfoThermalStateProvider: ThermalStateProviding {
    var currentThermalState: ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }
}

/// Monitors `ProcessInfo.thermalState` and forwards deduplicated thermal transitions.
final class ThermalMonitor {
    private let stateProvider: ThermalStateProviding
    private let notificationCenter: NotificationCenter
    private let notificationObject: Any?
    private let lock = NSLock()
    private var observerToken: NSObjectProtocol?
    private var lastEmittedLevel: EngineDeviceThermalLevel?

    init(
        stateProvider: ThermalStateProviding = ProcessInfoThermalStateProvider(),
        notificationCenter: NotificationCenter = .default,
        notificationObject: Any? = ProcessInfo.processInfo
    ) {
        self.stateProvider = stateProvider
        self.notificationCenter = notificationCenter
        self.notificationObject = notificationObject
    }

    deinit {
        stopListening()
    }

    func currentThermalLevel() -> EngineDeviceThermalLevel {
        return ThermalMonitor.mapThermalState(stateProvider.currentThermalState)
    }

    func startListening(onLevelChanged: @escaping (EngineDeviceThermalLevel) -> Void) {
        lock.lock()
        stopListeningLocked()
        lastEmittedLevel = ThermalMonitor.mapThermalState(stateProvider.currentThermalState)
        let token = notificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: notificationObject,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            let mapped = self.currentThermalLevel()
            var shouldEmit = false
            self.lock.lock()
            if self.observerToken != nil && mapped != self.lastEmittedLevel {
                self.lastEmittedLevel = mapped
                shouldEmit = true
            }
            self.lock.unlock()
            if shouldEmit {
                onLevelChanged(mapped)
            }
        }
        observerToken = token
        lock.unlock()
    }

    func stopListening() {
        lock.lock()
        stopListeningLocked()
        lock.unlock()
    }

    private func stopListeningLocked() {
        if let token = observerToken {
            notificationCenter.removeObserver(token)
            observerToken = nil
        }
        lastEmittedLevel = nil
    }

    static func mapThermalState(_ state: ProcessInfo.ThermalState) -> EngineDeviceThermalLevel {
        switch state {
        case .nominal:
            return .nominal
        case .fair:
            return .fair
        case .serious:
            return .serious
        case .critical:
            return .critical
        @unknown default:
            return .serious
        }
    }
}
