import Darwin
import Foundation

protocol DiskSpaceProviding {
    func availableBytes(for directoryURL: URL) -> Int64
}

struct URLVolumeDiskSpaceProvider: DiskSpaceProviding {
    func availableBytes(for directoryURL: URL) -> Int64 {
        guard let target = resolveExistingDirectory(directoryURL) else {
            return 0
        }
        do {
            let values = try target.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ])
            if let importantCapacity = values.volumeAvailableCapacityForImportantUsage {
                return max(0, importantCapacity)
            }
            if let standardCapacity = values.volumeAvailableCapacity {
                return max(0, Int64(standardCapacity))
            }
            return 0
        } catch {
            return 0
        }
    }

    private func resolveExistingDirectory(_ url: URL) -> URL? {
        let fm = FileManager.default
        var current = url.standardizedFileURL
        while true {
            if fm.fileExists(atPath: current.path) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }
}

enum StorageGuardError: Error, Equatable {
    case invalidPathComponent(String)
    case pathEscapedSandbox(String)
    case directoryCreationFailed(String)
    case fileCreationFailed(String)
}

/// Enforces isolated scratch space (`temporaryDirectory/aeroshrink_work/`),
/// integer-safe 1.5x preflight storage checks, path-traversal-proof temp files,
/// and guaranteed zero-leak cleanup.
final class StorageGuard {
    static let workDirectoryName = "aeroshrink_work"
    static let defaultOrphanMaxAgeSeconds: TimeInterval = 24 * 60 * 60
    static let defaultMinimumFloorBytes: Int64 = 200 * 1024 * 1024
    private static let maxUniqueCreateAttempts = 8

    let workDirectory: URL
    private let diskSpaceProvider: DiskSpaceProviding
    private let nowProvider: () -> Date
    private let fileManager: FileManager
    private let minimumFloorBytes: Int64

    init(
        workParentDirectory: URL = FileManager.default.temporaryDirectory,
        diskSpaceProvider: DiskSpaceProviding = URLVolumeDiskSpaceProvider(),
        nowProvider: @escaping () -> Date = { Date() },
        fileManager: FileManager = .default,
        minimumFloorBytes: Int64 = StorageGuard.defaultMinimumFloorBytes
    ) {
        self.workDirectory = workParentDirectory
            .appendingPathComponent(StorageGuard.workDirectoryName, isDirectory: true)
            .standardizedFileURL
        self.diskSpaceProvider = diskSpaceProvider
        self.nowProvider = nowProvider
        self.fileManager = fileManager
        self.minimumFloorBytes = max(0, minimumFloorBytes)
    }

    func checkPreflight(inputFileSizeBytes: Int64) -> EngineStorageCheckResult {
        return autoreleasepool {
            ensureWorkDirectoryIfNeeded()
            let available = max(0, diskSpaceProvider.availableBytes(for: workDirectory))
            if inputFileSizeBytes < 0 {
                return EngineStorageCheckResult(
                    hasEnoughSpace: false,
                    availableBytes: available,
                    requiredBytes: 0
                )
            }

            if inputFileSizeBytes == 0 {
                let requiredBytes = minimumFloorBytes
                let hasEnoughSpace: Bool = requiredBytes <= 0
                    ? (available > 0)
                    : (available > requiredBytes)
                return EngineStorageCheckResult(
                    hasEnoughSpace: hasEnoughSpace,
                    availableBytes: available,
                    requiredBytes: requiredBytes
                )
            }

            let halfFloor = inputFileSizeBytes / 2
            let remainder = inputFileSizeBytes % 2
            if inputFileSizeBytes > Int64.max - halfFloor - remainder {
                return EngineStorageCheckResult(
                    hasEnoughSpace: false,
                    availableBytes: available,
                    requiredBytes: Int64.max
                )
            }

            let scaledRequired = inputFileSizeBytes + halfFloor + remainder
            let thresholdFloor = inputFileSizeBytes + halfFloor
            let requiredBytes = max(minimumFloorBytes, scaledRequired)
            let compareFloor = max(minimumFloorBytes, thresholdFloor)
            let hasEnoughSpace = available > compareFloor

            return EngineStorageCheckResult(
                hasEnoughSpace: hasEnoughSpace,
                availableBytes: available,
                requiredBytes: requiredBytes
            )
        }
    }

