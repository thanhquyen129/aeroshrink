# Prompt 06 — Phase 4 (T4.1, T4.2, T4.3): Lifetime Monetization, Edge-Case Hardening, <15MB Release & Privacy Audit

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `docs/ARCHITECTURE_SPEC.md`, and `report/R05_zero_trash_share_sheet.md` first.

**Subagent Assignment:** `flutter-ui-architect`, `android-media-engineer`, `ios-media-engineer`, with final release gate controlled by `qa-stress-auditor`.

## Commercial Objective
Prepare **AeroShrink (`com.tbapp.aeroshrink`)** for Google Play and Apple App Store commercial launch: implement clean One-Time Lifetime Purchase monetization, harden every real-world edge case, strip debug scaffolding, verify **< 15 MB** release binary size, and pass 100% Zero-Data-Collection privacy compliance.

## Technical Requirements
1. **Fair Freemium & Anti-Subscription Lifetime Paywall (T4.1):**
   - Integrate official in-app purchases (**Google Play Billing** on Android, **StoreKit 2** on iOS) with local cryptographically verified entitlement caching for offline use and reliable **Restore Purchases** button.
   - Product ID: `com.tbapp.aeroshrink.lifetime` (One-Time Non-Consumable Purchase).
   - **Fair Free Tier (Always Free, Zero Ads, Zero Watermarks):**
     - Full EXIF/Metadata preservation & OS Trash safety.
     - Single file & small batch compression (up to **5 files per batch**).
     - Basic Zero-Trash Share Sheet & Before/After preview.
   - **Lifetime Pro Unlock:**
     - Unlimited batch queue (hundreds/thousands of files).
     - Overnight Smart Shrink & iOS Bedside Mode.
     - Full Bloat Radar 1-tap cleanup & Live/Motion Photo bulk extractor.
     - Advanced custom codec/bitrate/target-size overrides.
   - Present a clean, honest paywall anchored to the user's own Cloud Bill Killer savings (e.g., *"Pay once, own forever — no subscriptions"*).
2. **Commercial Edge-Case Hardening (T4.2):**
   - **Low Storage Guard:** Gracefully block starting any task when free storage `< max(200 MB, fileSize * 1.5)` with a clear actionable message (zero crash).
   - **iCloud / Cloud-Only Assets:** Detect photos/videos not downloaded locally (`PHAssetResource` / `isNetworkAccessAllowed = false` pre-check); clearly badge them as "On Cloud" and offer explicit user choice to skip or download before shrinking (never hang indefinitely offline).
   - **Limited / Revoked Permissions:** Handle Android 14+ Selected Photos Access (`READ_MEDIA_VISUAL_USER_SELECTED`) and iOS Limited Photos Library (`PHAuthorizationStatus.limited`) gracefully with an in-app "Manage Selected Photos" action.
   - **Orphaned Temp Sweep & App Lifecycle:** Ensure cold launch cleans any stale temp files > 24h not tied to an active resumable batch.
3. **Production Cleanup, Bundle Size & Zero-Data-Collection Audit (T4.3):**
   - Remove `lib/features/engine_debug/` completely from production builds (and remove any debug-only packages).
   - Verify Android R8/ProGuard minification, resource shrinking (`isShrinkResources = true`), and split-per-ABI / AAB configuration.
   - Verify iOS Release build strips debug symbols cleanly and contains zero unused assets.
   - Audit `AndroidManifest.xml` permissions (strictly minimal; zero `INTERNET` permission unless required solely by Google Play Billing library — document exact manifest merged permissions) and iOS `PrivacyInfo.xcprivacy` (Privacy Manifest accurately declaring **Zero Data Collected** and Required Reason APIs for disk space/file timestamps).
   - Generate store-ready Privacy Summary notes for Google Play Data Safety & Apple App Privacy Labels.
4. **Final Commercial Release Verification:**
   - Run full `flutter analyze`, full test suite across Dart/Kotlin/Swift, and release build verification commands (`flutter build appbundle --release`, `flutter build apk --split-per-abi --release`, `flutter build ipa --release` where toolchain permits).
   - Measure and record exact release artifact sizes (target **< 15 MB**).

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R06_monetization_hardening_release.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
