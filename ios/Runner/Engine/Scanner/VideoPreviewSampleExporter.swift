import AVFoundation
import Foundation

enum VideoPreviewSampleExporterError: Error {
    case invalidSource
    case exportFailed(String)
}

/// Trims a ~3s preview sample with AVAssetExportSession(.passthrough). No FFmpeg.
final class VideoPreviewSampleExporter {
    func exportSample(
        sourceURL: URL,
        outputURL: URL,
        durationSeconds: Double = 3.0
    ) async throws -> URL {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let asset = AVURLAsset(url: sourceURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoPreviewSampleExporterError.invalidSource
        }
        _ = track
        let duration = try await asset.load(.duration)
        let end = min(duration.seconds, max(durationSeconds, 0.5))
        let timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: end, preferredTimescale: 600)
        )

        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw VideoPreviewSampleExporterError.exportFailed("Unable to create export session.")
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.timeRange = timeRange

        await session.export()
        if session.status == .completed {
            return outputURL
        }
        throw VideoPreviewSampleExporterError.exportFailed(
            session.error?.localizedDescription ?? "Export status \(session.status.rawValue)"
        )
    }
}
