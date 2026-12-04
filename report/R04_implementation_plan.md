# Implementation Plan: [R04] — Phase 3 (T3.1, T3.2, T3.3): Bloat Radar Indexer, Minimal 3-Tap UI, Cloud Bill Killer & Before/After Preview

> **Author:** Dev AI (Antigravity)  
> **For Approval by:** Principal Architect  
> **Date:** 2026-12-04  
> **Prompt Target:** `prompts/04_phase3_bloat_radar_ui_preview.md`  
> **Status:** `AWAITING_ARCHITECT_APPROVAL` *(Plan-First — zero source/config/code files modified in this step)*  
> **Baseline Commit:** `47cab63` (`docs(r03): record Phase 2 closing quarantine verification…` — working tree clean after R03-Q close)

---

## 0. Mục tiêu thương mại & Phạm vi Phase 3

Chuyển hóa Execution Layer Phase 2 thành **sản phẩm người dùng cuối có thể dùng ngay** (Intelligence Layer + Entry Points):
- **T3.1 — Fast Header-Only Media Indexer & Bloat Radar:** Quét metadata thuần (`MediaStore` / `PHAsset`), tính **Bloat Score**, nhóm Smart Buckets, phân trang thumbnail chống OOM — mục tiêu **10.000 item < 1.5s**, UI **60/120 fps**.
- **T3.2 — Minimal 3-Tap UI + Cloud Bill Killer + Safety Net History:** Tap Bucket → Tap Preset → Shrink Now; hoàn thành với bộ đếm GB + ước tính tiền cloud offline; CTA Trash 30 ngày; màn lịch sử Safety Net nối sạch `BatchQueueHostApi`.
- **T3.3 — Before/After Preview:** Slider ảnh + clip thử 3 giây video; **không** ghi Gallery; dọn `aeroshrink_work/` ngay khi đóng/đổi preset.
- **Micro-fix R03-Q (cùng PR Phase 3):** Ghi EXIF `DateTimeOriginal` từ `effectiveDateTakenMs` khi JPEG đầu ra thiếu EXIF gốc (chống `datetaken = NULL` sau `IS_PENDING = 0`).

**Ngoài phạm vi Phase 3 (cắt rõ, giao Phase 4+):** Lifetime Paywall / IAP, Share Sheet production entry, Overnight Bedside OLED polish sâu hơn debug hiện có, loại bỏ `file_picker` debug-only.

---

## 1. Hợp đồng Pigeon cho Smart Discovery / Bloat Radar (`pigeons/media_scanner_api.dart`)

### 1.1 Bất biến Phase 1 + Phase 2 (BẮT BUỘC duyệt)
| File | Diff cho phép |
| :--- | :--- |
| `pigeons/media_engine_api.dart` | **`0 bytes`** |
| `pigeons/batch_queue_api.dart` | **`0 bytes`** |
| Generated `media_engine_api.g.*` / `batch_queue_api.g.*` | **`0 bytes`** (không regenerate) |
| Lõi nén + queue Phase 1/2 (`PerceptualImageCompressor`, `HardwareVideoCompressor`, `BatchQueueCoordinator`, …) | Chỉ đụng khi **Micro-fix §4** (`AndroidGalleryCommitter` + test) |

### 1.2 File hợp đồng mới — độc lập, chống trùng symbol Pigeon v25.3.2
Tạo `pigeons/media_scanner_api.dart` với `@ConfigurePigeon`:

```dart
@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/generated/media_scanner_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaScannerApi.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.tbapp.aeroshrink.bridge',
      includeErrorClass: false, // MediaEngineApi.g.kt đã có FlutterError
    ),
    swiftOut: 'ios/Runner/Bridge/MediaScannerApi.g.swift',
    swiftOptions: SwiftOptions(
      includeErrorClass: false, // MediaEngineApi.g.swift đã có PigeonError
    ),
  ),
)
```

**Prefix enum `Scan*` / `Bloat*` / `Library*`** (không import cross-file Pigeon) + mapper zero-cost sang `BatchMediaType` / `CompressionPreset` ở Dart feature layer khi enqueue.

### 1.3 Bề mặt API đề xuất

