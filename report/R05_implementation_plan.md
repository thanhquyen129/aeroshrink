# Implementation Plan: [R05] — Phase 3 (T3.4): Zero-Trash Share Sheet, Anti-Recompression Presets & 1-Tap Privacy Stripper

> **Author:** Dev AI (Antigravity)  
> **For Approval by:** Principal Architect  
> **Date:** 2026-12-05  
> **Prompt Target:** `prompts/05_phase3_zero_trash_share_sheet.md`  
> **Status:** `ANDROID_SHARE_IMPLEMENTED` *(iOS Share Extension pending separate prompt)*  
> **Baseline Commit:** `625f754` (`docs(r04.1): record CI green Run 47390776384 (68 XCTests) for UX polish` — working tree clean; R04.1 verification already committed)  
> **Size Baseline:** `app-armeabi-v7a-release.apk` = **14.67 MiB** / internal ceiling **14.90 MiB** → headroom **0.23 MiB**

---

## 0. Mục tiêu thương mại & Phạm vi Prompt 05

Tích hợp AeroShrink vào **OS Share Sheet** để người dùng chọn ảnh/video từ Gallery / File Manager → chọn AeroShrink → 1-tap preset chống recompress → chuyển thẳng sang Zalo / WhatsApp / Messenger / Gmail / cổng chính phủ với **1-Tap Strip GPS** (mặc định BẬT) và **Zero-Trash** (không bao giờ ghi bản nén vào Gallery/Photos).

