import CoreLocation
import Foundation
import Photos

struct StagedMediaInput: Equatable, Sendable {
    let localURL: URL
    let originalSizeBytes: Int64
    let isStagedCopy: Bool
    let photoAssetIdentifier: String?
}

enum StageInputOutcome: Equatable, Sendable {
    case ready(StagedMediaInput)
    case failed(BatchErrorCode, String)
}

enum GalleryCommitOutcome: Equatable, Sendable {
    case committed(committedUri: String)
    case failed(BatchErrorCode, String)
}

protocol GalleryCommitOperating: AnyObject, Sendable {
    func stageInput(item: StoredBatchItem, isCancelled: @escaping @Sendable () -> Bool) async -> StageInputOutcome
    func commitCompressedFile(
        tempOutputURL: URL,
        item: StoredBatchItem,
        originalPhotoAssetId: String?,
        stripPrivacyMetadata: Bool
    ) async -> GalleryCommitOutcome
    func verifyAssetExists(uri: String) -> Bool
    func probeGalleryUri(_ uri: String) -> (exists: Bool, sizeBytes: Int64)
    func requestTrashOriginals(
        jobId: String,
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult
    func requestTrashOriginalUris(
        jobId: String,
        originalUris: [String],
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult
}

/// 4-Step Safe Gallery Committer & Batch OS Trash Manager for iOS (`PhotoKit`).
///
/// Enforces:
/// - `autoreleasepool` on every file/PhotoKit operation
/// - `PHAssetResource` priority: `.fullSizePhoto`/`.fullSizeVideo` BEFORE `.photo`/`.video`
/// - `options.isNetworkAccessAllowed = false` -> maps iCloud-only assets to `.cloudAssetNotDownloaded`
/// - Integer-safe `2.5x` storage preflight when staging PhotoKit assets (`1.5x` for local files)
/// - Exact `creationDate`, `location` (stripped when `stripPrivacyMetadata == true`), `isFavorite`
/// - User `.album` attachment ONLY where `collection.canPerform(.addContent)` — NEVER `.smartAlbum`
/// - Post-commit `PHAsset` existence verification prior to DB commit
/// - Single batched `PHAssetChangeRequest.deleteAssets` (iOS Recently Deleted 30 days) with
///   double-verification that every `compressedUri` still exists
final class IOSGalleryCommitter: GalleryCommitOperating, @unchecked Sendable {
    private let storageGuard: StorageGuard
    private let fileManager: FileManager

    init(
        storageGuard: StorageGuard,
        fileManager: FileManager = .default
    ) {
        self.storageGuard = storageGuard
        self.fileManager = fileManager
    }

    // MARK: - Step 1: Preflight & Source Staging

    func stageInput(
        item: StoredBatchItem,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> StageInputOutcome {
        if isCancelled() || Task.isCancelled {
            return .failed(.unknown, "Cancelled prior to staging input.")
        }

        // Case A: Local file path or file:// URL
        if let localPath = resolveLocalFilePath(from: item.sourceUri) {
            return autoreleasepool {
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: localPath, isDirectory: &isDir), !isDir.boolValue else {
                    return .failed(.corruptedInput, "Local media file does not exist: \(localPath)")
                }
                guard fileManager.isReadableFile(atPath: localPath) else {
                    return .failed(.permissionDenied, "Permission denied reading input file.")
                }
                let size = (try? fileManager.attributesOfItem(atPath: localPath)[.size] as? NSNumber)?.int64Value ?? item.originalSizeBytes
                guard size > 0 else {
                    return .failed(.corruptedInput, "Input file is empty (0 bytes).")
                }
                let preflight = storageGuard.checkPreflight(inputFileSizeBytes: size)
                guard preflight.hasEnoughSpace else {
                    return .failed(
                        .insufficientStorage,
                        "Insufficient storage: need > \(preflight.requiredBytes) B, available \(preflight.availableBytes) B."
                    )
                }
                return .ready(
                    StagedMediaInput(
                        localURL: URL(fileURLWithPath: localPath),
                        originalSizeBytes: size,
                        isStagedCopy: false,
                        photoAssetIdentifier: nil
                    )
                )
            }
        }

        // Case B: PhotoKit PHAsset.localIdentifier
        guard isPhotoLibraryAuthorizedForRead() else {
            return .failed(.permissionDenied, "Photo Library read permission is not authorized.")
        }

        let assetFetchResult: (asset: PHAsset, resource: PHAssetResource, estimatedSize: Int64, fileExt: String)? = autoreleasepool {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [photoAssetLocalIdentifier(from: item.sourceUri)], options: nil).firstObject else {
                return nil
            }
            let resources = PHAssetResource.assetResources(for: asset)
            guard let selected = Self.selectPreferredResource(from: resources, mediaType: item.mediaType) else {
                return nil
            }
            let reportedSize = (selected.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
            let estimated = reportedSize > 0 ? reportedSize : max(1, item.originalSizeBytes)
            let ext = Self.sanitizedExtension(from: selected.originalFilename, mediaType: item.mediaType)
            return (asset, selected, estimated, ext)
        }

        guard let fetched = assetFetchResult else {
            return .failed(.corruptedInput, "PHAsset or primary media resource not found for identifier: \(item.sourceUri)")
        }

        // Integer-safe 2.5x preflight check for staging + compressed output
        let preflight25 = checkStagingPreflight25x(inputFileSizeBytes: fetched.estimatedSize)
        guard preflight25.hasEnoughSpace else {
            return .failed(
                .insufficientStorage,
                "Insufficient storage for PhotoKit staging (2.5x): need > \(preflight25.requiredBytes) B, available \(preflight25.availableBytes) B."
            )
        }

        let stagedURL: URL
        let fileHandle: FileHandle
        do {
            stagedURL = try storageGuard.createTempOutputFile(taskId: item.itemId, extension: fetched.fileExt)
            fileHandle = try FileHandle(forWritingTo: stagedURL)
        } catch {
            return .failed(.unknown, "Unable to create PhotoKit staging file: \(error.localizedDescription)")
        }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false

        let writeResult: Result<Void, Error> = await withCheckedContinuation { continuation in
            let resumed = AtomicOnceFlag()
            let writeErrorBox = LockedErrorBox()
            let requestIdBox = LockedRequestIdBox()
            let requestId = PHAssetResourceManager.default().requestData(
                for: fetched.resource,
                options: options,
                dataReceivedHandler: { chunk in
                    autoreleasepool {
                        if writeErrorBox.get() != nil { return }
                        if isCancelled() || Task.isCancelled {
                            if let id = requestIdBox.get() {
                                PHAssetResourceManager.default().cancelDataRequest(id)
                            }
                            writeErrorBox.set(CancellationError())
                            return
                        }
                        do {
                            try fileHandle.write(contentsOf: chunk)
                        } catch {
                            if let id = requestIdBox.get() {
                                PHAssetResourceManager.default().cancelDataRequest(id)
                            }
                            writeErrorBox.set(error)
                        }
                    }
                },
                completionHandler: { error in
                    try? fileHandle.close()
                    guard resumed.tryMark() else { return }
                    if let writeErr = writeErrorBox.get() {
                        continuation.resume(returning: .failure(writeErr))
                    } else if let error = error {
                        continuation.resume(returning: .failure(error))
                    } else {
                        continuation.resume(returning: .success(()))
                    }
                }
            )
            requestIdBox.set(requestId)
            if isCancelled() || Task.isCancelled {
                PHAssetResourceManager.default().cancelDataRequest(requestId)
                if resumed.tryMark() {
                    try? fileHandle.close()
                    continuation.resume(returning: .failure(CancellationError()))
                }
            }
        }

        switch writeResult {
        case .success:
            return autoreleasepool {
                let actualSize = (try? fileManager.attributesOfItem(atPath: stagedURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard actualSize > 0 else {
                    try? fileManager.removeItem(at: stagedURL)
                    return .failed(.corruptedInput, "Staged PhotoKit resource is empty.")
                }
                return .ready(
                    StagedMediaInput(
                        localURL: stagedURL,
                        originalSizeBytes: actualSize,
                        isStagedCopy: true,
                        photoAssetIdentifier: fetched.asset.localIdentifier
                    )
                )
            }

        case .failure(let error):
            try? fileManager.removeItem(at: stagedURL)
            if error is CancellationError {
                return .failed(.unknown, "Staging cancelled.")
            }
            let mapped = Self.mapPhotoKitReadError(error)
            return .failed(mapped.code, mapped.message)
        }
    }

    // MARK: - Step 3: Atomic PhotoKit Gallery Commit

    func commitCompressedFile(
        tempOutputURL: URL,
        item: StoredBatchItem,
        originalPhotoAssetId: String?,
        stripPrivacyMetadata: Bool
    ) async -> GalleryCommitOutcome {
        let outputSize = autoreleasepool {
            (try? fileManager.attributesOfItem(atPath: tempOutputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard fileManager.fileExists(atPath: tempOutputURL.path), outputSize > 0 else {
            return .failed(.outputValidationFailed, "Compressed temp file missing or empty prior to gallery commit.")
        }

        guard isPhotoLibraryAuthorizedForWrite() else {
            return .failed(.permissionDenied, "Photo Library write permission is not authorized.")
        }

        // Capture original asset metadata & eligible user `.album` collections ONLY (NEVER `.smartAlbum`)
        let originalContext: (
            creationDate: Date?,
            location: CLLocation?,
            isFavorite: Bool,
            writableUserAlbums: [PHAssetCollection]
        ) = autoreleasepool {
            guard let assetId = originalPhotoAssetId,
                  let originalAsset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
                let fallbackDate = item.creationTimeMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000.0) }
                return (fallbackDate, nil, false, [])
            }

            let albumsFetch = PHAssetCollection.fetchAssetCollectionsContaining(
                originalAsset,
                with: .album,
                options: nil
            )
            var eligibleAlbums: [PHAssetCollection] = []
            albumsFetch.enumerateObjects { collection, _, _ in
                if collection.assetCollectionType == .album && collection.canPerform(.addContent) {
                    eligibleAlbums.append(collection)
                }
            }

            let resolvedCreationDate = originalAsset.creationDate
                ?? item.creationTimeMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000.0) }
            let resolvedLocation = stripPrivacyMetadata ? nil : originalAsset.location
            return (resolvedCreationDate, resolvedLocation, originalAsset.isFavorite, eligibleAlbums)
        }

        let resourceType: PHAssetResourceType = (item.mediaType == .video) ? .video : .photo
        let createdIdBox = LockedStringBox()

        let commitResult: Result<Void, Error> = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                autoreleasepool {
                    let creationRequest = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    creationRequest.addResource(with: resourceType, fileURL: tempOutputURL, options: options)

                    if let creationDate = originalContext.creationDate {
                        creationRequest.creationDate = creationDate
                    }
                    creationRequest.location = stripPrivacyMetadata ? nil : originalContext.location
                    creationRequest.isFavorite = originalContext.isFavorite

                    if let placeholder = creationRequest.placeholderForCreatedAsset {
                        createdIdBox.set(placeholder.localIdentifier)
                        for album in originalContext.writableUserAlbums {
                            if album.canPerform(.addContent),
                               let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) {
                                albumChangeRequest.addAssets([placeholder] as NSArray)
                            }
                        }
                    }
                }
            }, completionHandler: { success, error in
                if success {
                    continuation.resume(returning: .success(()))
                } else {
                    continuation.resume(returning: .failure(error ?? NSError(
                        domain: "com.tbapp.aeroshrink.gallery",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "PHPhotoLibrary performChanges returned false."]
                    )))
                }
            })
        }

        switch commitResult {
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == PHPhotosError.errorDomain &&
                (nsError.code == PHPhotosError.Code.accessRestricted.rawValue ||
                 nsError.code == PHPhotosError.Code.accessUserDenied.rawValue) {
                return .failed(.permissionDenied, nsError.localizedDescription)
            }
            if StorageFailureSignals.isOutOfSpace(nsError) {
                return .failed(.insufficientStorage, nsError.localizedDescription)
            }
            return .failed(.galleryCommitFailed, nsError.localizedDescription)

        case .success:
            guard let newId = createdIdBox.get(), !newId.isEmpty else {
                return .failed(.galleryCommitFailed, "PHAssetCreationRequest did not yield a localIdentifier.")
            }
            // Post-commit verification: only query PhotoKit when read access is granted
            // (under `.addOnly`, `PHAsset.fetchAssets` returns empty even after a valid insert).
            if isPhotoLibraryAuthorizedForRead() {
                guard verifyAssetExists(uri: newId) else {
                    return .failed(.galleryCommitFailed, "Created PHAsset could not be verified after commit: \(newId)")
                }
            }
            return .committed(committedUri: newId)
        }
    }

    func verifyAssetExists(uri: String) -> Bool {
        return probeGalleryUri(uri).exists
    }

    func probeGalleryUri(_ uri: String) -> (exists: Bool, sizeBytes: Int64) {
        return autoreleasepool {
            if let localPath = resolveLocalFilePath(from: uri) {
                let size = (try? fileManager.attributesOfItem(atPath: localPath)[.size] as? NSNumber)?.int64Value ?? 0
                return size > 0 ? (true, size) : (false, 0)
            }
            let identifier = photoAssetLocalIdentifier(from: uri)
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
                return (false, 0)
            }
            var total: Int64 = 0
            for resource in PHAssetResource.assetResources(for: asset) {
                let reported = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                if reported > 0 {
                    total += reported
                }
            }
            return (true, total)
        }
    }

    func photoAssetLocalIdentifier(from uri: String) -> String {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "phasset://"
        if trimmed.lowercased().hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }

    private func originalUriMatches(_ candidate: String, allowed: [String]) -> Bool {
        let candidateId = photoAssetLocalIdentifier(from: candidate)
        for item in allowed {
            if item == candidate { return true }
            if photoAssetLocalIdentifier(from: item) == candidateId { return true }
        }
        return false
    }

    // MARK: - Step 4: Explicit User-Confirmed Batch OS Trash (Recently Deleted 30 Days)

    func requestTrashOriginals(
        jobId: String,
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult {
        return await requestTrashOriginalUris(
            jobId: jobId,
            originalUris: [],
            database: database,
            nowMs: nowMs,
            restrictToOriginalUris: false
        )
    }

    func requestTrashOriginalUris(
        jobId: String,
        originalUris: [String],
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult {
        return await requestTrashOriginalUris(
            jobId: jobId,
            originalUris: originalUris,
            database: database,
            nowMs: nowMs,
            restrictToOriginalUris: true
        )
    }

    private func requestTrashOriginalUris(
        jobId: String,
        originalUris: [String],
        database: BatchQueueDatabase,
        nowMs: Int64,
        restrictToOriginalUris: Bool
    ) async -> TrashOriginalsResult {
        let pendingMappings: [SafetyNetItemMapping]
        do {
            pendingMappings = try database.listSafetyNetMappings(jobId: jobId, pendingTrashOnly: true)
        } catch {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .failed,
                requestedCount: 0,
                trashedCount: 0,
                skippedNonGalleryCount: 0,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "Failed to read Safety Net mappings: \(error.localizedDescription)"
            )
        }

        guard !pendingMappings.isEmpty else {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .nothingToTrash,
                requestedCount: 0,
                trashedCount: 0,
                skippedNonGalleryCount: 0,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "No untrashed original files remain for this batch."
            )
        }

        let scopedMappings: [SafetyNetItemMapping]
        if restrictToOriginalUris {
            scopedMappings = pendingMappings.filter { mapping in
                originalUriMatches(mapping.originalUri, allowed: originalUris)
            }
        } else {
            scopedMappings = pendingMappings
        }
        guard !scopedMappings.isEmpty else {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .nothingToTrash,
                requestedCount: 0,
                trashedCount: 0,
                skippedNonGalleryCount: 0,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "No selected originals are still safe to move to Trash."
            )
        }

        guard isPhotoLibraryAuthorizedForRead() else {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .permissionDenied,
                requestedCount: Int64(scopedMappings.count),
                trashedCount: 0,
                skippedNonGalleryCount: 0,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "Photo Library permission required to move originals to Recently Deleted."
            )
        }

        // Double Verification: verify EVERY compressedUri still exists before including its originalUri
        var verifiedAssets: [PHAsset] = []
        var verifiedMappingIds: [String] = []
        var verifiedBytes: Int64 = 0
        var skippedNonGalleryCount: Int64 = 0

        autoreleasepool {
            for mapping in scopedMappings {
                let compressed = probeGalleryUri(mapping.compressedUri)
                guard compressed.exists else {
                    skippedNonGalleryCount += 1
                    continue
                }
                if compressed.sizeBytes <= 0, resolveLocalFilePath(from: mapping.compressedUri) != nil {
                    skippedNonGalleryCount += 1
                    continue
                }
                if resolveLocalFilePath(from: mapping.originalUri) != nil {
                    skippedNonGalleryCount += 1
                    continue
                }
                let originalId = photoAssetLocalIdentifier(from: mapping.originalUri)
                if let originalAsset = PHAsset.fetchAssets(withLocalIdentifiers: [originalId], options: nil).firstObject {
                    verifiedAssets.append(originalAsset)
                    verifiedMappingIds.append(mapping.mappingId)
                    verifiedBytes += max(0, mapping.originalSizeBytes)
                } else {
                    skippedNonGalleryCount += 1
                }
            }
        }

        guard !verifiedAssets.isEmpty else {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .nothingToTrash,
                requestedCount: Int64(pendingMappings.count),
                trashedCount: 0,
                skippedNonGalleryCount: skippedNonGalleryCount,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "No verified Photo Library originals eligible for OS Trash."
            )
        }

        // Single batched OS Trash confirmation dialog (iOS Recently Deleted — 30-day Safety Net)
        let deleteResult: Result<Void, Error> = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.deleteAssets(verifiedAssets as NSArray)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume(returning: .success(()))
                } else {
                    continuation.resume(returning: .failure(error ?? NSError(
                        domain: PHPhotosError.errorDomain,
                        code: PHPhotosError.Code.userCancelled.rawValue,
                        userInfo: [NSLocalizedDescriptionKey: "Photo Library delete request did not succeed."]
                    )))
                }
            })
        }

        switch deleteResult {
        case .success:
            let expiresAtMs = nowMs + BatchQueueDatabase.safetyNetRetentionMs
            let allTrashed = verifiedMappingIds.count == pendingMappings.count &&
                scopedMappings.count == pendingMappings.count
            let trashStatus: SafetyNetTrashStatus = allTrashed ? .trashed : .partial
            try? database.markMappingsTrashed(
                jobId: jobId,
                mappingIds: verifiedMappingIds,
                trashedAtMs: nowMs,
                trashExpiresAtMs: expiresAtMs,
                trashStatus: trashStatus,
                markJobCompleted: allTrashed
            )
            return TrashOriginalsResult(
                jobId: jobId,
                status: .trashed,
                requestedCount: Int64(verifiedAssets.count),
                trashedCount: Int64(verifiedAssets.count),
                skippedNonGalleryCount: skippedNonGalleryCount,
                bytesMarkedForTrash: verifiedBytes,
                trashExpiresAtEpochMs: expiresAtMs,
                message: "Moved \(verifiedAssets.count) originals to iOS Recently Deleted (30-day Safety Net)."
            )

        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == PHPhotosError.errorDomain && nsError.code == PHPhotosError.Code.userCancelled.rawValue {
                try? database.upsertSafetyNetHistory(
                    jobId: jobId,
                    trashStatusOverride: .userCancelled,
                    trashExpiresAtMs: nil,
                    nowMs: nowMs
                )
                return TrashOriginalsResult(
                    jobId: jobId,
                    status: .userCancelled,
                    requestedCount: Int64(verifiedAssets.count),
                    trashedCount: 0,
                    skippedNonGalleryCount: skippedNonGalleryCount,
                    bytesMarkedForTrash: 0,
                    trashExpiresAtEpochMs: 0,
                    message: "User cancelled moving originals to Recently Deleted."
                )
            }
            if nsError.domain == PHPhotosError.errorDomain &&
                (nsError.code == PHPhotosError.Code.accessRestricted.rawValue ||
                 nsError.code == PHPhotosError.Code.accessUserDenied.rawValue) {
                return TrashOriginalsResult(
                    jobId: jobId,
                    status: .permissionDenied,
                    requestedCount: Int64(verifiedAssets.count),
                    trashedCount: 0,
                    skippedNonGalleryCount: skippedNonGalleryCount,
                    bytesMarkedForTrash: 0,
                    trashExpiresAtEpochMs: 0,
                    message: nsError.localizedDescription
                )
            }
            return TrashOriginalsResult(
                jobId: jobId,
                status: .failed,
                requestedCount: Int64(verifiedAssets.count),
                trashedCount: 0,
                skippedNonGalleryCount: skippedNonGalleryCount,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: nsError.localizedDescription
            )
        }
    }

    // MARK: - Helpers & Priority Locks

    /// PHAssetResource priority lock:
    /// - Image / MotionPhoto: `.fullSizePhoto` BEFORE `.photo` (then `.alternatePhoto`)
    /// - Video: `.fullSizeVideo` BEFORE `.video`
    static func selectPreferredResource(
        from resources: [PHAssetResource],
        mediaType: BatchMediaType
    ) -> PHAssetResource? {
        let priorityOrder: [PHAssetResourceType]
        switch mediaType {
        case .video:
            priorityOrder = [.fullSizeVideo, .video]
        case .image, .motionPhoto:
            priorityOrder = [.fullSizePhoto, .photo, .alternatePhoto]
        }
        for preferredType in priorityOrder {
            if let match = resources.first(where: { $0.type == preferredType }) {
                return match
            }
        }
        return nil
    }

    /// Integer-safe `2.5x` storage preflight check for PhotoKit staging + output.
    func checkStagingPreflight25x(inputFileSizeBytes: Int64) -> EngineStorageCheckResult {
        let baseCheck = storageGuard.checkPreflight(inputFileSizeBytes: 0)
        let available = max(0, baseCheck.availableBytes)
        if inputFileSizeBytes < 0 {
            return EngineStorageCheckResult(hasEnoughSpace: false, availableBytes: available, requiredBytes: 0)
        }
        let halfFloor = inputFileSizeBytes / 2
        let remainder = inputFileSizeBytes % 2
        if inputFileSizeBytes > (Int64.max - halfFloor - remainder) / 2 {
            return EngineStorageCheckResult(hasEnoughSpace: false, availableBytes: available, requiredBytes: Int64.max)
        }
        let scaledFloor = inputFileSizeBytes * 2 + halfFloor
        let absoluteFloor = StorageGuard.defaultMinimumFloorBytes
        let requiredBytes = max(absoluteFloor, scaledFloor + remainder)
        let compareFloor = max(absoluteFloor, scaledFloor)
        let hasEnough = available > compareFloor
        return EngineStorageCheckResult(
            hasEnoughSpace: hasEnough,
            availableBytes: available,
            requiredBytes: requiredBytes
        )
    }

    private func resolveLocalFilePath(from uri: String) -> String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed), url.isFileURL {
            return url.path
        }
        if trimmed.hasPrefix("/") {
            return trimmed
        }
        return nil
    }

    private func isPhotoLibraryAuthorizedForRead() -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private func isPhotoLibraryAuthorizedForWrite() -> Bool {
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if addStatus == .authorized || addStatus == .limited {
            return true
        }
        let rwStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return rwStatus == .authorized || rwStatus == .limited
    }

    private static func sanitizedExtension(from filename: String, mediaType: BatchMediaType) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let allowed = ext.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 48 && v <= 57) || (v >= 97 && v <= 122)
        }
        if !ext.isEmpty && ext.count <= 10 && allowed {
            return ext
        }
        return mediaType == .video ? "mov" : "heic"
    }

    private static func mapPhotoKitReadError(_ error: Error) -> (code: BatchErrorCode, message: String) {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError

        let isCloudError =
            (nsError.domain == PHPhotosError.errorDomain && nsError.code == PHPhotosError.Code.networkAccessRequired.rawValue) ||
            nsError.code == 3164 ||
            (underlying?.domain == PHPhotosError.errorDomain && underlying?.code == PHPhotosError.Code.networkAccessRequired.rawValue) ||
            underlying?.code == 3164 ||
            nsError.domain.lowercased().contains("cloudphotolibrary")

        if isCloudError {
            return (
                .cloudAssetNotDownloaded,
                "iCloud asset is not downloaded locally (isNetworkAccessAllowed=false)."
            )
        }

        if nsError.domain == PHPhotosError.errorDomain &&
            (nsError.code == PHPhotosError.Code.accessRestricted.rawValue ||
             nsError.code == PHPhotosError.Code.accessUserDenied.rawValue) {
            return (.permissionDenied, nsError.localizedDescription)
        }

        return (.corruptedInput, nsError.localizedDescription)
    }
}

private final class AtomicOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func tryMark() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if marked { return false }
        marked = true
        return true
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String?) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class LockedErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Error?

    func set(_ error: Error) {
        lock.lock()
        if value == nil {
            value = error
        }
        lock.unlock()
    }

    func get() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class LockedRequestIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PHAssetResourceDataRequestID?

    func set(_ requestId: PHAssetResourceDataRequestID) {
        lock.lock()
        value = requestId
        lock.unlock()
    }

    func get() -> PHAssetResourceDataRequestID? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
