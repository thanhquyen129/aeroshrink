package com.tbapp.aeroshrink.engine.queue

import android.content.IntentSender
import android.net.Uri
import android.os.Build
import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchItemInput
import com.tbapp.aeroshrink.bridge.BatchItemStatus
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.bridge.EnqueueBatchRequest
import com.tbapp.aeroshrink.bridge.TrashConfirmationHostRegistry
import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import com.tbapp.aeroshrink.engine.image.ImageConcurrencyLimiter
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class BatchQueueCoordinatorStressTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private lateinit var dbName: String
    private lateinit var database: BatchQueueDatabase

    @Before
    fun setUp() {
        dbName = File(tempFolder.root, "coord.db").absolutePath
        database = BatchQueueDatabase(
            context = RuntimeEnvironment.getApplication(),
            databaseName = dbName,
        )
    }

    @After
    fun tearDown() {
        database.close()
    }

    @Test
    fun midBatchDiskFull_commitsFirst5Marks6thInsufficientStoragePausesJobWithZeroTempLeaks() = runBlocking {
        val availableBytes = AtomicLong(100_000_000L)
        val storageGuard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { availableBytes.get() },
            minimumFloorBytes = 0L,
        )
        val committedCount = AtomicInteger(0)
        val inputFiles = (1..10).map { idx ->
            File(tempFolder.root, "photo_$idx.jpg").apply {
                writeBytes(ByteArray(10_000) { idx.toByte() })
            }
        }

        val thermal = nominalThermal()
        // Use 1-core thermal controller so execution is strictly sequential (item 1..5 -> drop space -> item 6 fails).
        val thermalController = BatchThermalController(
            thermalLevelProvider = { thermal.currentThermalLevel() },
            availableCores = 2,
        )
        val slotController = BatchSlotController(
            imageConcurrencyLimiter = ImageConcurrencyLimiter({ thermal.currentThermalLevel() }, maxNominalPermits = 1),
            videoConcurrencyGate = VideoConcurrencyGate(thermal),
        )
        val galleryPort = SimpleMemoryGalleryPort(
            onCommit = {
                if (committedCount.incrementAndGet() == 5) {
                    // Drop available disk space below 1.5x of 10_000 bytes immediately after item 5 commits!
                    availableBytes.set(14_000L)
                }
            },
        )
        val committer = AndroidGalleryCommitter(galleryPort, TrashConfirmationHostRegistry())

        val coordinator = BatchQueueCoordinator(
            database = database,
            storageGuard = storageGuard,
            thermalController = thermalController,
            slotController = slotController,
            mediaCompressor = FakeSuccessCompressor(storageGuard),
            galleryCommitter = committer,
            inputResolver = AndroidBatchInputSourceResolver(RuntimeEnvironment.getApplication()),
            backgroundDispatcher = Dispatchers.Default,
        )

        val request = EnqueueBatchRequest(
            jobId = "job_disk_full",
            trigger = BatchJobTrigger.MANUAL,
            preset = BatchPreset.SMART_BALANCE,
            outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
            stripPrivacyMetadata = false,
            autoCommitToGallery = true,
            items = inputFiles.mapIndexed { i, f ->
                BatchItemInput(
                    itemId = "df_${i + 1}",
                    sourceUri = f.absolutePath,
                    displayName = f.name,
                    mediaType = BatchMediaType.IMAGE,
                    originalSizeBytes = f.length(),
                    muteAudio = false,
                )
            },
        )

        coordinator.enqueueBatch(request, startImmediately = false)
        val snap = coordinator.runJobUntilIdle("job_disk_full")!!

        assertEquals(BatchJobStatus.PAUSED, snap.status)
        assertEquals(5L, snap.committedCount)
        assertEquals(1L, snap.failedCount)
        assertEquals(4L, snap.queuedCount)

        val item6 = database.getItemRecord("df_6")!!
        assertEquals(BatchItemStatus.FAILED, item6.status)
        assertEquals(BatchErrorCode.INSUFFICIENT_STORAGE, item6.errorCode)

        // Items 7..10 preserved QUEUED with attempt_count == 0
        for (idx in 7..10) {
            val rec = database.getItemRecord("df_$idx")!!
            assertEquals(BatchItemStatus.QUEUED, rec.status)
            assertEquals(0, rec.attemptCount)
        }

        // Zero temp files leaked in aeroshrink_work/
        assertEquals(0, storageGuard.workDirectory.listFiles()?.size ?: 0)
        coordinator.dispose()
    }

    @Test
    fun pauseJob_cancelsActiveThermalCooldownImmediatelyWithoutIncrementingAttemptCount() = runBlocking {
        val storageGuard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val inputFile = File(tempFolder.root, "hot.jpg").apply { writeBytes(ByteArray(5_000) { 1 }) }

        val enteredCooldown = CompletableDeferred<Unit>()
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_SEVERE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
        val thermalController = BatchThermalController(
            thermalLevelProvider = { thermal.currentThermalLevel() },
            delayProvider = DelayProvider { ms ->
                enteredCooldown.complete(Unit)
                delay(ms)
            },
        )
        val coordinator = BatchQueueCoordinator(
            database = database,
            storageGuard = storageGuard,
            thermalController = thermalController,
            slotController = BatchSlotController(
                ImageConcurrencyLimiter({ thermal.currentThermalLevel() }),
                VideoConcurrencyGate(thermal),
            ),
            mediaCompressor = FakeSuccessCompressor(storageGuard),
            galleryCommitter = AndroidGalleryCommitter(SimpleMemoryGalleryPort(), TrashConfirmationHostRegistry()),
            inputResolver = AndroidBatchInputSourceResolver(RuntimeEnvironment.getApplication()),
            backgroundDispatcher = Dispatchers.Default,
        )

        coordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId = "job_hot_cancel",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = listOf(
                    BatchItemInput("hot_1", inputFile.absolutePath, "hot.jpg", BatchMediaType.IMAGE, inputFile.length(), muteAudio = false),
                ),
            ),
            startImmediately = true,
        )

        enteredCooldown.await()
        val startPauseNs = System.nanoTime()
        coordinator.pauseJob("job_hot_cancel", "User paused during thermal cooldown.")
        val pauseDurationMs = (System.nanoTime() - startPauseNs) / 1_000_000L

        assertTrue("pauseJob must abort thermal cooldown immediately (<1000ms), took ${pauseDurationMs}ms", pauseDurationMs < 1_000L)
        val snap = coordinator.getJobSnapshot("job_hot_cancel")!!
        assertEquals(BatchJobStatus.PAUSED, snap.status)
        val item = database.getItemRecord("hot_1")!!
        assertEquals(BatchItemStatus.QUEUED, item.status)
        assertEquals(0, item.attemptCount)
        coordinator.dispose()
    }

    @Test
    fun autoCommitFalse_cleansTaskDirOnFailCancelSkipAndDeletesStagedCopyOnSuccess() = runBlocking {
        val storageGuard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val stagedFilesByItemId = mutableMapOf<String, File>()

        val stagingResolver = object : BatchInputSourceResolver {
            override fun resolveAndPreflight(
                item: BatchItemRecord,
                stripPrivacyMetadata: Boolean,
                storageGuard: StorageGuard,
            ): InputResolutionOutcome {
                val staged = storageGuard.createTempOutputFile(item.itemId, "jpg").apply {
                    writeBytes(ByteArray(4_096) { 0x55 })
                }
                stagedFilesByItemId[item.itemId] = staged
                return InputResolutionOutcome.Ready(
                    ResolvedInputSource(
                        inputFile = staged,
                        originalSizeBytes = staged.length(),
                        isStagedCopy = true,
                    ),
                )
            }
        }

        val mixedCompressor = object : BatchMediaCompressor {
            override fun compressImage(
                request: CompressionRequest,
                originalSizeBytes: Long,
                isCancelled: () -> Boolean,
                onProgress: (Double) -> Unit,
            ): CompressionResult {
                return when (request.taskId) {
                    "nc_ok" -> {
                        val out = storageGuard.createTempOutputFile(request.taskId, "jpg").apply {
                            writeBytes(ByteArray(1_500) { 0x22 })
                        }
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.SUCCESS,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = out.length(),
                            durationMs = 5L,
                            errorCode = CompressionErrorCode.NONE,
                            outputTempPath = out.absolutePath,
                            outputMimeType = "image/jpeg",
                            errorMessage = null,
                        )
                    }
                    "nc_skip" -> {
                        // Even if a leftover scratch file exists in task dir, finally MUST remove task dir.
                        storageGuard.createTempOutputFile(request.taskId, "tmp").writeBytes(ByteArray(256))
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.SKIPPED_NO_GAIN,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = 0L,
                            durationMs = 5L,
                            errorCode = CompressionErrorCode.NONE,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Less than 10% gain",
                        )
                    }
                    "nc_fail" -> {
                        storageGuard.createTempOutputFile(request.taskId, "tmp").writeBytes(ByteArray(256))
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.FAILED,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = 0L,
                            durationMs = 5L,
                            errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Corrupted input",
                        )
                    }
                    else -> {
                        storageGuard.createTempOutputFile(request.taskId, "tmp").writeBytes(ByteArray(256))
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.CANCELLED,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = 0L,
                            durationMs = 5L,
                            errorCode = CompressionErrorCode.NONE,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Cancelled",
                        )
                    }
                }
            }

            override suspend fun compressVideo(
                request: CompressionRequest,
                originalSizeBytes: Long,
                isCancelled: () -> Boolean,
                onProgress: (Double) -> Unit,
            ): CompressionResult = compressImage(request, originalSizeBytes, isCancelled, onProgress)

            override fun cancelVideo(taskId: String) = Unit
        }

        val thermal = nominalThermal()
        val coordinator = BatchQueueCoordinator(
            database = database,
            storageGuard = storageGuard,
            thermalController = BatchThermalController(
                thermalLevelProvider = { thermal.currentThermalLevel() },
                availableCores = 2,
            ),
            slotController = BatchSlotController(
                imageConcurrencyLimiter = ImageConcurrencyLimiter({ thermal.currentThermalLevel() }, maxNominalPermits = 1),
                videoConcurrencyGate = VideoConcurrencyGate(thermal),
            ),
            mediaCompressor = mixedCompressor,
            galleryCommitter = AndroidGalleryCommitter(SimpleMemoryGalleryPort(), TrashConfirmationHostRegistry()),
            inputResolver = stagingResolver,
            backgroundDispatcher = Dispatchers.Default,
        )

        // Job 1: exercises SUCCESS, SKIPPED_NO_GAIN, and FAILED with autoCommitToGallery = false.
        coordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId = "job_no_commit_mix",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = true,
                autoCommitToGallery = false,
                items = listOf(
                    BatchItemInput("nc_ok", "content://media/external/images/media/1", "ok.jpg", BatchMediaType.IMAGE, 4_096L, muteAudio = false),
                    BatchItemInput("nc_skip", "content://media/external/images/media/2", "skip.jpg", BatchMediaType.IMAGE, 4_096L, muteAudio = false),
                    BatchItemInput("nc_fail", "content://media/external/images/media/3", "fail.jpg", BatchMediaType.IMAGE, 4_096L, muteAudio = false),
                ),
            ),
            startImmediately = false,
        )
        coordinator.runJobUntilIdle("job_no_commit_mix")

        // 1. SUCCESS item kept its compressed output file, while its staged copy was deleted!
        val okRecord = database.getItemRecord("nc_ok")!!
        assertEquals(BatchItemStatus.COMMITTED, okRecord.status)
        val okOutputPath = okRecord.committedUri
        assertNotNull(okOutputPath)
        val okOutputFile = File(okOutputPath!!)
        assertTrue("Compressed output must be retained when autoCommitToGallery=false", okOutputFile.exists())
        val okStaged = stagedFilesByItemId["nc_ok"]!!
        assertFalse("Staged input copy MUST be deleted on success", okStaged.exists())
        val okDirFiles = File(storageGuard.workDirectory, "nc_ok").listFiles()?.toList().orEmpty()
        assertEquals(listOf(okOutputFile), okDirFiles)

        // 2. SKIPPED_NO_GAIN and FAILED task dirs MUST be completely deleted!
        assertFalse(
            "aeroshrink_work/nc_skip/ must be deleted on SKIPPED_NO_GAIN",
            File(storageGuard.workDirectory, "nc_skip").exists(),
        )
        assertFalse(
            "aeroshrink_work/nc_fail/ must be deleted on FAILED",
            File(storageGuard.workDirectory, "nc_fail").exists(),
        )

        // Job 2: exercises CANCELLED with autoCommitToGallery = false.
        val cancelStarted = CompletableDeferred<Unit>()
        val cancelGate = CompletableDeferred<Unit>()
        val cancellingCoordinator = BatchQueueCoordinator(
            database = database,
            storageGuard = storageGuard,
            thermalController = BatchThermalController(
                thermalLevelProvider = { thermal.currentThermalLevel() },
                availableCores = 2,
            ),
            slotController = BatchSlotController(
                imageConcurrencyLimiter = ImageConcurrencyLimiter({ thermal.currentThermalLevel() }, maxNominalPermits = 1),
                videoConcurrencyGate = VideoConcurrencyGate(thermal),
            ),
            mediaCompressor = object : BatchMediaCompressor {
                override fun compressImage(
                    request: CompressionRequest,
                    originalSizeBytes: Long,
                    isCancelled: () -> Boolean,
                    onProgress: (Double) -> Unit,
                ): CompressionResult {
                    storageGuard.createTempOutputFile(request.taskId, "tmp").writeBytes(ByteArray(256))
                    cancelStarted.complete(Unit)
                    runBlocking { cancelGate.await() }
                    return CompressionResult(
                        taskId = request.taskId,
                        status = CompressionStatus.CANCELLED,
                        originalSizeBytes = originalSizeBytes,
                        compressedSizeBytes = 0L,
                        durationMs = 5L,
                        errorCode = CompressionErrorCode.NONE,
                        outputTempPath = null,
                        outputMimeType = null,
                        errorMessage = "Cancelled",
                    )
                }

                override suspend fun compressVideo(
                    request: CompressionRequest,
                    originalSizeBytes: Long,
                    isCancelled: () -> Boolean,
                    onProgress: (Double) -> Unit,
                ): CompressionResult = compressImage(request, originalSizeBytes, isCancelled, onProgress)

                override fun cancelVideo(taskId: String) {
                    cancelGate.complete(Unit)
                }
            },
            galleryCommitter = AndroidGalleryCommitter(SimpleMemoryGalleryPort(), TrashConfirmationHostRegistry()),
            inputResolver = stagingResolver,
            backgroundDispatcher = Dispatchers.Default,
        )

        cancellingCoordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId = "job_no_commit_cancel",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = true,
                autoCommitToGallery = false,
                items = listOf(
                    BatchItemInput("nc_cancel", "content://media/external/images/media/4", "cancel.jpg", BatchMediaType.IMAGE, 4_096L, muteAudio = false),
                ),
            ),
            startImmediately = true,
        )
        cancelStarted.await()
        cancelGate.complete(Unit)
        cancellingCoordinator.cancelJob("job_no_commit_cancel")

        assertEquals(BatchItemStatus.CANCELLED, database.getItemRecord("nc_cancel")!!.status)
        assertFalse(
            "aeroshrink_work/nc_cancel/ must be deleted on CANCELLED",
            File(storageGuard.workDirectory, "nc_cancel").exists(),
        )

        coordinator.dispose()
        cancellingCoordinator.dispose()
    }

    private fun nominalThermal(): ThermalMonitor = ThermalMonitor(
        object : ThermalStatusSource {
            override val sdkInt: Int = 34
            override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
            override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
        },
    )

    private class FakeSuccessCompressor(
        private val storageGuard: StorageGuard,
    ) : BatchMediaCompressor {
        override fun compressImage(
            request: CompressionRequest,
            originalSizeBytes: Long,
            isCancelled: () -> Boolean,
            onProgress: (Double) -> Unit,
        ): CompressionResult {
            val out = storageGuard.createTempOutputFile(request.taskId, "jpg").apply {
                writeBytes(ByteArray((originalSizeBytes / 2L).coerceAtLeast(100L).toInt()) { 0x33 })
            }
            onProgress(1.0)
            return CompressionResult(
                taskId = request.taskId,
                status = CompressionStatus.SUCCESS,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = out.length(),
                durationMs = 5L,
                errorCode = CompressionErrorCode.NONE,
                outputTempPath = out.absolutePath,
                outputMimeType = "image/jpeg",
                errorMessage = null,
            )
        }

        override suspend fun compressVideo(
            request: CompressionRequest,
            originalSizeBytes: Long,
            isCancelled: () -> Boolean,
            onProgress: (Double) -> Unit,
        ): CompressionResult = compressImage(request, originalSizeBytes, isCancelled, onProgress)

        override fun cancelVideo(taskId: String) = Unit
    }

    private class SimpleMemoryGalleryPort(
        private val onCommit: () -> Unit = {},
    ) : GalleryMediaStorePort {
        override val sdkInt: Int = Build.VERSION_CODES.UPSIDE_DOWN_CAKE
        private var nextId = 100L
        private val committed = mutableSetOf<String>()

        override fun queryOriginalMetadata(sourceUri: String, mediaType: BatchMediaType): OriginalMediaMetadata? = null

        override fun insertPendingRow(
            mediaType: BatchMediaType,
            displayName: String,
            mimeType: String,
            relativePath: String,
            dateTakenMs: Long,
            dateModifiedSec: Long,
        ): Uri = Uri.parse("content://media/external/images/media/${nextId++}")

        override fun openOutputStream(uri: Uri): OutputStream = ByteArrayOutputStream()
        override fun verifyReadableSize(uri: Uri, expectedMinBytes: Long): Boolean = true
        override fun publishPendingRow(uri: Uri, dateTakenMs: Long, dateModifiedSec: Long): Boolean {
            committed.add(uri.toString())
            onCommit()
            return true
        }
        override fun deletePendingRow(uri: Uri): Boolean = true
        override fun commitLegacyFile(
            compressedTempFile: File,
            targetDirectory: File,
            displayName: String,
            mimeType: String,
            mediaType: BatchMediaType,
            dateTakenMs: Long,
            dateModifiedSec: Long,
        ): Uri = Uri.parse("content://media/external/images/media/${nextId++}")
        override fun existsInGallery(uriString: String): Boolean = uriString in committed

        override fun visibleByteCount(uriString: String): Long =
            if (uriString in committed) 1L else 0L
        override fun normalizeToMediaStoreUri(uriString: String, mediaTypeHint: BatchMediaType?): Uri? = null
        override fun createTrashIntentSender(mediaUris: List<Uri>): IntentSender = error("unused")
    }
}
