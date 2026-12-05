# Implementation Plan: [R06] — Phase 4 (T4.1–T4.3): Lifetime Monetization, Edge-Case Hardening & Release

> **Author:** Dev AI (Antigravity)  
> **For Approval by:** Principal Architect  
> **Date:** 2026-12-05  
> **Prompt Target:** `prompts/06_phase4_monetization_hardening_release.md`  
> **Status:** `AWAITING_ARCHITECT_APPROVAL` — **PLAN ONLY** (0 code / 0 pigeon / 0 manifest edits until duyệt)  
> **Baseline Commit:** `e8f2312` (`docs(r05-q.2): close Phase 3 quarantine — READY_FOR_AUDIT with CI + device evidence`)  
> **Size Baseline (R05-Q measured):**  
> - `app-armeabi-v7a-release.apk` = **15,404,482 B (14.69 MiB)** ≤ internal ceiling **14.90 MiB**  
> - `app-arm64-v8a-release.apk` ≈ **17.2 MB** (raw split APK; store deliverable = AAB per-ABI ≤ 15 MB)  
> **Phase 3 lock:** Officially closed. Phase 4 unlocked.

---

## 0. Bước Git (Bước 1 — đã hoàn tất, không tạo commit mới)

| Kiểm tra | Kết quả |
| :--- | :--- |
| `report/R05_phase3_quarantine_verification.md` đã commit? | **Có** — `e8f2312` (đã trên `origin/master`) |
| Message user yêu cầu vs HEAD | Nội dung đã đóng nắp R05-Q.2; HEAD message gần tương đương (đã gồm CI + device evidence). **Không amend / không re-commit** (đã push; file không dirty). |
| `tools/r05q*` tracked? | **Không** — `git ls-files tools/r05q*` rỗng |
| `build/` tracked? | **Không** |
| Working tree | Chỉ còn `tools/` (local `gh.exe` zip — **đã có trong `.gitignore`**, tuyệt đối không add) |

**Kết luận Bước 1:** Working tree sạch về mặt Phase 3 deliverable. Không cần commit. Chuyển sang Bước 2 = plan dưới đây.

---

## 1. Mục tiêu thương mại & Phạm vi Prompt 06

Chuẩn bị **AeroShrink (`com.tbapp.aeroshrink`)** lên kệ Google Play / App Store: Lifetime IAP offline-friendly (0 quảng cáo / 0 analytics), harden edge-case thực tế, gỡ debug harness + dependency bloat, verify release **&lt; 15 MB**, và privacy audit **"Không thu thập dữ liệu"**.

| Trong phạm vi | Ngoài phạm vi (cắt rõ) |
| :--- | :--- |
| T4.1 Lifetime Paywall + Native Billing + offline entitlement + Restore | Server receipt validation / backend account |
| T4.2 Low-storage / Cloud-only / Permission-revoked / orphan temp sweep UX | Đổi thuật toán nén / codec mới |
| T4.3 Gỡ `file_picker`, đánh giá `cupertino_icons`, gỡ `engine_debug` khỏi Release | Thêm AdMob / Firebase / remote config |
| R8/ProGuard harden + Privacy Manifest + store Data Safety notes | Thay đổi 3 hợp đồng Pigeon media/batch/scanner |
| Unit/Widget + JVM/XCTest + release AOT size gates | Fabricate device metrics (ghi `PENDING_DEVICE_VERIFICATION` khi thiếu máy) |

**Subagent assignment (khi được duyệt code):** `flutter-ui-architect` + `android-media-engineer` + `ios-media-engineer`; release gate cuối = `qa-stress-auditor`.

---

## 2. Bất biến hợp đồng Pigeon (Khóa cứng)

| File | Diff cho phép trong Phase 4 |
| :--- | :--- |
| `pigeons/media_engine_api.dart` | **`0 bytes`** |
| `pigeons/batch_queue_api.dart` | **`0 bytes`** |
| `pigeons/media_scanner_api.dart` | **`0 bytes`** |
| Generated `*.g.dart` / `*.g.kt` / `*.g.swift` của 3 API trên | **`0 bytes`** (không regenerate) |

**Hợp đồng mới (duy nhất được tạo):** `pigeons/billing_api.dart` với:

