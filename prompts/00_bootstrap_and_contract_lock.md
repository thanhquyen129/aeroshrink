# Prompt 00 — Phase 1 Step 0: Commercial Bootstrap, Pigeon Contract Lock & StorageGuard

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `docs/ARCHITECTURE_SPEC.md`, `docs/REPORT_TEMPLATE.md`, and `pigeons/media_engine_api.dart` completely before taking any action.

**Subagent Assignment:** Coordinate across `android-media-engineer`, `ios-media-engineer`, and `flutter-ui-architect`, then audit with `qa-stress-auditor`.

## Commercial Objective
Establish a rock-solid, zero-bloat foundation for **AeroShrink (`com.tbapp.aeroshrink`)** with locked Dart/Kotlin/Swift bindings, production-grade `StorageGuard` utilities on both native platforms, and a minimal internal `EngineDebugScreen` to benchmark real media files throughout Phase 1.

## Technical Requirements
1. **Project Identity & Build Hygiene:**
   - Verify `applicationId = "com.tbapp.aeroshrink"` (Android `build.gradle.kts`, `AndroidManifest.xml`, Kotlin package) and Bundle Identifier `com.tbapp.aeroshrink` (iOS `project.pbxproj`, `Info.plist`).
   - Android: Configure `minSdk = 26`, `compileSdk = 35`, `targetSdk = 35`, ProGuard/R8 shrinking rules ready for release, ABI packaging optimized for `arm64-v8a` & `armeabi-v7a`.
   - iOS: Minimum deployment target `iOS 15.0`.
   - Add ONLY `pigeon` in `dev_dependencies` and minimal standard file/permission picker strictly needed for the Phase 1 debug harness (document every package added). Zero FFmpeg or compression plugins.
2. **Pigeon Code Generation & Bridge Wiring:**
   - Run `dart run pigeon --input pigeons/media_engine_api.dart` to generate:
     - `lib/core/generated/media_engine_api.g.dart`
     - `android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaEngineApi.g.kt`
     - `ios/Runner/Bridge/MediaEngineApi.g.swift`
   - Wire `MediaEngineBridge` in `MainActivity.kt` (Android) and `AppDelegate.swift` (iOS) so `checkStoragePreflight`, `getThermalLevel`, and `cleanupAllTempFiles` work end-to-end immediately, while `compressMedia` returns a clean typed `unsupportedCodec` / `notYetImplemented` structured result until Prompts 01 & 02 land.
3. **Production `StorageGuard` & `ThermalMonitor` (Android + iOS):**
   - Implement `StorageGuard.kt` and `StorageGuard.swift`:
     - Dedicated isolated working folder `aeroshrink_work/` inside app cache/tmp directory.
     - `checkPreflight(inputSizeBytes)`: checks `availableBytes > inputSizeBytes * 1.5` using `StatFs` (Android) and `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` (iOS).
     - Atomic temp file creator (`createTempOutputFile(taskId, extension)`) and safe recursive cleaner (`cleanupTaskFiles(taskId)`, `cleanupAllTempFiles()`, plus orphan sweep for files > 24h on app startup).
   - Implement `ThermalMonitor.kt` (`PowerManager.currentThermalStatus`, API 29+ with safe nominal fallback on API 26–28) and `ThermalMonitor.swift` (`ProcessInfo.processInfo.thermalState`), forwarding live changes to `MediaEngineProgressApi.onThermalLevelChanged`.
4. **Minimal Phase 1 `EngineDebugScreen` (`lib/features/engine_debug/`):**
   - Clean internal test screen showing live storage preflight result, live thermal level, temp-folder cleanup button, and a media runner panel ready to invoke `compressMedia` and display `originalSize`, `compressedSize`, `% saved`, `durationMs`, `status`, and `errorCode`.
5. **Automated Tests:**
   - Unit tests for `StorageGuard` (preflight threshold boundary, temp file creation, zero-leak cleanup) and `ThermalMonitor` mapping on both platforms, plus `flutter analyze` passing with zero warnings.

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R00_bootstrap_and_contract_lock.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
