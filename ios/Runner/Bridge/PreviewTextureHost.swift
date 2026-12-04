import AVFoundation
import CoreVideo
import Flutter
import Foundation
import QuartzCore
import UIKit

/// Zero-dependency Flutter Texture backed by AVPlayer + AVPlayerItemVideoOutput.
final class PreviewTextureHost: NSObject, FlutterTexture {
    private let registry: FlutterTextureRegistry
    private(set) var textureId: Int64 = -1
    private var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var displayLink: CADisplayLink?
    private var latestPixelBuffer: CVPixelBuffer?

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
        super.init()
        self.textureId = registry.register(self)
    }

    func setSource(path: String) throws {
        pause()
        latestPixelBuffer = nil
        let url = URL(fileURLWithPath: path)
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(loopVideo),
            name: .AVPlayerItemDidPlayToEndTime,
            object: item
        )
        self.videoOutput = output
        self.player = player
    }

    func play() {
        guard player != nil else { return }
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(onDisplayLink))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        player?.play()
    }

    func pause() {
        player?.pause()
        displayLink?.invalidate()
        displayLink = nil
    }

    func dispose() {
        pause()
        NotificationCenter.default.removeObserver(self)
        player?.replaceCurrentItem(with: nil)
        player = nil
        videoOutput = nil
        latestPixelBuffer = nil
        if textureId >= 0 {
            registry.unregisterTexture(textureId)
            textureId = -1
        }
    }

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        guard let buffer = latestPixelBuffer else { return nil }
        return Unmanaged.passRetained(buffer)
    }

    @objc private func onDisplayLink() {
        guard let output = videoOutput, let player = player else { return }
        let time = player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            latestPixelBuffer = buffer
            registry.textureFrameAvailable(textureId)
        }
    }

    @objc private func loopVideo() {
        player?.seek(to: .zero)
        player?.play()
    }
}

final class PreviewTexturePlayer {
    private let registry: FlutterTextureRegistry
    private var hosts: [Int64: PreviewTextureHost] = [:]

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
    }

    func create() -> Int64 {
        let host = PreviewTextureHost(registry: registry)
        hosts[host.textureId] = host
        return host.textureId
    }

    func setSource(textureId: Int64, path: String) throws {
        try hosts[textureId]?.setSource(path: path)
    }

    func play(textureId: Int64) {
        hosts[textureId]?.play()
    }

    func pause(textureId: Int64) {
        hosts[textureId]?.pause()
    }

    func dispose(textureId: Int64) {
        hosts.removeValue(forKey: textureId)?.dispose()
    }

    func disposeAll() {
        for id in Array(hosts.keys) {
            dispose(textureId: id)
        }
    }
}
