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
        stripLabel.text = AeroShrinkL10n.string("ios.share.strip")
        stripPrivacySwitch.isOn = true
        presetControl.selectedSegmentIndex = 0
        presetControl.apportionsSegmentWidthsByContent = true
        applySegmentTitles()

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = AeroShrinkL10n.string("ios.share.preparing")
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel

        shareButton.setTitle(AeroShrinkL10n.string("ios.share.button"), for: .normal)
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

    private func applySegmentTitles() {
        let zalo = AeroShrinkL10n.currentLanguageTag() == "vi" ? "Zalo HD" : "HD"
        let titles = [zalo, "WA 16MB", "Mail 25MB", "100KB", "200KB"]
        for (index, title) in titles.enumerated() {
            presetControl.setTitle(title, forSegmentAt: index)
        }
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
            fail(AeroShrinkL10n.string("ios.share.noItems"))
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
                            lock.lock(); ingestError = AeroShrinkL10n.string("ios.share.unsupported"); lock.unlock()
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
                            lock.lock(); ingestError = AeroShrinkL10n.string("ios.share.unsupported"); lock.unlock()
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
                self.fail(AeroShrinkL10n.string("ios.share.unsupported"))
                return
            }
            let videos = collected.filter(\.isVideo).count
            let images = collected.count - videos
            if videos > 0 && images > 0 {
                self.fail(AeroShrinkL10n.string("ios.share.mix"))
                return
            }
            if videos > 1 {
                self.fail(AeroShrinkL10n.string("ios.share.oneVideo"))
                return
            }
            if images > 10 {
                self.fail(AeroShrinkL10n.string("ios.share.tooMany", 10))
                return
            }
            self.stagedItems = collected
            self.statusLabel.text = AeroShrinkL10n.string("ios.share.ready", images, videos)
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
        statusLabel.text = AeroShrinkL10n.string("ios.share.compressing")

        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.pipeline.process(
                items: self.stagedItems,
                sessionId: self.sessionId,
                stripPrivacy: self.stripPrivacySwitch.isOn,
                preset: self.selectedPreset()
            ) { progress in
                DispatchQueue.main.async {
                    self.statusLabel.text = AeroShrinkL10n.string("ios.share.progress", progress * 100)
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
            statusLabel.text = AeroShrinkL10n.string("ios.share.handoffStatus")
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