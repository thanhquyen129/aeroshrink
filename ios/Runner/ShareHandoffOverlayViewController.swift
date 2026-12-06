import UIKit

final class ShareHandoffOverlayViewController: UIViewController {
    private let token: String
    private let storageGuard: StorageGuard
    private let imageCompressor: PerceptualImageCompressor
    private let videoCompressor: HardwareVideoCompressor
    private let statusLabel = UILabel()
    private let actionButton = UIButton(type: .system)

    init(token: String) {
        self.token = token
        let parent = ShareAppGroupPaths.containerRoot()
        let guardInstance = StorageGuard(workParentDirectory: parent)
        self.storageGuard = guardInstance
        let thermal = { ThermalMonitor.mapThermalState(ProcessInfo.processInfo.thermalState) }
        self.imageCompressor = PerceptualImageCompressor(storageGuard: guardInstance)
        self.videoCompressor = HardwareVideoCompressor(storageGuard: guardInstance, thermalLevelProvider: thermal)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.55)

        let card = UIView()
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = AeroShrinkL10n.string("ios.overlay.title")
        title.font = .preferredFont(forTextStyle: .title2)

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = AeroShrinkL10n.string("ios.overlay.loading")

        actionButton.setTitle(AeroShrinkL10n.string("ios.share.button"), for: .normal)
        actionButton.addTarget(self, action: #selector(runHandoff), for: .touchUpInside)

        let close = UIButton(type: .system)
        close.setTitle(AeroShrinkL10n.string("ios.overlay.dismiss"), for: .normal)
        close.addTarget(self, action: #selector(dismissOverlay), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [title, statusLabel, actionButton, close])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
        ])
    }

    @objc private func dismissOverlay() {
        cleanupHandoff()
        dismiss(animated: true)
    }

    @objc private func runHandoff() {
        actionButton.isEnabled = false
        statusLabel.text = AeroShrinkL10n.string("ios.overlay.compressing")
        Task { [weak self] in
            await self?.executeHandoff()
        }
    }

    private func executeHandoff() async {
        let dir = ShareAppGroupPaths.handoffDirectory(token: token)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stripPrivacy = json["stripPrivacy"] as? Bool,
              let sessionId = json["sessionId"] as? String else {
            await updateStatus(AeroShrinkL10n.string("ios.overlay.badManifest"))
            return
        }

        let fm = FileManager.default
        let inputs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent != "manifest.json" } ?? []
        if inputs.isEmpty {
            await updateStatus(AeroShrinkL10n.string("ios.share.noItems"))
            return
        }

        let outDir = ShareAppGroupPaths.shareOutRoot(sessionId: sessionId)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        var outputs: [URL] = []

        for input in inputs {
            let size = (try? fm.attributesOfItem(atPath: input.path)[.size] as? NSNumber)?.int64Value ?? 0
            let isVideo = ["mov", "mp4", "m4v"].contains(input.pathExtension.lowercased())
            if isVideo {
                let request = EngineCompressionRequest(
                    taskId: "handoff_vid_\(UUID().uuidString.prefix(8))",
                    inputPath: input.path,
                    mediaType: .video,
                    preset: .smartBalance,
                    outputFormat: .autoOptimal,
                    stripPrivacyMetadata: stripPrivacy,
                    targetSizeBytes: nil,
                    maxDimensionPx: nil,
                    muteAudio: false,
                    privacyPassthroughOnNoGain: true
                )
                let result = await videoCompressor.compress(
                    request: request,
                    originalSizeBytes: size,
                    isCancelled: { false },
                    onProgress: { _ in }
                )
                guard result.status == .success, let path = result.outputTempPath else {
                    await updateStatus(AeroShrinkL10n.string("ios.share.imageFailed"))
                    return
                }
                outputs.append(URL(fileURLWithPath: path))
            } else {
                let request = EngineCompressionRequest(
                    taskId: "handoff_img_\(UUID().uuidString.prefix(8))",
                    inputPath: input.path,
                    mediaType: .image,
                    preset: .smartBalance,
                    outputFormat: .autoOptimal,
                    stripPrivacyMetadata: stripPrivacy,
                    targetSizeBytes: nil,
                    maxDimensionPx: 2560,
                    muteAudio: false,
                    privacyPassthroughOnNoGain: true
                )
                let result = imageCompressor.compress(
                    request: request,
                    originalSizeBytes: size,
                    isCancelled: { false },
                    onProgress: { _ in }
                )
                guard result.status == .success, let path = result.outputTempPath else {
                    await updateStatus(AeroShrinkL10n.string("ios.share.imageFailed"))
                    return
                }
                outputs.append(URL(fileURLWithPath: path))
            }
        }

        await MainActor.run {
            statusLabel.text = AeroShrinkL10n.string("ios.overlay.opening")
            let controller = UIActivityViewController(activityItems: outputs, applicationActivities: nil)
            controller.completionWithItemsHandler = { [weak self] _, _, _, _ in
                ShareAppGroupPaths.deleteSessionDirs(sessionId: sessionId)
                self?.cleanupHandoff()
                self?.dismiss(animated: true)
            }
            present(controller, animated: true)
        }
    }

    private func cleanupHandoff() {
        try? FileManager.default.removeItem(at: ShareAppGroupPaths.handoffDirectory(token: token))
    }

    @MainActor
    private func updateStatus(_ text: String) {
        statusLabel.text = text
        actionButton.isEnabled = true
    }
}