```dart
@ConfigurePigeon(PigeonOptions(
  dartOut: 'lib/core/generated/billing_api.g.dart',
  kotlinOut: 'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/BillingApi.g.kt',
  kotlinOptions: KotlinOptions(
    package: 'com.tbapp.aeroshrink.bridge',
    includeErrorClass: false, // giữ 1 Pigeon.FlutterError dùng chung
  ),
  swiftOut: 'ios/Runner/Bridge/BillingApi.g.swift',
  swiftOptions: SwiftOptions(includeErrorClass: false),
))
```

**Lý do `includeErrorClass: false`:** Giống `batch_queue_api` / `media_scanner_api` — tránh sinh class `FlutterError` trùng symbol khi nhiều Pigeon file cùng target. `media_engine_api` giữ nguyên (có thể vẫn là nguồn `FlutterError` gốc).

---

## 3. ĐIỂM DUYỆT #1 — Lifetime Paywall & IAP (`T4.1`)

### 3.1 Quyết định kiến trúc đề xuất: **Native Billing qua Pigeon** (KHÔNG Flutter IAP plugin)

| Tiêu chí | Native (Play Billing Client + StoreKit 2) | Flutter plugin (`in_app_purchase` / RevenueCat) |
| :--- | :--- | :--- |
| Binary size | Chỉ AAR Billing nhỏ + StoreKit system | Plugin + transitive AndroidX / platform channels |
| Tracking SDK | **0** (kiểm soát 100% deps) | RevenueCat = remote / analytics-adjacent — **CẤM** |
| Offline entitlement | Custom Keystore/Keychain cache trong `engine/`-adjacent billing module | Thường phụ thuộc network restore |
| Engine/UI isolation | HostApi bridge sạch; UI Flutter chỉ gọi gateway | Plugin gắn Flutter embedding sâu hơn |
| **Đề xuất** | **CHỐT** | Từ chối |

**Product ID (đã khóa trong prompt):** `com.tbapp.aeroshrink.lifetime` — One-Time Non-Consumable / Non-consumable Lifetime.

### 3.2 Ranh giới Fair Freemium Gate (khớp `ARCHITECTURE_SPEC` §2.5 + Prompt 06)

| Tính năng | Free (Always Free, 0 ads, 0 watermark) | Lifetime Pro |
| :--- | :--- | :--- |
| EXIF / metadata preserve + OS Trash safety | **Full** | Full |
| Single file & small batch | **≤ 5 files / batch** | Unlimited (hundreds/thousands) |
| Zero-Trash Share Sheet + Before/After preview | **Basic** | Full |
| Overnight Smart Shrink + iOS Bedside Mode | Locked → Paywall | Unlocked |
| Full Bloat Radar 1-tap cleanup | Limited view OK; **1-tap bulk cleanup** Locked | Unlocked |
| Live/Motion Photo bulk extractor | Single/extract-still trong free batch ≤5 | Bulk unlocked |
| Advanced codec / bitrate / target-size overrides | Chat presets Share Sheet vẫn free; **custom advanced overrides trong Library** Locked | Unlocked |

**Enforcement layers (defense-in-depth):**

1. **Flutter UI gate** (`FreemiumGate` + `LifetimePaywall`): block CTA trước khi gọi HostApi; copy trung thực *"Pay once, own forever — no subscriptions"* + Cloud Bill Killer savings đã có (`CloudSavingsCalculator`).
2. **Dart repository gate** (`BatchQueueRepository.enqueueBatch`): nếu `!entitlement.isPro && items.length > 5` → trả lỗi domain `freemiumBatchLimit` (UI-level; **không** sửa `batch_queue_api`).
3. **Native billing source of truth** chỉ quyết định `isLifetimeUnlocked`; **không** nhúng billing vào `engine/` media path (Iron Rule 2). Overnight scheduler / Bedside entry đọc entitlement qua thin bridge trước khi schedule.

> **Assumption ghi nhận:** Gate Free Tier **không** sửa enum `BatchErrorCode` trong pigeon đã khóa. Dùng Flutter-side `FreemiumException` / result wrapper trước khi gọi Pigeon. Nếu Architect muốn native enforce hard-cap: hỏi §8 Q1.

