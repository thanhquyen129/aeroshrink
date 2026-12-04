package com.tbapp.aeroshrink.bridge

import android.Manifest
import android.app.Activity
import android.content.ContentResolver
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import com.tbapp.aeroshrink.engine.scanner.IndexedMediaHeader
import com.tbapp.aeroshrink.engine.scanner.IndexedMediaKind
import com.tbapp.aeroshrink.engine.scanner.MediaStoreHeaderIndexer
import com.tbapp.aeroshrink.engine.scanner.MediaThumbnailLoader
import com.tbapp.aeroshrink.engine.scanner.VideoPreviewSampleCutter
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.view.TextureRegistry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

interface LibraryPermissionHost {
    fun requestMediaPermissions(onResult: (LibraryAccessLevel) -> Unit)
}

/**
 * Pigeon HostApi for Smart Discovery / Preview. Activity permission + TextureRegistry live here;
 * MediaStore indexing stays in engine/scanner (Iron Rule 2).
 */
class MediaScannerBridge(
    private val activityRef: WeakReference<Activity>,
    private val container: AeroShrinkEngineContainer,
    private val indexer: MediaStoreHeaderIndexer,
    private val thumbnailLoader: MediaThumbnailLoader,
    private val sampleCutter: VideoPreviewSampleCutter,
    private val texturePlayer: PreviewTexturePlayer,
    private val imageCompressor: PerceptualImageCompressor,
    private val videoCompressor: HardwareVideoCompressor,
    private val videoGate: VideoConcurrencyGate,
    private val storageGuard: StorageGuard,
    private val excludedUriProvider: () -> Set<String>,
    private val onScanProgress: (Double, Long) -> Unit,
    private val onAccessLevelChanged: (LibraryAccessLevel) -> Unit,
) : MediaScannerHostApi {

    constructor(
        activity: Activity,
        container: AeroShrinkEngineContainer,
        binaryMessenger: BinaryMessenger,
        textureRegistry: TextureRegistry,
    ) : this(
        activityRef = WeakReference(activity),
        container = container,
        indexer = MediaStoreHeaderIndexer(activity.applicationContext),
        thumbnailLoader = MediaThumbnailLoader(activity.applicationContext),
        sampleCutter = VideoPreviewSampleCutter(activity.applicationContext),
        texturePlayer = PreviewTexturePlayer(textureRegistry),
        imageCompressor = container.imageCompressor,
        videoCompressor = container.videoCompressor,
        videoGate = container.videoConcurrencyGate,
        storageGuard = container.storageGuard,
        excludedUriProvider = { container.batchQueueDatabase.loadExcludedOvernightUris() },
        onScanProgress = createScanProgressCallback(binaryMessenger),
        onAccessLevelChanged = createAccessCallback(binaryMessenger),
    )

    private val disposed = AtomicBoolean(false)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val permissionCallback = AtomicReference<((LibraryAccessLevel) -> Unit)?>(null)
    private val cancelledPreviews = ConcurrentHashMap.newKeySet<String>()
    private val previewTempFiles = ConcurrentHashMap.newKeySet<File>()

    fun attachPermissionResult(grantResults: IntArray) {
        val callback = permissionCallback.getAndSet(null) ?: return
        val level = computeAccessLevel()
        callback(level)
        dispatchAccess(level)
    }

    override fun requestLibraryAccess(callback: (Result<LibraryAccessLevel>) -> Unit) {
        val activity = activityRef.get()
        if (activity == null) {
            callback(Result.success(LibraryAccessLevel.DENIED))
            return
        }
        val current = computeAccessLevel()
        if (current == LibraryAccessLevel.AUTHORIZED || current == LibraryAccessLevel.LIMITED) {
            callback(Result.success(current))
            dispatchAccess(current)
            return
        }
        permissionCallback.set { level -> callback(Result.success(level)) }
        ActivityCompat.requestPermissions(
            activity,
            mediaPermissions(),
            REQUEST_CODE_MEDIA_PERMISSION,
        )
    }

    override fun getLibraryAccessLevel(): LibraryAccessLevel = computeAccessLevel()

    override fun openLimitedLibraryPicker(callback: (Result<LibraryAccessLevel>) -> Unit) {
        val activity = activityRef.get()
        if (activity == null) {
            callback(Result.success(LibraryAccessLevel.DENIED))
            return
        }
        // Android 14+: re-request READ_MEDIA_* so the OS shows "Select more photos and videos"
        // and expands the MediaStore grant. Do NOT use ACTION_PICK_IMAGES.
        if (Build.VERSION.SDK_INT >= 34) {
            permissionCallback.set { level -> callback(Result.success(level)) }
            ActivityCompat.requestPermissions(
                activity,
                mediaPermissions(),
                REQUEST_CODE_MEDIA_PERMISSION,
            )
            return
        }
        callback(Result.success(computeAccessLevel()))
    }

    override fun scanLibraryHeaders(callback: (Result<LibraryScanSummary>) -> Unit) {
        scope.launch {
            try {
                val summary = indexer.scanHeaders(
                    excludedUris = excludedUriProvider(),
                    onProgress = { progress, count ->
                        dispatchMain {
                            onScanProgress(progress, count.toLong())
                        }
                    },
                )
                // Pure MediaStore header scan duration — not app cold-start wall clock.
                Log.i(
                    TAG,
                    "headerScanDurationMs=${summary.scanDurationMs} totalItems=${summary.totalItems}",
                )
                val level = computeAccessLevel()
                callback(
                    Result.success(
                        LibraryScanSummary(
                            totalItems = summary.totalItems.toLong(),
                            totalBytes = summary.totalBytes,
                            scanDurationMs = summary.scanDurationMs,
                            scannedAtEpochMs = summary.scannedAtEpochMs,
                            accessLevel = level,
                            limitedSelectionCount = if (level == LibraryAccessLevel.LIMITED) {
                                summary.totalItems.toLong()
                            } else {
                                null
                            },
                        ),
                    ),
                )
            } catch (t: Throwable) {
                callback(Result.failure(t))
            }
        }
    }

    override fun fetchHeaderChunk(offset: Long, limit: Long): List<ScannedMediaHeader> {
        return indexer.fetchChunk(offset.toInt().coerceAtLeast(0), limit.toInt().coerceAtLeast(0))
            .map { it.toPigeon() }
    }

    override fun enrichHeaderSizes(
        assetIds: List<String>,
        callback: (Result<List<ScannedMediaHeader>>) -> Unit,
    ) {
        scope.launch {
            try {
                callback(Result.success(indexer.enrichSizes(assetIds).map { it.toPigeon() }))
            } catch (t: Throwable) {
                callback(Result.failure(t))
            }
        }
    }

    override fun loadThumbnails(
        requests: List<ThumbnailRequest>,
        callback: (Result<List<ThumbnailResult>>) -> Unit,
    ) {
        scope.launch {
            try {
                val results = requests.take(24).map { req ->
                    val header = indexer.cache.findById(req.assetId)
                    if (header == null) {
                        ThumbnailResult(req.assetId, null, 0, 0)
                    } else {
                        val loaded = thumbnailLoader.load(
                            assetId = req.assetId,
                            sourceUri = header.sourceUri,
                            maxEdgePx = req.maxEdgePx.toInt().coerceIn(64, 512),
                        )
                        ThumbnailResult(
                            assetId = loaded.assetId,
                            jpegBytes = loaded.jpegBytes,
                            width = loaded.width.toLong(),
                            height = loaded.height.toLong(),
                        )
                    }
                }
                callback(Result.success(results))
            } catch (t: Throwable) {
                callback(Result.failure(t))
            }
        }
    }

    override fun prepareBeforeAfterPreview(
        request: PreviewRequest,
        callback: (Result<PreviewResult>) -> Unit,
    ) {
        scope.launch {
            try {
                cancelledPreviews.remove(request.assetId)
                val header = indexer.cache.findById(request.assetId)
                    ?: throw IllegalArgumentException("Unknown asset ${request.assetId}")
                val workDir = ensureWorkDir()
                val preset = mapPreset(request.preset)
                val result = when (header.kind) {
                    IndexedMediaKind.VIDEO,
                    IndexedMediaKind.MOTION_PHOTO,
                    IndexedMediaKind.LIVE_PHOTO,
                    -> prepareVideoPreview(header, request, workDir, preset)
                    else -> prepareImagePreview(header, request, workDir, preset)
                }
                callback(Result.success(result))
            } catch (t: Throwable) {
                callback(
                    Result.success(
                        PreviewResult(
                            assetId = request.assetId,
                            status = ScanPreviewStatus.FAILED,
                            beforeDisplayPath = null,
                            afterTempPath = null,
                            originalSizeBytes = 0,
                            compressedSizeBytes = 0,
                            savedRatio = 0.0,
                            errorMessage = t.message ?: t.javaClass.simpleName,
                        ),
                    ),
                )
            }
        }
    }

    override fun cancelPreview(assetId: String) {
        cancelledPreviews.add(assetId)
    }

    override fun cleanupPreviewTemps(): Long {
        var reclaimed = 0L
        val iterator = previewTempFiles.iterator()
        while (iterator.hasNext()) {
            val file = iterator.next()
            if (file.exists()) {
                reclaimed += file.length()
                file.delete()
            }
            iterator.remove()
        }
        // Also sweep preview_* under work dir
        runCatching {
            val dir = ensureWorkDir()
            dir.listFiles()?.forEach { file ->
                if (file.isFile && file.name.startsWith("preview_")) {
                    reclaimed += file.length()
                    file.delete()
                }
            }
        }
        return reclaimed
    }

    private fun ensureWorkDir(): File {
        val dir = storageGuard.workDirectory
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    override fun createPreviewTexture(): PreviewTextureHandle =
        PreviewTextureHandle(texturePlayer.create())

    override fun setPreviewTextureSource(textureId: Long, absolutePath: String) {
        texturePlayer.setSource(textureId, absolutePath)
    }

    override fun playPreviewTexture(textureId: Long) {
        texturePlayer.play(textureId)
    }

    override fun pausePreviewTexture(textureId: Long) {
        texturePlayer.pause(textureId)
    }

    override fun disposePreviewTexture(textureId: Long) {
        texturePlayer.dispose(textureId)
    }

    fun dispose() {
        if (!disposed.compareAndSet(false, true)) return
        texturePlayer.disposeAll()
        cleanupPreviewTemps()
        scope.cancel()
        permissionCallback.set(null)
    }

    private suspend fun prepareImagePreview(
        header: IndexedMediaHeader,
        request: PreviewRequest,
        workDir: File,
        preset: CompressionPreset,
    ): PreviewResult {
        if (cancelledPreviews.contains(request.assetId)) {
            return cancelledResult(request.assetId)
        }
        val staged = stageLocalCopy(header, workDir, extension = "jpg")
        previewTempFiles.add(staged)
        val taskId = "preview_${request.assetId}_${UUID.randomUUID().toString().take(8)}"
        val compressionRequest = CompressionRequest(
            taskId = taskId,
            inputPath = staged.absolutePath,
            mediaType = MediaType.IMAGE,
            preset = preset,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            stripPrivacyMetadata = false,
            targetSizeBytes = null,
            maxDimensionPx = null,
            muteAudio = false,
        )
        val outcome = imageCompressor.compress(
            request = compressionRequest,
            originalSizeBytes = staged.length(),
            isCancelled = { cancelledPreviews.contains(request.assetId) },
            onProgress = { },
        )
        if (cancelledPreviews.contains(request.assetId)) {
            outcome.outputTempPath?.let { File(it).delete() }
            return cancelledResult(request.assetId)
        }
        val after = outcome.outputTempPath?.let { File(it) }
        if (after != null) previewTempFiles.add(after)
        val original = outcome.originalSizeBytes.coerceAtLeast(staged.length())
        val compressed = outcome.compressedSizeBytes
        val status = when (outcome.status) {
            CompressionStatus.SUCCESS -> ScanPreviewStatus.SUCCESS
            CompressionStatus.SKIPPED_NO_GAIN -> ScanPreviewStatus.SKIPPED_NO_GAIN
            CompressionStatus.CANCELLED -> ScanPreviewStatus.CANCELLED
            else -> ScanPreviewStatus.FAILED
        }
        return PreviewResult(
            assetId = request.assetId,
            status = status,
            beforeDisplayPath = staged.absolutePath,
            afterTempPath = after?.absolutePath,
            originalSizeBytes = original,
            compressedSizeBytes = compressed,
            savedRatio = if (original > 0) {
                ((original - compressed).toDouble() / original.toDouble()).coerceIn(0.0, 1.0)
            } else {
                0.0
            },
            errorMessage = outcome.errorMessage,
        )
    }

    private suspend fun prepareVideoPreview(
        header: IndexedMediaHeader,
        request: PreviewRequest,
        workDir: File,
        preset: CompressionPreset,
    ): PreviewResult {
        if (!videoGate.tryAcquire(request.assetId)) {
            return PreviewResult(
                assetId = request.assetId,
                status = ScanPreviewStatus.FAILED,
                beforeDisplayPath = null,
                afterTempPath = null,
                originalSizeBytes = header.sizeBytes,
                compressedSizeBytes = 0,
                savedRatio = 0.0,
                errorMessage = "hardwareEncoderBusy",
            )
        }
        try {
            if (cancelledPreviews.contains(request.assetId)) {
                return cancelledResult(request.assetId)
            }
            val beforeFile = File(workDir, "preview_${request.assetId}_before.mp4")
            sampleCutter.cutSample(
                sourceUri = header.sourceUri,
                outputFile = beforeFile,
                durationMs = request.videoSampleDurationMs.coerceAtLeast(500L),
            )
            previewTempFiles.add(beforeFile)

            val taskId = "preview_vid_${request.assetId}_${UUID.randomUUID().toString().take(8)}"
            val compressionRequest = CompressionRequest(
                taskId = taskId,
                inputPath = beforeFile.absolutePath,
                mediaType = MediaType.VIDEO,
                preset = preset,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                targetSizeBytes = null,
                maxDimensionPx = null,
                muteAudio = false,
            )
            val outcome = videoCompressor.compress(
                request = compressionRequest,
                originalSizeBytes = beforeFile.length(),
                isCancelled = { cancelledPreviews.contains(request.assetId) },
                onProgress = { },
            )
            if (cancelledPreviews.contains(request.assetId)) {
                outcome.outputTempPath?.let { File(it).delete() }
                beforeFile.delete()
                return cancelledResult(request.assetId)
            }
            val after = outcome.outputTempPath?.let { File(it) }
            if (after != null) previewTempFiles.add(after)
            val original = beforeFile.length().coerceAtLeast(1L)
            val compressed = after?.length() ?: outcome.compressedSizeBytes
            val status = when (outcome.status) {
                CompressionStatus.SUCCESS -> ScanPreviewStatus.SUCCESS
                CompressionStatus.SKIPPED_NO_GAIN -> ScanPreviewStatus.SKIPPED_NO_GAIN
                CompressionStatus.CANCELLED -> ScanPreviewStatus.CANCELLED
                else -> ScanPreviewStatus.FAILED
            }
            return PreviewResult(
                assetId = request.assetId,
                status = status,
                beforeDisplayPath = beforeFile.absolutePath,
                afterTempPath = after?.absolutePath,
                originalSizeBytes = original,
                compressedSizeBytes = compressed,
                savedRatio = ((original - compressed).toDouble() / original.toDouble()).coerceIn(0.0, 1.0),
                errorMessage = outcome.errorMessage,
            )
        } finally {
            videoGate.release(request.assetId)
        }
    }

    private fun stageLocalCopy(
        header: IndexedMediaHeader,
        workDir: File,
        extension: String,
    ): File {
        val out = File(workDir, "preview_${header.assetId}_src.$extension")
        if (out.exists()) out.delete()
        val uri = Uri.parse(header.sourceUri)
        val activity = activityRef.get()
            ?: throw IllegalStateException("Activity unavailable for staging.")
        val resolver: ContentResolver = activity.applicationContext.contentResolver
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(out).use { output ->
                    input.copyTo(output, 64 * 1024)
                }
            } ?: throw IllegalStateException("Unable to open ${header.sourceUri}")
        } else {
            val src = File(header.sourceUri)
            src.copyTo(out, overwrite = true)
        }
        if (!out.isFile || out.length() <= 0L) {
            throw IllegalStateException("Staged preview source empty for ${header.assetId}")
        }
        return out
    }

    private fun cancelledResult(assetId: String) = PreviewResult(
        assetId = assetId,
        status = ScanPreviewStatus.CANCELLED,
        beforeDisplayPath = null,
        afterTempPath = null,
        originalSizeBytes = 0,
        compressedSizeBytes = 0,
        savedRatio = 0.0,
        errorMessage = null,
    )

    private fun mapPreset(preset: ScanPreviewPreset): CompressionPreset = when (preset) {
        ScanPreviewPreset.MAX_CLARITY -> CompressionPreset.MAX_CLARITY
        ScanPreviewPreset.SMART_BALANCE -> CompressionPreset.SMART_BALANCE
        ScanPreviewPreset.ULTRA_SAVE -> CompressionPreset.ULTRA_SAVE
    }

    private fun computeAccessLevel(): LibraryAccessLevel {
        val activity = activityRef.get() ?: return LibraryAccessLevel.DENIED
        val images = ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_MEDIA_IMAGES)
        val video = ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_MEDIA_VIDEO)
        if (Build.VERSION.SDK_INT >= 34) {
            val selected = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            )
            if (images == PackageManager.PERMISSION_GRANTED &&
                video == PackageManager.PERMISSION_GRANTED
            ) {
                return LibraryAccessLevel.AUTHORIZED
            }
            if (selected == PackageManager.PERMISSION_GRANTED) {
                return LibraryAccessLevel.LIMITED
            }
            return LibraryAccessLevel.DENIED
        }
        if (Build.VERSION.SDK_INT >= 33) {
            return if (images == PackageManager.PERMISSION_GRANTED &&
                video == PackageManager.PERMISSION_GRANTED
            ) {
                LibraryAccessLevel.AUTHORIZED
            } else {
                LibraryAccessLevel.DENIED
            }
        }
        val legacy = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.READ_EXTERNAL_STORAGE,
        )
        return if (legacy == PackageManager.PERMISSION_GRANTED) {
            LibraryAccessLevel.AUTHORIZED
        } else {
            LibraryAccessLevel.DENIED
        }
    }

    private fun mediaPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= 34) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            )
        } else if (Build.VERSION.SDK_INT >= 33) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    private fun dispatchAccess(level: LibraryAccessLevel) {
        dispatchMain { onAccessLevelChanged(level) }
    }

    private fun dispatchMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun IndexedMediaHeader.toPigeon(): ScannedMediaHeader = ScannedMediaHeader(
        assetId = assetId,
        sourceUri = sourceUri,
        displayName = displayName,
        kind = when (kind) {
            IndexedMediaKind.IMAGE -> ScanMediaKind.IMAGE
            IndexedMediaKind.VIDEO -> ScanMediaKind.VIDEO
            IndexedMediaKind.MOTION_PHOTO -> ScanMediaKind.MOTION_PHOTO
            IndexedMediaKind.LIVE_PHOTO -> ScanMediaKind.LIVE_PHOTO
            IndexedMediaKind.RAW_STILL -> ScanMediaKind.RAW_STILL
            IndexedMediaKind.SCREENSHOT -> ScanMediaKind.SCREENSHOT
            IndexedMediaKind.UNKNOWN -> ScanMediaKind.UNKNOWN
        },
        sizeBytes = sizeBytes,
        width = width.toLong(),
        height = height.toLong(),
        durationMs = durationMs,
        createdAtEpochMs = createdAtEpochMs,
        isFavorite = isFavorite,
        isCloudOnly = isCloudOnly,
        sizeResolved = sizeResolved,
        albumName = albumName,
        mimeType = mimeType,
    )

    companion object {
        private const val TAG = "AeroShrinkScanner"
        const val REQUEST_CODE_MEDIA_PERMISSION = 0x5A32

        private fun createScanProgressCallback(
            binaryMessenger: BinaryMessenger,
        ): (Double, Long) -> Unit {
            val api = MediaScannerProgressApi(binaryMessenger)
            return { progress, count ->
                api.onScanProgress(progress, count) { /* ignore */ }
            }
        }

        private fun createAccessCallback(
            binaryMessenger: BinaryMessenger,
        ): (LibraryAccessLevel) -> Unit {
            val api = MediaScannerProgressApi(binaryMessenger)
            return { level ->
                api.onAccessLevelChanged(level) { /* ignore */ }
            }
        }
    }
}
