import Foundation
import Photos

enum AssetResourceRole: Equatable {
    case photo
    case video
    case pairedVideo
    case alternatePhoto
    case fullSizePhoto
    case fullSizeVideo
    case adjustmentData
    case unknown
}

protocol AssetResourceMetadataReadable: AnyObject {
    var originalFilename: String { get }
    var uniformTypeIdentifier: String { get }
    var resourceRole: AssetResourceRole { get }

    func metadataValue(forKey key: String) -> Any?
}

extension PHAssetResource: AssetResourceMetadataReadable {
    var resourceRole: AssetResourceRole {
        switch type {
        case .photo:
            return .photo
        case .video:
            return .video
        case .pairedVideo:
            return .pairedVideo
        case .alternatePhoto:
            return .alternatePhoto
        case .fullSizePhoto:
            return .fullSizePhoto
        case .fullSizeVideo:
            return .fullSizeVideo
        case .adjustmentData:
            return .adjustmentData
        default:
            return .unknown
        }
    }

    func metadataValue(forKey key: String) -> Any? {
        value(forKey: key)
    }
}

struct AssetResourceMetadata: Equatable {
    let originalFilename: String
    let uniformTypeIdentifier: String
    let resourceRole: AssetResourceRole
    let sizeBytes: Int64
    let isLocallyAvailable: Bool?
}

protocol AssetResourceMetadataReading: AnyObject {
    var networkAccessAllowed: Bool { get }

    func read(_ resource: AssetResourceMetadataReadable) -> AssetResourceMetadata
}

/// Header-only PhotoKit resource metadata reader.
///
/// This object never requests asset bytes from PhotoKit; it only reads already-exposed
/// `PHAssetResource` metadata and keeps the conceptual network policy pinned to false.
final class AssetResourceMetadataReader: AssetResourceMetadataReading {
    let networkAccessAllowed = false

    func read(_ resource: AssetResourceMetadataReadable) -> AssetResourceMetadata {
        return AssetResourceMetadata(
            originalFilename: resource.originalFilename,
            uniformTypeIdentifier: resource.uniformTypeIdentifier,
            resourceRole: resource.resourceRole,
            sizeBytes: Self.int64Value(resource.metadataValue(forKey: "fileSize")) ?? 0,
            isLocallyAvailable: Self.boolValue(resource.metadataValue(forKey: "isLocallyAvailable"))
        )
    }

    static func int64Value(_ rawValue: Any?) -> Int64? {
        switch rawValue {
        case let number as NSNumber:
            return number.int64Value
        case let intValue as Int:
            return Int64(intValue)
        case let int64Value as Int64:
            return int64Value
        case let uint64Value as UInt64 where uint64Value <= UInt64(Int64.max):
            return Int64(uint64Value)
        case let stringValue as String:
            return Int64(stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    static func boolValue(_ rawValue: Any?) -> Bool? {
        switch rawValue {
        case let boolValue as Bool:
            return boolValue
        case let number as NSNumber:
            return number.boolValue
        case let stringValue as String:
            let normalized = stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "yes", "1"].contains(normalized) {
                return true
            }
            if ["false", "no", "0"].contains(normalized) {
                return false
            }
            return nil
        default:
            return nil
        }
    }
}
