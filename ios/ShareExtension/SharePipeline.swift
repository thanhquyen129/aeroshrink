import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct SharePipelineItem {
    let stagedURL: URL
    let isVideo: Bool
    let originalSizeBytes: Int64
}

enum SharePipelineOutcome {
    case ready(outputs: [URL], sessionId: String)
    case handoff(token: String, sessionId: String)
    case failed(String)
}

final class SharePipeline {
    private let storageGuard: StorageGuard
    private let imageCompressor: PerceptualImageCompressor
    private let imageLimiter: ImageConcurrencyLimiter
    private let videoCompressor: HardwareVideoCompressor
    private let fileManager: FileManager

    init() {
        let parent = ShareAppGroupPaths.containerRoot()
        let guardInstance = StorageGuard(workParentDirectory: parent)
        self.storageGuard = guardInstance
        self.fileManager = .default
        let thermal = { ThermalMonitor.mapThermalState(ProcessInfo.processInfo.thermalState) }
        self.imageCompressor = PerceptualImageCompressor(storageGuard: guardInstance)
        self.imageLimiter = ImageConcurrencyLimiter(
            maxNominalPermits: 1,
            thermalLevelProvider: thermal
        )
        self.videoCompressor = HardwareVideoCompressor(
            storageGuard: guardInstance,
            thermalLevelProvider: thermal
        )
    }

    enum SharePresetKind {
        case zaloHd
        case whatsApp16
        case messengerGmail25
        case gov100
        case gov200
        case custom(Int64)
    }

    func process(
        items: [SharePipelineItem],
        sessionId: String,
        stripPrivacy: Bool,
        preset: SharePresetKind = .zaloHd,
        onProgress: @escaping (Double) -> Void
    ) async -> SharePipelineOutcome {
        let outDir = ShareAppGroupPaths.shareOutRoot(sessionId: sessionId)
        do {
            try fileManager.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed("Unable to create share output directory.")
        }

        var outputs: [URL] = []
        let total = max(1, items.count)
        for (index, item) in items.enumerated() {
            onProgress(Double(index) / Double(total))
            if item.isVideo {
                if shouldHandoffVideo(at: item.stagedURL, sizeBytes: item.originalSizeBytes) {
                    let token = UUID().uuidString
                    guard writeHandoffManifest(
                        token: token,
                        sessionId: sessionId,
                        inputs: items.map(\.stagedURL),
                        stripPrivacy: stripPrivacy
                    ) else {
                        return .failed("Unable to stage video handoff.")
                    }
                    return .handoff(token: token, sessionId: sessionId)
                }
                let taskId = "share_vid_\(UUID().uuidString.prefix(8))"
                let request = shareVideoRequest(
                    taskId: taskId,
                    inputPath: item.stagedURL.path,
                    stripPrivacy: stripPrivacy,
                    preset: preset
                )
                let result = await videoCompressor.compress(
                    request: request,
                    originalSizeBytes: item.originalSizeBytes,
                    isCancelled: { false },
                    onProgress: { _ in }
                )
                guard result.status == .success, let path = result.outputTempPath else {
                    return .failed(result.errorMessage ?? "Video compression failed.")
                }
                let out = outDir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
                try? copyReplacing(src: URL(fileURLWithPath: path), dst: out)
                outputs.append(out)
            } else {
                let taskId = "share_img_\(UUID().uuidString.prefix(8))"
                let request = shareImageRequest(
                    taskId: taskId,
                    inputPath: item.stagedURL.path,
                    stripPrivacy: stripPrivacy,
                    preset: preset
                )
                let compressOutcome: EngineCompressionResult
                do {
                    compressOutcome = try await imageLimiter.withPermit(isCancelled: { false }) {
                        await withCheckedContinuation { continuation in
                            DispatchQueue.global(qos: .userInitiated).async {
                                let res = autoreleasepool {
                                    self.imageCompressor.compress(
                                        request: request,
                                        originalSizeBytes: item.originalSizeBytes,
                                        isCancelled: { false },
                                        onProgress: { _ in }
                                    )
                                }
                                continuation.resume(returning: res)
                            }
                        }
                    }
                } catch {
                    return .failed(error.localizedDescription)
                }
                guard compressOutcome.status == .success, let path = compressOutcome.outputTempPath else {
                    return .failed(compressOutcome.errorMessage ?? "Image compression failed.")
                }
                let out = outDir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
                try? copyReplacing(src: URL(fileURLWithPath: path), dst: out)
                if stripPrivacy, !MetadataHandler.isImagePrivacyStripped(at: out) {
                    return .failed("Privacy strip validation failed (GPS still present).")
                }
                outputs.append(out)
            }
        }
        onProgress(1.0)
        return .ready(outputs: outputs, sessionId: sessionId)
    }

