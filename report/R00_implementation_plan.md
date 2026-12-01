# Kế hoạch Triển khai & Trạng thái Kiểm tra Hiện tại: [R00] — Commercial Bootstrap, Pigeon Contract Lock & StorageGuard

> **Người lập:** Dev AI (Antigravity)  
> **Đối tượng duyệt:** Kiến trúc sư trưởng (Principal Architect)  
> **Ngày:** 2026-12-01  
> **Prompt tham chiếu:** `prompts/00_bootstrap_and_contract_lock.md`  
> **Trạng thái hiện tại:** `PLAN_PENDING_APPROVAL` *(Chưa tạo/chỉnh sửa bất kỳ file code nào theo quy tắc Plan-First)*

---

## 1. Kết quả kiểm tra hiện trạng (Đã thực hiện)

### 1.1. Tài liệu & Hợp đồng đã đọc đầy đủ
- `AGENTS.md`
- `.agent/rules/architect-iron-rules.md`
- `docs/ARCHITECTURE_SPEC.md`
- `docs/REPORT_TEMPLATE.md`
- `pigeons/media_engine_api.dart`
- `prompts/00_bootstrap_and_contract_lock.md`
- `README.md`, `report/README.md`
- Các hồ sơ subagent trong `.agent/agents/`: `android-media-engineer.md`, `ios-media-engineer.md`, `flutter-ui-architect.md`, `qa-stress-auditor.md`

### 1.2. Hiện trạng cấu trúc repo (`f:\code\aeroshrink`)
- Repo hiện chỉ ở trạng thái **khung thư mục khởi tạo** (chứa các file `.gitkeep` trong `lib/`, `android/`, `ios/`), **chưa có** `pubspec.yaml`, `android/app/build.gradle.kts`, `ios/Runner.xcodeproj`, hay file code nào được sinh ra (`flutter create` chưa được chạy).
- Chưa khởi tạo Git repository (`.git` chưa tồn tại).
- Hợp đồng Pigeon tại `pigeons/media_engine_api.dart` đang nguyên vẹn (142 dòng), định nghĩa đầy đủ:
  - Enums: `MediaType`, `CompressionPreset`, `OutputFormat`, `CompressionStatus`, `CompressionErrorCode`, `DeviceThermalLevel`
  - Models: `CompressionRequest`, `CompressionResult`, `StorageCheckResult`
  - `@HostApi() MediaEngineHostApi`: `compressMedia` (`@async`), `cancelTask`, `checkStoragePreflight`, `getThermalLevel`, `cleanupAllTempFiles`
  - `@FlutterApi() MediaEngineProgressApi`: `onProgress`, `onThermalLevelChanged`

### 1.3. Kết quả kiểm tra môi trường build (`flutter doctor -v` & SDK)
- **Flutter / Dart:** `Flutter 3.24.5` (channel stable), `Dart 3.5.4` trên Windows x64.
- **Android Toolchain:** Đã cài sẵn Android SDK tại `C:\Users\nguyenthanhbinh\AppData\Local\Android\Sdk` (các platform gồm `android-33`, `android-34`, `android-35`, `android-36`; build-tools `36.0.0`), JDK `17.0.12+7-LTS` tại `C:\Users\nguyenthanhbinh\jdk17\bin\java`, Android Studio `2024.3.2`, đã chấp nhận toàn bộ Android licenses.
  - Có thể chạy trực tiếp trên máy này: `dart run pigeon`, `flutter analyze`, `flutter test`, `./gradlew testDebugUnitTest`, `./gradlew assembleDebug` / `flutter build apk`.
- **iOS Toolchain:** Không khả dụng trên Windows (`xcodebuild` / `XCTest` / iOS Simulator / thiết bị thật iOS). Các lệnh build & kiểm thử iOS sẽ được ghi nhận rõ là `NOT_AVAILABLE_IN_ENV` / `PENDING_DEVICE_VERIFICATION` kèm lệnh chạy chuẩn xác trên macOS/Xcode khi xuất báo cáo nghiệm thu sau khi code.