| Trong phạm vi | Ngoài phạm vi (cắt rõ → Prompt 06+) |
| :--- | :--- |
| Android Transparent `ShareCompressActivity` + native bottom sheet (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`) | Lifetime Paywall / IAP |
| iOS `ShareExtension` thuần Swift/UIKit (`Peak RAM < 90 MB`) | Gỡ `file_picker` / `cupertino_icons` / Debug Panels (Prompt 06) |
| Anti-recompress presets + Custom Target Size | Overnight Bedside OLED polish sâu hơn |
| Privacy strip mặc định ON + vá lỗ `skippedNoGain` + GPS | Flutter “Share History” UI đầy đủ trong app chính (optional later) |
| FileProvider / App Groups temp share + TTL sweep | Analytics / remote config |

**Subagent assignment (khi được duyệt code):** `android-media-engineer` + `ios-media-engineer` + `qa-stress-auditor`.

---

## 1. Hợp đồng Pigeon & Cô lập kiến trúc (ĐIỂM DUYỆT #4)

### 1.1 Bất biến hợp đồng — `0 bytes diff` (BẮT BUỘC)

| File | Diff cho phép |
| :--- | :--- |
| `pigeons/media_engine_api.dart` | **`0 bytes`** |
| `pigeons/batch_queue_api.dart` | **`0 bytes`** |
| `pigeons/media_scanner_api.dart` | **`0 bytes`** |
| Generated `*.g.dart` / `*.g.kt` / `*.g.swift` cho 3 API trên | **`0 bytes`** (không regenerate) |

**Lý do:** Share Sheet là **entry point native độc lập** (Android Activity / iOS Share Extension). Luồng nén tái sử dụng trực tiếp lõi `engine/` đã khóa bởi Phase 1–2; **không** đi qua Flutter MethodChannel/Pigeon trong hot path mở sheet (`< 0.5s`).

### 1.2 Cầu nối app chính ↔ Share (quyết định đề xuất)

**Phương án chốt đề xuất: KHÔNG thêm Pigeon mới trong Prompt 05.**

| Nhu cầu | Giải pháp không-Pigeon |
| :--- | :--- |
| Đếm “đã chia sẻ hôm nay” / telemetry local | `SharedPreferences` (Android) / `UserDefaults(suiteName: App Group)` (iOS) — đọc optional sau từ MainActivity/AppDelegate nếu UI cần badge; **không** bắt buộc UI Flutter trong R05 |
| Handoff video 4K iOS Extension → Main App | URL scheme `aeroshrink://share-handoff/<token>` + file trong App Group container (xem §3) |
| Đọc lịch sử Safety Net / Batch | Đã có `BatchQueueHostApi` — **không** dùng cho Share Sheet (Share không commit Gallery) |

**Phương án dự phòng (chỉ nếu Architect yêu cầu badge Flutter ngay R05):** tạo `pigeons/share_sheet_api.dart` độc lập với `includeErrorClass: false` (cùng pattern `batch_queue_api` / `media_scanner_api`) — **Host API tối thiểu** `getShareSessionStats()` / không đụng 3 hợp đồng cũ. Mặc định plan này **không** tạo file đó.

### 1.3 Engine / UI Isolation (Iron Rule 2)

| Layer | Được phép | Cấm |
| :--- | :--- | :--- |
| `engine/` (Kotlin/Swift) | Nén, metadata, StorageGuard, staging I/O thuần file/URI stream | `Activity`, `Fragment`, Flutter, `UIViewController`, SwiftUI |
| Android `share/` package (ngoài `engine/`) | `ShareCompressActivity`, Bottom Sheet views, `FileProvider`, Intent chooser | Import Flutter Embedding / khởi động `FlutterEngine` |
| iOS `ShareExtension/` target | `UIViewController`, `NSExtensionContext`, UIKit sheet | Flutter engine / `FlutterViewController` / import `Runner` Flutter plugins |
| Share pipeline helper | Gọi `PerceptualImageCompressor` / `HardwareVideoCompressor` / `MetadataHandler` / `StorageGuard` | Gọi `AndroidGalleryCommitter` / `IOSGalleryCommitter` / `MediaStore.insert` / `PHAssetChangeRequest` |

---

## 2. Kiến trúc Android Share Sheet (ĐIỂM DUYỆT #1)

### 2.1 Entry: Transparent Activity — không cold-boot Flutter

```
Gallery / Files / Chrome
        │ ACTION_SEND | ACTION_SEND_MULTIPLE
        │ mime: image/* | video/*
        ▼
ShareCompressActivity  (Theme.Translucent.NoTitleBar | NoDisplay→BottomSheet)
        │  process may already be warm; NEVER create FlutterEngine
        ▼
Native Bottom Sheet (XML + AppCompat Dialog / custom slide-up Panel)
        │  presets + Strip GPS toggle (default ON)
        ▼
SharePipeline (Kotlin, ngoài engine/)
        │  stage → compress/strip → FileProvider URI
        ▼
Intent.createChooser(ACTION_SEND*) + FLAG_GRANT_READ_URI_PERMISSION
        │
        ▼
Destination app (Zalo / WA / Gmail …)
```

**Manifest (dự kiến thêm vào `AndroidManifest.xml`):**

```xml
<activity
    android:name=".share.ShareCompressActivity"
    android:exported="true"
    android:excludeFromRecents="true"
    android:finishOnTaskLaunch="false"
    android:launchMode="singleTask"
    android:theme="@style/Theme.AeroShrink.ShareTranslucent"
    android:taskAffinity="">
  <intent-filter>
    <action android:name="android.intent.action.SEND" />
    <category android:name="android.intent.category.DEFAULT" />
    <data android:mimeType="image/*" />
    <data android:mimeType="video/*" />
  </intent-filter>
  <intent-filter>
    <action android:name="android.intent.action.SEND_MULTIPLE" />
    <category android:name="android.intent.category.DEFAULT" />
    <data android:mimeType="image/*" />
    <data android:mimeType="video/*" />
  </intent-filter>
</activity>

<provider
    android:name="androidx.core.content.FileProvider"
    android:authorities="${applicationId}.sharefileprovider"
    android:exported="false"
    android:grantUriPermissions="true">
  <meta-data
      android:name="android.support.FILE_PROVIDER_PATHS"
      android:resource="@xml/aeroshrink_share_file_paths" />
</provider>
```

- **Theme:** `Theme.Translucent.NoTitleBar` (platform) + dim — **không** Material Components library mới.
- **UI:** XML layout + `Dialog`/`PopupWindow` slide-up tự viết (0 dependency UI). Không `share_plus` / `receive_sharing_intent`.
- **Mở `< 0.5s`:** Activity chỉ inflate bottom sheet + parse Intent URI list trên main thread ≤ vài ms; compression chạy `Dispatchers.IO` sau khi user chọn preset (hoặc auto-apply preset mặc định “Chat HD” nếu Architect duyệt 1-tap nhanh hơn).

### 2.2 Nhận URI: Gallery `content://` **và** SAF Document URI (folder ẩn)

| Nguồn | Ví dụ URI | Chiến lược đọc |
| :--- | :--- | :--- |
| MediaStore Gallery | `content://media/external/images/media/…` | `ContentResolver.openInputStream` + MIME từ `getType` |
| Photo Picker | `content://media/picker/…` | Giống trên; giữ grant trong lifecycle Activity |
| SAF / Files (folder ẩn `.nomedia`, Downloads, USB) | `content://com.android.externalstorage.documents/document/…` | **Bắt buộc** `openInputStream` / `AssetFileDescriptor`; **không** giả định path filesystem; không yêu cầu `READ_MEDIA_*` nếu Intent đã grant |
| `file://` (hiếm, legacy) | `file:///storage/…` | Chỉ chấp nhận nếu `File.canRead()` trong sandbox/grant; ngược lại fail sạch |

**Staging bắt buộc** vào:

```
cacheDir/aeroshrink_work/share_staging/<sessionId>/<index>.<ext>
```

- Copy stream 64 KiB buffer (reuse pattern `AndroidGalleryCommitter.copyStream64K`).
- Giữ `DisplayName` + MIME từ `OpenableColumns` khi có.
- `StorageGuard.checkPreflight(totalStagedBytes)` trước khi nén; abort `insufficientStorage`.
- **Max concurrency Share Sheet:** 1 video **hoặc** ≤ 3 images (Iron Rule 3) — queue tuần tự trong session.

### 2.3 Preset Anti-Recompression (map vào engine hiện có)

| UI Preset | Engine mapping | Ghi chú |
| :--- | :--- | :--- |
| **Zalo HD Sharp** (default) | Image: `smartBalance` / maxEdge ≤ 1920 JPEG; Video: 1080p30 HEVC→H.264 fallback, bitrate planner “chat sharp” | Ưu tiên sắc nét trước khi Zalo nén lại |
| **WhatsApp (≤ 16 MB)** | `targetSize` + `targetSizeBytes = 16 * 1024 * 1024` | Iron Rule 4: targetSize **không** smart-skip vì vượt cap |
| **Messenger / Gmail (≤ 25 MB)** | `targetSize` + `25 MiB` | Cùng nhánh |
| **ID / Gov Form (≤ 100 KB / ≤ 200 KB)** | `targetSize` + `102400` hoặc `204800` + JPEG | Toggle 100/200 trên sheet |
| **Custom Target Size** | `targetSize` + user KB/MB | Validate `> 0` |
| **Chat / Email image quick** | Alias UI → Zalo HD / Gmail tùy tab | Không thêm enum Pigeon |

`stripPrivacyMetadata = true` **mặc định ON** trên Share Sheet (có thể tắt 1-tap).  
`muteAudio` mặc định `false` (trừ khi Architect muốn mute cho form — mặc định giữ audio).

### 2.4 Zero-Trash commit path + FileProvider

```
share_staging/  →  compress/strip →  share_out/<sessionId>/out_N.*
                                         │
                                         ▼
                              FileProvider.getUriForFile(...)
                                         │
                                         ▼
                    Intent.ACTION_SEND / SEND_MULTIPLE + ClipData
                    FLAG_GRANT_READ_URI_PERMISSION
                    (optional FLAG_GRANT_WRITE_URI_PERMISSION = KHÔNG)
```

**Cấm tuyệt đối:**

- `MediaStore.insert` / `ContentValues` IS_PENDING gallery write  
- `MediaScannerConnection.scanFile` trên `share_out`  
- Ghi vào `DCIM/` / `Pictures/`  
- Trả `file://` URI thô cho app ngoài (bắt buộc `content://` FileProvider)

**`@xml/aeroshrink_share_file_paths`:** chỉ expose `cache-path` name=`share_out` path=`aeroshrink_work/share_out/` (không expose toàn bộ cache).

### 2.5 Dọn rác `share_out/` + TTL (tránh xóa trước khi chat app đọc)

| Thời điểm | Hành vi |
| :--- | :--- |
| Sau `startActivity(chooser)` | **Không** xóa ngay `share_out` session hiện tại |
| `onActivityResult` / `ActivityResultLauncher` chooser return | Schedule xóa session sau **TTL_SHARE_MS = 15 phút** (Alarm/Handler) — đủ để Zalo/WA đọc URI |
| `onDestroy` / process death | Để file; dựa vào sweep |
| Startup `MainActivity` + `ShareCompressActivity.onCreate` | `ShareTempSweeper.sweep(maxAge = 24h)` trên `share_staging/` + `share_out/` **trừ** session đang active |
| User Cancel sheet | Xóa ngay staging + out của session (chưa cấp URI cho app ngoài) |

Reuse / extend `StorageGuard.sweepOrphanedTempFiles` với prefix filter `share_staging` / `share_out` **hoặc** helper `ShareTempSweeper` ngoài `engine/` gọi API public của `StorageGuard` — **không** phá contract cleanup 24h hiện có của batch queue.

### 2.6 Package structure (Android) — file dự kiến

| Path | Vai trò |
| :--- | :--- |
| `…/share/ShareCompressActivity.kt` | Intent parse + bottom sheet host |
| `…/share/ShareBottomSheetController.kt` | UI presets / toggle / progress |
| `…/share/SharePipeline.kt` | Stage → compress/strip → out paths (orchestration) |
| `…/share/ShareUriStager.kt` | SAF + MediaStore stream copy |
| `…/share/ShareTempSweeper.kt` | TTL + orphan sweep |
| `…/share/SharePreset.kt` | Enum UI → CompressionRequest factory |
| `res/layout/share_bottom_sheet.xml` | UI thuần XML |
| `res/xml/aeroshrink_share_file_paths.xml` | FileProvider paths |
| `res/values/styles.xml` (+ strings) | Translucent theme + EN/VI labels tối thiểu |

Engine reuse qua `AeroShrinkEngineContainer` (applicationContext) — **không** duplicate compressor instances.

---

## 3. Kiến trúc iOS Share Extension (ĐIỂM DUYỆT #2)

### 3.1 Target & bundle

| Item | Value |
| :--- | :--- |
| Product Name | `ShareExtension` |
| Bundle ID | `com.tbapp.aeroshrink.ShareExtension` |
| Deployment | Đồng bộ Runner (`IPHONEOS_DEPLOYMENT_TARGET`) |
| UI | **UIKit only** (`UIViewController` + simple stack of preset buttons) |
| Flutter | **0** — không embed Flutter.framework trong Extension |

### 3.2 Tái sử dụng Engine với trần RAM `< 90 MB`

**Nguyên tắc biên dịch chung:** các file Swift dưới `ios/Runner/Engine/{Image,Video,Metadata,Common}` được **thêm vào target membership** của `ShareExtension` **chỉ khi** chúng **không** phụ thuộc PhotosUI / BatchQueue / Flutter Bridge.

| Module | ShareExtension | Ghi chú |
| :--- | :--- | :--- |
| `PerceptualImageCompressor` | ✅ | `ImageConcurrencyLimiter(maxNominalPermits: 1)`; cap `maxDimensionPx ≤ 2560` |
| `MetadataHandler` (+ `rewriteImageFileWithPrivacyApplied`) | ✅ | Privacy strip + skippedNoGain path |
| `HardwareVideoCompressor` + `VideoBitratePlanner` + `VideoConcurrencyGate` | ⚠️ Có điều kiện | Chỉ khi peak ước lượng an toàn; xem handoff |
| `StorageGuard` / `ThermalMonitor` | ✅ | Work dir trỏ App Group container hoặc extension `tmp` |
| `BatchQueue*` / `IOSGalleryCommitter` / Bridges / Scanner | ❌ | Không link vào Extension |

**Anti-OOM ảnh (bắt buộc):**

- Mọi vòng lặp file bọc `autoreleasepool { … }`  
- Decode qua `CGImageSourceCreateThumbnailAtIndex` / compressor hiện có (không `UIImage(data:)` full decode)  
- Concurrency images = **1** trong Extension (R01 note: Share Sheet không dùng 3 slot)

**Video 4K lớn — chiến lược 2 tầng (đề xuất chốt):**

1. **In-Extension stream** nếu `estimatedPeakRss < 75 MB` heuristic (duration × buffer budget + resolution): `AVAssetReader`/`AVAssetWriter` low buffer như engine hiện có + `stripPrivacyMetadata`.  
2. **Handoff App Groups** nếu vượt heuristic / lỗi memory warning / file > ngưỡng (ví dụ `> 80 MB` hoặc 4K60 > 15s):  
   - Copy/move staged input → `group.com.tbapp.aeroshrink/share_handoff/<token>/`  
   - `extensionContext.open(URL(string: "aeroshrink://share-handoff/<token>")!)`  
   - Main app (`AppDelegate` / dedicated `ShareHandoffViewController` **native UIKit overlay**, không full Flutter Bloat Radar) chạy compress + `UIActivityViewController`  
   - `defer` / completion handler xóa handoff + `share_out`

### 3.3 Cấu hình Xcode / entitlements / Info.plist

**`ios/ShareExtension/Info.plist`:**

```xml
NSExtension
  NSExtensionPointIdentifier = com.apple.share-services
  NSExtensionPrincipalClass = $(PRODUCT_MODULE_NAME).ShareViewController
  NSExtensionAttributes
    NSExtensionActivationRule (dictionary — KHÔNG dùng TRUEPREDICATE lên App Store):
      NSExtensionActivationSupportsImageWithMaxCount = 10
      NSExtensionActivationSupportsMovieWithMaxCount = 3
      NSExtensionActivationSupportsFileWithMaxCount = 10
```

**Entitlements (cả Runner + ShareExtension):**

```
com.apple.security.application-groups = [ group.com.tbapp.aeroshrink ]
```

**`project.pbxproj` work:**

- PBXNativeTarget `ShareExtension` (app_extension)  
- Embed Foundation Extension in Runner `Embed App Extensions` build phase  
- Shared Engine `.swift` file refs → multi-target membership  
- `CODE_SIGN_ENTITLEMENTS` cho Debug/Release  
- Scheme: giữ `Runner` làm scheme CI; Extension build như dependency embed

### 3.4 CI GitHub Actions `macos-latest` (`--no-codesign`)

Pipeline hiện tại (`.github/workflows/ci_verify.yml`):

1. `flutter build ios --simulator --no-codesign`  
2. `pod install`  
3. `xcodebuild test -workspace … -scheme Runner … CODE_SIGNING_ALLOWED=NO`

**Bổ sung bắt buộc trong Prompt 05 (sau khi Architect duyệt):**

| Kiểm tra | Kỳ vọng |
| :--- | :--- |
| `flutter build ios --simulator --no-codesign` | Vẫn xanh; Extension được compile & embed |
| `xcodebuild build -workspace ios/Runner.xcworkspace -scheme Runner -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` | ShareExtension target builds |
| `xcodebuild test … -only-testing:RunnerTests` | **≥ 68** existing + **new** Share/Metadata strip tests xanh |
| Optional | `-only-testing:ShareExtensionTests` nếu tách target test (ưu tiên gắn test engine-facing vào `RunnerTests` để tránh phức tạp codesign CI) |

App Groups trên Simulator với `CODE_SIGNING_ALLOWED=NO`: dùng shared container path fallback (`FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:) ?? temporaryDirectory/AeroShrinkGroupFallback`) — đã có pattern fallback DB trong `AeroShrinkEngineContainer`.

---

## 4. Vá lỗ `stripPrivacyMetadata == true` + `skippedNoGain` (ĐIỂM DUYỆT #3)

### 4.1 Gốc vấn đề (ghi sổ R01 §7.2)

Iron Rule 4: khi **không** phải `targetSize` và `savedRatio < 0.10`, compressor **xóa temp** và trả `skippedNoGain` với `outputTempPath = null`.  
Nếu Share Sheet lúc đó forward **file gốc**, GPS/camera **bị lộ** dù user đã bật Strip GPS.

### 4.2 Luồng SharePipeline tường minh (Android + iOS)

```
compress(request with stripPrivacyMetadata = userToggle)
        │
        ├─ SUCCESS → dùng outputTempPath (đã bị strip bởi MetadataHandler trong engine)
        │
        ├─ skippedNoGain && stripPrivacy == false
        │     → share bản staged gốc (không strip)  [hiếm trên Share vì default ON]
        │
        ├─ skippedNoGain && stripPrivacy == true     ← LỖ HỔNG R01 — BỊT Ở ĐÂY
        │     → PrivacyPassthroughRewrite:
        │         copy staged → share_out/clean.*
        │         MetadataHandler strip-only (KHÔNG re-encode perceptual)
        │         validate header + assert GPS tags absent
        │         share clean file
        │
        ├─ targetSize path: engine đã không skip khi cần đạt cap;
        │     nếu original <= target && stripPrivacy → engine R01 đã buộc rewrite
        │     (verify regression test vẫn giữ)
        │
        └─ failed / cancelled → UI lỗi trung thực; cleanup staging; không share
```

### 4.3 API strip-only (không giảm chất lượng ảnh)

| Platform | Cơ chế |
| :--- | :--- |
| **iOS** | Reuse sẵn `MetadataHandler.rewriteImageFileWithPrivacyApplied(source:dest:stripPrivacyMetadata:true, pixelsAlreadyOriented:)` — `CGImageDestinationCopyImageSource` (passthrough pixels) |
| **Android** | Thêm `MetadataHandler.rewriteFileWithPrivacyApplied(source, dest)` (public): byte-copy file rồi `applyMetadata(…, stripPrivacyMetadata=true, pixelsAlreadyOriented=false)` + `stripJpegPrivacySegments` cho JPEG; HEIC/WebP: copy + ExifInterface null-out tags hỗ trợ được; nếu container không strip được GPS → fail sạch **không** share gốc |
| **Video** | `skippedNoGain` + stripPrivacy: **không** mux passthrough thiếu metadata API ổn định → chạy nhánh encode ngắn với cùng resolution/bitrate ≈ source **chỉ để** ghi metadata array rỗng (iOS) / strip location atoms (Android Media3) **hoặc** nếu detect “no GPS/location in source” thì cho phép share staged copy. Prefer: gọi compressor với flag nội bộ `forcePrivacyRewriteEvenIfNoGain` **chỉ từ SharePipeline** (không đổi Pigeon; parameter nội bộ Kotlin/Swift request DTO mirror) |

**Đề xuất chốt video:** thêm parameter nội bộ engine (không Pigeon) `privacyPassthroughOnNoGain: Boolean = false` trên request DTO native mirror — SharePipeline set `true`. Khi smart-skip sắp fire mà flag này + `stripPrivacyMetadata`, **không** xóa output; thay bằng metadata-only rewrite / minimal remux. Library/Batch giữ `false` → hành vi R01–R04 không đổi.

### 4.4 Assertion bắt buộc trước khi `createChooser` / `UIActivityViewController`

- Ảnh: GPS lat/long tags == null; Make/Model == null (spot-check ExifInterface / CGImageMetadata)  
- Video: không còn ISO 6709 location metadata item  
- Path nằm dưới `share_out/` (không phải URI MediaStore gốc)

---

## 5. Kỷ luật Dependency & Biên độ dung lượng (ĐIỂM DUYỆT #5)

### 5.1 Cam kết dependency

| Surface | Prompt 05 |
| :--- | :--- |
| `pubspec.yaml` | **0** package mới; **không** `share_plus`, `receive_sharing_intent`, UI kit |
| `android/app/build.gradle.kts` | **0** `implementation` mới (FileProvider nằm trong `androidx.core` đã transitive qua Flutter) |
| `Podfile` / SPM | **0** pod mới — chỉ Apple system frameworks |
| FFmpeg / telemetry SDK | **Cấm tuyệt đối** |

Nếu thiếu `androidx.core.content.FileProvider` symbol (không kỳ vọng): dùng `androidx.core:core-ktx` đã transitive — **không** pin version mới trừ khi compile fail; mọi pin phải báo cáo bytes.

### 5.2 Ước tính chi phí dung lượng Prompt 05 (`armeabi-v7a`)

| Thành phần | Ước tính Δ APK |
| :--- | :--- |
| `ShareCompressActivity` + Pipeline + Stager + Sweeper (DEX sau R8) | **+40–80 KiB** |
| Layout/XML/strings/styles + FileProvider xml | **+8–20 KiB** |
| Engine nội bộ `privacyPassthroughOnNoGain` (nếu thêm nhánh) | **+5–15 KiB** |
| iOS Share Extension | **0** đối với APK Android (binary IPA riêng) |
| **Tổng Δ dự kiến `armeabi-v7a`** | **≈ +0.05–0.12 MiB** |
| **Trần sau R05** | **14.67 + 0.12 ≈ 14.79 MiB ≤ 14.90** (còn ~0.11 MiB trước Prompt 06) |

**Gate CI/local bắt buộc trước merge R05:**  
`app-armeabi-v7a-release.apk ≤ 14.90 MiB` và hard `< 15 MB`.  
Nếu đo thực tế vượt 14.90: ưu tiên R8 keep rules hẹp / rút string / gộp layout — **không** cắt chức năng Zero-Trash; Prompt 06 mới dọn `file_picker` để lấy lại headroom lớn.

### 5.3 Giữ nguyên debug deps tới Prompt 06

`file_picker` + `cupertino_icons` vẫn tạm giữ (đã ghi nợ R00/R01/R04). Share Sheet **không** phụ thuộc chúng.

---

## 6. Kế hoạch Kiểm thử (ĐIỂT DUYỆT #6)

### 6.1 Android JVM / Robolectric (bắt buộc xanh trên `ubuntu-latest`)

| Suite (mới) | Case chính |
| :--- | :--- |
| `ShareUriStagerTest` | Stage MediaStore-like + SAF `DocumentFile` fake streams; reject empty; path traversal guard |
| `SharePipelinePrivacyTest` | `stripPrivacy=true` + mock compressor `SKIPPED_NO_GAIN` → output clean file **không** chứa GPS; never returns source path |
| `SharePipelineZeroGalleryTest` | Spy/ContentResolver verify **0** `insert` vào MediaStore trong share flow |
| `ShareTempSweeperTest` | Active session không bị xóa; file > 24h bị xóa; TTL 15′ logic với fake clock |
| `SharePresetMappingTest` | 16/25/100/200 KB caps map đúng `targetSizeBytes` |
| `MetadataHandlerPrivacyPassthroughTest` | `rewriteFileWithPrivacyApplied` giữ kích thước ≈ copy, GPS = null |
| Regression | Toàn bộ suite hiện có (83+ JVM) vẫn pass |

### 6.2 iOS XCTest (bắt buộc xanh trên `macos-latest`)

| Suite | Case chính |
| :--- | :--- |
| `SharePrivacyPassthroughTests` | `skippedNoGain` + strip → `rewriteImageFileWithPrivacyApplied`; GPS absent |
| `ShareTempCleanupTests` | `defer` / completion xóa `share_out`; cancel = 0 leftover |
| `ShareActivationRuleSmoke` (optional compile-only) | Info.plist keys present |
| `PerceptualImageCompressor` / `MetadataHandler` regression | Existing 68+ tests remain green |
| Memory unit heuristic | Assert Share path sets `maxNominalPermits: 1` + maxDimension ≤ 2560 |

### 6.3 Thực chiến máy thật — `PENDING_DEVICE_VERIFICATION` checklist

| # | Platform | Bước | Pass criteria |
| :--- | :--- | :--- | :--- |
| 1 | Android | Share JPEG có GPS từ Gallery → AeroShrink → Strip ON → Zalo; đo cold start Activity | Mở sheet **< 0.5 s**; Zalo nhận ảnh; `exiftool` GPS empty; **0** ảnh mới trong Gallery |
| 2 | Android | Files app → folder ẩn / Downloads SAF URI → Share | Stage thành công; nén/share OK |
| 3 | Android | WhatsApp preset video > 16 MB | Output ≤ 16 MB; không vào MediaStore |
| 4 | Android | Cancel sheet giữa chừng | `share_staging` + `share_out` session = 0 files |
| 5 | iOS | Share Extension ảnh 12MP | Instruments Allocations peak **< 90 MB** |
| 6 | iOS | Share 4K60 video dài | Hoặc compress in-ext dưới 90 MB, hoặc handoff main overlay; `UIActivityViewController` rồi temp = 0 |
| 7 | iOS | Strip GPS + ảnh đã nhẹ (no gain) | Activity item **không** còn GPS |

Profiler commands (ghi vào verification report sau khi code):

```text
# Android open latency
adb shell am start -W -a android.intent.action.SEND -t image/jpeg \
  -n com.tbapp.aeroshrink/.share.ShareCompressActivity

# iOS Instruments (physical device)
# Xcode → Product → Profile → Allocations → ShareExtension process
```

---

## 7. Thứ tự triển khai đề xuất (sau khi Architect duyệt)

1. **Engine micro-patch (cả 2 OS):** `privacyPassthroughOnNoGain` / `rewriteFileWithPrivacyApplied` + unit tests (vá R01 hole trước UI).  
2. **Android SharePipeline + FileProvider + Sweeper + Activity/UI** + Robolectric.  
3. **iOS ShareExtension target + pbxproj + entitlements + UI** + XCTest; wire App Group handoff.  
4. **CI verify** (Android JVM + iOS XCTest + `armeabi-v7a` size gate).  
5. **`report/R05_zero_trash_share_sheet.md`** theo `docs/REPORT_TEMPLATE.md` (verbatim logs; device metrics label `PENDING_DEVICE_VERIFICATION` nếu thiếu máy).

---

## 8. Ma trận Iron Rules (kế hoạch tuân thủ)

| Rule | Kế hoạch Prompt 05 |
| :--- | :--- |
| 1. Zero FFmpeg / < 15 MB | 0 dep mới; APK gate ≤ 14.90 MiB |
| 2. Engine/UI isolation | Share UI ngoài `engine/`; Extension không Flutter |
| 3. Anti-OOM | Ext concurrency 1; thumbnail/streaming; handoff 4K |
| 4. Smart Skip | Giữ cho Library; Share + strip → passthrough privacy branch |
| 5. Safe write / temp cleanup | Chỉ `aeroshrink_work/share_*`; TTL + 24h sweep; **không** Gallery commit |
| 6. Metadata vs Privacy | Default strip ON trên Share; Library batch không đổi |
| 7. Thermal | Reuse ThermalMonitor; Share session ngắn — pause nếu serious |
| 8. Verification | JVM + XCTest + device checklist + audit report |

---

## 9. Rủi ro & quyết định cần Architect xác nhận

| ID | Quyết định | Đề xuất Dev | Cần duyệt |
| :--- | :--- | :--- | :--- |
| A | Pigeon mới cho share stats? | **Không** trong R05 | ☑ APPROVED |
| B | Video `skippedNoGain` + strip | Internal flag `privacyPassthroughOnNoGain` | ☑ APPROVED |
| C | iOS 4K strategy | Heuristic in-ext + App Group handoff overlay **native** (không full Flutter) | ☑ APPROVED |
| D | Default preset | Zalo HD Sharp + Strip GPS ON | ☑ APPROVED |
| E | SEND_MULTIPLE max | ≤ 10 images hoặc 1 video / session | ☑ APPROVED |
| F | Bottom sheet UI lib | Pure XML/Dialog — 0 Material artifact mới | ☑ APPROVED |

---

## 10. Definition of Done (khi được phép code)

- [ ] 3 file `pigeons/*.dart` = `0 bytes` diff  
- [ ] Android Share mở từ Gallery **và** SAF; Zero MediaStore insert  
- [ ] iOS ShareExtension build trên CI `--no-codesign` / `CODE_SIGNING_ALLOWED=NO`  
- [ ] GPS không bao giờ lọt khi Strip ON kể cả `skippedNoGain`  
- [ ] Temp leak = 0 sau cancel/complete (+ TTL documented)  
- [ ] `armeabi-v7a-release.apk ≤ 14.90 MiB`  
- [ ] Tests JVM + XCTest xanh; audit `report/R05_zero_trash_share_sheet.md` đầy đủ  

---

**STOP — Chờ Principal Architect phê duyệt Implementation Plan này trước khi tạo/sửa bất kỳ file source/config nào.**