### 3.3 Hợp đồng `billing_api.dart` (dự kiến — chưa tạo)

```text
enum BillingPurchaseState { unknown, notOwned, pending, purchased, restored, cancelled, refunded, error }
enum BillingErrorCode { none, storeUnavailable, productNotFound, userCancelled, pending, networkUnavailable, verificationFailed, unknown }

class BillingProductInfo { productId; title; description; formattedPrice; currencyCode }
class EntitlementSnapshot {
  bool isLifetimeUnlocked
  BillingPurchaseState state
  int? purchaseEpochMs
  String? lastVerifiedSource   // "play" | "storekit" | "cache"
  bool isOfflineCache
}

@HostApi()
abstract class BillingHostApi {
  EntitlementSnapshot getEntitlement()
  @async BillingProductInfo? queryLifetimeProduct()
  @async EntitlementSnapshot purchaseLifetime()
  @async EntitlementSnapshot restorePurchases()
  @async EntitlementSnapshot refreshEntitlement()  // store query when online; else cache
}

@FlutterApi()
abstract class BillingFlutterApi {
  void onEntitlementChanged(EntitlementSnapshot snapshot)
}
```

### 3.4 Android — Google Play Billing Client

- Module: `android/.../billing/` (**ngoài** `engine/`), class `PlayBillingGateway` + `BillingBridge` implements `BillingHostApi`.
- Dependency đề xuất: `com.android.billingclient:billing-ktx:7.x` (phiên bản cụ thể chốt lúc implement; ghi size impact trong R06 audit).
- Flow:
  1. `startConnection` → `queryProductDetails` (`ProductType.INAPP`) cho `com.tbapp.aeroshrink.lifetime`.
  2. `launchBillingFlow` → listener `PurchasesUpdatedListener`.
  3. States: `PURCHASED` → acknowledge (`AcknowledgePurchaseParams`) → persist entitlement; `PENDING` → UI “Đang chờ thanh toán”; user cancel → `cancelled`; không owned → `notOwned`.
  4. Restore / cold start: `queryPurchasesAsync(INAPP)` + cache reconcile.
  5. Refunded / revoked: purchase biến mất khỏi query → clear local Pro + notify Flutter.
- **INTERNET permission đánh giá (đề xuất chốt):**
  - Play Billing giao tiếp **IPC với Play Store process** — app **không** cần tự mở socket.
  - Manifest app hiện tại: **không có** `INTERNET` (đã kiểm `AndroidManifest.xml`) — **giữ sạch**.
  - Sau khi thêm Billing AAR: chạy `./gradlew :app:processReleaseManifest` / merged manifest dump; nếu AAR merge `INTERNET`:
    - **Phương án A (ưu tiên):** `tools:node="remove"` trên `INTERNET` nếu Billing vẫn hoạt động trên thiết bị thật (expected).
    - **Phương án B:** nếu OEM/Play bắt buộc keep `INTERNET` chỉ vì Billing library merge — document rõ *"permission present solely for Play Billing IPC dependency merge; app performs 0 network calls / 0 telemetry"* trong Data Safety + R06 report. **Không** dùng permission cho analytics.
  - Thêm `<uses-permission android:name="com.android.vending.BILLING" />` chỉ nếu merged manifest yêu cầu (Billing 6+ thường tự khai).

### 3.5 iOS — StoreKit 2

- Module: `ios/Runner/Billing/` (`StoreKitLifetimeGateway.swift` + `BillingBridge.swift`), **chỉ** target `Runner` (+ tests `RunnerTests`).
- Dùng `Product.products(for:)`, `product.purchase()`, `Transaction.currentEntitlements`, `Transaction.updates`.
- Verify on-device (`VerificationResult.verified`); reject `.unverified`.
- Restore: `AppStore.sync()` + re-read entitlements.
- Refund / Revoke: `Transaction.updates` / entitlement set không còn product → clear Pro.
- **ShareExtension:** tuyệt đối **không** link StoreKit billing files (extension không bán IAP; tránh phình RAM/binary).

### 3.6 Offline entitlement persistence (an toàn, 0 server)

