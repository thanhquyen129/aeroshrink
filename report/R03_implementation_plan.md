# Implementation Plan: [R03] — Phase 2 (T2.1, T2.2, T2.3): Persistent Batch Queue, Thermal Guard, Overnight Smart Shrink & Safe Gallery Trash

> **Author:** Dev AI (Antigravity)  
> **For Approval by:** Principal Architect  
> **Date:** 2026-12-04  
> **Prompt Target:** `prompts/03_phase2_batch_queue_thermal_overnight.md`  
> **Status:** `AWAITING_ARCHITECT_APPROVAL` *(Plan-First — zero source/config files modified)*  
> **Baseline Commit:** `0435827` (Phase 1 Closing Quarantine Approved — `git status` clean)

---

## 0. Mục tiêu thương mại & Phạm vi Phase 2

Chuyển hóa engine nén đơn tệp đã kiểm dịch ở Phase 1 thành **Execution Layer thương mại hoàn chỉnh**:
- **T2.1 — Persistent Resumable Batch Queue:** Hàng đợi lưu bền vững trên SQLite thuần (`~0 KB` bloat), chịu được OS kill / force-stop giữa chừng, tự phục hồi (`RUNNING -> QUEUED`) kèm dọn sạch file tạm mồ côi, tuân thủ tuyệt đối trần concurrency (`1 video` HOẶC `≤ 3 images`).
- **T2.2 — Thermal Guard, Foreground Service & Overnight Smart Shrink:** Máy trạng thái hạ nhiệt lũy tiến (`5s -> 15s -> thermalPaused`), Android `WorkManager` + Foreground Service `dataSync`, iOS `BGProcessingTask` + **Bedside Mode** an toàn nguồn sạc/nhiệt độ, và thông báo tổng kết buổi sáng.
- **T2.3 — 4-Step Safe Gallery Commit, OS Trash API & Safety Net 30 ngày:** Ghi nguyên tử vào đúng album + mốc thời gian gốc (`MediaStore IS_PENDING` / `PHAssetCreationRequest`), gom batch xác nhận xóa vào Thùng rác hệ thống (tuyệt đối không xóa âm thầm), và lưu sổ cái **Safety Net 30 ngày** (`originalUri <-> compressedUri`).

---

## 1. Hợp đồng Pigeon mới cho Phase 2 (`pigeons/batch_queue_api.dart`)

### 1.1 Chiến lược tách riêng file — 100% Zero Breaking Changes với Phase 1
- **Giữ nguyên 100% (0 bytes diff):** `pigeons/media_engine_api.dart`, `lib/core/generated/media_engine_api.g.dart`, `MediaEngineApi.g.kt`, `MediaEngineApi.g.swift`, và toàn bộ lõi nén Phase 1 (`PerceptualImageCompressor`, `HardwareVideoCompressor`, `MetadataHandler`, `StorageGuard`, `ThermalMonitor`, `ImageConcurrencyLimiter`, `VideoConcurrencyGate`).
- **Tạo mới file hợp đồng độc lập:** `pigeons/batch_queue_api.dart` sinh ra:
  - Dart: `lib/core/generated/batch_queue_api.g.dart`
  - Android: `android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/BatchQueueApi.g.kt`
  - iOS: `ios/Runner/Bridge/BatchQueueApi.g.swift`
- **Chống xung đột symbol Pigeon v25.3.2 (quan trọng):**
  - `MediaEngineApi.g.kt` đã sinh `class FlutterError` trong package `com.tbapp.aeroshrink.bridge`, và `MediaEngineApi.g.swift` đã sinh `final class PigeonError: Error` trong module `Runner`.
  - Vì vậy `@ConfigurePigeon` của `pigeons/batch_queue_api.dart` BẮT BUỘC cấu hình:
    - `kotlinOptions: KotlinOptions(package: 'com.tbapp.aeroshrink.bridge', includeErrorClass: false)`
    - `swiftOptions: SwiftOptions(includeErrorClass: false)`
  - Vì Pigeon v25 không hỗ trợ import enum giữa hai file `.dart` riêng lẻ, `batch_queue_api.dart` định nghĩa các enum prefix `Batch*` độc lập và một lớp `BatchContractMapper` thuần (zero-cost) ánh xạ sang `CompressionRequest`/`DeviceThermalLevel` của Phase 1 ở tầng Native Bridge.

### 1.2 Chia sẻ Process-Scoped Engine Container (Chống đụng phần cứng)
- Để cuộc gọi nén đơn lẻ (`MediaEngineBridge` — debug screen / Share Sheet Phase 3) và hàng đợi nền (`BatchQueueCoordinator` — Foreground Service / WorkManager / BGProcessingTask) **dùng chung duy nhất 1 khóa phần cứng**, giới thiệu `AeroShrinkEngineContainer` (Android process-scoped holder khởi tạo từ `applicationContext`; iOS `AeroShrinkEngineContainer.shared`):
  - Sở hữu 1 instance duy nhất của: `StorageGuard`, `ThermalMonitor`, `PerceptualImageCompressor`, `ImageConcurrencyLimiter`, `HardwareVideoCompressor`, `VideoConcurrencyGate`, và `BatchQueueStore` (SQLite).
  - `MediaEngineBridge` nhận các dependency này qua constructor hiện hữu (không đổi API công khai, toàn bộ unit test Phase 1 pass nguyên trạng).

### 1.3 Bề mặt API (`BatchQueueHostApi` & `BatchQueueProgressApi`)

