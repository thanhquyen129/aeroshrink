# AeroShrink (`com.tbapp.aeroshrink`) — Architecture & Product Specification (v2.0)

## 1. Product Positioning
- **Category:** Smart Gallery Shrinker (NOT a generic FFmpeg converter, NOT an Office/PDF utility).
- **Scope Boundary (v1.0):** Photos (JPEG, HEIC, PNG, WebP, RAW/48MP, Live/Motion Photos) & Videos (MP4, MOV, 4K60, HDR) ONLY. Explicitly excludes Word, Excel, PowerPoint, and PDF compression to protect binary size (<15MB) and zero-corruption reliability.
- **Core Promise:** Ultra-lightweight (<15MB), 100% offline on-device processing, zero data collection, hardware-accelerated speed, zero broken photo timelines.

## 2. Competitive Moat — 10 Killer Differentiators
1. **Bloat Radar (Bloat Score):** Ranks media by actual storage waste (`Size / Duration` for video, `Size / Megapixels` for images) instead of raw file size alone, surfacing worst offenders (e.g., 20s 4K60 clip = 200MB, 9MB PNG screenshot).
2. **Free 100% Memory Preservation & Safe Trash:** Never paywall EXIF/creation date preservation. Always commit into original albums with exact timestamps and move originals to OS Trash (30-day safety window).
3. **Overnight Smart Shrink:** Auto-shrinks media older than N months while charging overnight with thermal throttling (Android `WorkManager` + iOS `BGProcessingTask` + OLED **Bedside Mode**).
4. **Zero-Trash Share Sheet:** Instant compression straight from OS Share Sheet (`ACTION_SEND` Transparent Activity on Android; `<90MB` Share Extension on iOS) that forwards to WhatsApp/Zalo/Gmail and auto-deletes temp files without polluting the Gallery.
5. **Anti-Subscription Lifetime Monetization:** Clean ad-free free tier (single/small batches up to 5 files, full metadata preservation, basic Share Sheet) + fair **One-Time Lifetime Purchase** (unlimited batch, Overnight Shrink, full Bloat Radar, advanced codec options).
6. **Live / Motion Photo & RAW Hunter:** Strips hidden 3-second video payloads from old Motion/Live Photos while preserving the sharpest high-res still image.
7. **Cloud Bill Killer Counter:** Translates gigabytes saved into tangible annual iCloud / Google One subscription savings directly on the completion screen.
8. **1-Tap Privacy Stripper (Share Sheet):** Toggle on Share Sheet to erase GPS location & camera model before sending to strangers/marketplaces, while Library mode keeps 100% metadata.
9. **Anti-Recompression Chat Presets:** Pre-tuned hardware bitrates for Zalo HD, Messenger (25MB), WhatsApp (16MB), Gmail (25MB), and Government/ID Forms (<100KB / <200KB) so chat apps don't crush video quality.
10. **30-Day Safety Net History:** Batch history showing exactly what was shrunk and confirming originals remain safely recoverable in the OS Trash for 30 days.

## 3. 4-Layer Isolated Architecture
1. `core_engine` **(100% Native Kotlin / Swift):** Hardware video & perceptual image compression, Motion/Live photo extraction, Metadata Copier & Privacy Stripper, Smart Skip (<10%), StorageGuard.
2. `intelligence_layer` **(Native Indexer + Dart Scoring):** Fast header-only library scanner (<1.5s for 10,000 items), Bloat Score ranking, smart category bucketing.
3. `execution_layer` **(Native Queue & Workers):** SQLite/Room/SwiftData persistent resumable queue, strict concurrency locks, Thermal Monitor, Overnight Scheduler + Bedside Mode, Safe Gallery Commit & OS Trash API.
4. `entry_points` **(Flutter UI + Native OS Extensions):** Minimal 3-Tap Main App, Before/After Interactive Split-Screen Preview, Lifetime Paywall, and Zero-Trash Share Sheet.

## 4. Non-Functional Commercial Targets
- Release install size (AAB/APK/IPA): **< 15 MB**
- Video 4K60 1-minute encode time (mid-range device): **< 20 seconds**
- Batch Stress Peak RAM (250 images + 20 videos): **< 250 MB**
- iOS Share Extension Peak RAM: **< 90 MB**
- Gallery scan time (10,000 items): **< 1.5 seconds**
- UI scroll performance: **60 / 120 fps steady**
- Data collection / network transmission of user media: **0 bytes (100% offline)**