---

## 2. Implementation Plan — Prompt 00 (Chờ duyệt trước khi ghi code)

### Bước 1: Khởi tạo dự án Flutter & Chuẩn hóa Build Hygiene
1. Chạy `flutter create --org com.tbapp --project-name aeroshrink --platforms=android,ios .` (giữ nguyên toàn bộ file hiện có như `AGENTS.md`, `README.md`, `docs/`, `pigeons/`, `prompts/`, `report/`, `.agent/` và cấu trúc thư mục sẵn có).
2. Cấu hình `pubspec.yaml`:
   - `dev_dependencies`: chỉ thêm `pigeon` (tương thích Dart `3.5.4`), giữ `flutter_test` và `flutter_lints`.
   - `dependencies`: chỉ thêm gói chuẩn tối thiểu cần cho Phase 1 debug harness (dự kiến `file_picker` để chọn file media gốc phục vụ benchmark mà không làm biến đổi byte/EXIF như Photo Picker; xem xét thêm `permission_handler` nếu thật sự cần và ghi rõ từng package + ước tính dung lượng). **Tuyệt đối không** dùng FFmpeg, wrapper nén bên thứ ba, hoặc SDK analytics/quảng cáo.
3. **Cấu hình Android (`android-media-engineer`):**
   - Đảm bảo Gradle dùng Kotlin DSL (`android/settings.gradle.kts`, `android/build.gradle.kts`, `android/app/build.gradle.kts`) với `namespace = "com.tbapp.aeroshrink"` và `applicationId = "com.tbapp.aeroshrink"`.
   - Thiết lập `minSdk = 26`, `compileSdk = 35`, `targetSdk = 35`, Kotlin 2.x, Coroutines.
   - Bật R8/ProGuard cho release (`isMinifyEnabled = true`, `isShrinkResources = true`) kèm `android/app/proguard-rules.pro` bảo toàn Flutter và Pigeon bindings.
   - Tối ưu ABI packaging cho `arm64-v8a` và `armeabi-v7a` qua `ndk.abiFilters`.
   - Kiểm tra `android/app/src/main/AndroidManifest.xml` (tên ứng dụng `AeroShrink`, các quyền/queries tối thiểu cho debug file picker).
4. **Cấu hình iOS (`ios-media-engineer`):**
   - Kiểm tra Bundle Identifier `com.tbapp.aeroshrink` cho mọi cấu hình (`Debug`, `Release`, `Profile`) trong `ios/Runner.xcodeproj/project.pbxproj`.
   - Đặt minimum deployment target `IPHONEOS_DEPLOYMENT_TARGET = 15.0` (và `ios/Podfile` `platform :ios, '15.0'`).
   - Kiểm tra `ios/Runner/Info.plist` (`CFBundleDisplayName = AeroShrink`, `NSPhotoLibraryUsageDescription` nếu cần cho debug picker).

### Bước 2: Khóa Hợp đồng & Sinh Code Pigeon
1. Giữ nguyên `pigeons/media_engine_api.dart` không thay đổi.
2. Chạy `dart run pigeon --input pigeons/media_engine_api.dart` để sinh:
   - `lib/core/generated/media_engine_api.g.dart`
   - `android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaEngineApi.g.kt`
   - `ios/Runner/Bridge/MediaEngineApi.g.swift`
3. Tạo lớp trừu tượng gateway phía Dart tại `lib/core/contracts/media_engine_gateway.dart` bọc `MediaEngineHostApi` và `MediaEngineProgressApi` để tách biệt tầng UI/controller khỏi platform channel và hỗ trợ unit test.

### Bước 3: Triển khai `StorageGuard`, `ThermalMonitor` & Nối Bridge Native
Phối hợp `android-media-engineer` và `ios-media-engineer`, bảo đảm **cách ly tuyệt đối Engine / UI** (tuyệt đối không import Flutter, `Activity`, `Fragment`, `UIViewController`, hay `SwiftUI` bên trong `engine/` hoặc `Engine/`):

