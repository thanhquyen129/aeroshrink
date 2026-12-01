# AeroShrink — Principal Architect Iron Rules (v2.0)

Any code violating these rules WILL BE REJECTED during Principal Architect Cross-Audit.

## Rule 1: Zero FFmpeg & Strict Dependency Budget (< 15 MB Binary)
- **Forbidden:** `ffmpeg_kit_flutter`, `video_compress` (if bundling software codecs), `flutter_image_compress` (when redundant with our native engine), `MuPDF`, `PDFBox`, Firebase Analytics, AdMob, Facebook SDK, or any telemetry/ad library.
- **Allowed Native Media Dependencies:**
  - Android: `androidx.media3:media3-transformer`, `androidx.media3:media3-effect`, `androidx.exifinterface:exifinterface`, `androidx.work:work-runtime-ktx`, `androidx.room:room-*`.
  - iOS: Built-in Apple frameworks only (`AVFoundation`, `VideoToolbox`, `ImageIO`, `Photos`, `CoreMedia`, `BackgroundTasks`, `StoreKit`).
- Every new package added to `pubspec.yaml`, `build.gradle.kts`, or `Podfile` MUST be justified in the audit report with its estimated APK/IPA size impact.

## Rule 2: Engine / UI Clean Isolation
- Native `engine/` packages are pure domain + infrastructure layers.
- Never pass a `BuildContext`, `Activity`, `UIViewController`, or Flutter widget reference into `engine/`.
- Progress and state updates MUST flow strictly through Pigeon `@FlutterApi`, Kotlin `Flow`/callbacks, or Swift `AsyncStream`/closures.

## Rule 3: Anti-OOM Streaming & Concurrency Locks
- Never load full-resolution bitmaps or entire video files into RAM concurrently.
- **Hard Concurrency Caps:**
  - Video compression: `maxConcurrentVideos = 1` (enforced via mutex/semaphore; reject overlapping direct calls with `hardwareEncoderBusy` or enqueue cleanly in `BatchQueueManager`).
  - Image compression: `maxConcurrentImages = min(3, availableCores / 2)`.
- **Memory Disposal:**
  - Android: Use `ImageDecoder.OnHeaderDecodedListener` to calculate target sample size BEFORE decoding. Call `bitmap.recycle()` in `finally`.
  - iOS: Pipe directly through `CGImageSource` -> `CGImageDestination` (`kCGImageSourceCreateThumbnailFromImageAlways` / `kCGImageDestinationImageMaxPixelSize`) to avoid `UIImage` full-bitmap allocations. Wrap every per-file loop body in `autoreleasepool { ... }`.
- **iOS Share Extension Hard Cap:** Peak memory MUST remain strictly under **90 MB** (Apple kills extensions at 120 MB).

## Rule 4: Smart Skip Rule (Zero Useless Degradation)
- After encoding and validation, compute `savedRatio = (originalSize - compressedSize) / originalSize`.
- Unless the user explicitly invoked `targetSize` mode to meet a strict external upload cap (e.g., 100 KB form upload or 16 MB WhatsApp cap), if `savedRatio < 0.10`:
  - Delete the temporary output file immediately.
  - Return `CompressionStatus.skippedNoGain` with `outputTempPath = null`.
  - Never degrade image/video quality for negligible storage gain.

## Rule 5: Immutable 4-Step Safe Write & Zero Temp Leak
1. **Preflight:** Check `StorageGuard.hasEnoughSpace(originalSize * 1.5)`. Abort with `insufficientStorage` if false.
2. **Isolated Work Dir:** Write exclusively inside app-private `cacheDir/aeroshrink_work/` (Android) or `FileManager.default.temporaryDirectory/aeroshrink_work/` (iOS).
3. **Output Validation:** Before marking a task successful, verify:
   - File exists and `size > 0`.
   - Images: Header decodes cleanly and output width/height > 0.
   - Videos: Container opens cleanly, video track is readable, and `abs(outputDuration - originalDuration) <= 0.5s` (or within 2% for very short clips).
4. **Guaranteed Cleanup:** Every failure, cancellation, or post-commit step MUST remove temporary files inside `try { ... } finally { ... }` (Kotlin) or `defer { ... }` (Swift). App startup MUST also sweep orphaned temp files older than 24 hours that do not belong to an active resumable queue job.

## Rule 6: Metadata Preservation vs. Privacy Stripper
- **Library Shrink Mode (`stripPrivacyMetadata = false`):**
  - Images: Preserve `DateTimeOriginal`, `DateTimeDigitized`, `DateTime`, sub-second times, GPS latitude/longitude/altitude/refs, orientation (or bake orientation cleanly and set tag to `Normal`), and ICC/Display P3/HDR gain map.
  - Videos: Preserve creation date metadata (`com.apple.quicktime.creationdate` / ISO 6709 location / MP4 creation time), rotation transform, and color space.
  - Gallery Commit: Insert compressed file into the **same album/bucket** as the original when OS permissions permit, and set `MediaStore` / `PHAssetCreationRequest.creationDate` explicitly so the photo NEVER jumps to "Today".
- **Share Sheet Privacy Mode (`stripPrivacyMetadata = true`):**
  - Strip 100% GPS tags, device make/model, lens info, serial numbers, and software strings.
  - Preserve visual orientation and color profile so the image never appears rotated or washed out.

## Rule 7: Thermal Safety & iOS Overnight Realism
- Poll `PowerManager.currentThermalStatus` (Android API 29+) and `ProcessInfo.processInfo.thermalState` (iOS).
- At `THERMAL_STATUS_MODERATE` / `.fair`: throttle image concurrency to 1.
- At `THERMAL_STATUS_SEVERE` / `.serious` or higher: pause batch loop for progressive cool-down intervals (5s -> 15s -> pause queue with `thermalPaused` status) to prevent OS termination.
- **iOS Overnight Mode:** Do NOT rely solely on `BGProcessingTask` for 50+ 4K videos (iOS grants unpredictable short execution windows). Implement BOTH `BGProcessingTask` (opportunistic small batches) AND a dedicated **Bedside Mode** (dimmed OLED black screen at 1% brightness, `isIdleTimerDisabled = true` ONLY while charging, auto-stops if unplugged or battery drops).

## Rule 8: Commercial-Ready Verification & Reporting Protocol
- Every task MUST ship with runnable automated tests (unit + instrumented/XCTest where applicable).
- Never fabricate test results or benchmarks. If a physical device test cannot be run in the current sandbox/CI environment, explicitly label the metric as `PENDING_DEVICE_VERIFICATION` and provide the exact shell/IDE command for the human reviewer to run.
- Every prompt MUST end by generating `report/R0X_<task>.md` using `docs/REPORT_TEMPLATE.md`.
