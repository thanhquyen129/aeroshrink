import XCTest
@testable import Runner
import Photos

private final class CountingResourceReader: AssetResourceMetadataReading {
    private(set) var readCount = 0
    let networkAccessAllowed = false

    func read(_ resource: AssetResourceMetadataReadable) -> AssetResourceMetadata {
        readCount += 1
        return AssetResourceMetadata(
            originalFilename: resource.originalFilename,
            uniformTypeIdentifier: resource.uniformTypeIdentifier,
            resourceRole: resource.resourceRole,
            sizeBytes: 12_345_678,
            isLocallyAvailable: true
        )
    }
}

private final class FakeResource: AssetResourceMetadataReadable {
    let originalFilename: String
    let uniformTypeIdentifier: String
    let resourceRole: AssetResourceRole
    private let values: [String: Any]

    init(
        originalFilename: String,
        uniformTypeIdentifier: String,
        resourceRole: AssetResourceRole,
        values: [String: Any]
    ) {
        self.originalFilename = originalFilename
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.resourceRole = resourceRole
        self.values = values
    }

    func metadataValue(forKey key: String) -> Any? {
        values[key]
    }
}

private struct FakeAsset: PhotoKitAssetSnapshot {
    var localIdentifier: String
    var mediaType: PHAssetMediaType
    var mediaSubtypes: PHAssetMediaSubtype
    var pixelWidth: Int
    var pixelHeight: Int
    var duration: TimeInterval
    var creationDate: Date?
    var isFavorite: Bool
    var sourceType: PHAssetSourceType
}

private final class FakeFetcher: PhotoKitAssetFetching {
    var assets: [PhotoKitAssetSnapshot]
    var resourcesById: [String: [AssetResourceMetadataReadable]]
    private(set) var resourceFetchCount = 0

    init(
        assets: [PhotoKitAssetSnapshot],
        resourcesById: [String: [AssetResourceMetadataReadable]] = [:]
    ) {
        self.assets = assets
        self.resourcesById = resourcesById
    }

    func fetchAllAssets() -> [PhotoKitAssetSnapshot] { assets }

    func asset(forLocalIdentifier id: String) -> PhotoKitAssetSnapshot? {
        assets.first(where: { $0.localIdentifier == id })
    }

    func resourceReadables(forLocalIdentifier id: String) -> [AssetResourceMetadataReadable] {
        resourceFetchCount += 1
        return resourcesById[id] ?? []
    }
}

final class PhotoKitHeaderIndexerTests: XCTestCase {
    func testPhase1NeverTouchesAssetResources() {
        let reader = CountingResourceReader()
        let fetcher = FakeFetcher(
            assets: [
                FakeAsset(
                    localIdentifier: "id-1",
                    mediaType: .image,
                    mediaSubtypes: [],
                    pixelWidth: 4032,
                    pixelHeight: 3024,
                    duration: 0,
                    creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                    isFavorite: false,
                    sourceType: .typeUserLibrary
                )
            ]
        )
        let indexer = PhotoKitHeaderIndexer(fetcher: fetcher, resourceReader: reader)
        let summary = indexer.scanHeaders()
        XCTAssertEqual(summary.totalItems, 1)
        XCTAssertEqual(reader.readCount, 0)
        XCTAssertEqual(fetcher.resourceFetchCount, 0)
        let chunk = indexer.fetchChunk(offset: 0, limit: 10)
        XCTAssertEqual(chunk.count, 1)
        XCTAssertFalse(chunk[0].sizeResolved)
        XCTAssertEqual(chunk[0].sizeBytes, 0)
    }

    func testEnrichUpdatesSizesViaInjectableReader() {
        let reader = CountingResourceReader()
        let resource = FakeResource(
            originalFilename: "IMG.HEIC",
            uniformTypeIdentifier: "public.heic",
            resourceRole: .photo,
            values: ["fileSize": 12_345_678, "isLocallyAvailable": true]
        )
        let fetcher = FakeFetcher(
            assets: [
                FakeAsset(
                    localIdentifier: "id-2",
                    mediaType: .video,
                    mediaSubtypes: [],
                    pixelWidth: 1920,
                    pixelHeight: 1080,
                    duration: 12,
                    creationDate: Date(),
                    isFavorite: true,
                    sourceType: .typeUserLibrary
                )
            ],
            resourcesById: ["id-2": [resource]]
        )
        let indexer = PhotoKitHeaderIndexer(fetcher: fetcher, resourceReader: reader)
        _ = indexer.scanHeaders()
        let enriched = indexer.enrichHeaderSizes(assetIds: ["id-2"])
        XCTAssertEqual(enriched.count, 1)
        XCTAssertEqual(enriched[0].sizeBytes, 12_345_678)
        XCTAssertTrue(enriched[0].sizeResolved)
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(fetcher.resourceFetchCount, 1)
    }

    func testSafeKVCReaderDoesNotForceCast() {
        let reader = AssetResourceMetadataReader()
        let resource = FakeResource(
            originalFilename: "x.jpg",
            uniformTypeIdentifier: "public.jpeg",
            resourceRole: .photo,
            values: ["fileSize": "999", "isLocallyAvailable": "yes"]
        )
        let meta = reader.read(resource)
        XCTAssertEqual(meta.sizeBytes, 999)
        XCTAssertEqual(meta.isLocallyAvailable, true)
        XCTAssertFalse(reader.networkAccessAllowed)
    }

    func testRawDetectionUsesUniformTypeIdentifiersNotSubtypeBits() {
        XCTAssertTrue(AssetResourceMetadataReader.isRawImageUTI("public.camera-raw-image"))
        XCTAssertTrue(AssetResourceMetadataReader.isRawImageUTI("com.adobe.raw-image"))
        XCTAssertFalse(AssetResourceMetadataReader.isRawImageUTI("public.jpeg"))
        XCTAssertFalse(AssetResourceMetadataReader.isRawImageUTI("public.heic"))

        let dngResource = FakeResource(
            originalFilename: "IMG_0001.DNG",
            uniformTypeIdentifier: "public.jpeg",
            resourceRole: .photo,
            values: [:]
        )
        XCTAssertTrue(AssetResourceMetadataReader.isRawImageResource(dngResource))

        let fetcher = FakeFetcher(
            assets: [
                FakeAsset(
                    localIdentifier: "raw-1",
                    mediaType: .image,
                    mediaSubtypes: [],
                    pixelWidth: 6000,
                    pixelHeight: 4000,
                    duration: 0,
                    creationDate: Date(),
                    isFavorite: false,
                    sourceType: .typeUserLibrary
                )
            ],
            resourcesById: [
                "raw-1": [
                    FakeResource(
                        originalFilename: "IMG_0001.DNG",
                        uniformTypeIdentifier: "com.adobe.raw-image",
                        resourceRole: .photo,
                        values: ["fileSize": 45_000_000, "isLocallyAvailable": true]
                    )
                ]
            ]
        )
        let indexer = PhotoKitHeaderIndexer(fetcher: fetcher)
        _ = indexer.scanHeaders()
        let phase1 = indexer.fetchChunk(offset: 0, limit: 1)
        XCTAssertEqual(phase1.first?.kind, .image)
        let enriched = indexer.enrichHeaderSizes(assetIds: ["raw-1"])
        XCTAssertEqual(enriched.first?.kind, .rawStill)
        XCTAssertEqual(enriched.first?.sizeBytes, 45_000_000)
    }
}