```dart
enum ScanMediaKind { image, video, motionPhoto, livePhoto, rawStill, screenshot, unknown }
enum LibraryAccessLevel { notDetermined, denied, restricted, limited, authorized }
enum BloatBucketId {
  mostBloated,
  heavyVideosOver100Mb,
  rawOr48Mp,
  motionOrLive,
  screenshots,
  olderThanSixMonths,
}

class ScannedMediaItem { /* assetId, uri/localId, displayName, kind, sizeBytes,
  width, height, durationMs, createdAtEpochMs, isFavorite, isCloudOnly,
  albumName, mimeType, bloatScore, bucketFlags bitmask */ }

class LibraryScanSummary {
  /* totalItems, totalBytes, estimatedReclaimableBytes, scannedAtEpochMs,
     accessLevel, limitedSelectionCount? */
}

class ThumbnailRequest { String assetId; int maxEdgePx; /* default 256 */ }
class ThumbnailResult { String assetId; Uint8List? jpegBytes; int width; int height; }

class PreviewRequest {
  String assetId;
  ScanMediaKind kind;
  /* map to CompressionPreset via Dart — mirror BatchPreset names as ScanPreviewPreset */
  ScanPreviewPreset preset;
  int videoSampleDurationMs; // default 3000
}

class PreviewResult {
  String assetId;
  String? beforeDisplayPath;   // staged readable local path (image) or sample
  String? afterTempPath;       // compressed sample in aeroshrink_work/
  int originalSizeBytes;
  int compressedSizeBytes;
  double savedRatio;
  Compression-status mirror via ScanPreviewStatus { success, skippedNoGain, failed, cancelled }
  String? errorMessage;
}
```

| Interface | Methods | Vai trò |
| :--- | :--- | :--- |
| `@HostApi() MediaScannerHostApi` | `requestLibraryAccess()` → `LibraryAccessLevel`<br>`getLibraryAccessLevel()`<br>`openLimitedLibraryPicker()` *(iOS Limited / Android Photo Picker selected)* | Quyền thư viện + Limited Access UX |
| | `scanLibraryHeaders()` → `LibraryScanSummary` + đẩy item qua FlutterApi **hoặc** trả page đầu<br>`queryBucketPage(BloatBucketId, offset, limit, sortByBloatDesc)` → `List<ScannedMediaItem>` | Index metadata thuần + phân trang |
| | `computeLibraryHeadline()` → `(totalBytes, estimatedReclaimableBytes)` | Headline *"Library uses X GB — Reclaim ~Y GB"* |
| | `loadThumbnails(List<ThumbnailRequest>)` → `List<ThumbnailResult>` | Batch nhỏ ≤ 24/request, decode thumbnail OS |
| | `prepareBeforeAfterPreview(PreviewRequest)` → `PreviewResult`<br>`cancelPreview(String assetId)`<br>`cleanupPreviewTemps()` | Preview HW qua `AeroShrinkEngineContainer` dùng chung; **0** thay đổi `MediaEngineHostApi` |
| `@FlutterApi() MediaScannerProgressApi` | `onScanProgress(double 0..1, int itemsIndexed)`<br>`onAccessLevelChanged(LibraryAccessLevel)` | Tiến độ scan / đổi quyền lúc runtime |

**Wire-up:** `MainActivity.configureFlutterEngine` / `AppDelegate` đăng ký `MediaScannerHostApi` **song song** bridge Phase 1/2; dispose trong `cleanUpFlutterEngine` / `deinit` giống pattern hiện có.

**Enqueue Phase 2:** Dart `BloatRadarController` map `ScannedMediaItem` → `BatchItemInput` rồi gọi `BatchQueueHostApi.enqueueBatch` — **không** thêm method enqueue vào scanner API.

---

## 2. Chiến lược Fast Media Indexer & Bloat Score

### 2.1 Android — `ContentResolver` / `MediaStore` projection thuần
- **Scanner class:** `android/.../engine/scanner/MediaStoreHeaderIndexer.kt` (trong `engine/`, **không** import Activity/Fragment/Flutter).
- **Projection tối thiểu (Images + Video UNION logic):**  
  `_ID`, `_DATA`/`DATA` (chỉ khi cần legacy), `DISPLAY_NAME`, `MIME_TYPE`, `SIZE`, `WIDTH`, `HEIGHT`, `DATE_TAKEN`, `DATE_ADDED`, `DATE_MODIFIED`, `DURATION`, `BUCKET_DISPLAY_NAME`, `RELATIVE_PATH`, `IS_FAVORITE` (API 30+), `ORIENTATION`.