```dart
// pigeons/batch_queue_api.dart (tóm tắt hợp đồng đề xuất)
enum BatchMediaType { image, video, motionPhoto }
enum BatchPreset { maxClarity, smartBalance, ultraSave, targetSize, extractStillOnly }
enum BatchOutputFormat { autoOptimal, hevc, h264, heic, webp, jpeg }
enum BatchJobTrigger { manual, overnight, bedside }
enum BatchJobStatus { queued, running, paused, thermalPaused, awaitingTrash, completed, cancelled, failed }
enum BatchItemStatus { queued, running, committed, skippedNoGain, failed, cancelled }
enum BatchErrorCode {
  none, insufficientStorage, unsupportedCodec, corruptedInput, permissionDenied,
  cloudAssetNotDownloaded, hardwareEncoderBusy, outputValidationFailed,
  thermalThrottled, galleryCommitFailed, trashDenied, unknown,
}
enum BatchThermalState { nominal, fair, serious, critical }
enum TrashOutcomeStatus {
  trashed, userCancelled, requiresManualConfirmation, permissionDenied, nothingToTrash, failed,
}
```

| Interface | Methods | Vai trò |
| :--- | :--- | :--- |
| `@HostApi() BatchQueueHostApi` | `enqueueBatch(EnqueueBatchRequest)`<br>`getJobSnapshot(String jobId)`<br>`listActiveAndRecentJobs(int limit)`<br>`listJobItems(String jobId)`<br>`pauseJob(String jobId)`<br>`resumeJob(String jobId)`<br>`cancelJob(String jobId)`<br>`recoverAndResumeInterruptedJobs()` | Điều khiển vòng đời lô nén bền vững & phục hồi sau khi app bị OS kill. |
| `@HostApi() BatchQueueHostApi` *(Trash & Safety Net)* | `requestTrashOriginals(String jobId)`<br>`listSafetyNetHistory(int limit)`<br>`listSafetyNetMappings(String jobId)` | Gọi OS Trash API **chỉ khi người dùng bấm xác nhận**, truy xuất lịch sử Safety Net 30 ngày. |
| `@HostApi() BatchQueueHostApi` *(Overnight & Bedside)* | `configureOvernightShrink(OvernightScheduleConfig)`<br>`getOvernightConfig()`<br>`cancelOvernightShrink()`<br>`startBedsideMode(String jobId)`<br>`stopBedsideMode(String reason)`<br>`getBedsideModeStatus()` | Lập lịch Overnight (`WorkManager` / `BGProcessingTask`) & điều khiển iOS Bedside Mode (Android trả về trạng thái no-op chuẩn xác khi không cần). |
| `@FlutterApi() BatchQueueProgressApi` | `onJobSnapshotUpdated(BatchJobSnapshot)`<br>`onItemProgressUpdated(String jobId, String itemId, double progress, BatchItemStatus status)`<br>`onBedsideModeChanged(BedsideModeStatus)`<br>`onTrashConfirmationRequired(String jobId, int pendingCount)` | Đẩy tiến độ tổng hợp, tổng byte tiết kiệm, trạng thái nhiệt độ/Bedside lên Flutter theo Iron Rule 2. |

---

## 2. Chiến lược Persistent Batch Queue (SQLite thuần ~0 KB bloat)

### 2.1 Kiến trúc lưu trữ không ORM
- **Android:** `android.database.sqlite.SQLiteOpenHelper` tích hợp sẵn trong Android SDK (**`+0 KB`** APK bloat, không kéo `androidx.room:*`, không cần KSP/annotation processor). File DB: `context.getDatabasePath("aeroshrink_batch_v1.db")`.
- **iOS:** Thư viện hệ thống `import SQLite3` (`libsqlite3` built-in — **`+0 KB`** IPA bloat, tương thích 100% với `iOS 15.0` hiện tại trong `ios/Podfile`, không bị giới hạn iOS 17+ như SwiftData và không cần file `.xcdatamodeld`). File DB: `Application Support/AeroShrink/aeroshrink_batch_v1.db` (gắn cờ `isExcludedFromBackup = true` để không chiếm iCloud Backup).
- **Cấu hình độ bền (Durability & Thread Safety):**
  - Bật `PRAGMA journal_mode = WAL;`, `PRAGMA synchronous = NORMAL;`, `PRAGMA foreign_keys = ON;`, `PRAGMA busy_timeout = 5000;`.
  - Mọi truy vấn ghi đi qua một serial DB executor duy nhất (Android `Executors.newSingleThreadExecutor` / Swift serial `DispatchQueue`) bọc trong transaction nguyên tử `BEGIN IMMEDIATE ... COMMIT` để loại bỏ hoàn toàn race condition hoặc `SQLITE_BUSY`.

### 2.2 Schema SQLite (Version 1 — Đồng nhất 100% giữa Android & iOS)

