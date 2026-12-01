# Prompt 01 — Phase 1 (T1.2 & T1.3): Commercial Image Engine, Motion/Live Photo Extractor & Metadata/Privacy Engine

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `pigeons/media_engine_api.dart`, and `report/R00_bootstrap_and_contract_lock.md` first.

**Subagent Assignment:** Execute `android-media-engineer` and `ios-media-engineer` in parallel, wire into Flutter bridge, then ruthlessly verify with `qa-stress-auditor`.

## Commercial Objective
Build a zero-OOM, commercial-grade native Image Compression, Motion/Live Photo Extraction, and Metadata/Privacy Engine on both Android (Kotlin) and iOS (Swift) capable of handling 48MP/RAW photos, HDR/Display P3 assets, PNG screenshots, and strict KB target-size presets (e.g., 100 KB ID/government form photos).

## Technical Requirements
1. **Perceptual Image Compression (`PerceptualImageCompressor.kt` & `.swift`):**
   - **Android:** Use `ImageDecoder` (API 28+) with `OnHeaderDecodedListener` target downsampling + safe `BitmapFactory` (`inSampleSize`) fallback for API 26–27. Encode via `Bitmap.CompressFormat.WEBP_LOSSY` (API 30+) / `WEBP` (API 26–29) or optimized `JPEG`. Recycle every `Bitmap` in `finally`.
   - **iOS:** Use `CGImageSource` + `CGImageDestination` (`UTType.heic` with automatic `.jpeg` fallback if device lacks HEIC encode support) using `kCGImageSourceCreateThumbnailFromImageAlways` / `kCGImageDestinationImageMaxPixelSize` to avoid intermediate full-resolution `UIImage` RAM spikes. Wrap every operation in `autoreleasepool { ... }`.
   - **Preset Profiles:**
     - `maxClarity`: Preserve original resolution; perceptual quality ~85–88%.
     - `smartBalance`: Cap long edge at `2560px` (never upscale smaller images); quality ~78–82%.
     - `ultraSave`: Cap long edge at `1600px`; quality ~68–72%.
     - `targetSize`: Bounded binary search (max 6 iterations) tuning quality (down to perceptual floor 35%) and progressive scale down if needed to land strictly inside **`[-15%, 0%]`** of `targetSizeBytes` (e.g., 85 KB–100 KB for a 100 KB request). Clean up every intermediate binary-search trial file immediately.
2. **Motion Photo & Live Photo Still Extraction (`extractStillOnly`):**
   - **Android:** Parse XMP metadata (`GCamera:MotionPhoto`, `GCamera:MicroVideoOffset`, `Container:Item` / `Item:Length` for Google Pixel and Samsung Motion Photos) to cleanly extract ONLY the primary high-resolution JPEG payload without corrupting EXIF or leaving trailing MP4 bytes.
   - **iOS:** Support extracting the highest-resolution still image cleanly (preserving HEIC/JPEG quality & metadata) without embedding the companion MOV track.
3. **Metadata Integrity vs. 1-Tap Privacy Stripper (`MetadataHandler.kt` & `.swift`):**
   - When `stripPrivacyMetadata == false` (Library Mode): Copy 100% of `DateTimeOriginal`, `DateTimeDigitized`, `DateTime`, sub-second timestamps, GPS coordinates/altitude/refs, orientation, and ICC / Display P3 color profile (plus HDR gain map where platform supports it).
   - When `stripPrivacyMetadata == true` (Share Sheet Privacy Mode): Erase 100% of GPS tags, camera Make/Model, lens info, software, and user comments, while strictly preserving visual orientation and color profile so images never rotate or wash out.
4. **Safety, Smart Skip & Concurrency Control:**
   - Enforce `StorageGuard.checkPreflight()` before processing.
   - Enforce max concurrency cap (`<= 3` concurrent images via Semaphore/Actor).
   - Validate output decodes cleanly with `width > 0 && height > 0 && size > 0`.
   - Apply the **10% Smart Skip Rule** (for non-`targetSize` presets): if `compressedSize >= originalSize * 0.90`, delete temp file and return `skippedNoGain`.
   - Guarantee zero temp leaks via `try/finally` (Kotlin) and `defer` (Swift).
5. **Mandatory Automated Verification Suite:**
   - Write comprehensive native unit/instrumentation tests on BOTH Android and iOS covering:
     1. Exact EXIF `DateTimeOriginal` & GPS preservation (`stripPrivacyMetadata = false`).
     2. Complete GPS & Make/Model erasure (`stripPrivacyMetadata = true`).
     3. 100 KB `targetSize` accuracy within `[85 KB, 100 KB]` on a large test image.
     4. Motion Photo extraction removing trailing video bytes while keeping valid JPEG + EXIF.
     5. Smart Skip triggering on an already heavily compressed image.
     6. Corrupted / 0-byte file returning `corruptedInput` with 0 temp files left behind.

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R01_image_motion_metadata_engine.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