- **Zero full decode lúc scan:** Không `BitmapFactory`, không `ImageDecoder.decodeBitmap`, không mở `MediaExtractor` cho toàn thư viện. Motion Photo / screenshot / RAW suy ra từ `MIME_TYPE` + tên + (tuỳ chọn) cờ MediaStore / relative path `Screenshots/`, `RAW/`.
- **Cloud-only:** Không kích hoạt download; đánh dấu `isCloudOnly` nếu không đọc được size ổn định / volume offline (best-effort; không block scan).
- **Thumbnail:** `ContentResolver.loadThumbnail(uri, Size(edge, edge), null)` (API 29+) theo trang visible; LRU cache native **hoặc** Dart `MemoryImage` cache capped (xem §2.4).
- **Permission / Limited (Android 14+ Selected Photos Access):**
  - Manifest bổ sung: `READ_MEDIA_VISUAL_USER_SELECTED` (giữ `READ_MEDIA_IMAGES` / `READ_MEDIA_VIDEO` / legacy `READ_EXTERNAL_STORAGE maxSdk 32`).
  - Runtime: nếu user chọn partial → `accessLevel = limited`; chỉ index URI trong grant; CTA `openLimitedLibraryPicker()` mở hệ thống Photo Picker / `ACTION_PICK_IMAGES` (multi) để mở rộng selection **mà không** kéo `permission_handler` / `photo_manager`.
  - Bridge `MediaScannerBridge` (ngoài `engine/`) mới được giữ `Activity` ref yếu cho permission + picker intents — giống `TrashConfirmationHost`.

### 2.2 iOS — `PHAsset.fetchAssets` + `PHAssetResource` (không tải iCloud)
- **Scanner class:** `ios/Runner/Engine/Scanner/PhotoKitHeaderIndexer.swift`.
- `PHAsset.fetchAssets(with: options)` + enumerate trong `autoreleasepool`; đọc `pixelWidth/Height`, `duration`, `creationDate`, `mediaType/mediaSubtypes` (`.photoLive`, `.hdr`, screenshot subtype), `sourceType`.
- Size bytes: `PHAssetResource.assetResources(for:)` → `fileSize` / `originalFilename` — **`isNetworkAccessAllowed = false`** mọi request dữ liệu; nếu chỉ có cloud → `isCloudOnly = true`, vẫn giữ metadata để hiện trong Radar với badge “Cần tải về”.
- Thumbnail: `PHImageManager.requestImage` với `.fastFormat`, target ngắn, `deliveryMode = .fastFormat`, `resizeMode = .fast`, **networkAccessAllowed = false**.
- **Limited Photo Library:** `PHPhotoLibrary.authorizationStatus(for: .readWrite)` → `.limited` đã được Overnight/Commit xử lý; Phase 3 UI gọi `presentLimitedLibraryPicker` (via Bridge, không qua `engine/`) + lắng nghe `PHPhotoLibraryChangeObserver` → `onAccessLevelChanged` / soft rescan.

### 2.3 Công thức Bloat Score (deterministic, unit-testable thuần)
Triển khai **một lần ở Dart** (`lib/features/bloat_radar/bloat_score.dart`) trên metadata native trả về — native **không** cần nhân bản công thức (tránh drift). Native chỉ gửi số đo thô.

**Video:**
\[
bytesPerSecond = sizeBytes / \max(durationSec, 1.0)
\]
\[
hevcBaselineBps(resolution) = \text{lookup table (720p/1080p/4K/8K)} \quad\text{(offline constants)}
\]
\[
bloatScore_{video} = clamp(bytesPerSecond / hevcBaselineBps, 0, 100) \times 100
\]
*(điểm cao = lãng phí cao; clip 20s 4K60 200MB xếp trên clip dài bitrate thấp)*

**Ảnh:**
\[
bytesPerMegapixel = sizeBytes / \max(megapixels, 0.5)
\]
\[
bloatScore_{image} = normalize(bytesPerMegapixel) + bonuses
\]
- Bonus cố định (cộng điểm, clamp 0–100): PNG screenshot `+15`, `48MP+` `+10`, RAW mime `+20`, Motion/Live `+12` (payload video ẩn).

