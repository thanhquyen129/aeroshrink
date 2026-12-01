# AeroShrink (`com.tbapp.aeroshrink`) — Principal Architect Directives

## 1. Project Identity & Commercial Mission
- **App Name:** AeroShrink — Smart Gallery Shrinker
- **App ID / Bundle ID:** `com.tbapp.aeroshrink`
- **Architecture:** Flutter UI Layer + 100% Native Hardware Media Engine (Kotlin on Android, Swift on iOS), communicating strictly through type-safe **Pigeon** bindings.
- **Quality Standard:** **COMMERCIAL-READY PRODUCTION GRADE ONLY.** No `TODO` stubs, no placeholder logic, no mocked compression outputs, no hardcoded local paths, no silent catch blocks. Every deliverable must be ready to ship to Google Play and Apple App Store users without crashes, data loss, or memory leaks.

## 2. Mandatory Reference Reading
Before proposing any Implementation Plan or modifying any file, you MUST read:
1. `.agent/rules/architect-iron-rules.md`
2. `docs/ARCHITECTURE_SPEC.md`
3. `docs/REPORT_TEMPLATE.md`
4. `pigeons/media_engine_api.dart`

## 3. Non-Negotiable Iron Rules (Summary — Full Spec in `.agent/rules/architect-iron-rules.md`)
1. **ZERO FFMPEG / ZERO BLOAT:** Strictly forbid `ffmpeg_kit`, software x264/x265, heavy C++ PDF/Office libs, or analytics/tracking SDKs. Release binary MUST remain **< 15 MB**.
2. **HARDWARE-FIRST ENGINE:** Android MUST use `androidx.media3:media3-transformer`, `MediaCodec`, `ImageDecoder`, `ExifInterface`. iOS MUST use `VideoToolbox`, `AVAssetReader`/`AVAssetWriter`, `ImageIO`, `PHPhotoLibrary`.
3. **STRICT ENGINE/UI ISOLATION:** Code inside `engine/` MUST NEVER import Flutter, UIKit Views, SwiftUI, or Android Activity/Fragment classes.
4. **ANTI-OOM STREAMING:** Max concurrency = **1 video** OR **3 images**. Android MUST downsample and call `bitmap.recycle()`. iOS MUST wrap every file operation in `autoreleasepool { ... }`. iOS Share Extension MUST stay **< 90 MB** peak RAM.
5. **SMART SKIP (< 10% GAIN):** If `compressedSize >= originalSize * 0.90`, delete the temp compressed output immediately and return `skippedNoGain`.
6. **4-STEP SAFE WRITE PROTOCOL:** Never overwrite originals in-place. Always: Preflight storage check (`freeSpace > originalSize * 1.5`) -> Write to `tmp/aeroshrink_work/` -> Validate integrity -> Commit to gallery & request OS Trash API (`MediaStore.createTrashRequest` / `PHPhotoLibrary`). Always clean temp files in `try/finally` or `defer`.
7. **METADATA INTEGRITY vs. PRIVACY STRIPPER:** Library mode preserves 100% `DateTimeOriginal`, video creation time, GPS, orientation, and HDR/Display P3. Share Sheet privacy mode strips 100% GPS & camera model while keeping visual orientation & color profile.
8. **PLAN-FIRST & MANDATORY AUDIT REPORT:** Always output an Implementation Plan for approval before editing code. Upon completing every prompt, you MUST generate a thorough verification report in `report/R0X_<name>.md` strictly following `docs/REPORT_TEMPLATE.md` so the Principal Architect can cross-audit your work.
