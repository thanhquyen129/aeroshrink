import Flutter
import Foundation
import Photos
import PhotosUI
import UIKit

/// Pigeon HostApi for Smart Discovery / Preview on iOS.
final class MediaScannerBridge: NSObject, MediaScannerHostApi, PHPhotoLibraryChangeObserver {
    private let container: AeroShrinkEngineContainer
    private let indexer: PhotoKitHeaderIndexer
    private let sampleExporter: VideoPreviewSampleExporter
    private let texturePlayer: PreviewTexturePlayer
    private let progressApi: MediaScannerProgressApi
    private weak var presenter: UIViewController?

    private let stateLock = NSLock()
    private var disposed = false
    private var cancelledPreviews = Set<String>()
    private var previewTempURLs = Set<URL>()

    init(
        binaryMessenger: FlutterBinaryMessenger,
        textureRegistry: FlutterTextureRegistry,
        presenter: UIViewController?,
        container: AeroShrinkEngineContainer = .shared
    ) {
        self.container = container
        self.indexer = PhotoKitHeaderIndexer()
        self.sampleExporter = VideoPreviewSampleExporter()
        self.texturePlayer = PreviewTexturePlayer(registry: textureRegistry)
        self.progressApi = MediaScannerProgressApi(binaryMessenger: binaryMessenger)
        self.presenter = presenter
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    func dispose() {
        stateLock.lock()
        disposed = true
        stateLock.unlock()
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
        texturePlayer.disposeAll()
        _ = try? cleanupPreviewTemps()
    }

    func requestLibraryAccess(completion: @escaping (Result<LibraryAccessLevel, Error>) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            let level = Self.mapAuth(status)
            DispatchQueue.main.async {
                self?.progressApi.onAccessLevelChanged(level: level) { _ in }
                completion(.success(level))
            }
        }
    }