```sql
-- 1. Bảng lô nén (Jobs)
CREATE TABLE batch_jobs (
  job_id TEXT PRIMARY KEY,
  trigger TEXT NOT NULL,                 -- MANUAL | OVERNIGHT | BEDSIDE
  preset TEXT NOT NULL,                  -- MAX_CLARITY | SMART_BALANCE | ...
  output_format TEXT NOT NULL,           -- AUTO_OPTIMAL | HEVC | ...
  strip_privacy_metadata INTEGER NOT NULL DEFAULT 0,
  auto_commit_to_gallery INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL,                  -- QUEUED | RUNNING | PAUSED | THERMAL_PAUSED | AWAITING_TRASH | COMPLETED | CANCELLED | FAILED
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  thermal_cooldown_until_ms INTEGER NOT NULL DEFAULT 0,
  trash_completed INTEGER NOT NULL DEFAULT 0,
  last_error_message TEXT
);

-- 2. Bảng từng tệp trong lô (Items)
CREATE TABLE batch_items (
  item_id TEXT PRIMARY KEY,
  job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
  sort_order INTEGER NOT NULL,
  source_uri TEXT NOT NULL,              -- Android: content:// hoặc path; iOS: PHAsset.localIdentifier hoặc path
  display_name TEXT NOT NULL,
  media_type TEXT NOT NULL,              -- IMAGE | VIDEO | MOTION_PHOTO
  album_name TEXT,
  creation_time_ms INTEGER,
  original_size_bytes INTEGER NOT NULL,
  compressed_size_bytes INTEGER NOT NULL DEFAULT 0,
  target_size_bytes INTEGER,
  max_dimension_px INTEGER,
  mute_audio INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL,                  -- QUEUED | RUNNING | COMMITTED | SKIPPED_NO_GAIN | FAILED | CANCELLED
  error_code TEXT NOT NULL DEFAULT 'NONE',
  error_message TEXT,
  temp_output_path TEXT,                 -- NULL ngay sau khi commit hoặc cleanup
  committed_uri TEXT,                    -- Android content:// mới hoặc iOS localIdentifier mới
  attempt_count INTEGER NOT NULL DEFAULT 0,
  updated_at_ms INTEGER NOT NULL
);
CREATE INDEX idx_batch_items_job_status ON batch_items(job_id, status, sort_order);

-- 3. Bảng tổng kết Safety Net 30 ngày (Batch History)
CREATE TABLE safety_net_history (
  record_id TEXT PRIMARY KEY,
  job_id TEXT NOT NULL UNIQUE REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
  trigger TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL,
  trash_expires_at_ms INTEGER NOT NULL DEFAULT 0, -- trashed_at_ms + 30 ngày (0 khi chưa xóa)
  files_committed INTEGER NOT NULL DEFAULT 0,
  files_trashed INTEGER NOT NULL DEFAULT 0,
  files_skipped_no_gain INTEGER NOT NULL DEFAULT 0,
  files_failed INTEGER NOT NULL DEFAULT 0,
  total_original_bytes INTEGER NOT NULL DEFAULT 0,
  total_compressed_bytes INTEGER NOT NULL DEFAULT 0,
  total_bytes_saved INTEGER NOT NULL DEFAULT 0,
  trash_status TEXT NOT NULL DEFAULT 'PENDING'    -- PENDING | TRASHED | PARTIAL | USER_CANCELLED | MANUAL_REQUIRED
);

-- 4. Bảng ánh xạ Safety Net 30 ngày (Original <-> Compressed)
CREATE TABLE safety_net_mappings (
  mapping_id TEXT PRIMARY KEY,
  job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
  item_id TEXT NOT NULL UNIQUE,
  original_uri TEXT NOT NULL,
  compressed_uri TEXT NOT NULL,
  display_name TEXT NOT NULL,
  original_size_bytes INTEGER NOT NULL,
  compressed_size_bytes INTEGER NOT NULL,
  committed_at_ms INTEGER NOT NULL,
  trashed_at_ms INTEGER,                 -- NULL cho tới khi user xác nhận OS Trash
  trash_expires_at_ms INTEGER            -- trashed_at_ms + 30 * 86_400_000 ms
);
CREATE INDEX idx_safety_mappings_job ON safety_net_mappings(job_id);

-- 5. Cấu hình Overnight Smart Shrink (Singleton row)
CREATE TABLE overnight_config (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  enabled INTEGER NOT NULL DEFAULT 0,
  window_start_hour INTEGER NOT NULL DEFAULT 23,
  window_start_minute INTEGER NOT NULL DEFAULT 0,
  window_end_hour INTEGER NOT NULL DEFAULT 6,
  window_end_minute INTEGER NOT NULL DEFAULT 0,
  min_media_age_months INTEGER NOT NULL DEFAULT 3,
  preset TEXT NOT NULL DEFAULT 'SMART_BALANCE',
  output_format TEXT NOT NULL DEFAULT 'AUTO_OPTIMAL',
  max_files_per_night INTEGER NOT NULL DEFAULT 200,
  min_battery_percent INTEGER NOT NULL DEFAULT 20,
  updated_at_ms INTEGER NOT NULL
);
```

### 2.3 Cơ chế Crash-Recovery (Chống mất trạng thái & chống rác file tạm)
Khi app khởi động (`BatchQueueCoordinator.recoverOnStartup()`) hoặc Worker nền bắt đầu chạy:
1. **Atomic Recovery Transaction:**
   - Truy vấn mọi `batch_items` đang mắc kẹt ở `status = 'RUNNING'`.
   - Ghi nhận danh sách `interruptedItemIds` và `temp_output_path`.
   - Nếu `attempt_count >= 3` (chống *poison-pill* — tệp lỗi làm crash tiến trình lặp vô hạn) -> chuyển sang `FAILED` với `error_code = 'CORRUPTED_INPUT'`.
   - Ngược lại -> chuyển `RUNNING -> QUEUED`, xóa `temp_output_path = NULL`, giữ nguyên thứ tự `sort_order`.
   - Mọi `batch_jobs` có `status = 'RUNNING'` nhưng tiến trình cũ đã chết được đưa về trạng thái sẵn sàng nối tiếp (không tạo trùng bản ghi đã `COMMITTED` vì `committed_uri` + `status = 'COMMITTED'` + `safety_net_mappings` được ghi trong cùng **1 transaction nguyên tử**).
2. **Orphan Temp Sweep (0-Leak Guarantee):**
   - Xóa ngay toàn bộ thư mục `aeroshrink_work/<item_id>/` thuộc `interruptedItemIds` vừa phục hồi.
   - Chạy `storageGuard.sweepOrphanedTempFiles(activeTaskIds, maxAge = 24h)` quét sạch mọi thư mục tạm mồ côi không thuộc tác vụ nào đang chạy.

### 2.4 Luật điều phối Concurrency (Mutual Exclusion + Thermal-Adaptive)
- **Bất biến cứng (Hard Invariant — Iron Rule 3):**
  $$\bigl(\text{activeVideos} = 1 \land \text{activeImages} = 0\bigr) \;\lor\; \bigl(\text{activeVideos} = 0 \land 0 \le \text{activeImages} \le L_{\text{img}}\bigr)$$
  **Tuyệt đối không bao giờ chạy song song video với ảnh** để khóa đỉnh RAM `< 250 MB`.
