package com.tbapp.aeroshrink.engine.video

import android.media.MediaCodecInfo
import android.os.Build
import androidx.media3.common.MimeTypes
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.OutputFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HardwareCodecCapabilityDetectorTest {

    @Test
    fun isKnownSoftwareCodecName_filtersGoogleAndroidAndFfmpegSoftwareEncoders() {
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("c2.android.hevc.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("OMX.google.h264.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("OMX.google.hevc.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("c2.android.avc.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("OMX.ffmpeg.h264.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("c2.vendor.sw.hevc.encoder"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("vendor.sw"))
        assertTrue(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName(""))
        assertFalse(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("c2.qti.hevc.encoder"))
        assertFalse(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("OMX.qcom.video.encoder.hevc"))
        assertFalse(HardwareCodecCapabilityDetector.isKnownSoftwareCodecName("c2.exynos.avc.encoder"))
    }

    @Test
    fun isStrictHardwareEncoder_rejectsSoftwareOnlyAndSoftwareNamedEncodersAcrossSdk() {
        val softwareNamed = CodecDescriptor(
            name = "c2.android.hevc.encoder",
            isEncoder = true,
            isHardwareAccelerated = true,
            isSoftwareOnly = false,
            mimeCapabilities = listOf(hevcCap()),
        )
        assertFalse(
            HardwareCodecCapabilityDetector.isStrictHardwareEncoder(softwareNamed, Build.VERSION_CODES.Q),
        )

        val softwareOnlyFlag = CodecDescriptor(
            name = "c2.qti.hevc.encoder",
            isEncoder = true,
            isHardwareAccelerated = false,
            isSoftwareOnly = true,
            mimeCapabilities = listOf(hevcCap()),
        )
        assertFalse(
            HardwareCodecCapabilityDetector.isStrictHardwareEncoder(softwareOnlyFlag, Build.VERSION_CODES.Q),
        )

        val preQSoftwareOnly = CodecDescriptor(
            name = "OMX.qcom.video.encoder.hevc",
            isEncoder = true,
            isHardwareAccelerated = null,
            isSoftwareOnly = true,
            mimeCapabilities = listOf(hevcCap()),
        )
        assertFalse(
            HardwareCodecCapabilityDetector.isStrictHardwareEncoder(preQSoftwareOnly, Build.VERSION_CODES.P),
        )

        val hwQ = CodecDescriptor(
            name = "c2.qti.hevc.encoder",
            isEncoder = true,
            isHardwareAccelerated = true,
            isSoftwareOnly = false,
            mimeCapabilities = listOf(hevcCap()),
        )
        assertTrue(HardwareCodecCapabilityDetector.isStrictHardwareEncoder(hwQ, Build.VERSION_CODES.Q))

        val preQHw = CodecDescriptor(
            name = "OMX.qcom.video.encoder.hevc",
            isEncoder = true,
            isHardwareAccelerated = null,
            isSoftwareOnly = null,
            mimeCapabilities = listOf(hevcCap()),
        )
        assertTrue(HardwareCodecCapabilityDetector.isStrictHardwareEncoder(preQHw, Build.VERSION_CODES.P))
    }

    @Test
    fun findHardwareEncoders_filtersSoftwareHevcEvenWhenListedFirst() {
        val source = FakeCodecInfoSource(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            codecs = listOf(
                CodecDescriptor(
                    name = "c2.android.hevc.encoder",
                    isEncoder = true,
                    isHardwareAccelerated = false,
                    isSoftwareOnly = true,
                    mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                ),
                CodecDescriptor(
                    name = "OMX.google.hevc.encoder",
                    isEncoder = true,
                    isHardwareAccelerated = false,
                    isSoftwareOnly = true,
                    mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                ),
                CodecDescriptor(
                    name = "c2.qti.hevc.encoder",
                    isEncoder = true,
                    isHardwareAccelerated = true,
                    isSoftwareOnly = false,
                    mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                ),
            ),
        )
        val detector = HardwareCodecCapabilityDetector(source)
        val matches = detector.findHardwareEncoders(MimeTypes.VIDEO_H265)
        assertEquals(1, matches.size)
        assertEquals("c2.qti.hevc.encoder", matches[0].first.name)
    }

    @Test
    fun selectCodec_explicitHevcUnsupportedWhenOnlySoftwareOrAvcHardwareExists() {
        val detector = HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.android.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = false,
                        isSoftwareOnly = true,
                        mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                    ),
                    CodecDescriptor(
                        name = "c2.qti.avc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(avcCap(supportsAnySize = true)),
                    ),
                ),
            ),
        )

        val outcome = detector.selectCodec(
            preset = CompressionPreset.SMART_BALANCE,
            outputFormat = OutputFormat.HEVC,
            targetWidth = 1920,
            targetHeight = 1080,
        )
        assertTrue(outcome is CodecSelectionOutcome.Unsupported)
        val unsupported = outcome as CodecSelectionOutcome.Unsupported
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, unsupported.errorCode)
        assertTrue(unsupported.reason.contains("HEVC", ignoreCase = true))
    }

    @Test
    fun selectCodec_autoOptimalFallsBackToHardwareAvcWhenHevcMissing() {
        val detector = HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.android.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = false,
                        isSoftwareOnly = true,
                        mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                    ),
                    CodecDescriptor(
                        name = "c2.qti.avc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(avcCap(supportsAnySize = true, widthAlign = 16, heightAlign = 16)),
                    ),
                ),
            ),
        )

        val outcome = detector.selectCodec(
            preset = CompressionPreset.SMART_BALANCE,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            targetWidth = 1920,
            targetHeight = 1080,
        )
        assertTrue(outcome is CodecSelectionOutcome.Supported)
        val codec = (outcome as CodecSelectionOutcome.Supported).codec
        assertEquals(MimeTypes.VIDEO_H264, codec.mimeType)
        assertEquals("c2.qti.avc.encoder", codec.encoderName)
        assertTrue(codec.usedAutoFallbackToAvc)
        assertEquals(16, codec.widthAlignment)
        assertEquals(16, codec.heightAlignment)
    }

    @Test
    fun selectCodec_prefersHardwareHevcForAutoOptimalWhenSizeSupported() {
        val detector = HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.qti.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(hevcCap(supportsAnySize = true)),
                    ),
                    CodecDescriptor(
                        name = "c2.qti.avc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(avcCap(supportsAnySize = true)),
                    ),
                ),
            ),
        )
        val outcome = detector.selectCodec(
            preset = CompressionPreset.MAX_CLARITY,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            targetWidth = 3840,
            targetHeight = 2160,
        ) as CodecSelectionOutcome.Supported
        assertEquals(MimeTypes.VIDEO_H265, outcome.codec.mimeType)
        assertFalse(outcome.codec.usedAutoFallbackToAvc)
    }

    @Test
    fun sizeAlignment_normalizeEvenAndRejectUnsupportedTargetSize() {
        assertEquals(2, CodecMimeCapability.normalizeEvenAlignment(1))
        assertEquals(2, CodecMimeCapability.normalizeEvenAlignment(2))
        assertEquals(16, CodecMimeCapability.normalizeEvenAlignment(16))
        assertEquals(6, CodecMimeCapability.normalizeEvenAlignment(3))

        val detector = HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.Q,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.qti.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(
                            hevcCap(
                                supportsAnySize = false,
                                supportedSizes = setOf(1920 to 1080, 1280 to 720),
                                widthAlign = 16,
                                heightAlign = 8,
                            ),
                        ),
                    ),
                ),
            ),
        )

        val supported = detector.selectCodecForMimeType(
            mimeType = MimeTypes.VIDEO_H265,
            targetWidth = 1920,
            targetHeight = 1080,
        ) as CodecSelectionOutcome.Supported
        assertEquals(16, supported.codec.widthAlignment)
        assertEquals(8, supported.codec.heightAlignment)

        val unsupported = detector.selectCodecForMimeType(
            mimeType = MimeTypes.VIDEO_H265,
            targetWidth = 1918,
            targetHeight = 1078,
        )
        assertTrue(unsupported is CodecSelectionOutcome.Unsupported)
        assertEquals(
            CompressionErrorCode.UNSUPPORTED_CODEC,
            (unsupported as CodecSelectionOutcome.Unsupported).errorCode,
        )
    }

    @Test
    fun hdr10Capability_hooksExposeMain10AndHdrProfilesOnlyForHevc() {
        val hevcHdr = CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H265,
            profileLevels = listOf(
                MediaCodecInfo.CodecProfileLevel.HEVCProfileMain,
                MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10,
            ),
        )
        assertTrue(hevcHdr.supportsHevc10BitHdr())

        val hevcMain10 = CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H265,
            profileLevels = listOf(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10),
        )
        assertTrue(hevcMain10.supportsHevc10BitHdr())

        val hevcMainOnly = CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H265,
            profileLevels = listOf(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain),
        )
        assertFalse(hevcMainOnly.supportsHevc10BitHdr())

        val avc = CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H264,
            profileLevels = listOf(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10),
        )
        assertFalse(avc.supportsHevc10BitHdr())

        val detector = HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.Q,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.qti.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(
                            hevcCap(
                                supportsAnySize = true,
                                profileLevels = listOf(
                                    MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10Plus,
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        )
        val selected = detector.selectCodec(
            preset = CompressionPreset.MAX_CLARITY,
            outputFormat = OutputFormat.HEVC,
            targetWidth = 1920,
            targetHeight = 1080,
        ) as CodecSelectionOutcome.Supported
        assertTrue(selected.codec.supportsHdr10Bit)
    }

    @Test
    fun validatePresetAndFormat_rejectsImageFormatsAndExtractStillOnly() {
        val detector = HardwareCodecCapabilityDetector(FakeCodecInfoSource(Build.VERSION_CODES.Q, emptyList()))
        val still = detector.validatePresetAndFormat(
            CompressionPreset.EXTRACT_STILL_ONLY,
            OutputFormat.AUTO_OPTIMAL,
        )
        assertTrue(still is CodecSelectionOutcome.Unsupported)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, still!!.errorCode)

        val jpeg = detector.validatePresetAndFormat(
            CompressionPreset.SMART_BALANCE,
            OutputFormat.JPEG,
        )
        assertTrue(jpeg is CodecSelectionOutcome.Unsupported)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, jpeg!!.errorCode)
    }

    private fun hevcCap(
        supportsAnySize: Boolean = true,
        supportedSizes: Set<Pair<Int, Int>> = emptySet(),
        widthAlign: Int = 2,
        heightAlign: Int = 2,
        profileLevels: List<Int> = emptyList(),
    ): CodecMimeCapability {
        return CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H265,
            widthAlignment = widthAlign,
            heightAlignment = heightAlign,
            profileLevels = profileLevels,
            sizeSupportChecker = { w, h ->
                if (supportsAnySize) w > 0 && h > 0 else supportedSizes.contains(w to h)
            },
        )
    }

    private fun avcCap(
        supportsAnySize: Boolean = true,
        supportedSizes: Set<Pair<Int, Int>> = emptySet(),
        widthAlign: Int = 2,
        heightAlign: Int = 2,
    ): CodecMimeCapability {
        return CodecMimeCapability(
            mimeType = MimeTypes.VIDEO_H264,
            widthAlignment = widthAlign,
            heightAlignment = heightAlign,
            sizeSupportChecker = { w, h ->
                if (supportsAnySize) w > 0 && h > 0 else supportedSizes.contains(w to h)
            },
        )
    }

    private class FakeCodecInfoSource(
        override val sdkInt: Int,
        private val codecs: List<CodecDescriptor>,
    ) : CodecInfoSource {
        override fun listCodecs(): List<CodecDescriptor> = codecs
    }
}