| Nền tảng | Lưu trữ | Nội dung | Xác thực |
| :--- | :--- | :--- | :--- |
| Android | `EncryptedSharedPreferences` hoặc file trong `no_backup` + AES key trong Android Keystore | `productId`, `purchaseToken` hash, `purchaseEpochMs`, `ack=true`, schema version | Chỉ ghi sau `BillingClient` success; cold start tin cache; khi Play available → `queryPurchasesAsync` reconcile |
| iOS | Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) | `productId`, `transactionId`, `purchaseDate`, schema version | Chỉ ghi từ `VerificationResult.verified`; reconcile qua `Transaction.currentEntitlements` |

**Anti-tamper tối thiểu (offline-honest, không giương đông):**

- Payload HMAC bằng key trong Keystore/Keychain (không hardcode secret trong Dart).
- Nếu HMAC fail → treat as `notOwned` + force refresh khi store available.
- **Không** claim “uncrackable”; đủ để chống sửa SharedPreferences/plist tầm thường; khớp app offline lifetime.

**Purchase / Restore UX:**

1. Paywall CTA → native purchase → success sheet + unlock ngay (kể cả airplane mode sau khi đã purchased lần đầu — đọc cache).
2. Nút **Restore Purchases** luôn visible trên Paywall + Settings.
3. Pending: disable double-tap, show non-blocking banner; không crash; không giả unlock.
4. Cancelled: đóng sheet, giữ Free.
5. Refunded: hạ Pro → soft dialog “Lifetime đã bị hoàn tiền / thu hồi”.

---

## 4. ĐIỂM DUYỆT #2 — Edge-Case Hardening (`T4.2`)

### 4.1 Low Storage Guard (`&lt; 200 MB` floor **và** `fileSize * 1.5`)

**Hiện trạng:** `StorageGuard.checkPreflight` (Android/iOS) chỉ enforce `available > fileSize * 1.5` (integer-safe). **Chưa** có absolute floor 200 MB theo Prompt 06.

**Kế hoạch (không đụng pigeon contract):**

1. Thêm helper nội bộ `StorageGuard.hasEnoughSpaceForJob(inputBytes)`:
   - `required = max(200 MiB, ceil(inputBytes * 1.5))` với overflow-safe math hiện có.
   - Giữ `checkPreflight(input)` API Pigeon **nguyên chữ ký**; mở rộng **logic bên trong** native implementation (cùng return type `StorageCheckResult` — `requiredBytes` phản ánh ngưỡng thật đã áp dụng).
2. **Trước lô:** Flutter `Freemium`/`BloatRadarController.shrinkSelected` gọi `checkStoragePreflight(sumSelectedSizes)` + native BatchQueueCoordinator preflight hiện có.
3. **Giữa lô:** Batch loop đã preflight per-item; bổ sung re-check trước mỗi item; nếu fail → pause job với `insufficientStorage`, UI actionable *"Giải phóng dung lượng rồi Resume"* (map sẵn `BatchErrorCode.insufficientStorage` — **0 pigeon diff**).
4. Share Sheet: `ShareUriStager` / `SharePipeline` dùng cùng floor (tránh crash khi cache partition đầy).
5. Tests: unit StorageGuard với fake `DiskSpaceProvider` (199 MB free, 201 MB free, file 100 MB cần 150 MB nhưng floor 200 MB, v.v.).

> **Cần Architect chốt (§8 Q2):** Floor 200 MB áp dụng cho **mọi** preflight (kể cả ảnh 50 KB) hay chỉ khi bắt đầu batch/share session? Đề xuất: **mọi** compress/commit path để khớp Prompt 06 nguyên văn.

### 4.2 Cloud-only / iCloud / Google Photos chưa tải về máy

**Hiện trạng tốt:**

- Scanner đã có `ScannedMediaHeader.isCloudOnly`.
- Engine/Gallery commit iOS: `isNetworkAccessAllowed = false` → `cloudAssetNotDownloaded`.
- Android indexer: `size <= 0` → `isCloudOnly`.

**Còn thiếu (Phase 4 UI/flow):**

1. Badge rõ **"On Cloud" / "Trên Cloud"** trên Bloat Radar tile khi `header.isCloudOnly`.
2. Khi user chọn cloud item → bottom sheet: **Skip** | **Download rồi nén** (iOS: `PHImageManager` / resource request với `isNetworkAccessAllowed = true` **chỉ sau khi user đồng ý**; Android: nếu URI không đọc được / size 0 → hướng dẫn mở Google Photos download / skip — không treo).
3. Timeout + cancel: không `await` vô hạn offline; map lỗi hiện có; UI không spinner chết.
4. Widget/JVM/XCTest: cloud-only selection không crash; skip path xóa 0 temp.