**Ước lượng reclaimable (headline):** với preset mặc định Smart Balance, áp hệ số tiết kiệm kỳ vọng theo kind (video ~0.70, JPEG lớn ~0.55, PNG screenshot ~0.75, Live/Motion extract ~0.85 payload) × `sizeBytes`, sau đó UI ghi rõ *"ước tính"* — Cloud Bill Killer dùng cùng nguồn khi chưa có số thực từ batch.

### 2.4 Smart Buckets (tab Home)
| Tab (EN / VI) | Predicate |
| :--- | :--- |
| Most Bloated / Béo phì nhất | Top N theo `bloatScore` desc (N=200 page) |
| Heavy Videos / Video >100MB | `kind=video && sizeBytes > 100MB` |
| 48MP / RAW | `megapixels ≥ 48` OR RAW mime/subtype |
| Motion / Live Photo | Motion Photo (Android) / `.photoLive` (iOS) |
| Screenshots / Ảnh chụp màn hình | Screenshot mime/path/subtype |
| Older than 6 months / Cũ hơn 6 tháng | `createdAt < now - 183d` |

Mỗi tab = query page `(offset, limit=60)` trên index đã cache trong memory (Dart `BloatIndexStore`) sau 1 lần scan header — **không** quét lại MediaStore mỗi lần đổi tab.

### 2.5 Phân trang + cache thumbnail chống OOM
- Grid Flutter: `GridView.builder` / sliver + `cacheExtent` vừa phải; **không** giữ `Uint8List` thumbnail ngoài viewport.
- `ThumbnailCacheController`: LRU cap **96** entries × max ~64 KB JPEG ≈ **≤ 6 MB** RAM cache Dart; dispose khi leave Home.
- Native `loadThumbnails`: tối đa **24** / batch, tuần tự trên background; Android recycle bất kỳ bitmap tạm; iOS `autoreleasepool` per item.
- Concurrency scan: **1** indexer job; hủy/rescan khi permission đổi.

### 2.6 Mục tiêu hiệu năng
| Metric | Target | Cách xác minh |
| :--- | :--- | :--- |
| Header scan 10k items | < 1.5 s | Device bench + log `scannedAt` delta; CI dùng fixture nhỏ + unit timing synthetic |
| Scroll | 60/120 fps | Widget test interaction + `PENDING_DEVICE_VERIFICATION` Instruments/Android GPU |
| Peak RAM indexer+grid | << 250 MB budget | Không decode full-res |

---

## 3. Minimal 3-Tap UI, Before/After Preview & Cloud Bill Killer

### 3.1 Cấu trúc Flutter feature (thay `EngineDebugScreen` làm `home`)
```
lib/
  features/
    bloat_radar/          # Home buckets, selection, headline
    shrink_flow/          # Tap 2 presets + Tap 3 Shrink / Overnight toggle
    preview/              # Before/After slider + telemetry badge
    cloud_bill/           # Offline savings math + completion counter
    safety_net/           # 30-Day History (BatchQueueHostApi)
    permissions/          # Denied / Limited empty states
  l10n/                   # en + vi ARB (flutter gen-l10n, SDK only)
  app/aeroshrink_app.dart # routes, theme light/dark + bedside pure black hook
```
Debug screens Phase 1/2 **giữ** sau hidden gesture / debug flag — không xóa capability audit.

### 3.2 3-Tap Flow
1. **Tap 1:** Chọn Smart Bucket **hoặc** drag-to-select trên grid + CTA **"Select all > 50 MB"** trong bucket hiện tại.
2. **Tap 2:** 3 preset rõ (`Max Clarity` / `Smart Balance [Recommended]` / `Ultra Save`); advanced (format, max dimension, mute, target size) trong panel bánh răng collapse.
3. **Tap 3:** **Shrink Now** → `enqueueBatch(trigger: manual, autoCommitToGallery: true, stripPrivacyMetadata: false)`; optional toggle Overnight / Bedside gọi API Phase 2 đã có.

**Drag-to-select:** `Listener`/`RawGestureDetector` thuần Flutter — long-press vào chế độ chọn, kéo cập nhật `Set<String> selectedIds`; **0** package gesture thêm.

