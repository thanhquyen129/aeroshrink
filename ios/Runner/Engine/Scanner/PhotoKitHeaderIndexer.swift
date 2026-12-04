import Foundation
import Photos

struct IndexedMediaHeader: Equatable {
    var assetId: String
    var sourceUri: String
    var displayName: String
    var kind: IndexedMediaKind
    var sizeBytes: Int64
    var width: Int
    var height: Int
    var durationMs: Int64
    var createdAtEpochMs: Int64
    var isFavorite: Bool
    var isCloudOnly: Bool
    var sizeResolved: Bool
    var albumName: String?
    var mimeType: String?
}

enum IndexedMediaKind: String {
    case image
    case video
    case motionPhoto
    case livePhoto
    case rawStill
    case screenshot
    case unknown
}

struct IndexScanSummary: Equatable {
    var totalItems: Int
    var totalBytes: Int64
    var scanDurationMs: Int64
    var scannedAtEpochMs: Int64
}

protocol PhotoKitAssetSnapshot {
    var localIdentifier: String { get }
    var mediaType: PHAssetMediaType { get }
    var mediaSubtypes: PHAssetMediaSubtype { get }
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    var duration: TimeInterval { get }
    var creationDate: Date? { get }
    var isFavorite: Bool { get }
    var sourceType: PHAssetSourceType { get }
}

extension PHAsset: PhotoKitAssetSnapshot {}

protocol PhotoKitAssetFetching {
    func fetchAllAssets() -> [PhotoKitAssetSnapshot]
    func asset(forLocalIdentifier id: String) -> PhotoKitAssetSnapshot?
    func resourceReadables(forLocalIdentifier id: String) -> [AssetResourceMetadataReadable]
}

final class DefaultPhotoKitAssetFetcher: PhotoKitAssetFetching {
    func fetchAllAssets() -> [PhotoKitAssetSnapshot] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)
        var snapshots: [PhotoKitAssetSnapshot] = []
        snapshots.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            snapshots.append(asset)
        }
        return snapshots
    }

    func asset(forLocalIdentifier id: String) -> PhotoKitAssetSnapshot? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        return result.firstObject
    }

    func resourceReadables(forLocalIdentifier id: String) -> [AssetResourceMetadataReadable] {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            return []
        }
        return PHAssetResource.assetResources(for: asset)
    }
}

final class NativeMediaIndexCache {
    private let lock = NSLock()
    private var items: [IndexedMediaHeader] = []

    func replaceAll(_ next: [IndexedMediaHeader]) {
        lock.lock()
        items = next
        lock.unlock()
    }

    func snapshot() -> [IndexedMediaHeader] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func chunk(offset: Int, limit: Int) -> [IndexedMediaHeader] {
        lock.lock()
        defer { lock.unlock() }
        guard offset >= 0, limit > 0, offset < items.count else { return [] }
        let end = min(offset + limit, items.count)
        return Array(items[offset..<end])
    }

    func update(_ updates: [String: IndexedMediaHeader]) {
        guard !updates.isEmpty else { return }
        lock.lock()
        items = items.map { updates[$0.assetId] ?? $0 }
        lock.unlock()
    }

    func find(assetId: String) -> IndexedMediaHeader? {
        lock.lock()
        defer { lock.unlock() }
        return items.first(where: { $0.assetId == assetId })
    }

    func totalBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return items.reduce(Int64(0)) { $0 + max($1.sizeBytes, 0) }
    }
}

/// Two-phase PhotoKit indexer:
/// Phase 1 — RAM properties only (no PHAssetResource XPC).
/// Phase 2 — batched size enrichment via injectable AssetResourceMetadataReader.
final class PhotoKitHeaderIndexer {
    let cache = NativeMediaIndexCache()
    private let fetcher: PhotoKitAssetFetching
    private let resourceReader: AssetResourceMetadataReading
    private let clockMs: () -> Int64