- **Giá trị $L_{\text{img}}$ co giãn động theo `ThermalMonitor`:**
  - `NOMINAL`: $L_{\text{img}} = \min(3, \max(1, \lfloor\text{cores}/2\rfloor))$, cho phép chạy `1` video.
  - `FAIR` (`MODERATE`): $L_{\text{img}} = 1$, cho phép chạy `1` video tuần tự.
  - `SERIOUS` (`SEVERE`): $L_{\text{img}} = 0$, dừng nạp video/ảnh mới -> kích hoạt cooldown lũy tiến.
  - `CRITICAL`: $L_{\text{img}} = 0$, dừng ngay lập tức -> `THERMAL_PAUSED`.
- **Luật xếp lịch (Anti-Starvation):** Duyệt hàng đợi theo `sort_order`. Nếu đầu hàng đợi là ảnh (`IMAGE`/`MOTION_PHOTO`), điều phối viên có thể nạp tối đa $L_{\text{img}}$ ảnh song song khi `activeVideos == 0`. Khi gặp `VIDEO`, điều phối viên chờ `activeImages` rút về `0`, chiếm `VideoConcurrencyGate`, nén video, nhả khóa, rồi tiếp tục.

---

## 3. Thermal Throttling & Overnight Smart Shrink (Android + iOS)

### 3.1 Máy trạng thái Thermal Guard (`BatchThermalController`)
Logic giống hệt nhau trên Kotlin & Swift (có injectable `clock` / `delay` để unit test 100% deterministic):

```mermaid
stateDiagram-v2
    [*] --> Normal
    Normal --> FairThrottle: FAIR / MODERATE (img max = 1)
    FairThrottle --> Normal: NOMINAL (img max <= 3)
    Normal --> Cooldown5s: SERIOUS / SEVERE (hit 1)
    FairThrottle --> Cooldown5s: SERIOUS / SEVERE (hit 1)
    Cooldown5s --> Normal: Drop to NOMINAL
    Cooldown5s --> FairThrottle: Drop to FAIR
    Cooldown5s --> Cooldown15s: Still SERIOUS after 5s
    Cooldown15s --> Normal: Drop to NOMINAL
    Cooldown15s --> FairThrottle: Drop to FAIR
    Cooldown15s --> ThermalPaused: Still SERIOUS after 15s
    Normal --> ThermalPaused: CRITICAL (immediate)
    FairThrottle --> ThermalPaused: CRITICAL (immediate)
    Cooldown5s --> ThermalPaused: CRITICAL (immediate)
    Cooldown15s --> ThermalPaused: CRITICAL (immediate)
```

- Khi vào `ThermalPaused`:
  1. Cập nhật `batch_jobs.status = 'THERMAL_PAUSED'` trong SQLite (các mục chưa xong giữ `QUEUED`; nếu đang chạy video khi gặp `CRITICAL` thì hủy an toàn & dọn `aeroshrink_work/<item_id>/` rồi trả về `QUEUED`).
  2. Dừng Foreground Service (Android) hoặc tắt Bedside Mode & khôi phục độ sáng + `isIdleTimerDisabled = false` (iOS).
  3. Gửi thông báo hệ thống rõ ràng (*"AeroShrink paused due to device heat — progress saved safely."*).

### 3.2 Android Background & Overnight (`WorkManager` + Foreground Service)
1. **Foreground Service (`BatchProcessingService`):**
   - Khai báo `android:foregroundServiceType="dataSync"` (`android:exported="false"`).
   - **Tương thích Android 15 (`targetSdk = 35`):** Override `onTimeout(startId: Int, fgsType: Int)` để khi chạm giới hạn thời gian FGS của Android 15, service tự pause lô gọn gàng vào SQLite, dọn file tạm và gọi `stopSelf()` — không bao giờ bị OS ném `RemoteServiceException`.
   - Notification channel `aeroshrink_batch_progress` (`IMPORTANCE_LOW`, silent): hiển thị thanh tiến độ thực (`"18 / 120 • Freed 640 MB"`), có 2 nút hành động trực tiếp: **Pause/Resume** và **Stop**.
   - Notification channel `aeroshrink_batch_summary` (`IMPORTANCE_DEFAULT`): thông báo kết thúc / tổng kết sáng (*"Overnight Shrink freed X.X GB across N files — quality preserved."*).
2. **Overnight Worker (`OvernightShrinkWorker : CoroutineWorker`):**
   - Đăng ký qua `WorkManager.enqueueUniquePeriodicWork("aeroshrink_overnight_shrink", ...)` kết hợp `OneTimeWorkRequest` căn đúng giờ bắt đầu khung giờ đêm (`windowStartHour:windowStartMinute`, mặc định `23:00–06:00`).
   - Ràng buộc cứng `Constraints`:
     - `setRequiresCharging(true)`
     - `setRequiresBatteryNotLow(true)`
     - `setRequiresDeviceIdle(true)`
     - `setRequiresStorageNotLow(true)`
   - Trong `doWork()`:
     - Kiểm tra lại giờ hiện tại nằm trong khung `[windowStart, windowEnd]` (hỗ trợ vắt qua nửa đêm `23:00 -> 06:00`), máy đang sạc, pin `>= minBatteryPercent`, nhiệt độ `< SERIOUS`.
     - Quét nhanh `MediaStore` lọc ảnh/video cũ hơn `minMediaAgeMonths` (chưa từng nằm trong `safety_net_mappings`, giới hạn `maxFilesPerNight`), tạo/nối tiếp job `OVERNIGHT`, gọi `setForeground(createForegroundInfo(...))` khi thực thi.
     - Tự dừng sạch khi: hết giờ `windowEnd`, `isStopped == true`, rút sạc, hoặc nhiệt độ `SERIOUS`/`CRITICAL`.
     - **Tuyệt đối không tự động xóa bản gốc ban đêm** — chuyển job sang `AWAITING_TRASH` và bắn thông báo sáng mời người dùng mở app xem & bấm **"Move Originals to Trash"**.

