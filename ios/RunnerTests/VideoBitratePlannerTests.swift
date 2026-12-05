import CoreGraphics
import Foundation
import XCTest
@testable import Runner

final class VideoBitratePlannerTests: XCTestCase {

    func testCodecAndFormatGuardsEnforceExplicitHevcFailureAndAutoOptimalFallback() {
        let source = VideoSourceDescriptor(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            durationSeconds: 15.0,
            nominalFrameRate: 30.0,
            sourceVideoBitrateBps: 0,
            hasAudio: true,
            originalSizeBytes: 30_000_000
        )

        // 1. extractStillOnly rejected for .video
        let stillOutcome = VideoBitratePlanner.plan(
            request: makeRequest(preset: .extractStillOnly, outputFormat: .autoOptimal),
            source: source,
            supportsHardwareHevc: true
        )
        XCTAssertEqual(stillOutcome, .failed(.unsupportedCodec, "Preset extractStillOnly is not supported for EngineMediaType.video."))

        // 2. Image EngineOutputFormats (.heic, .webp, .jpeg) rejected for .video
        for badFormat in [EngineOutputFormat.heic, .webp, .jpeg] {
            let outcome = VideoBitratePlanner.plan(
                request: makeRequest(preset: .smartBalance, outputFormat: badFormat),
                source: source,
                supportsHardwareHevc: true
            )
            if case .failed(let code, _) = outcome {
                XCTAssertEqual(code, .unsupportedCodec)
            } else {
                XCTFail("Expected .unsupportedCodec for \(badFormat)")
            }
        }

        // 3. Explicit EngineOutputFormat.hevc MUST fail with .unsupportedCodec when hardware HEVC is unavailable
        let explicitHevcUnsupported = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance, outputFormat: .hevc),
            source: source,
            supportsHardwareHevc: false,
            supportsHardwareH264: true
        )
        if case .failed(let code, _) = explicitHevcUnsupported {
            XCTAssertEqual(code, .unsupportedCodec)
        } else {
            XCTFail("Expected explicit .hevc to fail when supportsHardwareHevc == false")
        }

        // 4. EngineOutputFormat.autoOptimal auto-fallbacks cleanly to .h264 with 1.55x multiplier
        let hevcOutcome = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance, outputFormat: .autoOptimal),
            source: source,
            supportsHardwareHevc: true,
            supportsHardwareH264: true
        )
        let h264FallbackOutcome = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance, outputFormat: .autoOptimal),
            source: source,
            supportsHardwareHevc: false,
            supportsHardwareH264: true
        )

        guard case .ready(let hevcPlan) = hevcOutcome,
              case .ready(let h264Plan) = h264FallbackOutcome else {
            XCTFail("Expected both autoOptimal plans to succeed")
            return
        }

        XCTAssertEqual(hevcPlan.codec, .hevc)
        XCTAssertEqual(h264Plan.codec, .h264)
        let expectedRatio = Double(h264Plan.videoBitrateBps) / Double(hevcPlan.videoBitrateBps)
        XCTAssertEqual(expectedRatio, 1.55, accuracy: 0.005)
    }

    func testPresetsScale4K60AndPortrait90WithoutUpscalingOrCrushingPortraitWidth() {
        let landscape4K60 = VideoSourceDescriptor(
            naturalSize: CGSize(width: 3840, height: 2160),
            preferredTransform: .identity,
            durationSeconds: 60.0,
            nominalFrameRate: 60.0,
            sourceVideoBitrateBps: 0,
            hasAudio: true,
            originalSizeBytes: 400_000_000
        )

        // maxClarity keeps 3840x2160 @ 60fps (motionFps = 48.0)
        guard case .ready(let clarityPlan) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .maxClarity),
            source: landscape4K60,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected maxClarity plan")
            return
        }
        XCTAssertEqual(clarityPlan.targetDisplayWidth, 3840)
        XCTAssertEqual(clarityPlan.targetDisplayHeight, 2160)
        XCTAssertEqual(clarityPlan.effectiveFps, 60.0, accuracy: 0.01)
        XCTAssertFalse(clarityPlan.shouldDropFrames)
        let expectedClarityBps = Int64((3840.0 * 2160.0 * 48.0 * 0.085).rounded())
        XCTAssertEqual(clarityPlan.videoBitrateBps, expectedClarityBps)
        XCTAssertEqual(clarityPlan.audioBitrateBps, 128_000)

        // smartBalance scales 4K60 -> 1920x1080 @ 30fps and enables VFR frame drop
        guard case .ready(let balancePlan) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance),
            source: landscape4K60,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected smartBalance plan")
            return
        }
        XCTAssertEqual(balancePlan.targetDisplayWidth, 1920)
        XCTAssertEqual(balancePlan.targetDisplayHeight, 1080)
        XCTAssertEqual(balancePlan.effectiveFps, 30.0, accuracy: 0.01)
        XCTAssertTrue(balancePlan.shouldDropFrames)
        let expectedBalanceBps = Int64((1920.0 * 1080.0 * 30.0 * 0.068).rounded())
        XCTAssertEqual(balancePlan.videoBitrateBps, expectedBalanceBps)
        XCTAssertEqual(balancePlan.audioBitrateBps, 128_000)

        // ultraSave scales 4K60 -> 1280x720 @ 30fps with 96kbps audio
        guard case .ready(let ultraPlan) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .ultraSave),
            source: landscape4K60,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected ultraSave plan")
            return
        }
        XCTAssertEqual(ultraPlan.targetDisplayWidth, 1280)
        XCTAssertEqual(ultraPlan.targetDisplayHeight, 720)
        XCTAssertEqual(ultraPlan.effectiveFps, 30.0, accuracy: 0.01)
        XCTAssertTrue(ultraPlan.shouldDropFrames)
        let expectedUltraBps = Int64((1280.0 * 720.0 * 30.0 * 0.052).rounded())
        XCTAssertEqual(ultraPlan.videoBitrateBps, expectedUltraBps)
        XCTAssertEqual(ultraPlan.audioBitrateBps, 96_000)

        // Portrait 4K (3840x2160 buffer rotated 90 deg CW -> 2160x3840 display)
        let portrait90 = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2160, ty: 0)
        let portrait4K = VideoSourceDescriptor(
            naturalSize: CGSize(width: 3840, height: 2160),
            preferredTransform: portrait90,
            durationSeconds: 30.0,
            nominalFrameRate: 60.0,
            sourceVideoBitrateBps: 50_000_000,
            hasAudio: true,
            originalSizeBytes: 180_000_000
        )
        guard case .ready(let portraitPlan) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance),
            source: portrait4K,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected portrait smartBalance plan")
            return
        }
        XCTAssertEqual(portraitPlan.targetDisplayWidth, 1080)
        XCTAssertEqual(portraitPlan.targetDisplayHeight, 1920)
        XCTAssertEqual(portraitPlan.dstEncodedWidth, 1920)
        XCTAssertEqual(portraitPlan.dstEncodedHeight, 1080)
        XCTAssertEqual(portraitPlan.normalizedPreferredTransform.tx, 1080.0, accuracy: 0.001)
        XCTAssertEqual(portraitPlan.normalizedPreferredTransform.ty, 0.0, accuracy: 0.001)

        // Small 640x360 @ 24fps clip is NEVER upscaled
        let smallClip = VideoSourceDescriptor(
            naturalSize: CGSize(width: 640, height: 360),
            preferredTransform: .identity,
            durationSeconds: 10.0,
            nominalFrameRate: 24.0,
            sourceVideoBitrateBps: 2_000_000,
            hasAudio: false,
            originalSizeBytes: 2_500_000
        )
        guard case .ready(let smallPlan) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .smartBalance),
            source: smallClip,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected small clip plan")
            return
        }
        XCTAssertEqual(smallPlan.targetDisplayWidth, 640)
        XCTAssertEqual(smallPlan.targetDisplayHeight, 360)
        XCTAssertEqual(smallPlan.effectiveFps, 24.0, accuracy: 0.01)
        XCTAssertFalse(smallPlan.shouldDropFrames)
        XCTAssertEqual(smallPlan.audioBitrateBps, 0)
    }

    func testNormalizeTransformAcrossAllQuadrantsAndMirroredFrontCamera() {
        let encodedW = 1920
        let encodedH = 1080
        let srcRect = CGRect(x: 0, y: 0, width: encodedW, height: encodedH)

        // 0 degrees
        let t0 = VideoBitratePlanner.normalizeTransform(
            CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 999, ty: -555),
            encodedWidth: encodedW,
            encodedHeight: encodedH
        )
        let r0 = srcRect.applying(t0)
        XCTAssertEqual(r0.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(r0.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(r0.size.width, 1920, accuracy: 0.001)
        XCTAssertEqual(r0.size.height, 1080, accuracy: 0.001)

        // 90 degrees CW
        let t90 = VideoBitratePlanner.normalizeTransform(
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2160, ty: 0),
            encodedWidth: encodedW,
            encodedHeight: encodedH
        )
        let r90 = srcRect.applying(t90)
        XCTAssertEqual(r90.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(r90.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(r90.size.width, 1080, accuracy: 0.001)
        XCTAssertEqual(r90.size.height, 1920, accuracy: 0.001)

        // 180 degrees
        let t180 = VideoBitratePlanner.normalizeTransform(
            CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 3840, ty: 2160),
            encodedWidth: encodedW,
            encodedHeight: encodedH
        )
        let r180 = srcRect.applying(t180)
        XCTAssertEqual(r180.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(r180.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(r180.size.width, 1920, accuracy: 0.001)
        XCTAssertEqual(r180.size.height, 1080, accuracy: 0.001)

        // 270 degrees CW
        let t270 = VideoBitratePlanner.normalizeTransform(
            CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 3840),
            encodedWidth: encodedW,
            encodedHeight: encodedH
        )
        let r270 = srcRect.applying(t270)
        XCTAssertEqual(r270.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(r270.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(r270.size.width, 1080, accuracy: 0.001)
        XCTAssertEqual(r270.size.height, 1920, accuracy: 0.001)

        // Mirrored front-camera portrait transform
        let tMirror = VideoBitratePlanner.normalizeTransform(
            CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 2160, ty: 3840),
            encodedWidth: encodedW,
            encodedHeight: encodedH
        )
        let rMirror = srcRect.applying(tMirror)
        XCTAssertEqual(rMirror.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(rMirror.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(rMirror.size.width, 1080, accuracy: 0.001)
        XCTAssertEqual(rMirror.size.height, 1920, accuracy: 0.001)
    }

    func testTargetSizeAcross10s60s300sWhatsApp16MBGmail25MBAndMuteAudio() {
        let whatsApp16MB: Int64 = 16 * 1024 * 1024
        let gmail25MB: Int64 = 25 * 1024 * 1024

        // 1. 10s 1080p30 @ 16 MB WhatsApp -> keeps 1920x1080, exact 0.92 budget minus 128kbps audio
        let clip10s = VideoSourceDescriptor(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            durationSeconds: 10.0,
            nominalFrameRate: 30.0,
            sourceVideoBitrateBps: 25_000_000,
            hasAudio: true,
            originalSizeBytes: 32_000_000
        )
        guard case .ready(let plan10s) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: whatsApp16MB),
            source: clip10s,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected 10s WhatsApp plan")
            return
        }
        let expectedTotal10s = Int64((Double(whatsApp16MB) * 8.0 * 0.92) / 10.0)
        XCTAssertEqual(plan10s.targetDisplayWidth, 1920)
        XCTAssertEqual(plan10s.targetDisplayHeight, 1080)
        XCTAssertEqual(plan10s.audioBitrateBps, 128_000)
        XCTAssertEqual(plan10s.videoBitrateBps, expectedTotal10s - 128_000)

        // Same 10s clip with muteAudio = true reallocates full 128kbps budget to video
        guard case .ready(let mutedPlan10s) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: whatsApp16MB, muteAudio: true),
            source: clip10s,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected muted 10s WhatsApp plan")
            return
        }
        XCTAssertEqual(mutedPlan10s.audioBitrateBps, 0)
        XCTAssertEqual(mutedPlan10s.videoBitrateBps, expectedTotal10s)
        XCTAssertFalse(mutedPlan10s.includeAudio)

        // 2. 60s 4K60 @ 16 MB WhatsApp -> drops FPS to 30.0 and steps down ladder to 1280x720 (bpp >= 0.05)
        let clip60s4K60 = VideoSourceDescriptor(
            naturalSize: CGSize(width: 3840, height: 2160),
            preferredTransform: .identity,
            durationSeconds: 60.0,
            nominalFrameRate: 60.0,
            sourceVideoBitrateBps: 55_000_000,
            hasAudio: true,
            originalSizeBytes: 410_000_000
        )
        guard case .ready(let plan60sWA) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: whatsApp16MB),
            source: clip60s4K60,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected 60s 4K60 WhatsApp plan")
            return
        }
        XCTAssertEqual(plan60sWA.effectiveFps, 30.0, accuracy: 0.01)
        XCTAssertTrue(plan60sWA.shouldDropFrames)
        XCTAssertEqual(plan60sWA.targetDisplayWidth, 1280)
        XCTAssertEqual(plan60sWA.targetDisplayHeight, 720)
        XCTAssertGreaterThanOrEqual(plan60sWA.bitsPerPixel, 0.05)

        // 3. 60s 4K60 @ 25 MB Gmail -> drops FPS to 30.0 and guarantees bpp >= 0.05
        guard case .ready(let plan60sGmail) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: gmail25MB),
            source: clip60s4K60,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected 60s 4K60 Gmail plan")
            return
        }
        XCTAssertEqual(plan60sGmail.effectiveFps, 30.0, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(plan60sGmail.bitsPerPixel, 0.05)

        // 4. 300s (5-minute) 4K30 @ 16 MB WhatsApp -> totalBudget ~411kbps -> adaptive 96kbps audio -> 360p floor
        let clip300s = VideoSourceDescriptor(
            naturalSize: CGSize(width: 3840, height: 2160),
            preferredTransform: .identity,
            durationSeconds: 300.0,
            nominalFrameRate: 30.0,
            sourceVideoBitrateBps: 35_000_000,
            hasAudio: true,
            originalSizeBytes: 1_300_000_000
        )
        guard case .ready(let plan300s) = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: whatsApp16MB),
            source: clip300s,
            supportsHardwareHevc: true
        ) else {
            XCTFail("Expected 300s WhatsApp plan")
            return
        }
        XCTAssertEqual(plan300s.audioBitrateBps, 96_000)
        XCTAssertEqual(plan300s.targetDisplayWidth, 640)
        XCTAssertEqual(plan300s.targetDisplayHeight, 360)

        // 5. Pass-2 overshoot replanning scales down bitrate and re-evaluates 0.05 BPP ladder
        let pass2Outcome = VideoBitratePlanner.replanPass2ForOvershoot(
            previousPlan: plan60sWA,
            request: makeRequest(preset: .targetSize, targetSizeBytes: whatsApp16MB),
            source: clip60s4K60,
            pass1Bytes: Int64(Double(whatsApp16MB) * 1.45),
            targetSizeBytes: whatsApp16MB
        )
        guard case .ready(let pass2Plan) = pass2Outcome else {
            XCTFail("Expected valid Pass-2 replan")
            return
        }
        XCTAssertLessThan(pass2Plan.videoBitrateBps, plan60sWA.videoBitrateBps)
        XCTAssertGreaterThanOrEqual(pass2Plan.bitsPerPixel, 0.05)
    }

    func testTargetSizeInvalidInputsImpossibleFloorAndAlreadyUnderCapSkip() {
        let source = VideoSourceDescriptor(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            durationSeconds: 120.0,
            nominalFrameRate: 30.0,
            sourceVideoBitrateBps: 10_000_000,
            hasAudio: true,
            originalSizeBytes: 10_000_000
        )

        // Invalid targetSizeBytes (nil, 0, negative) -> .corruptedInput
        for invalidTarget in [nil as Int64?, 0, -4096] {
            let res = VideoBitratePlanner.plan(
                request: makeRequest(preset: .targetSize, targetSizeBytes: invalidTarget),
                source: source,
                supportsHardwareHevc: true
            )
            if case .failed(let code, _) = res {
                XCTAssertEqual(code, .corruptedInput)
            } else {
                XCTFail("Expected .corruptedInput for targetSizeBytes=\(String(describing: invalidTarget))")
            }
        }

        // Impossible target (120s video into 50 KB -> < 64_000 bps) -> .outputValidationFailed
        let impossible = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, targetSizeBytes: 50 * 1024),
            source: source,
            supportsHardwareHevc: true
        )
        if case .failed(let code, _) = impossible {
            XCTAssertEqual(code, .outputValidationFailed)
        } else {
            XCTFail("Expected .outputValidationFailed when videoBps < 64_000")
        }

        // Already <= targetSizeBytes without privacy strip or mute -> .skippedNoGain
        let skipped = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, stripPrivacy: false, targetSizeBytes: 16 * 1024 * 1024, muteAudio: false),
            source: source,
            supportsHardwareHevc: true
        )
        if case .skippedNoGain = skipped {
            // Expected
        } else {
            XCTFail("Expected .skippedNoGain when originalSizeBytes <= targetSizeBytes")
        }

        // Already <= targetSizeBytes WITH stripPrivacyMetadata == true -> proceeds to encode!
        let privacyProceed = VideoBitratePlanner.plan(
            request: makeRequest(preset: .targetSize, stripPrivacy: true, targetSizeBytes: 16 * 1024 * 1024, muteAudio: false),
            source: source,
            supportsHardwareHevc: true
        )
        if case .ready = privacyProceed {
            // Expected
        } else {
            XCTFail("Expected .ready when stripPrivacyMetadata == true even if original <= target")
        }
    }

    private func makeRequest(
        preset: EngineCompressionPreset,
        outputFormat: EngineOutputFormat = .autoOptimal,
        stripPrivacy: Bool = false,
        targetSizeBytes: Int64? = nil,
        maxDimensionPx: Int64? = nil,
        muteAudio: Bool = false
    ) -> EngineCompressionRequest {
        return EngineCompressionRequest(
            taskId: "test_plan",
            inputPath: "/tmp/input.mp4",
            mediaType: .video,
            preset: preset,
            outputFormat: outputFormat,
            stripPrivacyMetadata: stripPrivacy,
            targetSizeBytes: targetSizeBytes,
            maxDimensionPx: maxDimensionPx,
            muteAudio: muteAudio
        )
    }
}