### 4.3 Limited / Revoked permissions (Android 14+ / iOS)

**Hiện trạng:** `LibraryAccessLevel` + `openLimitedLibraryPicker` + partial UI limited banner đã có trong Bloat Radar.

**Bổ sung Phase 4:**

1. Listen `accessLevelStream` giữa chừng: nếu `authorized/limited → denied` trong lúc batch → pause gracefully (`permissionDenied`), không crash encoder.
2. Limited Access: CTA in-app **"Manage Selected Photos"** gọi sẵn `openLimitedLibraryPicker()`.
3. Android 14+: giữ `READ_MEDIA_VISUAL_USER_SELECTED`; verify partial grant path trên device (ghi PENDING nếu thiếu máy).
4. iOS: handle `.limited` + Photos picker; Settings deep-link chỉ khi denied cứng.

### 4.4 Orphaned Temp Sweep (cold launch)

- Đã có `cleanupAllTempFiles` / orphan &gt; 24h trong StorageGuard + Share sweeper.
- Phase 4: đảm bảo `main.dart` / AppDelegate / MainActivity cold start gọi sweep **một lần** (không phụ thuộc EngineDebug button); giữ active resumable batch dirs.

---

## 5. ĐIỂM DUYỆT #3 — Dependency Cleanup & Debug Harness (`T4.3`)

### 5.1 Gỡ `file_picker` (`# TODO(Phase 4)` trong `pubspec.yaml`)

| Hành động | Chi tiết |
| :--- | :--- |
| Xóa dep | `file_picker: ^8.3.7` khỏi `pubspec.yaml` |
| Xóa code | `FilePickerAdapter` / mọi import trong `engine_debug_controller`, `main.dart` |
| Thay thế | Không cần — Library flow dùng MediaScanner; Share Sheet native |
| Kỳ vọng size | **−0.4 ~ −1.0+ MiB** raw APK (ước tính; đo lại sau build) — đây là headroom chính để bù Billing AAR |

### 5.2 `cupertino_icons`

| Kiểm tra | Kế hoạch |
| :--- | :--- |
| Grep usage `CupertinoIcons` trong `lib/` | Nếu **0** usage production → **gỡ** package + font |
| Nếu còn icon Cupertino thật sự | Thay Material equivalent hoặc asset vector siêu nhẹ, rồi gỡ |
| Kỳ vọng | −100–300 KB (nhỏ nhưng miễn phí) |

### 5.3 Đóng hoàn toàn `lib/features/engine_debug/` khỏi Release

| Thành phần | Hành động |
| :--- | :--- |
| `EngineDebugScreen` / `EngineDebugController` / `EngineDebugStrings` | Xóa khỏi production tree **hoặc** chuyển `assert`-only / `kDebugMode` stub **không** ship vào AOT. **Đề xuất mạnh: xóa hẳn** + migrate test sang feature tests không phụ thuộc debug harness. |
| `BatchQueueDebugPanel` | Gỡ khỏi Release navigation; xóa hoặc giữ dưới `test/` only |
| `BloatRadarHomePage` route → EngineDebug | Thay bằng Paywall/Settings entry production |
| `main.dart` | Wire `BillingRepository` + `BloatRadarController` only — **0** FilePicker / DebugController |
| Tests hiện phụ thuộc EngineDebug | Viết lại pump với production widgets / fakes |

### 5.4 R8 / ProGuard & ước tính kích thước

**Hiện trạng:** `isMinifyEnabled = true`, `isShrinkResources = true`, `proguard-rules.pro` đã keep Pigeon bridge + WorkManager worker + FGS.

**Bổ sung keep rules dự kiến:**

```proguard
-keep class com.tbapp.aeroshrink.bridge.** { *; }
-keep class com.tbapp.aeroshrink.billing.** { *; }
-keep class com.android.vending.billing.** { *; }
-dontwarn com.android.billingclient.**
# Media3 / ExoPlayer reflection surfaces (verify after minify)
-keep class androidx.media3.** { *; }
```