### 3.3 iOS Background & Overnight Realism (`BGProcessingTask` + Bedside Mode)
1. **`BGProcessingTask` (`OvernightBackgroundTaskManager`):**
   - Identifier `com.tbapp.aeroshrink.overnight` đăng ký trong `Info.plist` (`BGTaskSchedulerPermittedIdentifiers` + `UIBackgroundModes: processing`).
   - Gọi `BGTaskScheduler.shared.register(forTaskWithIdentifier:using:launchHandler:)` ngay trong `AppDelegate.didFinishLaunchingWithOptions` trước khi return `true`.
   - `BGProcessingTaskRequest`: `requiresExternalPower = true`, `requiresNetworkConnectivity = false`, `earliestBeginDate` = mốc khung giờ đêm tiếp theo.
   - `task.expirationHandler`: lập tức phát tín hiệu dừng sạch tới `BatchQueueCoordinator`, trả mục dở dang về `QUEUED`, dọn `aeroshrink_work/`, đặt lịch lại cho đêm kế tiếp, rồi gọi `task.setTaskCompleted(success: true)`.
   - Gửi local notification qua `UNUserNotificationCenter` (*"Overnight Shrink freed X.X GB across N files — quality preserved."*).
2. **Bedside Mode (`BedsideModeController` — đặt tại `ios/Runner/Bridge/`, tuyệt đối không đưa UIKit vào `Engine/`):**
   - Dành cho lô lớn (50+ video 4K) khi cửa sổ `BGProcessingTask` của iOS quá ngắn.
   - **Điều kiện kích hoạt cứng:** Bật `UIDevice.current.isBatteryMonitoringEnabled = true`; từ chối kích hoạt nếu `batteryState != .charging && batteryState != .full`.
   - **Khi đang chạy:**
     - Lưu `previousBrightness = UIScreen.main.brightness`, hạ sáng xuống `0.01` (1% kết hợp nền OLED `#000000` ở Flutter UI).
     - Đặt `UIApplication.shared.isIdleTimerDisabled = true`.
     - Lắng nghe đồng thời `batteryStateDidChangeNotification`, `batteryLevelDidChangeNotification`, và `ThermalMonitor`:
       - **Tự động dừng tức thì** nếu: rút sạc (`unplugged`), pin tụt dưới `minBatteryPercent`, nhiệt độ vào `SERIOUS` (sau cooldown) hoặc `CRITICAL` (ngay lập tức), hoặc lô hoàn tất.
       - Khi dừng (kể cả trong `applicationWillTerminate` / `deinit`): **khôi phục `UIScreen.main.brightness = previousBrightness` và `isIdleTimerDisabled = false`**, lưu trạng thái SQLite và phát `onBedsideModeChanged`.

---

## 4. Giao thức 4 bước Safe Gallery Commit, OS Trash API & Safety Net 30 ngày

### 4.1 Luồng 4 bước bất biến cho từng tệp
1. **Bước 1 — Preflight & Input Resolution (`StorageGuard`):**
   - Đọc kích thước thực `originalSizeBytes` và metadata gốc.
   - Kiểm tra `StorageGuard.checkPreflight(...)`:
     - Android đọc trực tiếp file path khi đọc được qua FUSE/shared storage (`required > 1.5×`); chỉ stage bản sao đọc vào `aeroshrink_work/<item_id>/` khi là SAF/Picker URI không mở trực tiếp được (`required > 2.5×`, xóa bản stage trong `finally`).
     - iOS trích xuất từ `PHAssetResourceManager` với **`isNetworkAccessAllowed = false`** (nếu tệp nằm trên iCloud chưa tải về máy -> trả về `FAILED` với `cloudAssetNotDownloaded`, tuyệt đối không treo chờ mạng); preflight `> 2.5×` cho bản stage + output, xóa sạch trong `defer`.
   - Nếu hết dung lượng (`insufficientStorage`): đánh dấu mục hiện tại `FAILED` (`INSUFFICIENT_STORAGE`), đồng thời **tạm dừng job (`PAUSED`)** để không gây chuỗi lỗi hàng loạt trên các tệp còn lại.
2. **Bước 2 — Nén trong Sandbox cô lập (`aeroshrink_work/<item_id>/`):**
   - Gọi trực tiếp `PerceptualImageCompressor` / `HardwareVideoCompressor` của Phase 1.
   - Giữ nguyên 100% Smart Skip `< 10%` (trả `SKIPPED_NO_GAIN`, file tạm đã xóa, không ghi vào Gallery, giữ nguyên ảnh gốc).
   - Giữ nguyên 100% EXIF/GPS/orientation/HDR/P3 (Library mode) hoặc xóa GPS/camera (nếu `stripPrivacyMetadata == true`).
3. **Bước 3 — Hậu kiểm & Atomic Gallery Commit (`SafeGalleryCommitter`):**
   - Xác nhận file nén tồn tại, `size > 0`, đã vượt qua kiểm tra header/duration của Phase 1.
   - **Android (`AndroidGalleryCommitter`):**
     - Đọc từ `MediaStore` bản gốc: `RELATIVE_PATH` (API 29+) / thư mục cha (API 26–28), `DATE_TAKEN`, `DATE_MODIFIED`, `DISPLAY_NAME`, `MIME_TYPE`.
     - **API 29+ (`IS_PENDING = 1 -> 0`):**
       1. `insert()` vào `MediaStore.Images` / `MediaStore.Video` với `RELATIVE_PATH = originalRelativePath`, `DATE_TAKEN = originalDateTaken`, `IS_PENDING = 1`.
       2. Stream-copy từng khối `64 KB` (zero OOM) vào `openOutputStream(insertedUri)`.
       3. Hậu kiểm kích thước byte ghi ra khớp `compressedSizeBytes` và mở đọc lại được `AssetFileDescriptor`.
       4. `update(insertedUri, IS_PENDING = 0)` để công bố nguyên tử vào đúng album + đúng ngày chụp gốc.
       5. **Rollback bảo vệ:** Nếu lỗi ở bất kỳ bước nào -> `contentResolver.delete(insertedUri)` trong `catch` (0 file pending mồ côi).
     - **API 26–28:** Ghi cùng thư mục album gốc, giữ `DATE_TAKEN`, đăng ký `MediaScannerConnection`.
   - **iOS (`IOSGalleryCommitter`):**
     - Lấy `originalAsset.creationDate`, `originalAsset.location`, `originalAsset.isFavorite`, và danh sách `PHAssetCollection` (album người dùng chứa bản gốc).
     - Trong `PHPhotoLibrary.shared().performChanges`:
       - Dùng `PHAssetCreationRequest.forAsset()` thêm resource từ `tempOutputURL`.
       - Gán chính xác `creationDate = originalAsset.creationDate`, `location = stripPrivacy ? nil : originalAsset.location`, `isFavorite = originalAsset.isFavorite`.
       - Gắn `placeholderForCreatedAsset` vào mọi `PHAssetCollection` gốc có quyền `.addContent`.
     - Hậu kiểm `PHAsset.fetchAssets(withLocalIdentifiers: [newId])` tồn tại thực sự trước khi coi là thành công.
   - **Chốt DB nguyên tử & Dọn file tạm:**
     - Trong 1 transaction SQLite: cập nhật `batch_items (status='COMMITTED', committed_uri=newUri, temp_output_path=NULL)` + chèn bản ghi vào `safety_net_mappings`.
     - Trong `finally` / `defer`: xóa sạch `aeroshrink_work/<item_id>/`.