### 3.3 Before/After Slider (Flutter thuần + temp lifecycle)
- **Ảnh:** `Stack` + `CustomPaint` clip width theo drag `0..1`; hai `Image.file` / `Image.memory` (before = original staged hoặc full-res downsampled path; after = `PreviewResult.afterTempPath`). Zoom/pan: `InteractiveViewer` đồng bộ transform hai lớp.
- **Video (3 s):** `MediaScannerHostApi.prepareBeforeAfterPreview`:
  1. Stage sample ≤ 3000 ms vào `aeroshrink_work/preview_<assetId>_src.*` bằng `MediaExtractor`/`AVAssetReader` **không** FFmpeg.
  2. Nén qua **cùng** `HardwareVideoCompressor` trong `AeroShrinkEngineContainer` (mutex video = 1 — nếu batch đang chạy → trả lỗi trung thực `hardwareEncoderBusy` / disable Preview button).
  3. Playback: ưu tiên **PlatformView/Texture mỏng** tái sử dụng Media3 ExoPlayer (đã có trong APK) / AVPlayer → **+0 MB** dependency. Chỉ cân nhắc `video_player` nếu Architect duyệt sau khi đo APK delta và còn headroom < 15 MB.
- Telemetry badge: `14.2 MB → 2.1 MB (−85%)` từ `PreviewResult`.
- **Cleanup bắt buộc:** `dispose` route / đổi preset / `WillPopScope` → `cancelPreview` + `cleanupPreviewTemps()` + xóa path local; **không** `autoCommitToGallery`; quét orphan startup Phase 1 vẫn bảo hiểm.

### 3.4 Cloud Bill Killer (100% offline)
- File: `lib/features/cloud_bill/cloud_savings_calculator.dart`.
- Input: `bytesSaved` (ước tính trước batch **hoặc** `totalBytesSaved` từ `BatchJobSnapshot` sau hoàn thành).
- Bảng giá cấu hình offline (constants, có thể chỉnh locale):
  - iCloud: bậc 50 GB / 200 GB (USD + VND niêm yết nội bộ, ghi chú “ước tính công khai, không gọi mạng”).
  - Google One: bậc 100 GB / 200 GB tương tự.
- Output: `annualLow`–`annualHigh` theo tỷ lệ GB tiết kiệm / GB gói; UI completion: animated counter GB + chuỗi *"Saves ~X–Y VND / ~$A–$B/yr"*.
- **Không** analytics SDK, **không** HTTP.

### 3.5 Completion + Safety Net
- Primary CTA: **"Move Originals to Trash (30-Day Safe Recovery)"** → `requestTrashOriginals(jobId)` (Phase 2).
- Tab/sheet **30-Day Safety Net History:** `listSafetyNetHistory` + drill-down `listSafetyNetMappings`; hiển thị ngày còn lại = `trashExpiresAtEpochMs - now`.
- Tiến độ batch: subscribe `BatchQueueProgressApi` streams đã có trong `BatchQueueRepository`.

### 3.6 Localization & Theme
- `flutter: generate: true` + `lib/l10n/app_en.arb` / `app_vi.arb` (SDK `flutter_localizations`) — **không** `intl` version pin ngoài SDK nếu tránh được.
- Light / Dark Material 3 (giữ seed hiện có); Bedside pure-black route tái sử dụng `BedsideModeStatus` Phase 2.

---

## 4. Micro-fix ghi sổ từ R03-Q (`AndroidGalleryCommitter`)

### 4.1 Hiện tượng đã ghi trong R03-Q
4 JPEG nguồn thiếu EXIF `DateTimeOriginal` → sau `IS_PENDING = 0` MediaStore rescan ghi đè `DATE_TAKEN` → UI/`datetaken = NULL` dù committer đã set `DATE_TAKEN` trên row.

### 4.2 Sửa đề xuất (Library mode only)
Trong `AndroidGalleryCommitter.commitScopedStorageApi29Plus` / legacy path, **sau** copy bytes thành công và **trước** `publishPendingRow(..., IS_PENDING=0)`:
1. Nếu `mediaType == IMAGE` và output MIME là JPEG (hoặc HEIC nếu ExifInterface ghi được) **và** library mode (`stripPrivacyMetadata == false` — truyền thêm flag vào `GalleryCommitRequest` từ coordinator; mặc định `false` cho batch thư viện).
2. Mở `ExifInterface` trên file temp **hoặc** `ParcelFileDescriptor` của `insertedUri`.
3. Nếu thiếu `TAG_DATETIME_ORIGINAL` (và ideally `TAG_DATETIME`): format `effectiveDateTakenMs` → `yyyy:MM:dd HH:mm:ss` timezone local thiết bị; `setAttribute` + `saveAttributes()`.
4. **Không** ghi khi `stripPrivacyMetadata == true` (Share Sheet Phase 4) — tránh mâu thuẫn privacy.
5. Không invent GPS; chỉ timestamp.