    init(
        fetcher: PhotoKitAssetFetching = DefaultPhotoKitAssetFetcher(),
        resourceReader: AssetResourceMetadataReading = AssetResourceMetadataReader(),
        clockMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000.0) }
    ) {
        self.fetcher = fetcher
        self.resourceReader = resourceReader
        self.clockMs = clockMs
    }

    @discardableResult
    func scanHeaders(onProgress: ((Double, Int) -> Void)? = nil) -> IndexScanSummary {
        let started = clockMs()
        let assets = fetcher.fetchAllAssets()
        var headers: [IndexedMediaHeader] = []
        headers.reserveCapacity(assets.count)
        for (index, asset) in assets.enumerated() {
            autoreleasepool {
                headers.append(Self.phase1Header(from: asset))
                if index % 250 == 0 {
                    onProgress?(Double(index + 1) / Double(max(assets.count, 1)), index + 1)
                }
            }
        }
        onProgress?(1.0, headers.count)
        cache.replaceAll(headers)
        return IndexScanSummary(
            totalItems: headers.count,
            totalBytes: headers.reduce(Int64(0)) { $0 + max($1.sizeBytes, 0) },
            scanDurationMs: max(0, clockMs() - started),
            scannedAtEpochMs: clockMs()
        )
    }

    func fetchChunk(offset: Int, limit: Int) -> [IndexedMediaHeader] {
        cache.chunk(offset: offset, limit: limit)
    }

    func enrichHeaderSizes(assetIds: [String]) -> [IndexedMediaHeader] {
        var updates: [String: IndexedMediaHeader] = [:]
        for assetId in assetIds {
            autoreleasepool {
                guard var existing = cache.find(assetId: assetId) else { return }
                let resources = fetcher.resourceReadables(forLocalIdentifier: assetId)
                var total: Int64 = 0
                var locallyAvailable = true
                var filename = existing.displayName
                var uti = existing.mimeType
                for resource in resources {
                    let meta = resourceReader.read(resource)
                    total += max(meta.sizeBytes, 0)
                    if meta.isLocallyAvailable == false {
                        locallyAvailable = false
                    }
                    if !meta.originalFilename.isEmpty {
                        filename = meta.originalFilename
                    }
                    if !meta.uniformTypeIdentifier.isEmpty {
                        uti = meta.uniformTypeIdentifier
                    }
                }
                existing.sizeBytes = total
                existing.sizeResolved = true
                existing.isCloudOnly = !locallyAvailable || total <= 0
                existing.displayName = filename
                existing.mimeType = uti
                // Promote to RAW when resource UTIs / filenames prove it (Phase-1
                // never fetches PHAssetResource; Phase-2 may refine kind safely).
                let isRaw = resources.contains { resource in
                    AssetResourceMetadataReader.isRawImageResource(resource)
                } || AssetResourceMetadataReader.isRawImageUTI(uti ?? "")
                if isRaw, existing.kind == .image || existing.kind == .unknown {
                    existing.kind = .rawStill
                }
                updates[assetId] = existing
            }
        }
        cache.update(updates)
        return assetIds.compactMap { updates[$0] }
    }

    static func phase1Header(from asset: PhotoKitAssetSnapshot) -> IndexedMediaHeader {
        let kind = classify(asset)
        let createdMs = Int64((asset.creationDate?.timeIntervalSince1970 ?? 0) * 1000.0)
        return IndexedMediaHeader(
            assetId: asset.localIdentifier,
            sourceUri: "phasset://\(asset.localIdentifier)",
            displayName: asset.localIdentifier,
            kind: kind,
            sizeBytes: 0,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            durationMs: Int64(max(0, asset.duration) * 1000.0),
            createdAtEpochMs: createdMs,
            isFavorite: asset.isFavorite,
            isCloudOnly: false,
            sizeResolved: false,
            albumName: nil,
            mimeType: nil
        )
    }

    private static func classify(_ asset: PhotoKitAssetSnapshot) -> IndexedMediaKind {
        if asset.mediaType == .video {
            return .video
        }
        if asset.mediaSubtypes.contains(.photoLive) {
            return .livePhoto
        }
        if #available(iOS 9.1, *), asset.mediaSubtypes.contains(.photoScreenshot) {
            return .screenshot
        }
        // RAW is refined in Phase-2 via AssetResourceMetadataReader UTType checks
        // (Phase-1 must not touch PHAssetResource / XPC).
        if asset.mediaType == .image {
            return .image
        }
        return .unknown
    }
}