(Rules sẽ được **thu hẹp** sau mapping.txt audit — tránh keep quá rộng làm phình.)

**Ước tính kích thước cuối (trần cứng &lt; 15 MB):**

| Artifact | Baseline R05-Q | Δ Phase 4 (ước tính) | Mục tiêu sau R06 |
| :--- | ---: | ---: | ---: |
| `app-armeabi-v7a-release.apk` | **14.69 MiB** | −0.5~−1.2 (`file_picker`/debug) +0.15~0.35 (Billing) + Paywall Dart | **≤ 14.50 MiB** (nội bộ ≤ 14.90) |
| `app-arm64-v8a-release.apk` | ~17.2 MB raw | tương tự Δ | Báo cáo trung thực; **gate store = AAB** |
| `app-release.aab` | chưa đo R05 | Play serves per-ABI | **Per-ABI download &lt; 15 MB** (ghi cả AAB file size + `bundletool get-size total`) |

**Signing:** thay `signingConfig = debug` bằng release keystore config (local `key.properties` gitignored) trước store upload — không commit secrets.

---

## 6. ĐIỂM DUYỆT #4 — Release Store Hygiene & Privacy Audit (`T4.3`)

### 6.1 AndroidManifest

- Giữ tối thiểu quyền hiện có (media, FGS dataSync, notifications, boot, media location).
- **Không** thêm analytics / AdMob / RECEIVE network ads IDs.
- INTERNET: theo §3.4 — ưu tiên **không có**.
- Audit merged manifest trong report R06 (paste verbatim permission list).

### 6.2 iOS `Info.plist` + **PrivacyInfo.xcprivacy` (bắt buộc)**

**Hiện trạng:** `PrivacyInfo.xcprivacy` **chưa tồn tại** — Phase 4 phải tạo.

Đề xuất nội dung:

| Key | Giá trị đề xuất |
| :--- | :--- |
| `NSPrivacyTracking` | `false` |
| `NSPrivacyTrackingDomains` | `[]` |
| `NSPrivacyCollectedDataTypes` | `[]` (Zero Data Collected) |
| `NSPrivacyAccessedAPITypes` | Required Reason APIs thật sự dùng: disk space (`StatFs`/`URLResourceKey`), file timestamp (orphan sweep) — dùng reason code Apple hợp lệ (ví dụ `UserDefaults` / file timestamp / disk space codes tương ứng implementation) |

Gắn file vào target **Runner** (+ ShareExtension nếu extension cũng gọi API thuộc phạm vi; audit riêng để khai báo đúng, tránh phình không cần thiết).

### 6.3 Google Play Data Safety / Apple Privacy Label

Soạn note store-ready trong R06 audit (không phải code):

- Data collection: **No**
- Encryption in transit: N/A (0 network media transfer)
- Independent security review: No
- Approximate location / precise / photos: photos processed **on-device only**, never uploaded
- Purchases: handled by Apple/Google; developer không vận hành server nhận PII

### 6.4 ShareExtension target hygiene

| Quy tắc | Chi tiết |
| :--- | :--- |
| Swift Billing / Paywall / StoreKit | **Chỉ** `Runner` + `RunnerTests` |
| `PrivacyInfo` | Runner bắt buộc; ShareExtension chỉ nếu cần Required Reason API riêng |
| pbxproj checklist | Mọi file Phase 4 mới: verify membership **không** vào `ShareExtension` Sources |
| RAM | Không thêm IAP stack vào extension → bảo vệ trần **&lt; 90 MB** |

---

## 7. ĐIỂM DUYỆT #5 — Kế hoạch Kiểm thử

### 7.1 Dart Unit / Widget (bắt buộc)

| Suite | Nội dung |
| :--- | :--- |
| Freemium Gate | batch 5 = allow; batch 6 = block + paywall route; Pro unlock bypass |
| Lifetime Unlock / Restore | mock `BillingHostApi` → entitlement flip; Restore success/empty/error |
| Offline Entitlement | cache HMAC valid → Pro offline; tamper → notOwned |
| Low-storage UX | `hasEnoughSpace=false` → actionable dialog, 0 enqueue |
| Cloud-only UX | badge + skip; download-consent path mocked |
| Permission revoked | access stream denied mid-flow → safe phase |
| Regression | Bloat Radar / Completion Cloud Bill / Share không regress; **0** EngineDebug references |