    private func shareImageRequest(
        taskId: String,
        inputPath: String,
        stripPrivacy: Bool,
        preset: SharePresetKind
    ) -> EngineCompressionRequest {
        let mapped = mapPreset(preset, isVideo: false)
        return EngineCompressionRequest(
            taskId: taskId,
            inputPath: inputPath,
            mediaType: .image,
            preset: mapped.preset,
            outputFormat: mapped.outputFormat,
            stripPrivacyMetadata: stripPrivacy,
            targetSizeBytes: mapped.targetSizeBytes,
            maxDimensionPx: mapped.maxDimensionPx,
            muteAudio: false,
            privacyPassthroughOnNoGain: true
        )
    }

    private func shareVideoRequest(
        taskId: String,
        inputPath: String,
        stripPrivacy: Bool,
        preset: SharePresetKind
    ) -> EngineCompressionRequest {
        let mapped = mapPreset(preset, isVideo: true)
        return EngineCompressionRequest(
            taskId: taskId,
            inputPath: inputPath,
            mediaType: .video,
            preset: mapped.preset,
            outputFormat: mapped.outputFormat,
            stripPrivacyMetadata: stripPrivacy,
            targetSizeBytes: mapped.targetSizeBytes,
            maxDimensionPx: mapped.maxDimensionPx,
            muteAudio: false,
            privacyPassthroughOnNoGain: true
        )
    }

    private func mapPreset(
        _ preset: SharePresetKind,
        isVideo: Bool
    ) -> (preset: EngineCompressionPreset, outputFormat: EngineOutputFormat, targetSizeBytes: Int64?, maxDimensionPx: Int64?) {
        switch preset {
        case .zaloHd:
            return (.smartBalance, .autoOptimal, nil, isVideo ? nil : 1920)
        case .whatsApp16:
            return (.targetSize, isVideo ? .autoOptimal : .jpeg, 16 * 1024 * 1024, nil)
        case .messengerGmail25:
            return (.targetSize, isVideo ? .autoOptimal : .jpeg, 25 * 1024 * 1024, nil)
        case .gov100:
            return (.targetSize, .jpeg, 102_400, nil)
        case .gov200:
            return (.targetSize, .jpeg, 204_800, nil)
        case .custom(let bytes):
            return (.targetSize, isVideo ? .autoOptimal : .jpeg, max(1, bytes), nil)
        }
    }

    private func shouldHandoffVideo(at url: URL, sizeBytes: Int64) -> Bool {
        if sizeBytes > 80 * 1024 * 1024 { return true }
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else {
            return false
        }
        let dim = track.naturalSize.applying(track.preferredTransform)
        let w = abs(dim.width)
        let h = abs(dim.height)
        let is4K = max(w, h) >= 3840 || min(w, h) >= 2160
        let seconds = CMTimeGetSeconds(asset.duration)
        if is4K && seconds > 15 { return true }
        if ProcessInfo.processInfo.isiOSAppOnMac == false {
            // Conservative extension RAM guard for long HD clips
            if seconds > 120 && sizeBytes > 40 * 1024 * 1024 { return true }
        }
        return false
    }

    private func writeHandoffManifest(
        token: String,
        sessionId: String,
        inputs: [URL],
        stripPrivacy: Bool
    ) -> Bool {
        let dir = ShareAppGroupPaths.handoffDirectory(token: token)
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest: [String: Any] = [
                "token": token,
                "sessionId": sessionId,
                "stripPrivacy": stripPrivacy,
                "inputs": inputs.map(\.path),
                "createdAt": ISO8601DateFormatter().string(from: Date()),
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [])
            try data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
            for src in inputs {
                let dst = dir.appendingPathComponent(src.lastPathComponent)
                try copyReplacing(src: src, dst: dst)
            }
            return true
        } catch {
            return false
        }
    }

    private func copyReplacing(src: URL, dst: URL) throws {
        if fileManager.fileExists(atPath: dst.path) {
            try fileManager.removeItem(at: dst)
        }
        try fileManager.copyItem(at: src, to: dst)
    }
}