4. **Bước 4 — Gom Batch OS Trash API & Safety Net 30 ngày (Tuyệt đối không xóa âm thầm):**
   - Sau khi commit, lô chuyển sang `AWAITING_TRASH` (nếu `committedCount > 0`) và tạo/cập nhật bản ghi `safety_net_history`.
   - Chỉ khi người dùng chủ động gọi `requestTrashOriginals(jobId)` (**"Move Originals to Trash"**):
     - **Double Verification:** Duyệt tất cả `safety_net_mappings` chưa trash của `jobId`, kiểm tra lại từng `compressed_uri` vẫn đang tồn tại trong Gallery rồi mới đưa `original_uri` vào danh sách xin xóa!
     - **Android API 30+ (Android 11–17):** Gom 1 lần toàn bộ `List<Uri>` gọi `MediaStore.createTrashRequest(contentResolver, uris, true)` -> phát `IntentSender` thông qua một interface trung gian (`TrashConfirmationHost` đăng ký trên `MainActivity`, để `engine/` **không bao giờ import `Activity`**).
       - User bấm **Allow**: cập nhật `trashed_at_ms = now`, `trash_expires_at_ms = now + 30 ngày`, `trash_status = 'TRASHED'`, `job.status = 'COMPLETED'`.
       - User bấm **Deny**: giữ nguyên ảnh gốc, trả `TrashOutcomeStatus.userCancelled`.
     - **Android API 26–29 (Fallback minh bạch — KHÔNG xóa âm thầm):**
       - Android 10 (API 29) & API 26–28 **không có API Thùng rác 30 ngày cấp hệ thống**. `AndroidGalleryCommitter` **KHÔNG BAO GIỜ** tự gọi `contentResolver.delete()` xóa vĩnh viễn âm thầm; thay vào đó trả về `TrashOutcomeStatus.requiresManualConfirmation` kèm thông điệp tường minh để UI cảnh báo người dùng rằng phiên bản Android `< 11` không có Thùng rác 30 ngày và giữ bản gốc an toàn cho đến khi có thao tác xác nhận tường minh.
     - **iOS (`PHPhotoLibrary`):** Gom 1 lần mảng `PHAsset` gốc gọi `PHAssetChangeRequest.deleteAssets(assets as NSArray)` -> iOS hiện duy nhất 1 hộp thoại hệ thống di chuyển vào **Recently Deleted (30 ngày)**. Thành công -> ghi `trashed_at_ms = now`, `trash_expires_at_ms = now + 30 ngày`, `trash_status = 'TRASHED'`. Hủy -> giữ nguyên, trả `userCancelled`.

---

## 5. Kế hoạch Dependency, Ước tính APK Release & Thiết kế Stress Test

### 5.1 Dependency Diff & Dự toán kích thước Binary (`< 15 MB`)

| Tầng | Thay đổi | Ước tính tăng kích thước Release | Kiểm tra Iron Rule 1 |
| :--- | :--- | :---: | :--- |
| `pubspec.yaml` | **None** (`0` package mới) | `+0.00 MB` | PASS |
| `android/app/build.gradle.kts` | **ADD:** `androidx.work:work-runtime-ktx:2.10.0`<br>**TEST ONLY:** `androidx.work:work-testing:2.10.0`<br>**NO Room / NO KSP** (dùng `SQLiteOpenHelper` SDK) | `+0.20 ~ +0.30 MB` (sau R8 minify + shrinkResources) | PASS (`work-runtime-ktx` nằm trong whitelist Iron Rule 1) |
| Native Kotlin/Swift Queue + SQLite + Gallery | Code thuần (`SQLiteOpenHelper` / `SQLite3` / `Photos` / `BackgroundTasks`) | `+0.05 MB` | PASS (0 thư viện ngoài) |
| **Tổng dự toán `app-armeabi-v7a-release.apk`** | Từ `13.65 MiB` (R02) -> **`~13.95 MiB`** | **`< 15.0 MB` (PASS)** | Còn dư `~1.05 MiB` biên độ an toàn |

> *Ghi chú `app-arm64-v8a-release.apk`:* Tương tự R00–R02, raw APK arm64 mang overhead `file_picker` tạm + `libflutter.so` 16KB-aligned (~16.2 -> ~16.5 MiB) và sẽ về `< 15 MB` trên Play Store AAB sau khi gỡ `file_picker` ở Phase 4.

