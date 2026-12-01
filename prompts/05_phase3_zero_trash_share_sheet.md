# Prompt 05 — Phase 3 (T3.4): Zero-Trash Share Sheet, Anti-Recompression Presets & 1-Tap Privacy Stripper

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `docs/ARCHITECTURE_SPEC.md`, and `report/R04_bloat_radar_ui_preview.md` first.

**Subagent Assignment:** `android-media-engineer` (Transparent Share Activity) + `ios-media-engineer` (`<90MB` Share Extension) + `qa-stress-auditor` (RAM ceiling & zero-trash verification).

## Commercial Objective
Capture high-frequency daily utility by integrating AeroShrink directly into the OS Share Sheet. Users share a photo/video from their Gallery -> pick AeroShrink -> tap 1 Anti-Recompression preset -> forward immediately to Zalo, WhatsApp, Messenger, Gmail, or Government portals with **optional 1-Tap GPS/Camera Privacy Stripping** and **zero duplicate clutter left in the Gallery**.

## Technical Requirements
1. **Anti-Recompression & Form Presets:**
   - Provide 1-tap presets tuned to prevent chat apps from crushing quality:
     - **Zalo HD Sharp** (optimal 1080p HEVC/H.264 / clean JPEG)
     - **WhatsApp (<= 16 MB)**
     - **Messenger / Gmail (<= 25 MB)**
     - **ID / Gov Form Photo (<= 100 KB / <= 200 KB)**
     - **Custom Target Size (KB / MB)**
   - Include a prominent default-ON or 1-tap toggle on Share Sheet: **"Strip GPS & Camera Info"** (`stripPrivacyMetadata = true`) to protect user privacy when sharing externally.
2. **Android Implementation (Instant Native Transparent Bottom Sheet):**
   - Register a lightweight native `ShareCompressActivity` (`Theme.Translucent.NoTitleBar`) in `AndroidManifest.xml` handling `ACTION_SEND` and `ACTION_SEND_MULTIPLE` for `image/*` and `video/*` **without cold-booting the entire Flutter engine** (target open time **< 0.5s**).
   - Reuse `PerceptualImageCompressor`, `HardwareVideoCompressor`, `MetadataHandler`, and `StorageGuard` directly in Kotlin.
   - Serve compressed temp file via secure `FileProvider` URI to `Intent.createChooser` targeting the destination app.
   - **Zero-Trash Guarantee:** Never insert the shared temp file into `MediaStore`. Clean up the temporary shared file automatically once the share flow ends or via startup/24h orphan sweep.
3. **iOS Implementation (Strict `< 90 MB` RAM Share Extension):**
   - Create an iOS `ShareExtension` target (`com.tbapp.aeroshrink.ShareExtension`) configured with App Groups (`group.com.tbapp.aeroshrink`) for shared engine configuration/entitlements.
   - Reuse lightweight Swift `ImageIO` / `MetadataHandler` streaming code directly for images so peak RAM remains strictly **< 90 MB** (well below Apple's 120 MB kill ceiling).
   - For large 4K videos where extension memory headroom is tight: either stream-compress strictly under `< 90 MB` via low-buffer `AVAssetReader`/`AVAssetWriter` OR seamlessly hand off via App Group URL scheme to the main app's fast Share Overlay, then present `UIActivityViewController` and immediately purge the temp file in completion handler (`defer`).
4. **Verification & Leak Audit:**
   - Automated tests verifying:
     - Privacy stripper removes 100% GPS & camera model on Share Sheet output.
     - Target-size presets stay strictly at or below 100 KB / 16 MB / 25 MB limits.
     - Zero files written to Gallery/MediaStore/Photos Library during Share Sheet flow.
     - Zero leftover files in temp folder after share completion or cancellation.
   - Explicit Instruments / Android Profiler checklist for `< 0.5s` Android launch and `< 90 MB` iOS Extension peak memory.

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R05_zero_trash_share_sheet.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