1. **Android (`android/app/src/main/kotlin/com/tbapp/aeroshrink/`):**
   - `engine/common/StorageGuard.kt`:
     - Thư mục làm việc cô lập `<cacheDir>/aeroshrink_work/`.
     - Interface `DiskSpaceProvider` (mặc định `StatFsDiskSpaceProvider` dùng `StatFs.availableBytes`) để test biên chính xác trên JVM.
     - `checkPreflight(inputSizeBytes)`: tính `requiredBytes = ceil(inputSizeBytes * 1.5)` có chống tràn số `Long`, kiểm tra `availableBytes > requiredBytes` (xử lý an toàn biên `0` và số âm).
     - `createTempOutputFile(taskId, extension)`: chuẩn hóa chống path traversal (`..`, `/`, `\`), tạo file duy nhất nguyên tử bên trong `aeroshrink_work/<safeTaskId>/`.
     - `cleanupTaskFiles(taskId)`, `cleanupAllTempFiles()`, và `sweepOrphanedTempFiles(activeTaskIds, maxAgeMs = 24h)` (chạy khi khởi động app, không theo symlink ra ngoài sandbox, mọi lỗi/cleanup nằm trong `try { ... } finally { ... }`).
   - `engine/common/ThermalMonitor.kt`:
     - Đọc `PowerManager.currentThermalStatus` trên API 29+ (`NONE`/`LIGHT` -> `nominal`, `MODERATE` -> `fair`, `SEVERE` -> `serious`, `CRITICAL`/`EMERGENCY`/`SHUTDOWN` -> `critical`), fallback an toàn về `nominal` trên API 26–28.
     - Tách hàm thuần `mapAndroidThermalStatus(status: Int)` để unit test đầy đủ.
     - Đăng ký `PowerManager.OnThermalStatusChangedListener` (API 29+), khử trùng lặp (deduplicate) các mức giống nhau liên tiếp, có `startListening()` / `stopListening()` tránh rò rỉ listener.
   - `bridge/MediaEngineBridge.kt` & `MainActivity.kt`:
     - Nối `MediaEngineHostApi` (`checkStoragePreflight`, `getThermalLevel`, `cleanupAllTempFiles`, `cancelTask` hoạt động end-to-end ngay lập tức).
     - `compressMedia`: kiểm tra dung lượng đầu vào và `StorageGuard` preflight (trả `insufficientStorage` nếu thiếu dung lượng), còn lại trả về `CompressionResult` có cấu trúc rõ ràng với `status = CompressionStatus.failed` và `errorCode = CompressionErrorCode.unsupportedCodec` cho tới khi Prompts 01 & 02 hoàn thành.
     - Chạy quét file mồ côi >24h lúc khởi động và chuyển tiếp `ThermalMonitor` lên `MediaEngineProgressApi.onThermalLevelChanged` trên Main Looper.

2. **iOS (`ios/Runner/`):**
   - `Engine/Common/StorageGuard.swift`:
     - Thư mục làm việc cô lập `FileManager.default.temporaryDirectory/aeroshrink_work/`.
     - Protocol `DiskSpaceProviding` (mặc định dùng `URLResourceKey.volumeAvailableCapacityForImportantUsageKey`, fallback `.volumeAvailableCapacityKey`).
     - Triển khai đồng nhất kiểm tra `1.5x` chống tràn số, `createTempOutputFile(taskId, extension)` chống path traversal, `cleanupTaskFiles`, `cleanupAllTempFiles`, và `sweepOrphanedTempFiles` (>24h).
   - `Engine/Common/ThermalMonitor.swift`:
     - Ánh xạ `ProcessInfo.processInfo.thermalState` (`.nominal`, `.fair`, `.serious`, `.critical`), theo dõi `ProcessInfo.thermalStateDidChangeNotification`, khử trùng lặp và gỡ observer trong `stopListening()` / `deinit`.
   - `Bridge/MediaEngineBridge.swift` & `AppDelegate.swift`:
     - Nối `MediaEngineHostApi`, quét file mồ côi lúc khởi động, đẩy cập nhật nhiệt độ qua `MediaEngineProgressApi.onThermalLevelChanged` trên main thread (`@MainActor` / `DispatchQueue.main`), và trả `CompressionStatus.failed` + `CompressionErrorCode.unsupportedCodec` có cấu trúc cho `compressMedia` đến khi Prompts 01 & 02 hoàn thành.

### Bước 4: Màn hình `EngineDebugScreen` tối giản cho Phase 1 (`flutter-ui-architect`)
1. Xây dựng `lib/features/engine_debug/`:
   - `engine_debug_strings.dart`: tách toàn bộ chuỗi hiển thị khỏi widget (sẵn sàng đa ngôn ngữ EN/VI).
   - `engine_debug_controller.dart`: `ChangeNotifier` điều phối preflight, thermal live stream, cleanup temp, chọn file, tham số nén (`MediaType`, `CompressionPreset`, `OutputFormat`, `stripPrivacyMetadata`), tiến trình và kết quả.
   - `engine_debug_screen.dart`: Giao diện Material 3 hỗ trợ Light & Dark mode gồm:
     - Thẻ hiển thị mức nhiệt độ real-time + nút làm mới.
     - Thẻ kiểm tra Storage Preflight (nhập dung lượng test MB/bytes, xem `hasEnoughSpace`, `availableBytes`, `requiredBytes`).
     - Thẻ dọn thư mục tạm (`cleanupAllTempFiles` + hiển thị tổng bytes thu hồi).
     - Khu vực Media Runner: chọn file bằng `file_picker`, chọn preset/format/privacy toggle, chạy `compressMedia` / `cancelTask`, hiển thị `originalSize`, `compressedSize`, `% saved`, `durationMs`, `status`, `errorCode`, `outputTempPath`, `errorMessage`.
2. Đấu nối `lib/app/aeroshrink_app.dart` và `lib/main.dart`.

### Bước 5: Automated Tests, Cross-Audit nội bộ (`qa-stress-auditor`) & Báo cáo Nghiệm thu
1. **Android Unit Tests (`android/app/src/test/kotlin/com/tbapp/aeroshrink/engine/common/`):**
   - `StorageGuardTest.kt`: kiểm tra ngưỡng biên `1.5x` (`1499` / `1500` / `1501`), input `0` và âm, chống tràn số, chống path traversal, xóa theo `taskId`, xóa toàn bộ, và quét file mồ côi >24h giữ lại task đang chạy.
   - `ThermalMonitorTest.kt`: ánh xạ toàn bộ mã `THERMAL_STATUS_*`, giá trị lạ, khử trùng lặp callback, và fallback API 26–28.
2. **iOS XCTests (`ios/RunnerTests/`):**
   - `StorageGuardTests.swift` và `ThermalMonitorTests.swift` với bộ test biên & cleanup tương đương.
3. **Flutter / Dart Tests (`test/`):**
   - `test/features/engine_debug/engine_debug_controller_test.dart`
   - `test/features/engine_debug/engine_debug_screen_test.dart`
4. **Chạy kiểm chứng thực tế trên môi trường hiện có:**
   - `flutter analyze` (mục tiêu 0 warnings/errors)
   - `flutter test`
   - `android\gradlew.bat testDebugUnitTest`
   - `android\gradlew.bat assembleDebug`
5. **Xuất báo cáo nghiệm thu chính thức:**
   - Sau khi `qa-stress-auditor` rà soát xong, ghi đầy đủ báo cáo theo đúng `docs/REPORT_TEMPLATE.md` vào `report/R00_bootstrap_and_contract_lock.md`.

---

## 3. Câu hỏi chờ Kiến trúc sư trưởng xác nhận
- Bạn có duyệt **Implementation Plan** ở trên để tôi bắt đầu triển khai code cho **Prompt 00** (và cuối cùng xuất báo cáo nghiệm thu `report/R00_bootstrap_and_contract_lock.md`) hay muốn điều chỉnh điểm nào trước (ví dụ: lựa chọn package picker cho debug harness)?