### 5.2 Cập nhật Manifest / Entitlements / Info.plist
- **Android (`AndroidManifest.xml`):**
  - Permissions: `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`, `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE` (`maxSdkVersion="32"`), `ACCESS_MEDIA_LOCATION` (bắt buộc trên API 29+ để bảo toàn GPS khi nén ở Library Mode).
  - Service: `BatchProcessingService` (`exported="false"`, `foregroundServiceType="dataSync"`).
  - R8 `proguard-rules.pro`: thêm `-keep class com.tbapp.aeroshrink.engine.queue.OvernightShrinkWorker` để R8 không obfuscate constructor reflection của `WorkManager`.
- **iOS (`Info.plist`):**
  - `BGTaskSchedulerPermittedIdentifiers`: `["com.tbapp.aeroshrink.overnight"]`
  - `UIBackgroundModes`: `["processing"]`
  - `NSPhotoLibraryAddUsageDescription`: mô tả lý do lưu bản nén về đúng album gốc.

### 5.3 Thiết kế Kiểm thử Tự động & Stress Test Bền Bỉ

#### A. Automated Test Suite (Chạy 100% trên CI `ubuntu-latest` + `macos-latest`)
1. **Persistence & Crash-Recovery Tests (Kotlin Robolectric/JVM + Swift XCTest):**
   - Tạo lô 50 mục hỗn hợp -> ép 3 mục vào trạng thái `RUNNING` có thư mục file tạm thật trên đĩa -> mô phỏng OS kill (hủy coordinator không gọi `dispose`) -> khởi tạo coordinator mới & chạy `recoverOnStartup()`:
     - Xác nhận cả 3 mục quay về `QUEUED`, 0 mục bị mất.
     - Xác nhận 3 thư mục tạm trong `aeroshrink_work/` bị xóa sạch (`0` file sót).
     - Chạy tiếp đến hết lô -> xác nhận **0 commit trùng lặp** trong `safety_net_mappings`.
     - Kiểm tra *poison-pill*: mục crash 3 lần tự chuyển `FAILED` (`CORRUPTED_INPUT`).
2. **Concurrency & Thermal State-Machine Tests (Kotlin + Swift, fake clock):**
   - Kiểm chứng bất biến `1 video HOẶC ≤ 3 images` (không bao giờ chồng video + ảnh).
   - Kiểm chứng tuần tự: `NOMINAL (max=3)` -> `FAIR (max=1)` -> `SERIOUS #1 (5s)` -> hồi phục `NOMINAL` (reset bộ đếm) -> `SERIOUS #1 (5s)` -> `SERIOUS #2 (15s)` -> `SERIOUS #3 (THERMAL_PAUSED)` -> `CRITICAL (THERMAL_PAUSED ngay lập tức)`.
3. **Mid-Batch Disk Full Tests (Kotlin + Swift):**
   - Inject fake `DiskSpaceProvider` hạ dung lượng trống xuống `< 1.5×` ngay sau mục thứ 5/10 -> xác nhận mục 1..5 `COMMITTED`, mục 6 `FAILED` (`INSUFFICIENT_STORAGE`), job tự chuyển `PAUSED` bảo toàn mục 7..10, `aeroshrink_work/` còn **0 file**.
4. **Safe Gallery Commit, OS Trash & 30-Day Safety Net Tests (Kotlin + Swift + Dart):**
   - Rollback khi ghi Gallery thất bại (0 bản ghi pending rò rỉ).
   - `requestTrashOriginals` từ chối xóa nếu `compressed_uri` không còn tồn tại; xác nhận Android API 26–29 trả `requiresManualConfirmation` (tuyệt đối không xóa âm thầm); xác nhận `trash_expires_at_ms == trashed_at_ms + 30 ngày`.
5. **Overnight Window, WorkManager Constraints & iOS Bedside Mode Tests:**
   - Kiểm tra logic khung giờ qua nửa đêm (`23:00–06:00`).
   - Android `work-testing`: xác nhận `OvernightShrinkWorker` gắn đủ `requiresCharging`, `requiresDeviceIdle`, `requiresBatteryNotLow`, `requiresStorageNotLow`.
   - iOS XCTest: Bedside Mode từ chối bật khi rút sạc, tự khôi phục `brightness` + `isIdleTimerDisabled = false` khi rút sạc / pin thấp / thermal `CRITICAL` / xong lô.
6. **Flutter Batch Repository & Debug Harness Widget Tests (`flutter test`):**
   - Kiểm chứng `PigeonBatchQueueGateway`, `BatchQueueRepository`, trạng thái Pause/Resume/Cancel, luồng bấm **"Move Originals to Trash"** và hiển thị lịch sử Safety Net 30 ngày.

#### B. Physical Device Stress Test Runbook (Bản Release AOT — `SM-A356E` & iPhone thật)
- **Tập dữ liệu stress:** **250 ảnh + 20 video (gồm clip 4K)** đặt trong album test riêng (`DCIM/AeroShrinkStress/`).
- **Kịch bản 1 — Tắt app ngang (Force-Stop Mid-Batch):**
  - Chạy lô -> tại `~35%` thực hiện `adb shell am force-stop com.tbapp.aeroshrink` (Android) / vuốt tắt (iOS) -> mở lại app -> xác nhận nối tiếp đúng vị trí, **0 ảnh trùng trong album**, **0 file sót** trong `aeroshrink_work/`.
- **Kịch bản 2 — Giả lập Thermal `SERIOUS`:**
  - Android: `adb shell cmd thermalservice override-status 3` -> xác nhận đếm ngược `5s -> 15s -> THERMAL_PAUSED` + thông báo -> `adb shell cmd thermalservice reset` -> xác nhận `resumeJob` chạy tiếp trơn tru.
- **Kịch bản 3 — Ổ cứng đầy giữa lô:**
  - Chạy lô khi khoảng trống chỉ đủ cho nửa đầu -> xác nhận dừng sạch ở `insufficientStorage` + `0` file tạm rò rỉ.
