package com.tbapp.aeroshrink.engine.video

import android.media.MediaCodecInfo
import android.os.Build
import androidx.media3.common.Metadata
import androidx.media3.common.MimeTypes
import androidx.media3.container.Mp4LocationData
import androidx.media3.container.Mp4TimestampData
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class HardwareVideoCompressorTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun videoConcurrencyGate_rejectsSecondAcquireWithBusySemantics() {
        val thermal = nominalThermal()
        val gate = VideoConcurrencyGate(thermal)
        assertTrue(gate.tryAcquire("task_a"))
        assertFalse(gate.tryAcquire("task_b"))
        assertEquals("task_a", gate.activeTaskId())

        val busy = gate.executeOrReject(
            taskId = "task_b",
            originalSizeBytes = 1_000L,
            elapsedMsProvider = { 0L },
        ) {
            error("must not run")
        }
        assertEquals(CompressionStatus.FAILED, busy.status)
        assertEquals(CompressionErrorCode.HARDWARE_ENCODER_BUSY, busy.errorCode)

        assertTrue(gate.release("task_a"))
        assertNull(gate.activeTaskId())
        assertTrue(gate.tryAcquire("task_b"))
        gate.release("task_b")
    }

    @Test
    fun videoConcurrencyGate_thermalSevereReturnsThermalPausedWithoutRunningBlock() {
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_SEVERE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
        val gate = VideoConcurrencyGate(thermal)
        var ran = false
        val paused = gate.executeOrReject(
            taskId = "thermal_vid",
            originalSizeBytes = 2_000L,
            elapsedMsProvider = { 12L },
        ) {
            ran = true
            error("unreachable")
        }
        assertFalse(ran)
        assertEquals(CompressionStatus.THERMAL_PAUSED, paused.status)
        assertEquals(CompressionErrorCode.THERMAL_THROTTLED, paused.errorCode)
        assertNull(gate.activeTaskId())
    }

    @Test
    fun smartSkipMuteBypass_helpersPreserveMuteSavingsAndSkipNegligibleGain() {
        // Pure helper: mute intentional size reduction should NOT smart-skip when compressed <= original.
        assertTrue(shouldBypassSmartSkipForMute(muteAudio = true, sourceHasAudio = true, compressed = 900L, original = 1000L))
        assertFalse(shouldBypassSmartSkipForMute(muteAudio = false, sourceHasAudio = true, compressed = 900L, original = 1000L))
        assertFalse(shouldBypassSmartSkipForMute(muteAudio = true, sourceHasAudio = false, compressed = 900L, original = 1000L))
        assertFalse(shouldBypassSmartSkipForMute(muteAudio = true, sourceHasAudio = true, compressed = 1100L, original = 1000L))

        assertTrue(PerceptualImageCompressor.shouldSmartSkip(1000L, 950L))
        assertFalse(PerceptualImageCompressor.shouldSmartSkip(1000L, 800L))

        runBlocking {
            val originalSize = 10_000L
            val input = tempFolder.newFile("mute_source.mp4").apply { writeBytes(ByteArray(originalSize.toInt())) }

            // Mute + hasAudio + compressed slightly smaller than original -> SUCCESS (bypass Smart Skip)
            val muteBackend = ScriptedTranscodeBackend { spec, _, _ ->
                spec.outputFile.writeBytes(ByteArray(9_500))
                BackendTranscodeOutcome.Completed
            }
            val muteResult = buildCompressor(
                backend = muteBackend,
                probe = defaultProbe(hasAudio = true),
                outputBytes = 9_500L,
                durationMs = 5_000L,
            ).compress(
                request = videoRequest(
                    taskId = "mute_bypass",
                    inputPath = input.absolutePath,
                    muteAudio = true,
                    preset = CompressionPreset.SMART_BALANCE,
                ),
                originalSizeBytes = originalSize,
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, muteResult.status)
            assertEquals(9_500L, muteResult.compressedSizeBytes)
            assertNotNull(muteResult.outputTempPath)

            // Same sizes without mute -> SKIPPED_NO_GAIN
            val skipBackend = ScriptedTranscodeBackend { spec, _, _ ->
                spec.outputFile.writeBytes(ByteArray(9_500))
                BackendTranscodeOutcome.Completed
            }
            val skipResult = buildCompressor(
                backend = skipBackend,
                probe = defaultProbe(hasAudio = true),
                outputBytes = 9_500L,
                durationMs = 5_000L,
            ).compress(
                request = videoRequest(
                    taskId = "smart_skip",
                    inputPath = input.absolutePath,
                    muteAudio = false,
                    preset = CompressionPreset.SMART_BALANCE,
                ),
                originalSizeBytes = originalSize,
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SKIPPED_NO_GAIN, skipResult.status)
            assertNull(skipResult.outputTempPath)
        }
    }

    @Test
    fun pass2Replan_deletesPass1DraftAndRetriesOnceUnderTarget() = runBlocking {
        val originalSize = 50_000_000L
        val targetBytes = 10_000_000L
        val input = tempFolder.newFile("pass2_source.mp4").apply { writeBytes(ByteArray(4096)) }
        val passCounter = AtomicInteger(0)
        val deletedPass1 = AtomicBoolean(false)
        val pass1FileRef = AtomicReference<File?>(null)

        val backend = ScriptedTranscodeBackend { spec, onProgress, _ ->
            val pass = passCounter.incrementAndGet()
            if (pass == 1) {
                pass1FileRef.set(spec.outputFile)
                onProgress(1.0)
                spec.outputFile.writeBytes(ByteArray(12_000_000))
            } else {
                // Pass 2 must start only after Pass 1 draft is deleted by compressor.
                deletedPass1.set(pass1FileRef.get()?.exists() != true)
                onProgress(1.0)
                spec.outputFile.writeBytes(ByteArray(8_000_000))
            }
            BackendTranscodeOutcome.Completed
        }

        val result = buildCompressor(
            backend = backend,
            probe = defaultProbe(durationMs = 60_000L, width = 1920, height = 1080, fps = 30.0),
            outputBytesProvider = { file -> file.length() },
            durationMs = 60_000L,
        ).compress(
            request = videoRequest(
                taskId = "pass2",
                inputPath = input.absolutePath,
                preset = CompressionPreset.TARGET_SIZE,
                targetSizeBytes = targetBytes,
            ),
            originalSizeBytes = originalSize,
            isCancelled = { false },
            onProgress = {},
        )

        assertEquals(2, passCounter.get())
        assertTrue("Pass1 draft must be deleted before Pass2 encode", deletedPass1.get())
        assertEquals(CompressionStatus.SUCCESS, result.status)
        assertTrue(result.compressedSizeBytes <= targetBytes)
        assertNotNull(result.outputTempPath)
    }

    @Test
    fun corruptedInput_returnsFailedCorruptedAndCleansScratch() = runBlocking {
        val input = tempFolder.newFile("corrupt.mp4").apply { writeBytes(ByteArray(2048)) }
        val guard = StorageGuard(
            workParentDir = tempFolder.newFolder("work_corrupt"),
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val compressor = HardwareVideoCompressor(
            storageGuard = guard,
            thermalMonitor = nominalThermal(),
            transcodeBackend = ScriptedTranscodeBackend { _, _, _ ->
                error("backend must not run for null probe")
            },
            codecDetector = hardwareAvcDetector(),
            probeProvider = VideoProbeProvider { _, _ -> null },
            outputValidator = VideoOutputValidator { null },
        )

        val result = compressor.compress(
            request = videoRequest(taskId = "corrupt", inputPath = input.absolutePath),
            originalSizeBytes = input.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, result.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, result.errorCode)
        assertFalse(File(guard.workDirectory, "corrupt").exists())
        compressor.dispose()
    }

    @Test
    fun durationValidationHelper_rejectsDriftBeyond500MsAndMuteAudioLeak() {
        assertNull(
            validateEncodedOutputHelper(
                inspection = OutputVideoInspection(
                    hasVideo = true,
                    hasAudio = false,
                    width = 1280,
                    height = 720,
                    durationMs = 5_000L,
                ),
                originalDurationMs = 5_200L,
                muteAudioRequested = true,
                outputExists = true,
                outputLength = 1000L,
            ),
        )
        val drift = validateEncodedOutputHelper(
            inspection = OutputVideoInspection(
                hasVideo = true,
                hasAudio = false,
                width = 1280,
                height = 720,
                durationMs = 6_000L,
            ),
            originalDurationMs = 5_000L,
            muteAudioRequested = true,
            outputExists = true,
            outputLength = 1000L,
        )
        assertNotNull(drift)
        assertTrue(drift!!.contains("drifted"))

        val muteLeak = validateEncodedOutputHelper(
            inspection = OutputVideoInspection(
                hasVideo = true,
                hasAudio = true,
                width = 1280,
                height = 720,
                durationMs = 5_000L,
            ),
            originalDurationMs = 5_000L,
            muteAudioRequested = true,
            outputExists = true,
            outputLength = 1000L,
        )
        assertNotNull(muteLeak)
        assertTrue(muteLeak!!.contains("muteAudio"))
    }

    @Test
    fun durationValidation_endToEndFailsWhenValidatorReportsDrift() = runBlocking {
        val originalSize = 20_000L
        val input = tempFolder.newFile("drift_source.mp4").apply { writeBytes(ByteArray(originalSize.toInt())) }
        val backend = ScriptedTranscodeBackend { spec, _, _ ->
            spec.outputFile.writeBytes(ByteArray(5_000))
            BackendTranscodeOutcome.Completed
        }
        val result = buildCompressor(
            backend = backend,
            probe = defaultProbe(durationMs = 5_000L),
            outputBytes = 5_000L,
            durationMs = 6_000L, // > ±0.5s
        ).compress(
            request = videoRequest(taskId = "drift", inputPath = input.absolutePath),
            originalSizeBytes = originalSize,
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, result.status)
        assertEquals(CompressionErrorCode.OUTPUT_VALIDATION_FAILED, result.errorCode)
        assertTrue(result.errorMessage!!.contains("drifted"))
    }

    @Test
    fun videoMetadataHelper_parsesIso6709AndStripsPrivacyTimestamps() {
        val loc = VideoMetadataHelper.parseIso6709Location("+10.7626+106.6602/")
        assertNotNull(loc)
        assertEquals(10.7626f, loc!!.latitude, 0.0001f)
        assertEquals(106.6602f, loc.longitude, 0.0001f)

        val dms = VideoMetadataHelper.parseIso6709Location("+3746.29-12225.13/")
        assertNotNull(dms)

        assertNull(VideoMetadataHelper.parseIso6709Location("not-a-location"))
        assertNull(VideoMetadataHelper.parseIso6709Location(null))

        val mp4Seconds = VideoMetadataHelper.parseCreationDateToMp4Seconds("2026-05-10T14:30:22Z")
        assertNotNull(mp4Seconds)
        assertTrue(mp4Seconds!! > 0L)

        val entries = linkedSetOf<Metadata.Entry>(
            Mp4LocationData(10.7626f, 106.6602f),
            Mp4TimestampData(mp4Seconds, mp4Seconds),
        )
        VideoMetadataHelper.applyMetadataPolicy(
            metadataEntries = entries,
            stripPrivacyMetadata = true,
            sourceLocation = loc,
            sourceMp4TimestampSeconds = mp4Seconds,
        )
        assertTrue(entries.none { it is Mp4LocationData })
        val stamped = entries.filterIsInstance<Mp4TimestampData>()
        assertEquals(1, stamped.size)
        assertEquals(0L, stamped[0].creationTimestampSeconds)
        assertEquals(0L, stamped[0].modificationTimestampSeconds)

        assertTrue(VideoMetadataHelper.isPrivacyMdtaKey("com.android.manufacturer"))
        assertTrue(VideoMetadataHelper.isPrivacyMdtaKey("location.ISO6709"))
        assertFalse(VideoMetadataHelper.isPrivacyMdtaKey("com.android.capture.fps"))
    }

    @Test
    fun cancelHook_invokesRegisteredBackendCancelAndDisposeReleasesBackend() = runBlocking {
        val originalSize = 8_000L
        val input = tempFolder.newFile("cancel_source.mp4").apply { writeBytes(ByteArray(originalSize.toInt())) }
        val cancelInvoked = AtomicBoolean(false)
        val disposed = AtomicBoolean(false)
        val started = CountDownLatch(1)
        val releaseEncode = CountDownLatch(1)

        val backend = object : VideoTranscodeBackend {
            override suspend fun transcode(
                spec: VideoTranscodeJobSpec,
                onProgress: (Double) -> Unit,
                registerCancelHook: (() -> Unit) -> Unit,
            ): BackendTranscodeOutcome {
                registerCancelHook {
                    cancelInvoked.set(true)
                    releaseEncode.countDown()
                }
                started.countDown()
                assertTrue(releaseEncode.await(3, TimeUnit.SECONDS))
                return BackendTranscodeOutcome.Cancelled
            }

            override fun dispose() {
                disposed.set(true)
            }
        }

        val compressor = buildCompressor(
            backend = backend,
            probe = defaultProbe(),
            outputBytes = 100L,
            durationMs = 5_000L,
        )

        val job = Thread {
            runBlocking {
                compressor.compress(
                    request = videoRequest(taskId = "cancel_me", inputPath = input.absolutePath),
                    originalSizeBytes = originalSize,
                    isCancelled = { cancelInvoked.get() },
                    onProgress = {},
                )
            }
        }
        job.start()
        assertTrue(started.await(3, TimeUnit.SECONDS))
        compressor.cancel("cancel_me")
        job.join(5_000L)
        assertTrue(cancelInvoked.get())

        compressor.dispose()
        assertTrue(disposed.get())
    }

    @Test
    fun explicitHevcUnsupported_failsBeforeBackendWhenNoHardwareHevc() = runBlocking {
        val input = tempFolder.newFile("hevc_missing.mp4").apply { writeBytes(ByteArray(4096)) }
        val backendCalls = AtomicInteger(0)
        val compressor = HardwareVideoCompressor(
            storageGuard = StorageGuard(
                workParentDir = tempFolder.newFolder("work_hevc"),
                diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
                minimumFloorBytes = 0L,
            ),
            thermalMonitor = nominalThermal(),
            transcodeBackend = ScriptedTranscodeBackend { _, _, _ ->
                backendCalls.incrementAndGet()
                BackendTranscodeOutcome.Completed
            },
            codecDetector = HardwareCodecCapabilityDetector(
                FakeCodecInfoSource(
                    sdkInt = Build.VERSION_CODES.Q,
                    codecs = listOf(
                        CodecDescriptor(
                            name = "c2.qti.avc.encoder",
                            isEncoder = true,
                            isHardwareAccelerated = true,
                            isSoftwareOnly = false,
                            mimeCapabilities = listOf(
                                CodecMimeCapability(
                                    mimeType = MimeTypes.VIDEO_H264,
                                    sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                                ),
                            ),
                        ),
                    ),
                ),
            ),
            probeProvider = VideoProbeProvider { _, _ -> defaultProbe() },
            outputValidator = VideoOutputValidator {
                OutputVideoInspection(true, false, 1920, 1080, 5_000L)
            },
        )

        val result = compressor.compress(
            request = videoRequest(
                taskId = "hevc_explicit",
                inputPath = input.absolutePath,
                outputFormat = OutputFormat.HEVC,
            ),
            originalSizeBytes = input.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, result.status)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, result.errorCode)
        assertEquals(0, backendCalls.get())
        compressor.dispose()
    }

    /**
     * Mirrors the production mute Smart Skip bypass predicate in [HardwareVideoCompressor.compress]
     * so unit tests can assert the helper independently of Media3.
     */
    private fun shouldBypassSmartSkipForMute(
        muteAudio: Boolean,
        sourceHasAudio: Boolean,
        compressed: Long,
        original: Long,
    ): Boolean {
        return muteAudio && sourceHasAudio && compressed <= original
    }

    /**
     * Mirrors [HardwareVideoCompressor] private duration/container validation for pure JVM coverage.
     */
    @Test
    fun durationPolicy_keepsExtractorWhenRetrieverThrows_andRejects600msTrackDrift() {
        val retrieverThrew = VideoOutputDurationPolicy.Reading(
            extractorHasVideo = true,
            extractorWidth = 1280,
            extractorHeight = 720,
            extractorDurationMs = 120_000L,
            extractorHasAudio = true,
            retrieverFailed = true,
        )
        assertNull(
            VideoOutputDurationPolicy.validationError(
                outputExists = true,
                outputLength = 1_100_000_000L,
                reading = retrieverThrew,
                sourceTrackDurationMs = 120_200L,
                muteAudioRequested = false,
            ),
        )
        val drifted = retrieverThrew.copy(
            extractorDurationMs = 6_000L,
            retrieverFailed = false,
            retrieverHasVideo = true,
            retrieverWidth = 1280,
            retrieverHeight = 720,
            retrieverDurationMs = 8_000L,
        )
        val drift = VideoOutputDurationPolicy.validationError(
            outputExists = true,
            outputLength = 2_000L,
            reading = drifted,
            sourceTrackDurationMs = 5_400L,
            muteAudioRequested = false,
        )
        assertNotNull(drift)
        assertTrue(drift!!.contains("600"))
    }

    private fun validateEncodedOutputHelper(
        inspection: OutputVideoInspection?,
        originalDurationMs: Long,
        muteAudioRequested: Boolean,
        outputExists: Boolean,
        outputLength: Long,
    ): String? {
        val reading = inspection?.let {
            VideoOutputDurationPolicy.Reading(
                extractorHasVideo = it.hasVideo,
                extractorWidth = it.width,
                extractorHeight = it.height,
                extractorDurationMs = it.durationMs,
                extractorHasAudio = it.hasAudio,
            )
        }
        return VideoOutputDurationPolicy.validationError(
            outputExists = outputExists,
            outputLength = outputLength,
            reading = reading,
            sourceTrackDurationMs = originalDurationMs,
            muteAudioRequested = muteAudioRequested,
        )
    }

    private fun buildCompressor(
        backend: VideoTranscodeBackend,
        probe: VideoSourceProbe,
        outputBytes: Long = 1_000L,
        outputBytesProvider: ((File) -> Long)? = null,
        durationMs: Long = probe.durationMs,
        hasAudioOut: Boolean = false,
    ): HardwareVideoCompressor {
        val work = tempFolder.newFolder("work_${System.nanoTime()}")
        return HardwareVideoCompressor(
            storageGuard = StorageGuard(
                workParentDir = work,
                diskSpaceProvider = DiskSpaceProvider { 500_000_000L },
            ),
            thermalMonitor = nominalThermal(),
            transcodeBackend = backend,
            codecDetector = hardwareHevcAndAvcDetector(),
            probeProvider = VideoProbeProvider { _, _ -> probe },
            outputValidator = VideoOutputValidator { file ->
                val size = outputBytesProvider?.invoke(file) ?: outputBytes
                if (!file.exists() || size <= 0L) {
                    null
                } else {
                    OutputVideoInspection(
                        hasVideo = true,
                        hasAudio = hasAudioOut,
                        width = probe.displayWidth.coerceAtLeast(2),
                        height = probe.displayHeight.coerceAtLeast(2),
                        durationMs = durationMs,
                    )
                }
            },
            clockMillis = { System.nanoTime() / 1_000_000L },
        )
    }

    private fun defaultProbe(
        durationMs: Long = 5_000L,
        width: Int = 1920,
        height: Int = 1080,
        fps: Double = 30.0,
        hasAudio: Boolean = true,
    ): VideoSourceProbe {
        return VideoSourceProbe(
            durationMs = durationMs,
            rawWidth = width,
            rawHeight = height,
            rotationDegrees = 0,
            sourceFps = fps,
            sourceVideoBitrateBps = 8_000_000L,
            hasAudio = hasAudio,
            creationDateString = "2026-05-10T14:30:22Z",
            locationIso6709 = "+10.7626+106.6602/",
        )
    }

    private fun videoRequest(
        taskId: String,
        inputPath: String,
        preset: CompressionPreset = CompressionPreset.SMART_BALANCE,
        outputFormat: OutputFormat = OutputFormat.AUTO_OPTIMAL,
        muteAudio: Boolean = false,
        targetSizeBytes: Long? = null,
        stripPrivacyMetadata: Boolean = false,
    ): CompressionRequest {
        return CompressionRequest(
            taskId = taskId,
            inputPath = inputPath,
            mediaType = MediaType.VIDEO,
            preset = preset,
            outputFormat = outputFormat,
            stripPrivacyMetadata = stripPrivacyMetadata,
            targetSizeBytes = targetSizeBytes,
            maxDimensionPx = null,
            muteAudio = muteAudio,
        )
    }

    private fun nominalThermal(): ThermalMonitor {
        return ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
    }

    private fun hardwareAvcDetector(): HardwareCodecCapabilityDetector {
        return HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.Q,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.qti.avc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(
                            CodecMimeCapability(
                                mimeType = MimeTypes.VIDEO_H264,
                                sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                            ),
                        ),
                    ),
                ),
            ),
        )
    }

    private fun hardwareHevcAndAvcDetector(): HardwareCodecCapabilityDetector {
        return HardwareCodecCapabilityDetector(
            FakeCodecInfoSource(
                sdkInt = Build.VERSION_CODES.Q,
                codecs = listOf(
                    CodecDescriptor(
                        name = "c2.qti.hevc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(
                            CodecMimeCapability(
                                mimeType = MimeTypes.VIDEO_H265,
                                profileLevels = listOf(
                                    MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10,
                                ),
                                sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                            ),
                        ),
                    ),
                    CodecDescriptor(
                        name = "c2.qti.avc.encoder",
                        isEncoder = true,
                        isHardwareAccelerated = true,
                        isSoftwareOnly = false,
                        mimeCapabilities = listOf(
                            CodecMimeCapability(
                                mimeType = MimeTypes.VIDEO_H264,
                                sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                            ),
                        ),
                    ),
                ),
            ),
        )
    }

    private class FakeCodecInfoSource(
        override val sdkInt: Int,
        private val codecs: List<CodecDescriptor>,
    ) : CodecInfoSource {
        override fun listCodecs(): List<CodecDescriptor> = codecs
    }

    private class ScriptedTranscodeBackend(
        private val block: suspend (
            spec: VideoTranscodeJobSpec,
            onProgress: (Double) -> Unit,
            registerCancelHook: (() -> Unit) -> Unit,
        ) -> BackendTranscodeOutcome,
    ) : VideoTranscodeBackend {
        var disposed = false
            private set

        override suspend fun transcode(
            spec: VideoTranscodeJobSpec,
            onProgress: (Double) -> Unit,
            registerCancelHook: (() -> Unit) -> Unit,
        ): BackendTranscodeOutcome = block(spec, onProgress, registerCancelHook)

        override fun dispose() {
            disposed = true
        }
    }
}