### 4.3 Test
- Thêm case trong `AndroidGalleryCommitterTest` (Robolectric): JPEG temp **không** có EXIF → sau commit, fake port/`ExifInterface` trên file khẳng định `DateTimeOriginal` = `effectiveDateTakenMs`.
- Case phủ định: đã có `DateTimeOriginal` → không ghi đè.
- Case privacy strip flag → không inject.
- Chạy full `:app:testDebugUnitTest` — **không phá 74 test cũ** (kỳ vọng **74 + N mới**).

iOS: PhotoKit `creationDate` đã set rõ trong `IOSGalleryCommitter` — **không** cần micro-fix trừ khi audit thiết bị phát hiện lệch (ghi `N/A` trừ khi evidence mới).

---

## 5. Kỷ luật Dependency & Dung lượng (`armeabi-v7a` = 14.06 MiB / trần 15 MB)

### 5.1 Baseline
- `app-armeabi-v7a-release.apk` = **14,737,854 B (14.06 MiB)** — headroom ≈ **0.94 MiB** tới 15 MB.
- Cấm: FFmpeg, `photo_manager`, `permission_handler` nặng, analytics, `cached_network_image`, ORM mới, Room.

### 5.2 Dependency dự kiến thêm
| Thành phần | Quyết định | Ước tính APK |
| :--- | :--- | :--- |
| Pigeon gen `media_scanner_api` | Code only | **~0 KB** |
| Android MediaStore / Photo Picker | SDK | **0** |
| iOS PhotoKit / PHImageManager | System | **0** |
| Flutter `gen-l10n` + `flutter_localizations` (SDK) | Cho phép | **~0–50 KB** strings |
| `cupertino_icons` / `file_picker` | Giữ nguyên (file_picker vẫn debug) | **0 thêm** |
| `video_player` / gesture packages | **Mặc định KHÔNG** — playback qua Media3/AVPlayer sẵn có | **0** |
| Gradle mới | **Không** thêm artifact | **0** |
| Pod mới | **Không** | **0** |

**Tổng ước tính tăng APK release `armeabi-v7a`:** **≤ +0.15 MiB** (chủ yếu Dart AOT UI + l10n). Trần an toàn nội bộ: fail CI nếu split APK ≥ **14.90 MiB** trước khi merge.

### 5.3 Kế hoạch kiểm thử (đăng ký đủ)
**Dart**
- `test/features/bloat_radar/bloat_score_test.dart`
- `test/features/cloud_bill/cloud_savings_calculator_test.dart`
- Widget: 3-Tap flow, drag-select, Before/After slider, empty/denied/limited, EN/VI load
- `flutter analyze` + `flutter test`

**Android JVM**
- `MediaStoreHeaderIndexerTest` (projection parsing / bucket flags với fake cursor)
- `AndroidGalleryCommitterTest` + micro-fix EXIF cases
- Full `:app:testDebugUnitTest` (74 + mới)

**iOS XCTest**
- `PhotoKitHeaderIndexerTests` (mock/stub resources, limited auth branches, no-network flags)
- Đăng ký **đầy đủ** file + target membership trong `ios/Runner.xcodeproj/project.pbxproj` (bài học R02/R03-Q)
- Full suite hiện tại **64/64** phải giữ xanh + tests mới

**Device (ghi `PENDING_DEVICE_VERIFICATION` nếu không có máy)**
- Scan thư viện thật ≥ 1k / ideally 10k items — đo ms
- Limited Access Android 14 + iOS Limited picker
- Preview ảnh + video 3s + xác nhận 0 file gallery / 0 orphan temp
- Shrink Now → Trash → Safety Net card
- Đo lại `app-armeabi-v7a-release.apk` size

---

## 6. Bản đồ file dự kiến (khi được duyệt — CHƯA tạo ở bước này)