- **Kịch bản 4 — Đo đỉnh RAM trên bản Release AOT (`< 250 MB`):**
  - Build bản **Release AOT** (`flutter build apk --release --split-per-abi` / Xcode **Release** scheme) để loại bỏ ~180 MB overhead Flutter Debug JIT như đã ghi nhận ở R02-Q.
  - Android: vòng lặp thu thập `adb shell dumpsys meminfo com.tbapp.aeroshrink` mỗi 2 giây xuyên suốt lô 250 ảnh + 20 video -> ghi nhận Peak Total PSS, Java Heap, Native Heap, Graphics.
  - iOS: Xcode Instruments (**Activity Monitor / Allocations**) suốt lô + thử rút sạc đột ngột trong Bedside Mode -> xác nhận Peak Physical Footprint `< 250 MB` và màn hình tự phục hồi độ sáng tức thì.
- **Kịch bản 5 — Kiểm chứng Timeline & Thùng rác 30 ngày:**
  - Kiểm tra trong Google Photos / Apple Photos: toàn bộ bản nén nằm đúng album gốc, giữ đúng ngày chụp gốc (không nhảy lên "Today").
  - Bấm **"Move Originals to Trash"** -> xác nhận 1 hộp thoại hệ thống duy nhất -> xác nhận bản gốc nằm trong Thùng rác / Recently Deleted với hạn 30 ngày khớp sổ Safety Net.

---

## 6. Bản đồ tệp dự kiến tạo mới / chỉnh sửa & Phân công thực thi

| Nhóm | Tệp tạo mới / chỉnh sửa | Chịu trách nhiệm |
| :--- | :--- | :--- |
| **Pigeon & Flutter Contracts** | `pigeons/batch_queue_api.dart` *(NEW)*<br>`lib/core/generated/batch_queue_api.g.dart` *(GEN)*<br>`lib/core/contracts/batch_queue_gateway.dart` *(NEW)*<br>`lib/features/batch_queue/batch_queue_repository.dart` *(NEW)*<br>`test/features/batch_queue/batch_queue_repository_test.dart` *(NEW)* | `flutter-ui-architect` |
| **Android Native Execution Layer** | `android/.../bridge/BatchQueueApi.g.kt` *(GEN)*<br>`android/.../bridge/BatchQueueBridge.kt` *(NEW)*<br>`android/.../bridge/TrashConfirmationHost.kt` *(NEW)*<br>`android/.../engine/common/AeroShrinkEngineContainer.kt` *(NEW)*<br>`android/.../engine/queue/BatchQueueDatabase.kt` *(NEW — pure SQLiteOpenHelper)*<br>`android/.../engine/queue/BatchThermalController.kt` *(NEW)*<br>`android/.../engine/queue/BatchSlotController.kt` *(NEW)*<br>`android/.../engine/queue/BatchQueueCoordinator.kt` *(NEW)*<br>`android/.../engine/queue/AndroidGalleryCommitter.kt` *(NEW)*<br>`android/.../engine/queue/OvernightWindowEvaluator.kt` *(NEW)*<br>`android/.../engine/queue/OvernightShrinkWorker.kt` *(NEW)*<br>`android/.../service/BatchProcessingService.kt` *(NEW)*<br>`android/.../MainActivity.kt`, `AndroidManifest.xml`, `build.gradle.kts`, `proguard-rules.pro` *(MOD)*<br>Unit tests trong `android/app/src/test/.../queue/*` *(NEW)* | `android-media-engineer` |
| **iOS Native Execution Layer** | `ios/Runner/Bridge/BatchQueueApi.g.swift` *(GEN)*<br>`ios/Runner/Bridge/BatchQueueBridge.swift` *(NEW)*<br>`ios/Runner/Bridge/BedsideModeController.swift` *(NEW)*<br>`ios/Runner/Engine/Common/AeroShrinkEngineContainer.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/BatchQueueDatabase.swift` *(NEW — pure SQLite3)*<br>`ios/Runner/Engine/Queue/BatchThermalController.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/BatchSlotController.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/BatchQueueCoordinator.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/IOSGalleryCommitter.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/OvernightWindowEvaluator.swift` *(NEW)*<br>`ios/Runner/Engine/Queue/OvernightBackgroundTaskManager.swift` *(NEW)*<br>`ios/Runner/AppDelegate.swift`, `ios/Runner/Info.plist`, `ios/Runner.xcodeproj/project.pbxproj` *(MOD)*<br>XCTest trong `ios/RunnerTests/BatchQueue*Tests.swift` *(NEW)* | `ios-media-engineer` |
| **QA & Báo cáo nghiệm thu** | `report/R03_batch_queue_thermal_overnight.md` *(NEW — sau khi triển khai & kiểm chứng xong)* | `qa-stress-auditor` |

---

## 7. Điểm chốt chờ Kiến trúc sư trưởng phê duyệt trước khi viết code

1. **Xác nhận kiến trúc Pigeon tách file:** Đồng ý dùng `pigeons/batch_queue_api.dart` độc lập với `includeErrorClass: false` (Kotlin/Swift) để giữ `pigeons/media_engine_api.dart` bất biến 100%?
2. **Xác nhận SQLite thuần không ORM:** Đồng ý dùng `SQLiteOpenHelper` (Android) + `import SQLite3` (iOS) thay cho Room/CoreData/SwiftData nhằm giữ **`+0 KB`** ORM bloat và hỗ trợ đầy đủ `iOS 15.0+`?
3. **Xác nhận chính sách Android API 26–29 Trash Fallback:** Đồng ý **tuyệt đối không xóa vĩnh viễn âm thầm** trên API `< 30` (trả `requiresManualConfirmation` khi hệ điều hành không có Thùng rác 30 ngày)?
4. **Xác nhận Overnight không tự Trash:** Đồng ý quy trình Overnight ban đêm chỉ dừng ở `AWAITING_TRASH` + gửi thông báo sáng, và chỉ gọi OS Trash API khi người dùng chủ động xác nhận?

> **Đang dừng tại bước lập kế hoạch theo quy tắc Plan-First. Chờ lệnh phê duyệt từ Kiến trúc sư trưởng để bắt đầu triển khai Phase 2.**