### 7.2 Native JVM (Android)

| Suite | Nội dung |
| :--- | :--- |
| `StorageGuard` 200 MB floor | fake disk bytes matrix |
| `PlayBillingGateway` | Robolectric/fake BillingClient states: purchased/pending/cancel/refund reconcile |
| EntitlementStore | encrypt/decrypt/tamper |
| R8 smoke | `assembleRelease` + map class existence cho `BillingBridge`, Media3, Pigeon |

### 7.3 XCTest (iOS)

| Suite | Nội dung |
| :--- | :--- |
| StoreKit test / fake gateway | purchase/restore/refund entitlement transitions |
| Keychain entitlement tamper | |
| StorageGuard 200 MB floor | |
| Target membership sanity | Billing sources ∉ ShareExtension (script hoặc review checklist) |
| ShareExtension regression | existing privacy/passthrough tests vẫn xanh |

### 7.4 Release AOT Verification (bắt buộc trước đóng R06)

```text
flutter analyze
flutter test
./android/gradlew :app:testDebugUnitTest
# iOS (macOS): xcodebuild test RunnerTests + ShareExtension-related suites

flutter build apk --release --split-per-abi
flutter build appbundle --release
# iOS: flutter build ipa --release (khi toolchain cho phép)

# Size gates
Get-Item app-armeabi-v7a-release.apk   # ≤ 14.90 MiB nội bộ; hard < 15 MB
bundletool get-size total --apks=...   # per-ABI download < 15 MB

# R8 không cắt nhầm
# javap / mapping.txt grep BillingBridge, MediaEngineBridge, Media3 Transformer
```

Mọi số liệu device-only (StoreKit sandbox trên máy thật, Play Billing draft product, ShareExt Instruments) ghi `PENDING_DEVICE_VERIFICATION` + bước tái hiện exact.

---

## 8. ĐIỂM DUYỆT #6 — Câu hỏi cần Kiến trúc sư trưởng chốt

| # | Chủ đề | Đề xuất mặc định (nếu không phản hồi) | Cần chốt? |
| :--- | :--- | :--- | :--- |
| **Q1** | Free Tier hard-enforce ở native BatchQueue hay chỉ Flutter gate? | **Flutter + repository gate only** (0 đổi `batch_queue_api`) | Có — nếu muốn chống bypass debug channel |
| **Q2** | Absolute floor **200 MB** cho mọi `checkPreflight`, kể cả ảnh nhỏ? | **Có** — `max(200 MiB, fileSize*1.5)` mọi path | Có |
| **Q3** | Giá / store listing copy Lifetime? | Ngoài code; Paywall chỉ hiển thị `formattedPrice` từ Store | Không block code |
| **Q4** | Product đã tạo trên Play Console / App Store Connect? | Implement theo ID khóa; device purchase = PENDING until Console ready | Có (ops) |
| **Q5** | Nếu Billing AAR merge `INTERNET`: remove bằng `tools:node` hay giữ + document? | Thử **remove** trước; fallback document | Có |
| **Q6** | Xóa hẳn `engine_debug` hay giữ `#if DEBUG` / flavor? | **Xóa hẳn** khỏi repo production tree | Có |
| **Q7** | Free có được Overnight toggle UI (disabled) hay ẩn hẳn? | **Hiện disabled + lock icon → Paywall** (trung thực) | Có |
| **Q8** | R8: keep rộng `androidx.media3.**` hay thu hẹp theo mapping crash? | Keep rộng lần 1 → thu hẹp sau 1 release build | Không block |

---

## 9. Kế hoạch triển khai theo bước (sau khi Architect duyệt)

