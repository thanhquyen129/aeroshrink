import UniformTypeIdentifiers
import UIKit

final class ShareViewController: UIViewController {
    private let sessionId = UUID().uuidString
    private let pipeline = SharePipeline()
    private var stripPrivacySwitch = UISwitch()
    private var presetControl = UISegmentedControl(items: [
        "Zalo HD", "WA 16MB", "Mail 25MB", "100KB", "200KB",
    ])
    private var statusLabel = UILabel()
    private var shareButton = UIButton(type: .system)
    private var stagedItems: [SharePipelineItem] = []
    private var isBusy = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        layoutChrome()
        ingestSharedItems()
    }

    private func layoutChrome() {
        let titleLabel = UILabel()
        titleLabel.text = "AeroShrink"
        titleLabel.font = .preferredFont(forTextStyle: .title2)

        let stripLabel = UILabel()
        stripLabel.text = "Strip GPS & camera info"
        stripPrivacySwitch.isOn = true
        presetControl.selectedSegmentIndex = 0
        presetControl.apportionsSegmentWidthsByContent = true

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = "Preparing…"
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel

        shareButton.setTitle("Compress & Share", for: .normal)
        shareButton.isEnabled = false
        shareButton.addTarget(self, action: #selector(onShareTapped), for: .touchUpInside)

        let stripRow = UIStackView(arrangedSubviews: [stripLabel, stripPrivacySwitch])
        stripRow.axis = .horizontal
        stripRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [
            titleLabel, presetControl, stripRow, statusLabel, shareButton,
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func selectedPreset() -> SharePipeline.SharePresetKind {
        switch presetControl.selectedSegmentIndex {
        case 1: return .whatsApp16
        case 2: return .messengerGmail25
        case 3: return .gov100
        case 4: return .gov200
        default: return .zaloHd
        }
    }

    private func ingestSharedItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            fail("No share items.")
            return
        }
        let group = DispatchGroup()
        var collected: [SharePipelineItem] = []
        let lock = NSLock()
        var ingestError: String?

        let stagingDir = ShareAppGroupPaths.shareStagingRoot(sessionId: sessionId)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        for item in items {
            guard let providers = item.attachments else { continue }
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.video.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, error in
                        defer { group.leave() }
                        guard let url else {
                            lock.lock(); ingestError = error?.localizedDescription ?? "Video load failed"; lock.unlock()
                            return
                        }
                        if let staged = self.stageFile(url, stagingDir: stagingDir, isVideo: true) {
                            lock.lock()
                            collected.append(staged)
                            lock.unlock()
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                        defer { group.leave() }
                        guard let url else {
                            lock.lock(); ingestError = error?.localizedDescription ?? "Image load failed"; lock.unlock()
                            return
                        }
                        if let staged = self.stageFile(url, stagingDir: stagingDir, isVideo: false) {
                            lock.lock()
                            collected.append(staged)
                            lock.unlock()
                        }
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            if let ingestError {
                self.fail(ingestError)
                return
            }
            if collected.isEmpty {
                self.fail("No supported images or videos.")
                return
            }
            let videos = collected.filter(\.isVideo).count
            let images = collected.count - videos
            if videos > 0 && images > 0 {
                self.fail("Cannot mix images and video in one share session.")
                return
            }
            if videos > 1 {
                self.fail("Share one video at a time.")
                return
            }
            if images > 10 {
                self.fail("Too many images (max 10 per share).")
                return
            }
            self.stagedItems = collected
            self.statusLabel.text = "Ready: \(images) image(s), \(videos) video(s)."
            self.shareButton.isEnabled = true
        }
    }

    private func stageFile(
        _ tempURL: URL,
        stagingDir: URL,
        isVideo: Bool
    ) -> SharePipelineItem? {
        let fm = FileManager.default
        let ext = tempURL.pathExtension.isEmpty ? (isVideo ? "mov" : "jpg") : tempURL.pathExtension
        let dest = stagingDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: tempURL, to: dest)
            let size = (try fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
            return SharePipelineItem(stagedURL: dest, isVideo: isVideo, originalSizeBytes: size)
        } catch {
            return nil
        }
    }

    @objc private func onShareTapped() {
        guard !isBusy else { return }
        isBusy = true
        shareButton.isEnabled = false
        statusLabel.text = "Compressing…"

        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.pipeline.process(
                items: self.stagedItems,
                sessionId: self.sessionId,
                stripPrivacy: self.stripPrivacySwitch.isOn,
                preset: self.selectedPreset()
            ) { progress in
                DispatchQueue.main.async {
                    self.statusLabel.text = String(format: "Compressing… %.0f%%", progress * 100)
                }
            }
            await MainActor.run {
                self.handle(outcome)
            }
        }
    }

    private func handle(_ outcome: SharePipelineOutcome) {
        switch outcome {
        case .failed(let message):
            fail(message)
        case .handoff(let token, let sessionId):
            ShareAppGroupPaths.deleteSessionDirs(sessionId: sessionId)
            let panel = ShareHandoffPresenter.makeHandoffInstructionView(token: token)
            view.addSubview(panel)
            panel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            ])
            ShareHandoffPresenter.attemptOpenMainApp(token: token, from: self)
            statusLabel.text = "Handoff staged. Open AeroShrink main app."
            isBusy = false
            _ = sessionId
        case .ready(let outputs, let sessionId):
            presentShareSheet(outputs: outputs, sessionId: sessionId)
        }
    }

    private func presentShareSheet(outputs: [URL], sessionId: String) {
        let controller = UIActivityViewController(activityItems: outputs, applicationActivities: nil)
        controller.completionWithItemsHandler = { [weak self] _, _, _, _ in
            ShareAppGroupPaths.deleteSessionDirs(sessionId: sessionId)
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        present(controller, animated: true)
    }

    private func fail(_ message: String) {
        statusLabel.text = message
        shareButton.isEnabled = false
        isBusy = false
    }
}