| Action | Path | Purpose |
| :--- | :--- | :--- |
| CREATED | `pigeons/media_scanner_api.dart` | Hợp đồng Discovery / Preview |
| CREATED | `lib/core/generated/media_scanner_api.g.dart` | Pigeon Dart |
| CREATED | `android/.../bridge/MediaScannerApi.g.kt` + `MediaScannerBridge.kt` | Bridge + permission/picker |
| CREATED | `android/.../engine/scanner/MediaStoreHeaderIndexer.kt` | Header-only indexer |
| CREATED | `ios/Runner/Bridge/MediaScannerApi.g.swift` + `MediaScannerBridge.swift` | Bridge |
| CREATED | `ios/Runner/Engine/Scanner/PhotoKitHeaderIndexer.swift` | Header-only indexer |
| CREATED | `lib/features/bloat_radar/**`, `shrink_flow/**`, `preview/**`, `cloud_bill/**`, `safety_net/**`, `l10n/**` | UI thương mại |
| MODIFIED | `lib/main.dart`, `lib/app/aeroshrink_app.dart` | DI + home 3-Tap |
| MODIFIED | `MainActivity.kt`, `AppDelegate.swift` | setUp scanner API |
| MODIFIED | `AndroidManifest.xml`, `Info.plist` (copy nếu cần) | `READ_MEDIA_VISUAL_USER_SELECTED` / usage strings |
| MODIFIED | `AndroidGalleryCommitter.kt` (+ request flag) | Micro-fix EXIF |
| MODIFIED | `project.pbxproj` | Đăng ký Swift sources + XCTests |
| CREATED | `report/R04_bloat_radar_ui_preview.md` | Audit sau khi implement |

**Không sửa:** `pigeons/media_engine_api.dart`, `pigeons/batch_queue_api.dart`.

---

## 7. Thứ tự triển khai đề xuất (sau khi Architect APPROVE)

1. Pigeon `media_scanner_api.dart` → generate → wire MainActivity/AppDelegate (compile xanh).
2. Android/iOS header indexers + permission/limited + Dart Bloat Score/Buckets + unit tests.
3. Micro-fix EXIF + Robolectric (chốt sổ R03-Q sớm trong PR).
4. Flutter Home grid + selection + 3-Tap + l10n EN/VI.
5. Preview slider + temp cleanup + Cloud Bill Killer + Completion/Trash/Safety Net.
6. XCTest/pbxproj + JVM + `flutter test` + measure release APK → viết `report/R04_bloat_radar_ui_preview.md`.

---

## 8. Rủi ro & quyết định cần Architect chốt

| # | Rủi ro / Quyết định | Đề xuất mặc định (chuyên gia miền) |
| :--- | :--- | :--- |
| A | Playback video preview vs headroom 15 MB | Texture/ExoPlayer/AVPlayer có sẵn — **cấm** thêm `video_player` trừ khi đo và được duyệt |
| B | Bloat Score native vs Dart | **Dart-only** scoring để 1 nguồn sự thật + test nhanh |
| C | Scan đẩy streaming vs one-shot summary | One-shot index vào memory + `onScanProgress`; page từ RAM (10k metadata ≈ vài MB) |
| D | `GalleryCommitRequest.stripPrivacyMetadata` | Thêm field bool mặc định `false` — **không** đụng Pigeon batch contract |
| E | Giữ Engine Debug làm secondary route | Có — `home` = Bloat Radar; debug qua hidden entrance |

---

## 9. Definition of Done (Phase 3)

- [ ] `media_engine_api.dart` & `batch_queue_api.dart` vẫn **0 bytes diff**
- [ ] Indexer metadata-only; Limited Access Android 14+ / iOS Limited có UX đầy đủ
- [ ] 3-Tap + Preview cleanup + Cloud Bill offline + Safety Net nối Phase 2
- [ ] EXIF `DateTimeOriginal` inject khi thiếu (library mode) + tests
- [ ] `armeabi-v7a` release vẫn **< 15 MB** (mục tiêu nội bộ ≤ 14.90 MiB)
- [ ] Dart + Android JVM + iOS XCTests (pbxproj) xanh; audit `report/R04_bloat_radar_ui_preview.md` theo `docs/REPORT_TEMPLATE.md`

---

**STOP — Chờ Principal Architect phê duyệt Implementation Plan này trước khi tạo/sửa bất kỳ file source/config nào.**
