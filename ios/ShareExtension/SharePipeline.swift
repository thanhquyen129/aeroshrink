import Foundation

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

/// Share Extension pipeline: images compress in-extension; videos always App Group handoff.
final class SharePipeline {
    static let maxImageDimensionPx: Int64 = 2560

    private let imageCompressor: PerceptualImageCompressor
    private let imageLimiter: ImageConcurrencyLimiter
    private let fileManager: FileManager

    init() {
        let parent = ShareAppGroupPaths.containerRoot()
        let guardInstance = StorageGuard(workParentDirectory: parent)
        self.fileManager = .default
        let thermal: @Sendable () -> EngineDeviceThermalLevel = {
            ThermalMonitor.mapThermalState(ProcessInfo.processInfo.thermalState)
        }
        self.imageCompressor = PerceptualImageCompressor(storageGuard: guardInstance)
        self.imageLimiter = ImageConcurrencyLimiter(
            thermalLevelProvider: thermal,
            maxNominalPermits: 1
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
        // Video: always hand off to main app (ShareHandoffOverlayViewController + HardwareVideoCompressor).
        if items.contains(where: \.isVideo) {
            let token = UUID().uuidString
            guard writeHandoffManifest(
                token: token,
                sessionId: sessionId,
                inputs: items.map(\.stagedURL),
                stripPrivacy: stripPrivacy
            ) else {
                return .failed(AeroShrinkL10n.string("ios.share.imageFailed"))
            }
            onProgress(1.0)
            return .handoff(token: token, sessionId: sessionId)
        }

        let outDir = ShareAppGroupPaths.shareOutRoot(sessionId: sessionId)
        do {
            try fileManager.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(AeroShrinkL10n.string("ios.share.imageFailed"))
        }

        var outputs: [URL] = []
        let total = max(1, items.count)
        for (index, item) in items.enumerated() {
            onProgress(Double(index) / Double(total))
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
                return .failed(AeroShrinkL10n.string("ios.share.imageFailed"))
            }
            guard compressOutcome.status == .success, let path = compressOutcome.outputTempPath else {
                return .failed(AeroShrinkL10n.string("ios.share.imageFailed"))
            }
            let out = outDir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            try? copyReplacing(src: URL(fileURLWithPath: path), dst: out)
            if stripPrivacy, !MetadataHandler.isImagePrivacyStripped(at: out) {
                return .failed(AeroShrinkL10n.string("ios.share.gps"))
            }
            outputs.append(out)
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
        let mapped = mapPreset(preset)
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

    private func mapPreset(
        _ preset: SharePresetKind
    ) -> (preset: EngineCompressionPreset, outputFormat: EngineOutputFormat, targetSizeBytes: Int64?, maxDimensionPx: Int64?) {
        let capped: (Int64?) -> Int64? = { raw in
            guard let raw else { return SharePipeline.maxImageDimensionPx }
            return min(raw, SharePipeline.maxImageDimensionPx)
        }
        switch preset {
        case .zaloHd:
            return (.smartBalance, .autoOptimal, nil, capped(1920))
        case .whatsApp16:
            return (.targetSize, .jpeg, 16 * 1024 * 1024, capped(SharePipeline.maxImageDimensionPx))
        case .messengerGmail25:
            return (.targetSize, .jpeg, 25 * 1024 * 1024, capped(SharePipeline.maxImageDimensionPx))
        case .gov100:
            return (.targetSize, .jpeg, 102_400, capped(SharePipeline.maxImageDimensionPx))
        case .gov200:
            return (.targetSize, .jpeg, 204_800, capped(SharePipeline.maxImageDimensionPx))
        case .custom(let bytes):
            return (.targetSize, .jpeg, max(1, bytes), capped(SharePipeline.maxImageDimensionPx))
        }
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