| Step | Việc | Owner skill | Done when |
| ---: | :--- | :--- | :--- |
| 0 | Architect duyệt plan + trả lời Q1–Q8 | Principal Architect | Comment APPROVED |
| 1 | Tạo `pigeons/billing_api.dart` + generate **chỉ** billing `*.g.*` | flutter-ui + native | 0 diff 3 pigeon cũ |
| 2 | Android PlayBillingGateway + EntitlementStore + Bridge | android-media-engineer | JVM tests xanh |
| 3 | iOS StoreKit2 gateway + Keychain + Bridge (Runner only) | ios-media-engineer | XCTest xanh |
| 4 | Flutter FreemiumGate + Lifetime Paywall UI + wire main | flutter-ui-architect | Widget tests xanh |
| 5 | T4.2 Storage floor + Cloud badge/skip + permission mid-revoke | all | unit + UX strings |
| 6 | Gỡ `file_picker` / `cupertino_icons` (nếu safe) / xóa `engine_debug` | flutter-ui | analyze clean |
| 7 | ProGuard/R8 + PrivacyInfo + manifest audit | android + ios | merged perms documented |
| 8 | Full analyze/tests/release builds + size table | qa-stress-auditor | gates PASS |
| 9 | Viết `report/R06_monetization_hardening_release.md` theo `docs/REPORT_TEMPLATE.md` | Dev AI | READY_FOR_AUDIT |

---

## 10. Danh mục file dự kiến (khi được phép code — chưa tạo)

### CREATED (dự kiến)
- `pigeons/billing_api.dart`
- `lib/core/generated/billing_api.g.dart`
- `lib/core/contracts/billing_gateway.dart`
- `lib/features/monetization/` (paywall UI, freemium gate, entitlement controller, strings)
- `android/.../billing/*.kt` + `bridge/BillingBridge.kt` + `BillingApi.g.kt`
- `ios/Runner/Billing/*.swift` + `Bridge/BillingBridge.swift` + `BillingApi.g.swift`
- `ios/Runner/PrivacyInfo.xcprivacy`
- `test/features/monetization/*.dart`
- JVM/XCTest billing + storage floor suites
- `report/R06_monetization_hardening_release.md` (cuối phase)

### MODIFIED (dự kiến)
- `pubspec.yaml` (remove debug deps)
- `lib/main.dart`, `lib/app/aeroshrink_app.dart`, Bloat Radar / preset / completion navigation
- `StorageGuard` Android/iOS (200 MB floor)
- `AndroidManifest.xml` / `proguard-rules.pro` / `build.gradle.kts` (billing dep + signing prep)
- `ios/Runner/Info.plist` (nếu cần StoreKit key — thường không)
- `ios/Runner.xcodeproj/project.pbxproj` (Runner/RunnerTests only)
- Tests hiện phụ thuộc EngineDebug

### DELETED (dự kiến)
- `lib/features/engine_debug/**`
- `lib/features/batch_queue/batch_queue_debug_panel.dart` (hoặc chuyển test-only)
- `test/features/engine_debug/**` (thay bằng suite production)

### FORBIDDEN touches
- `pigeons/media_engine_api.dart`, `batch_queue_api.dart`, `media_scanner_api.dart` + generated cũ
- ShareExtension billing linkage
- FFmpeg / AdMob / Firebase / analytics / tracking SDKs

---

## 11. Iron Rules — Pre-flight Compliance Map (plan-time)

| Rule | Plan stance |
| :--- | :--- |
| 1. Zero FFmpeg / &lt; 15 MB | Billing only; remove file_picker; measure AAB/APK |
| 2. Engine/UI isolation | Billing ngoài `engine/`; không Activity vào compressor |
| 3. Anti-OOM | Không đổi concurrency; ShareExt không thêm IAP |
| 4. Smart Skip | Không đụng |
| 5. 4-Step Safe Write | Siết floor 200 MB + mid-batch recheck + cold sweep |
| 6. Metadata / Privacy | Không đụng; Share privacy vẫn free |
| 7. Thermal | Overnight/Bedside gated by Pro; không đổi thermal math |
| 8. Verification | Full tests + verbatim logs; no fabricated device proofs |

---

## 12. Stop Condition

**STOP — chờ Principal Architect APPROVED.**  
Chưa sửa/tạo bất kỳ file code, pigeon, manifest, pbxproj, hay dependency nào ngoài **file plan này** (`report/R06_implementation_plan.md`).

Sau khi duyệt (kèm câu trả lời Q1–Q8 nếu có), mới bắt đầu Step 1 bảng §9 và kết thúc bằng `report/R06_monetization_hardening_release.md`.
