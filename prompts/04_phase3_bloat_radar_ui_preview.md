# Prompt 04 — Phase 3 (T3.1, T3.2, T3.3): Bloat Radar Indexer, Minimal 3-Tap UI, Cloud Bill Killer & Before/After Preview

Read `AGENTS.md`, `.agent/rules/architect-iron-rules.md`, `docs/ARCHITECTURE_SPEC.md`, and `report/R03_batch_queue_thermal_overnight.md` first.

**Subagent Assignment:** `android-media-engineer` & `ios-media-engineer` for fast header-only Media Indexer; `flutter-ui-architect` for 60/120fps minimalist UI & Before/After slider; `qa-stress-auditor` for UX/performance audit.

## Commercial Objective
Deliver AeroShrink's signature user experience: instant Bloat Radar discovery (< 1.5s for 10,000 items), an ultra-clean **3-Tap Flow** anyone can master in 5 seconds, real-time **Before/After Split-Screen Preview** to build 100% visual trust, and the **Cloud Bill Killer** savings summary.

## Technical Requirements
1. **Fast Header-Only Media Indexer & Bloat Radar (T3.1):**
   - Native media scanner querying `MediaStore` projections (Android) and `PHAsset.fetchAssets` (iOS) strictly by metadata (zero full image/video decoding during scan).
   - Compute deterministic **Bloat Score** for every item:
     - Videos: `bytesPerSecond = sizeBytes / max(durationSec, 1.0)` normalized against efficient HEVC baseline for its resolution.
     - Images: `bytesPerMegapixel = sizeBytes / max(megapixels, 0.5)` plus bonus weight for PNG screenshots, 48MP/RAW, and Motion/Live Photos.
   - Automatically group into actionable Smart Buckets on Home:
     - **Most Bloated (Bloat Radar Top Offenders)**
     - **Heavy Videos (> 100 MB)**
     - **Live / Motion Photos & 48MP/RAW**
     - **Screenshots & Old Media (> 6 months)**
   - Compute top-of-screen headline estimate: *"Library uses X GB — Reclaim ~Y GB right now"*.
   - Support paginated thumbnail loading (virtualized grid, 60/120fps smooth scroll, drag-to-select gesture for fast multi-selection, and 1-tap "Select All > 50 MB").
2. **Minimalist 3-Tap Main UI & Cloud Bill Killer (T3.2):**
   - **Tap 1:** Pick a Smart Bucket (or drag-select media).
   - **Tap 2:** Choose 1 of 3 crystal-clear presets (*Max Clarity*, *Smart Balance [Recommended]*, *Ultra Save*) — tuck advanced options (format override, custom max dimension, mute audio, target size) behind a clean collapsible gear icon.
   - **Tap 3:** Press **Shrink Now** (or toggle **Overnight Smart Shrink** / **Bedside Mode**).
   - **Completion Screen (Cloud Bill Killer + Safe Trash):**
     - Animated storage reclaimed counter (e.g., `14.8 GB freed`) + transparent annual cloud savings estimate (*"Saves ~450,000–700,000 VND / ~$24–$36/yr on iCloud / Google One"* — configurable currency/locale).
     - Prominent, trustworthy primary CTA: **"Move Originals to Trash (30-Day Safe Recovery)"**.
     - Clean **30-Day Safety Net History** tab/sheet showing past batches and remaining recovery days.
   - Clean Light & Dark modes, plus pure-black OLED screen for iOS Bedside Mode.
   - Full localization infrastructure ready with complete **English (`en`)** and **Vietnamese (`vi`)** string bundles.
3. **Interactive Before/After Split-Screen Preview (T3.3):**
   - Before committing a 200-file batch, allow 1-tap **"Preview Quality"** on any selected photo (full zoom/pan split-screen slider) or video (real 3-second hardware-compressed sample clip split/toggle comparison).
   - Display exact live telemetry badge: `14.2 MB -> 2.1 MB (-85%)` so users trust visual fidelity before running bulk jobs.
   - Immediately clean up preview temp files on dismiss.
4. **Automated Tests:**
   - Unit tests for Bloat Score ranking algorithm and Cloud Bill Killer conversion math.
   - Flutter widget tests covering the 3-Tap Flow, drag-select state, Before/After slider interaction, Empty/Permission-Denied states, and EN/VI localization loading.

## Commercial-Ready Quality Bar (Mandatory)
- **Zero placeholders / Zero TODOs:** Every code path, error handler, cancellation hook, and resource cleanup must be production-complete.
- **No fabricated verification:** Run all available linters, static analyzers, and unit/instrumented tests in this environment. Paste verbatim summary logs. For hardware-only checks (e.g., physical phone thermal or Instruments RAM peak), clearly label `PENDING_DEVICE_VERIFICATION` and include exact reproduction steps.
- **Strict Iron Rules Enforcement:** Double-check every rule in `.agent/rules/architect-iron-rules.md` before finalizing.

## Mandatory Deliverable: Audit Report
Before concluding your response, you **MUST** write a complete verification report following `docs/REPORT_TEMPLATE.md` and save it to:
- **`report/R04_bloat_radar_ui_preview.md`**

Include:
1. Exact list of created/modified files.
2. Dependency diff and estimated binary size impact.
3. Line-by-line Iron Rules Compliance table with concrete symbol/file evidence.
4. Verbatim analyzer, build, and test outputs.
5. Explicit manual device verification steps for the Principal Architect's cross-audit.

**STOP AND PRESENT YOUR IMPLEMENTATION PLAN FIRST. Wait for approval before writing or modifying code.**
