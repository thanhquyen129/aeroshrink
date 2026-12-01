# Prompt 03 — Phase 2 (T2.1, T2.2, T2.3): Persistent Batch Queue, Thermal Guard, Overnight Smart Shrink & Safe Gallery Trash

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `docs/ARCHITECTURE_SPEC.md`, and `report/R02_hardware_video_engine.md` first.

**Subagent Assignment:** `android-media-engineer` + `ios-media-engineer` for native queue/workers/gallery commit, `flutter-ui-architect` for Pigeon batch contracts & repository, then `qa-stress-auditor` for stress & durability audit.

## Commercial Objective
Turn the single-file compression engine into a crash-proof, thermal-aware, background-capable **Batch & Overnight Processing Engine** that never loses a user's photo, never breaks gallery timelines, and survives process kills mid-batch.

## Technical Requirements
1. **Persistent Resumable Batch Queue (T2.1):**
   - Persist queue jobs and per-item state (`queued`, `running`, `completed`, `skippedNoGain`, `failed`, `cancelled`) in local native DB (**Room** on Android; **SQLite/CoreData/SwiftData** on iOS) so killing the app mid-batch resumes cleanly at the exact interrupted item on relaunch.
   - Strict scheduler limits: **1 active video** OR **up to 3 concurrent images** (dynamically reduced to 1 under moderate thermal load).
   - Expose clean Pigeon batch APIs (extend `pigeons/media_engine_api.dart` and regenerate bindings) for enqueuing batches, pausing/resuming, cancelling, and observing aggregate progress + bytes saved.
2. **Foreground Execution, Thermal Throttling & Overnight Smart Shrink (T2.2):**
   - **Thermal Guard:** Monitor `ThermalMonitor` continuously between items. On `fair/moderate` throttle concurrency to 1; on `serious/severe` pause with progressive cooldown (5s -> 15s); on `critical` pause queue cleanly with status `thermalPaused` and user notification.
   - **Android Background & Overnight:**
     - Foreground Service (`FOREGROUND_SERVICE_DATA_SYNC` / media processing notification) with live progress bar and Stop action for active user-triggered batches.
     - `WorkManager` periodic/one-time Overnight Worker with strict constraints: `requiresCharging = true`, `requiresDeviceIdle = true`, battery not low, running within user-configured overnight window (default 23:00–06:00) on eligible media older than N months.
   - **iOS Background & Overnight Realism:**
     - Register `BGProcessingTask` (`com.tbapp.aeroshrink.overnight`, `requiresExternalPower = true`, `requiresNetworkConnectivity = false`) for opportunistic background batches.
     - Implement **Bedside Mode** support (native hook to dim screen / OLED black overlay + `isIdleTimerDisabled = true` ONLY while device is plugged in, auto-stopping and re-enabling idle timer if unplugged or when batch completes).
   - Post a clear morning summary notification: *"Overnight Shrink freed X.X GB across N files — quality preserved."*
3. **Immutable Safe Gallery Commit, OS Trash API & 30-Day Safety Net Log (T2.3):**
   - **Atomic Gallery Commit:**
     - Android: Insert validated temp file via `MediaStore` (`IS_PENDING = 1 -> 0`), copying original `DATE_TAKEN`, `RELATIVE_PATH` (same album), and EXIF/video metadata.
     - iOS: Commit via `PHPhotoLibrary.performChanges` + `PHAssetCreationRequest`, assigning exact `creationDate`, `location`, and original `PHAssetCollection` album membership.
   - **Safe Original Trash (Zero Silent Permanent Deletes):**
     - Collect successfully committed original asset URIs/IDs and expose a single explicit user confirmation action: **"Move Originals to Trash"**.
     - Android: `MediaStore.createTrashRequest(contentResolver, uris, true)` (API 30+) with explicit OS permission dialog fallback on API 26–29.
     - iOS: `PHAssetChangeRequest.deleteAssets(assets)` (moves to "Recently Deleted" for 30 days).
   - **30-Day Safety Net History:** Persist batch summary records (timestamp, files shrunk, original vs new size, bytes saved, trash expiration date = +30 days) for UI display.
4. **Stress & Durability Tests:**
   - Automated persistence recovery test (simulate interrupted job -> verify resume without duplicates and 0 temp file leaks).
   - Thermal throttling state-machine unit tests.
   - Gallery commit & Safety Net repository tests.
   - Provide exact physical-device stress test runbook for **250 images + 20 videos (including 4K)** measuring peak RAM (`< 250 MB`).

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R03_batch_queue_thermal_overnight.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
