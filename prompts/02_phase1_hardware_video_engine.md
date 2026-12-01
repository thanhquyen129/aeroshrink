# Prompt 02 — Phase 1 (T1.1): Commercial Hardware Video Compression Engine (Media3 + VideoToolbox)

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `pigeons/media_engine_api.dart`, and `report/R01_image_motion_metadata_engine.md` first.

**Subagent Assignment:** Execute `android-media-engineer` and `ios-media-engineer` in parallel, integrate with `EngineDebugScreen`, then audit rigorously with `qa-stress-auditor`.

## Commercial Objective
Implement a blazing-fast, hardware-accelerated Video Compression Engine using **Media3 Transformer** (Android) and **VideoToolbox `AVAssetReader`/`AVAssetWriter`** (iOS) targeting `< 20s` for 1-minute 4K60 video, zero A/V sync drift, exact orientation/HDR handling, real-time progress, instant cancellation, and accurate target-size bitrate calculation.

## Technical Requirements
1. **Android Video Engine (`HardwareVideoCompressor.kt`):**
   - Add ONLY minimal `androidx.media3:media3-transformer` and `androidx.media3:media3-effect` dependencies (no exoplayer UI bloat).
   - Probe hardware HEVC encoder capability via `MediaCodecList` (prefer non-software encoder on API 29+); default to `video/hevc` with automatic fallback to `video/avc` on legacy chipsets.
   - Preserve rotation matrix, audio synchronization, and HDR/color info cleanly (or apply clean SDR tone-mapping when `ultraSave` / compatibility fallback requires it).
   - Preserve creation date & ISO 6709 location metadata when `stripPrivacyMetadata == false`; omit location & device metadata when `stripPrivacyMetadata == true`.
2. **iOS Video Engine (`HardwareVideoCompressor.swift`):**
   - Stream video & audio `CMSampleBuffer`s via `AVAssetReader` + `AVAssetWriter` on dedicated serial background queues (zero full-file RAM buffering; wrap sample buffer loops in `autoreleasepool`).
   - Encode with `AVVideoCodecType.hevc` (auto-fallback `.h264`), explicitly preserving `preferredTransform`, natural aspect ratio, audio tracks (`kAudioFormatMPEG4AAC`), and `AVMetadataCommonKeyCreationDate` + `AVMetadataCommonKeyLocation` (stripped when `stripPrivacyMetadata == true`).
   - Handle variable frame rate (VFR) iPhone recordings accurately without causing audio/video drift.
3. **Adaptive Bitrate & Resolution Profiles:**
   - `maxClarity`: Preserve source resolution & FPS; adaptive HEVC bitrate (~55% of H.264 equivalent or perceptual VBR ceiling) so quality is visually indistinguishable.
   - `smartBalance`: Cap resolution at `1080p` (never upscale) and `30fps`; target 65–80% size reduction.
   - `ultraSave`: Cap at `720p @ 30fps`; aggressive clean HEVC bitrate.
   - `targetSize`: Calculate video bitrate dynamically from:
     `videoBps = ((targetSizeBytes * 8 * 0.92) / durationSeconds) - audioBps`
     Auto-downscale resolution (e.g., 4K -> 1080p -> 720p -> 480p) whenever bits-per-pixel falls below the visual floor (`< 0.05 bpp`) to prevent macroblocking artifacts.
   - Honor `muteAudio = true` by dropping the audio track cleanly and reallocating full bitrate budget to video.
4. **Concurrency Lock, Progress, Cancellation & Post-Encode Validation:**
   - Hard concurrency lock: **max 1 active video encode at a time**. Reject overlapping direct calls cleanly with `CompressionErrorCode.hardwareEncoderBusy`.
   - Emit throttled real-time `0.0 -> 1.0` progress via `MediaEngineProgressApi.onProgress` (max ~5–10 updates/sec to avoid platform-channel saturation).
   - `cancelTask(taskId)` MUST abort hardware encoding immediately, release codecs/writers, and delete partial output files with zero leaks.
   - Post-encode validation: verify container opens via `MediaMetadataRetriever` / `AVURLAsset`, `outputSize > 0`, video track present, and `abs(outputDuration - originalDuration) <= 0.5s`.
   - Apply the **10% Smart Skip Rule** (for non-`targetSize` presets).
5. **Mandatory Automated Verification Suite:**
   - Tests covering bitrate & resolution floor calculator (unit-tested across 4K60, 1080p, 10s, 300s, WhatsApp 16MB, Gmail 25MB targets), concurrency lock rejection, mid-run cancellation cleanup, corrupted video handling, Smart Skip, and duration validation.
   - Update `EngineDebugScreen` to display real-time progress bar, cancel button, and video telemetry.

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R02_hardware_video_engine.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