    func getLibraryAccessLevel() throws -> LibraryAccessLevel {
        Self.mapAuth(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func openLimitedLibraryPicker(completion: @escaping (Result<LibraryAccessLevel, Error>) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completion(.success(.denied))
                return
            }
            if #available(iOS 14, *),
               let presenter = self.presenter {
                PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter)
            }
            let level = (try? self.getLibraryAccessLevel()) ?? .denied
            completion(.success(level))
        }
    }

    func scanLibraryHeaders(completion: @escaping (Result<LibraryScanSummary, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                completion(.failure(PigeonError(code: "disposed", message: "Bridge disposed", details: nil)))
                return
            }
            let summary = self.indexer.scanHeaders { progress, count in
                DispatchQueue.main.async {
                    self.progressApi.onScanProgress(progress: progress, itemsIndexed: Int64(count)) { _ in }
                }
            }
            // Pure PhotoKit header scan duration — not app cold-start wall clock.
            NSLog(
                "AeroShrink headerScanDurationMs=%lld totalItems=%d",
                summary.scanDurationMs,
                summary.totalItems
            )
            let level = (try? self.getLibraryAccessLevel()) ?? .denied
            let pigeon = LibraryScanSummary(
                totalItems: Int64(summary.totalItems),
                totalBytes: summary.totalBytes,
                scanDurationMs: summary.scanDurationMs,
                scannedAtEpochMs: summary.scannedAtEpochMs,
                accessLevel: level,
                limitedSelectionCount: level == .limited ? Int64(summary.totalItems) : nil
            )
            completion(.success(pigeon))
        }
    }

    func fetchHeaderChunk(offset: Int64, limit: Int64) throws -> [ScannedMediaHeader] {
        indexer.fetchChunk(offset: Int(offset), limit: Int(limit)).map { $0.toPigeon() }
    }

    func enrichHeaderSizes(
        assetIds: [String],
        completion: @escaping (Result<[ScannedMediaHeader], Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                completion(.success([]))
                return
            }
            let updated = self.indexer.enrichHeaderSizes(assetIds: assetIds).map { $0.toPigeon() }
            completion(.success(updated))
        }
    }

    func loadThumbnails(
        requests: [ThumbnailRequest],
        completion: @escaping (Result<[ThumbnailResult], Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let manager = PHImageManager.default()
            var results: [ThumbnailResult] = []
            let group = DispatchGroup()
            let lock = NSLock()
            for request in requests.prefix(24) {
                group.enter()
                autoreleasepool {
                    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [request.assetId], options: nil)
                    guard let asset = assets.firstObject else {
                        lock.lock()
                        results.append(ThumbnailResult(assetId: request.assetId, jpegBytes: nil, width: 0, height: 0))
                        lock.unlock()
                        group.leave()
                        return
                    }
                    let edge = CGFloat(max(64, min(512, request.maxEdgePx)))
                    let opts = PHImageRequestOptions()
                    opts.isNetworkAccessAllowed = false
                    opts.deliveryMode = .fastFormat
                    opts.resizeMode = .fast
                    opts.isSynchronous = true
                    manager.requestImage(
                        for: asset,
                        targetSize: CGSize(width: edge, height: edge),
                        contentMode: .aspectFill,
                        options: opts
                    ) { image, _ in
                        defer { group.leave() }
                        guard let image,
                              let data = image.jpegData(compressionQuality: 0.8) else {
                            lock.lock()
                            results.append(ThumbnailResult(assetId: request.assetId, jpegBytes: nil, width: 0, height: 0))
                            lock.unlock()
                            return
                        }
                        lock.lock()
                        results.append(
                            ThumbnailResult(
                                assetId: request.assetId,
                                jpegBytes: FlutterStandardTypedData(bytes: data),
                                width: Int64(image.size.width),
                                height: Int64(image.size.height)
                            )
                        )
                        lock.unlock()
                    }
                }
            }
            group.wait()
            completion(.success(results))
        }
    }

    func prepareBeforeAfterPreview(
        request: PreviewRequest,
        completion: @escaping (Result<PreviewResult, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                completion(.failure(PigeonError(code: "disposed", message: "Bridge disposed", details: nil)))
                return
            }
            do {
                let result = try self.preparePreviewSync(request)
                completion(.success(result))
            } catch {
                completion(
                    .success(
                        PreviewResult(
                            assetId: request.assetId,
                            status: .failed,
                            beforeDisplayPath: nil,
                            afterTempPath: nil,
                            originalSizeBytes: 0,
                            compressedSizeBytes: 0,
                            savedRatio: 0,
                            errorMessage: error.localizedDescription
                        )
                    )
                )
            }
        }
    }

    func cancelPreview(assetId: String) throws {
        stateLock.lock()
        cancelledPreviews.insert(assetId)
        stateLock.unlock()
    }

    func cleanupPreviewTemps() throws -> Int64 {
        stateLock.lock()
        let urls = previewTempURLs
        previewTempURLs.removeAll()
        stateLock.unlock()
        var reclaimed: Int64 = 0
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            reclaimed += Int64(size)
            try? FileManager.default.removeItem(at: url)
        }
        let work = container.storageGuard.workDirectory
        if let children = try? FileManager.default.contentsOfDirectory(
            at: work,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in children where url.lastPathComponent.hasPrefix("preview_") {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                reclaimed += Int64(size)
                try? FileManager.default.removeItem(at: url)
            }
        }
        return reclaimed
    }

    func createPreviewTexture() throws -> PreviewTextureHandle {
        PreviewTextureHandle(textureId: texturePlayer.create())
    }

    func setPreviewTextureSource(textureId: Int64, absolutePath: String) throws {
        try texturePlayer.setSource(textureId: textureId, path: absolutePath)
    }

    func playPreviewTexture(textureId: Int64) throws {
        texturePlayer.play(textureId: textureId)
    }

    func pausePreviewTexture(textureId: Int64) throws {
        texturePlayer.pause(textureId: textureId)
    }

    func disposePreviewTexture(textureId: Int64) throws {
        texturePlayer.dispose(textureId: textureId)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        let level = (try? getLibraryAccessLevel()) ?? .denied
        DispatchQueue.main.async {
            self.progressApi.onAccessLevelChanged(level: level) { _ in }
        }
    }

    private func preparePreviewSync(_ request: PreviewRequest) throws -> PreviewResult {
        if isCancelled(request.assetId) {
            return cancelledResult(request.assetId)
        }
        guard let header = indexer.cache.find(assetId: request.assetId) else {
            throw PigeonError(code: "not_found", message: "Asset missing from index", details: nil)
        }
        let preset: CompressionPreset
        switch request.preset {
        case .maxClarity: preset = .maxClarity
        case .smartBalance: preset = .smartBalance
        case .ultraSave: preset = .ultraSave
        }

        switch header.kind {
        case .video, .livePhoto, .motionPhoto:
            return try prepareVideo(header: header, request: request, preset: preset)
        default:
            return try prepareImage(header: header, request: request, preset: preset)
        }
    }

    private func prepareImage(
        header: IndexedMediaHeader,
        request: PreviewRequest,
        preset: CompressionPreset
    ) throws -> PreviewResult {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [header.assetId], options: nil)
        guard let asset = assets.firstObject else {
            throw PigeonError(code: "not_found", message: "PHAsset missing", details: nil)
        }
        let work = container.storageGuard.workDirectory
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let beforeURL = work.appendingPathComponent("preview_\(sanitized(header.assetId))_src.jpg")
        try exportStill(asset: asset, to: beforeURL)
        trackTemp(beforeURL)

        let taskId = "preview_\(UUID().uuidString.prefix(8))"
        let compressionRequest = EnginePigeonMapper.toEngine(
            CompressionRequest(
                taskId: taskId,
                inputPath: beforeURL.path,
                mediaType: .image,
                preset: preset,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                targetSizeBytes: nil,
                maxDimensionPx: nil,
                muteAudio: false
            )
        )
        let outcome = EnginePigeonMapper.toPigeon(container.imageCompressor.compress(
            request: compressionRequest,
            originalSizeBytes: fileSize(beforeURL),
            isCancelled: { self.isCancelled(request.assetId) },
            onProgress: { _ in }
        ))
        if isCancelled(request.assetId) {
            if let path = outcome.outputTempPath {
                try? FileManager.default.removeItem(atPath: path)
            }
            return cancelledResult(request.assetId)
        }
        if let path = outcome.outputTempPath {
            trackTemp(URL(fileURLWithPath: path))
        }
        return mapOutcome(request.assetId, before: beforeURL.path, outcome: outcome)
    }

    private func prepareVideo(
        header: IndexedMediaHeader,
        request: PreviewRequest,
        preset: CompressionPreset
    ) throws -> PreviewResult {
        let taskKey = sanitized(header.assetId)
        guard container.videoConcurrencyGate.tryAcquire(taskId: taskKey) else {
            return PreviewResult(
                assetId: request.assetId,
                status: .failed,
                beforeDisplayPath: nil,
                afterTempPath: nil,
                originalSizeBytes: header.sizeBytes,
                compressedSizeBytes: 0,
                savedRatio: 0,
                errorMessage: "hardwareEncoderBusy"
            )
        }
        defer { _ = container.videoConcurrencyGate.release(taskId: taskKey) }

        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [header.assetId], options: nil)
        guard let asset = assets.firstObject else {
            throw PigeonError(code: "not_found", message: "PHAsset missing", details: nil)
        }
        let work = container.storageGuard.workDirectory
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let originalURL = work.appendingPathComponent("preview_\(taskKey)_full.mov")
        try exportVideoResource(asset: asset, to: originalURL)
        trackTemp(originalURL)

        let beforeURL = work.appendingPathComponent("preview_\(taskKey)_before.mp4")
        let seconds = Double(max(500, request.videoSampleDurationMs)) / 1000.0
        _ = try awaitableExport(source: originalURL, output: beforeURL, seconds: seconds)
        trackTemp(beforeURL)

        let compressionRequest = EnginePigeonMapper.toEngine(
            CompressionRequest(
                taskId: "preview_vid_\(UUID().uuidString.prefix(8))",
                inputPath: beforeURL.path,
                mediaType: .video,
                preset: preset,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                targetSizeBytes: nil,
                maxDimensionPx: nil,
                muteAudio: false
            )
        )
        let outcome = awaitableVideoCompress(
            request: compressionRequest,
            originalSize: fileSize(beforeURL),
            assetId: request.assetId
        )
        if isCancelled(request.assetId) {
            if let path = outcome.outputTempPath {
                try? FileManager.default.removeItem(atPath: path)
            }
            return cancelledResult(request.assetId)
        }
        if let path = outcome.outputTempPath {
            trackTemp(URL(fileURLWithPath: path))
        }
        return mapOutcome(request.assetId, before: beforeURL.path, outcome: outcome)
    }

    private func awaitableExport(source: URL, output: URL, seconds: Double) throws -> URL {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<URL, Error> = .failure(PigeonError(code: "export", message: "timeout", details: nil))
        Task {
            do {
                let url = try await sampleExporter.exportSample(
                    sourceURL: source,
                    outputURL: output,
                    durationSeconds: seconds
                )
                result = .success(url)
            } catch {
                result = .failure(error)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 60)
        return try result.get()
    }

    private func awaitableVideoCompress(
        request: EngineCompressionRequest,
        originalSize: Int64,
        assetId: String
    ) -> CompressionResult {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: CompressionResult?
        Task {
            let engineOutcome = await container.videoCompressor.compress(
                request: request,
                originalSizeBytes: originalSize,
                isCancelled: { self.isCancelled(assetId) },
                onProgress: { _ in }
            )
            outcome = EnginePigeonMapper.toPigeon(engineOutcome)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 180)
        return outcome ?? CompressionResult(
            taskId: request.taskId,
            status: .failed,
            originalSizeBytes: originalSize,
            compressedSizeBytes: 0,
            durationMs: 0,
            errorCode: .unknown,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: "Video preview compress timed out."
        )
    }

    private func exportStill(asset: PHAsset, to url: URL) throws {
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = false
        opts.isSynchronous = true
        opts.deliveryMode = .highQualityFormat
        var error: Error?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, info in
            if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                error = PigeonError(code: "cancelled", message: "Image export cancelled", details: nil)
                return
            }
            guard let data else {
                error = PigeonError(code: "export", message: "No image data", details: nil)
                return
            }
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try data.write(to: url)
            } catch let writeError {
                error = writeError
            }
        }
        if let error { throw error }
    }

    private func exportVideoResource(asset: PHAsset, to url: URL) throws {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo || $0.type == .pairedVideo })
                ?? resources.first else {
            throw PigeonError(code: "export", message: "No video resource", details: nil)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = false
        let semaphore = DispatchSemaphore(value: 0)
        var exportError: Error?
        PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: opts) { error in
            exportError = error
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 60)
        if let exportError { throw exportError }
    }

    private func mapOutcome(
        _ assetId: String,
        before: String?,
        outcome: CompressionResult
    ) -> PreviewResult {
        let original = max(outcome.originalSizeBytes, 1)
        let compressed = outcome.compressedSizeBytes
        let status: ScanPreviewStatus
        switch outcome.status {
        case .success: status = .success
        case .skippedNoGain: status = .skippedNoGain
        case .cancelled: status = .cancelled
        default: status = .failed
        }
        return PreviewResult(
            assetId: assetId,
            status: status,
            beforeDisplayPath: before,
            afterTempPath: outcome.outputTempPath,
            originalSizeBytes: original,
            compressedSizeBytes: compressed,
            savedRatio: Double(original - compressed) / Double(original),
            errorMessage: outcome.errorMessage
        )
    }

    private func cancelledResult(_ assetId: String) -> PreviewResult {
        PreviewResult(
            assetId: assetId,
            status: .cancelled,
            beforeDisplayPath: nil,
            afterTempPath: nil,
            originalSizeBytes: 0,
            compressedSizeBytes: 0,
            savedRatio: 0,
            errorMessage: nil
        )
    }

    private func isCancelled(_ assetId: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelledPreviews.contains(assetId)
    }

    private func trackTemp(_ url: URL) {
        stateLock.lock()
        previewTempURLs.insert(url)
        stateLock.unlock()
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func sanitized(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: ".", with: "_")
    }

    private static func mapAuth(_ status: PHAuthorizationStatus) -> LibraryAccessLevel {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .limited: return .limited
        case .authorized: return .authorized
        @unknown default: return .denied
        }
    }
}

private extension IndexedMediaHeader {
    func toPigeon() -> ScannedMediaHeader {
        ScannedMediaHeader(
            assetId: assetId,
            sourceUri: sourceUri,
            displayName: displayName,
            kind: {
                switch kind {
                case .image: return .image
                case .video: return .video
                case .motionPhoto: return .motionPhoto
                case .livePhoto: return .livePhoto
                case .rawStill: return .rawStill
                case .screenshot: return .screenshot
                case .unknown: return .unknown
                }
            }(),
            sizeBytes: sizeBytes,
            width: Int64(width),
            height: Int64(height),
            durationMs: durationMs,
            createdAtEpochMs: createdAtEpochMs,
            isFavorite: isFavorite,
            isCloudOnly: isCloudOnly,
            sizeResolved: sizeResolved,
            albumName: albumName,
            mimeType: mimeType
        )
    }
}
