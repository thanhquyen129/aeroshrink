package com.tbapp.aeroshrink.engine.video

import androidx.media3.common.MimeTypes
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoBitratePlannerTest {

    @Test
    fun portrait4k60_smartBalance_preservesPortraitAspectAt1080x1920AndDropsTo30Fps() {
        val probe = VideoSourceProbe(
            durationMs = 60_000L,
            rawWidth = 3840,
            rawHeight = 2160,
            rotationDegrees = 90,
            sourceFps = 60.0,
            sourceVideoBitrateBps = 48_000_000L,
            hasAudio = true,
        )
        val req = request(preset = CompressionPreset.SMART_BALANCE)
        val outcome = VideoBitratePlanner.plan(
            request = req,
            probe = probe,
            originalSizeBytes = 360_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        )
        assertTrue(outcome is VideoPlanOutcome.Ready)
        val plan = (outcome as VideoPlanOutcome.Ready).plan

        assertEquals(2160, plan.sourceDisplayWidth)
        assertEquals(3840, plan.sourceDisplayHeight)
        assertEquals(1080, plan.targetDisplayWidth)
        assertEquals(1920, plan.targetDisplayHeight)
        assertEquals(30.0, plan.targetFps, 0.001)
        assertTrue(plan.shouldDropFrames)
        assertEquals(128_000L, plan.audioBitrateBps)
        assertFalse(plan.muteAudio)
        // 1080 * 1920 * 30 * 0.068 = 4,230,144 bps
        assertEquals(4_230_144L, plan.videoBitrateBps)
    }

    @Test
    fun lowResClip_neverUpscales_andOddDimensionsAlignEvenly() {
        val probe = VideoSourceProbe(
            durationMs = 15_000L,
            rawWidth = 640,
            rawHeight = 359,
            rotationDegrees = 0,
            sourceFps = 24.0,
            sourceVideoBitrateBps = 0L,
            hasAudio = true,
        )
        val outcome = VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.SMART_BALANCE),
            probe = probe,
            originalSizeBytes = 4_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready

        assertEquals(640, outcome.plan.targetDisplayWidth)
        assertEquals(358, outcome.plan.targetDisplayHeight)
        assertEquals(24.0, outcome.plan.targetFps, 0.001)
        assertFalse(outcome.plan.shouldDropFrames)
    }

    @Test
    fun maxClarityAndUltraSave_applyMotionFpsCodecMultiplierSourceCapAndMuteAudio() {
        val probe4k60 = VideoSourceProbe(
            durationMs = 60_000L,
            rawWidth = 3840,
            rawHeight = 2160,
            rotationDegrees = 0,
            sourceFps = 60.0,
            sourceVideoBitrateBps = 50_000_000L,
            hasAudio = true,
        )

        val hevcMax = (VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.MAX_CLARITY),
            probe = probe4k60,
            originalSizeBytes = 380_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        val avcMax = (VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.MAX_CLARITY),
            probe = probe4k60,
            originalSizeBytes = 380_000_000L,
            videoMimeType = MimeTypes.VIDEO_H264,
        ) as VideoPlanOutcome.Ready).plan

        // motionFps = 30 + (60 - 30) * 0.60 = 48.0
        // HEVC raw = 3840*2160*48*0.085 = 33.84 Mbps, capped at 50 Mbps * 0.60 = 30.0 Mbps
        assertEquals(30_000_000L, hevcMax.videoBitrateBps)
        // AVC raw = 33.84 Mbps * 1.55 = 52.45 Mbps, capped at 50 Mbps * 0.80 = 40.0 Mbps
        assertEquals(40_000_000L, avcMax.videoBitrateBps)
        assertFalse(hevcMax.shouldDropFrames)

        val ultraMuted = (VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.ULTRA_SAVE, muteAudio = true),
            probe = probe4k60,
            originalSizeBytes = 380_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        assertEquals(1280, ultraMuted.targetDisplayWidth)
        assertEquals(720, ultraMuted.targetDisplayHeight)
        assertEquals(30.0, ultraMuted.targetFps, 0.001)
        assertTrue(ultraMuted.shouldDropFrames)
        assertEquals(0L, ultraMuted.audioBitrateBps)
        assertTrue(ultraMuted.muteAudio)
    }

    @Test
    fun targetSize_whatsApp16MbAndGmail25MbAcross10s60s300s_applies005BppLadderAndMuteReallocation() {
        val whatsApp16Mb = 16L * 1024L * 1024L
        val gmail25Mb = 25L * 1024L * 1024L

        // 1. 60s 4K60 into WhatsApp 16 MB -> drops FPS to 30 and steps down to 720p so BPP >= 0.05
        val probe60s4k60 = VideoSourceProbe(
            durationMs = 60_000L,
            rawWidth = 3840,
            rawHeight = 2160,
            rotationDegrees = 0,
            sourceFps = 60.0,
            sourceVideoBitrateBps = 45_000_000L,
            hasAudio = true,
        )
        val wa60 = (VideoBitratePlanner.plan(
            request = request(
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = whatsApp16Mb,
            ),
            probe = probe60s4k60,
            originalSizeBytes = 340_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        assertEquals(1280, wa60.targetDisplayWidth)
        assertEquals(720, wa60.targetDisplayHeight)
        assertEquals(30.0, wa60.targetFps, 0.001)
        assertTrue(wa60.shouldDropFrames)
        assertEquals(128_000L, wa60.audioBitrateBps)
        assertTrue(wa60.bitsPerPixel >= VideoBitratePlanner.VISUAL_BPP_FLOOR)

        // 2. 10s 4K60 into Gmail 25 MB -> ~19.3 Mbps budget, keeps full 3840x2160
        val probe10s4k60 = probe60s4k60.copy(durationMs = 10_000L)
        val gmail10 = (VideoBitratePlanner.plan(
            request = request(
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = gmail25Mb,
            ),
            probe = probe10s4k60,
            originalSizeBytes = 65_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan
        assertEquals(3840, gmail10.targetDisplayWidth)
        assertEquals(2160, gmail10.targetDisplayHeight)

        // 3. 300s (5 min) 1080p30 into WhatsApp 16 MB with vs without muteAudio
        val probe300s = VideoSourceProbe(
            durationMs = 300_000L,
            rawWidth = 1920,
            rawHeight = 1080,
            rotationDegrees = 0,
            sourceFps = 30.0,
            sourceVideoBitrateBps = 12_000_000L,
            hasAudio = true,
        )
        val wa300WithAudio = (VideoBitratePlanner.plan(
            request = request(
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = whatsApp16Mb,
                muteAudio = false,
            ),
            probe = probe300s,
            originalSizeBytes = 450_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        val wa300Muted = (VideoBitratePlanner.plan(
            request = request(
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = whatsApp16Mb,
                muteAudio = true,
            ),
            probe = probe300s,
            originalSizeBytes = 450_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        assertEquals(640, wa300WithAudio.targetDisplayWidth)
        assertEquals(360, wa300WithAudio.targetDisplayHeight)
        assertEquals(96_000L, wa300WithAudio.audioBitrateBps)
        assertEquals(0L, wa300Muted.audioBitrateBps)
        assertEquals(wa300WithAudio.videoBitrateBps + 96_000L, wa300Muted.videoBitrateBps)
    }

    @Test
    fun targetSize_handlesInvalidInputAlreadyUnderTargetImpossibleFloorAndPass2Replan() {
        val probe = VideoSourceProbe(
            durationMs = 60_000L,
            rawWidth = 1920,
            rawHeight = 1080,
            rotationDegrees = 0,
            sourceFps = 30.0,
            sourceVideoBitrateBps = 8_000_000L,
            hasAudio = true,
        )

        // Missing targetSizeBytes -> CORRUPTED_INPUT
        val invalid = VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.TARGET_SIZE, targetSizeBytes = null),
            probe = probe,
            originalSizeBytes = 20_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        )
        assertTrue(invalid is VideoPlanOutcome.Failed)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, (invalid as VideoPlanOutcome.Failed).errorCode)

        // Already <= targetSizeBytes without privacy strip or mute -> SkipNoGain
        val alreadyUnder = VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.TARGET_SIZE, targetSizeBytes = 25_000_000L),
            probe = probe,
            originalSizeBytes = 20_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        )
        assertTrue(alreadyUnder is VideoPlanOutcome.SkipNoGain)

        // Already <= targetSizeBytes WITH stripPrivacyMetadata=true -> still encodes to strip tags!
        val underButPrivacy = VideoBitratePlanner.plan(
            request = request(
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = 25_000_000L,
                stripPrivacyMetadata = true,
            ),
            probe = probe,
            originalSizeBytes = 20_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        )
        assertTrue(underButPrivacy is VideoPlanOutcome.Ready)

        // Impossible target (100 KB for 300s video -> < 64 kbps floor) -> OUTPUT_VALIDATION_FAILED
        val impossible = VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.TARGET_SIZE, targetSizeBytes = 100L * 1024L),
            probe = probe.copy(durationMs = 300_000L),
            originalSizeBytes = 50_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        )
        assertTrue(impossible is VideoPlanOutcome.Failed)
        assertEquals(
            CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
            (impossible as VideoPlanOutcome.Failed).errorCode,
        )

        // Pass 2 overshoot replan scales bitrate down and steps resolution down if needed
        val pass1 = (VideoBitratePlanner.plan(
            request = request(preset = CompressionPreset.TARGET_SIZE, targetSizeBytes = 10_000_000L),
            probe = probe,
            originalSizeBytes = 50_000_000L,
            videoMimeType = MimeTypes.VIDEO_H265,
        ) as VideoPlanOutcome.Ready).plan

        val pass2 = (VideoBitratePlanner.replanTargetSizePass2(
            pass1Plan = pass1,
            probe = probe,
            targetSizeBytes = 10_000_000L,
            pass1Bytes = 12_000_000L,
            maxDimensionPx = null,
        ) as VideoPlanOutcome.Ready).plan

        assertTrue(pass2.videoBitrateBps < pass1.videoBitrateBps)
        assertTrue(pass2.targetDisplayWidth <= pass1.targetDisplayWidth)
    }

    private fun request(
        preset: CompressionPreset,
        targetSizeBytes: Long? = null,
        muteAudio: Boolean = false,
        stripPrivacyMetadata: Boolean = false,
    ): CompressionRequest {
        return CompressionRequest(
            taskId = "plan_test",
            inputPath = "/tmp/sample.mp4",
            mediaType = MediaType.VIDEO,
            preset = preset,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            stripPrivacyMetadata = stripPrivacyMetadata,
            targetSizeBytes = targetSizeBytes,
            maxDimensionPx = null,
            muteAudio = muteAudio,
        )
    }
}