    func createTempOutputFile(taskId: String, extension ext: String) throws -> URL {
        return try autoreleasepool {
            let safeTaskId = try validateTaskId(taskId)
            let safeExt = try validateExtension(ext)
            try ensureWorkDirectoryOrThrow()

            let rootCanonical = canonicalDirectoryPath(workDirectory)
            let taskDir = try resolveSafeChild(
                parent: workDirectory,
                childName: safeTaskId,
                isDirectory: true,
                rootCanonicalPath: rootCanonical
            )

            if isSymbolicLink(at: taskDir) {
                throw StorageGuardError.pathEscapedSandbox("Refusing symlink inside aeroshrink_work.")
            }
            var isDir: ObjCBool = false
            if !fileManager.fileExists(atPath: taskDir.path, isDirectory: &isDir) {
                do {
                    try fileManager.createDirectory(
                        at: taskDir,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                } catch {
                    throw StorageGuardError.directoryCreationFailed(error.localizedDescription)
                }
            } else if !isDir.boolValue {
                throw StorageGuardError.directoryCreationFailed("Task scratch path is not a directory.")
            }

            let resolvedTaskPath = taskDir.resolvingSymlinksInPath().standardizedFileURL.path
            guard isContained(childPath: resolvedTaskPath, insideRootPath: rootCanonical) else {
                throw StorageGuardError.pathEscapedSandbox("Task directory escaped aeroshrink_work.")
            }

            for _ in 0..<StorageGuard.maxUniqueCreateAttempts {
                let fileName = "out_\(UUID().uuidString).\(safeExt)"
                let candidate = try resolveSafeChild(
                    parent: taskDir,
                    childName: fileName,
                    isDirectory: false,
                    rootCanonicalPath: rootCanonical
                )
                let fd = Darwin.open(candidate.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
                if fd >= 0 {
                    Darwin.close(fd)
                    return candidate
                }
            }
            throw StorageGuardError.fileCreationFailed("Unable to atomically create temp file.")
        }
    }

    @discardableResult
    func cleanupTaskFiles(taskId: String) throws -> Int64 {
        let safeTaskId = try validateTaskId(taskId)
        guard fileManager.fileExists(atPath: workDirectory.path) else {
            return 0
        }
        let rootCanonical = canonicalDirectoryPath(workDirectory)
        let taskDir = try resolveSafeChild(
            parent: workDirectory,
            childName: safeTaskId,
            isDirectory: true,
            rootCanonicalPath: rootCanonical
        )
        return deleteSafelyRecursively(at: taskDir, rootCanonicalPath: rootCanonical)
    }

    @discardableResult
    func cleanupAllTempFiles() -> Int64 {
        guard fileManager.fileExists(atPath: workDirectory.path) else {
            return 0
        }
        let rootCanonical = canonicalDirectoryPath(workDirectory)
        guard let children = try? fileManager.contentsOfDirectory(
            at: workDirectory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return 0
        }

        var reclaimed: Int64 = 0
        for child in children {
            autoreleasepool {
                reclaimed += deleteSafelyRecursively(at: child, rootCanonicalPath: rootCanonical)
            }
        }
        return reclaimed
    }

    @discardableResult
    func sweepOrphanedTempFiles(
        activeTaskIds: Set<String> = [],
        maxAgeSeconds: TimeInterval = StorageGuard.defaultOrphanMaxAgeSeconds
    ) -> Int64 {
        guard fileManager.fileExists(atPath: workDirectory.path) else {
            return 0
        }
        let effectiveMaxAge = max(0, maxAgeSeconds)
        let rootCanonical = canonicalDirectoryPath(workDirectory)
        let now = nowProvider()
        guard let entries = try? fileManager.contentsOfDirectory(
            at: workDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return 0
        }

        var reclaimed: Int64 = 0
        for entry in entries {
            autoreleasepool {
                if activeTaskIds.contains(entry.lastPathComponent) {
                    return
                }
                if isSymbolicLink(at: entry) {
                    try? fileManager.removeItem(at: entry)
                    return
                }
                let newestDate = newestModificationDate(at: entry)
                if now.timeIntervalSince(newestDate) > effectiveMaxAge {
                    reclaimed += deleteSafelyRecursively(at: entry, rootCanonicalPath: rootCanonical)
                }
            }
        }
        return reclaimed
    }

    private func ensureWorkDirectoryIfNeeded() {
        guard !isSymbolicLink(at: workDirectory) else { return }
        if !fileManager.fileExists(atPath: workDirectory.path) {
            try? fileManager.createDirectory(
                at: workDirectory,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }
    }

    private func ensureWorkDirectoryOrThrow() throws {
        if isSymbolicLink(at: workDirectory) {
            throw StorageGuardError.pathEscapedSandbox("Refusing symlink for aeroshrink_work root.")
        }
        if !fileManager.fileExists(atPath: workDirectory.path) {
            do {
                try fileManager.createDirectory(
                    at: workDirectory,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            } catch {
                throw StorageGuardError.directoryCreationFailed(error.localizedDescription)
            }
        }
    }

    private func validateTaskId(_ taskId: String) throws -> String {
        guard !taskId.isEmpty,
              taskId.count <= 64,
              !containsUnsafePathTokens(taskId),
              taskId.unicodeScalars.allSatisfy(isAllowedTaskIdScalar) else {
            throw StorageGuardError.invalidPathComponent("Invalid taskId: \(taskId)")
        }
        return taskId
    }

    private func validateExtension(_ ext: String) throws -> String {
        guard !ext.isEmpty, !containsUnsafePathTokens(ext) else {
            throw StorageGuardError.invalidPathComponent("Invalid extension: \(ext)")
        }
        let trimmed = ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
        guard !trimmed.isEmpty,
              trimmed.count <= 16,
              trimmed.unicodeScalars.allSatisfy(isAllowedExtensionScalar) else {
            throw StorageGuardError.invalidPathComponent("Invalid extension: \(ext)")
        }
        return trimmed.lowercased()
    }

    private func isAllowedTaskIdScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95 || v == 45
    }

    private func isAllowedExtensionScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
    }

    private func containsUnsafePathTokens(_ value: String) -> Bool {
        return value == "." ||
            value == ".." ||
            value.contains("/") ||
            value.contains("\\") ||
            value.contains("\0") ||
            value.contains("..")
    }

    private func canonicalDirectoryPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }

    private func isContained(childPath: String, insideRootPath rootPath: String) -> Bool {
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return childPath.hasPrefix(prefix)
    }

    private func resolveSafeChild(
        parent: URL,
        childName: String,
        isDirectory: Bool,
        rootCanonicalPath: String
    ) throws -> URL {
        let candidate = parent.appendingPathComponent(childName, isDirectory: isDirectory).standardizedFileURL
        if isSymbolicLink(at: candidate) {
            return candidate
        }
        let resolvedPath = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        guard isContained(childPath: resolvedPath, insideRootPath: rootCanonicalPath) else {
            throw StorageGuardError.pathEscapedSandbox("Resolved path escaped aeroshrink_work: \(childName)")
        }
        return candidate
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path) else {
            return false
        }
        return (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private func newestModificationDate(at url: URL) -> Date {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return Date.distantPast
        }
        let ownDate = (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date.distantPast
        guard isDir.boolValue, !isSymbolicLink(at: url) else {
            return ownDate
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return ownDate
        }
        var newest = ownDate
        for child in children {
            let childDate = newestModificationDate(at: child)
            if childDate > newest {
                newest = childDate
            }
        }
        return newest
    }

    private func deleteSafelyRecursively(at url: URL, rootCanonicalPath: String) -> Int64 {
        let symlink = isSymbolicLink(at: url)
        let exists = fileManager.fileExists(atPath: url.path)
        guard exists || symlink else {
            return 0
        }
        if symlink {
            let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            if isContained(childPath: parentResolved, insideRootPath: rootCanonicalPath) || parentResolved == rootCanonicalPath {
                try? fileManager.removeItem(at: url)
            }
            return 0
        }

        let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard isContained(childPath: resolvedPath, insideRootPath: rootCanonicalPath) else {
            return 0
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return 0
        }

        var reclaimed: Int64 = 0
        if isDir.boolValue {
            if let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: []) {
                for child in children {
                    reclaimed += deleteSafelyRecursively(at: child, rootCanonicalPath: rootCanonicalPath)
                }
            }
            try? fileManager.removeItem(at: url)
        } else {
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            do {
                try fileManager.removeItem(at: url)
                reclaimed += max(0, size)
            } catch {
                // Best-effort cleanup if file vanished concurrently.
            }
        }
        return reclaimed
    }
}

enum StorageFailureSignals {
    static func isOutOfSpaceMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("enospc")
            || lower.contains("no space left")
            || lower.contains("not enough space")
            || lower.contains("no space")
    }

    static func isOutOfSpace(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == 28 {
            return true
        }
        if isOutOfSpaceMessage(error.localizedDescription) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isOutOfSpace(underlying)
        }
        return false
    }
}
