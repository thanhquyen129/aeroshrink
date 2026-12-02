# Kế hoạch Triển khai Chi tiết: [R01] — Phase 1: Commercial Image Engine, Motion/Live Photo Extractor & Metadata/Privacy Engine

> **Người lập:** Dev AI (Antigravity)  
> **Đối tượng duyệt:** Kiến trúc sư trưởng (Principal Architect)  
> **Ngày:** 2026-12-01  
> **Prompt tham chiếu:** `prompts/01_phase1_image_motion_metadata_engine.md`  
> **Trạng thái hiện tại:** `PLAN_PENDING_APPROVAL` *(Chưa sửa bất kỳ file code nào — tuân thủ quy tắc Plan-First)*

---

## 1. Mục tiêu Thương mại & Phạm vi Triển khai
Thay thế nhánh `MediaType.image` và `MediaType.motionPhoto` đang trả `unsupportedCodec` trong `MediaEngineBridge` (Android & iOS) bằng động cơ xử lý ảnh **100% Native Hardware/OS-level**, zero-OOM, bảo toàn trọn vẹn ký ức (EXIF/GPS/Display P3/HDR) ở Library mode và xóa sạch metadata định danh ở Privacy mode.

---

## 2. Cấu trúc Module & Thiết kế Chi tiết

### 2.1. Dependencies Bổ sung (Kiểm soát chặt Binary Size < 15 MB)
- **Android (`android/app/build.gradle.kts`):**
  - `implementation("androidx.exifinterface:exifinterface:1.3.7")` *(Jetpack ExifInterface đọc/ghi EXIF/GPS/Orientation/XMP an toàn, dung lượng nhẹ ~70 KB).*
  - `implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")` *(Điều phối nền không block UI thread và giới hạn concurrency bằng `Semaphore`, đồng bộ Kotlin `2.0.21`).*
  - `testImplementation("org.robolectric:robolectric:4.14.1")` *(CHỈ dùng ở `testImplementation` cho JVM unit test `ExifInterface`/`BitmapFactory`; **0 bytes** trong APK/AAB).*
  - `androidTestImplementation("androidx.test.ext:junit:1.2.1")` & `androidTestImplementation("androidx.test:runner:1.6.2")` *(Cho bộ instrumentation test chạy thực tế `ImageDecoder` + `Bitmap.compress` trên thiết bị/emulator).*
  - **Không thêm** bất kỳ thư viện nén ảnh bên thứ ba hay FFmpeg nào; chưa thêm `media3-transformer` ở Prompt 01 (để dành cho Prompt 02 nhằm giữ APK gọn nhất).
- **iOS (`ios/Podfile` / `project.pbxproj`):**
  - **0 Pod mới.** Chỉ sử dụng built-in Apple frameworks: `ImageIO`, `CoreGraphics`, `UniformTypeIdentifiers` (`UTType`), `Photos` (`PHAssetResourceManager` hook sẵn sàng cho Live Photo), `Foundation`.
- **Flutter (`pubspec.yaml`):**
  - **Không thêm** package mới nào (giữ nguyên cấu hình đã khóa ở R00).

---

### 2.2. Android Engine (`android/app/src/main/kotlin/com/tbapp/aeroshrink/`)

Tất cả các lớp trong `engine/` **tuyệt đối không** import `io.flutter.*`, `Activity`, `Fragment`, hay `View` (Iron Rule 2):

1. **`engine/image/ImageConcurrencyLimiter.kt`:**
   - Giới hạn cứng `maxConcurrentImages = min(3, max(1, Runtime.getRuntime().availableProcessors() / 2))`.
   - Liên kết với `ThermalMonitor.currentThermalLevel()`:
     - Khi `NOMINAL`: cho phép tối đa `maxConcurrentImages` (<= 3).
     - Khi `FAIR`: tự động hạ đồng thời xuống `1` (Iron Rule 7).
     - Khi `SERIOUS` hoặc `CRITICAL`: từ chối/tạm dừng ngay với `CompressionStatus.THERMAL_PAUSED` và `CompressionErrorCode.THERMAL_THROTTLED`.

2. **`engine/image/MotionPhotoExtractor.kt`:**
   - Đọc stream theo chunk 8 KB (không nạp toàn bộ file 20–50 MB vào RAM).
   - Hỗ trợ **cả 2 chuẩn Motion Photo phổ biến trên Android**:
     - **Google Pixel / Android 11+ (`GCamera:MotionPhoto == 1`):** Parse `Container:Directory` (`Item:Mime` = `image/jpeg` / `video/mp4`, `Item:Length`) để tính `primaryJpegEndOffset = fileSize - videoBytesLength`.
     - **Pixel đời cũ / Samsung (`GCamera:MicroVideo == 1`, `GCamera:MicroVideoOffset`, hoặc marker `MotionPhoto_Data` / `SEFT`):** Tính offset cắt tại ranh giới JPEG EOI (`0xFF 0xD9`) ngay trước box MP4 (`ftyp`).
   - Xác thực JPEG SOI (`0xFF 0xD8`) và EOI (`0xFF 0xD9`), cắt ghi phần ảnh tĩnh gốc sang file tạm trong `StorageGuard`, đồng thời loại bỏ XMP MotionPhoto/MicroVideo metadata thừa để Gallery nhận diện là ảnh tĩnh sạch (không lỗi metadata video).
   - Nếu là ảnh thường (không chứa Motion Photo payload), trả về kết quả phân tích để pipeline xử lý tiếp hoặc áp dụng Smart Skip khi không đạt >10% tiết kiệm.

3. **`engine/metadata/MetadataHandler.kt`:**
   - Dùng `androidx.exifinterface.media.ExifInterface`:
   - **`stripPrivacyMetadata == false` (Library Shrink Mode):**
     - Copy đầy đủ `TAG_DATETIME_ORIGINAL`, `TAG_DATETIME_DIGITIZED`, `TAG_DATETIME`, `TAG_SUBSEC_TIME*`, `TAG_OFFSET_TIME*`, toàn bộ GPS (`TAG_GPS_LATITUDE*`, `TAG_GPS_LONGITUDE*`, `TAG_GPS_ALTITUDE*`, `TAG_GPS_TIMESTAMP`, `TAG_GPS_DATESTAMP`, `TAG_GPS_PROCESSING_METHOD`), camera/lens/exposure tags (`TAG_MAKE`, `TAG_MODEL`, `TAG_LENS_*`, `TAG_F_NUMBER`, `TAG_EXPOSURE_TIME`, `TAG_ISO_SPEED_RATINGS`, `TAG_FOCAL_LENGTH*`).
     - **Chống xoay ảnh kép (Double-Rotation Guard):** Khi pixel đã được `ImageDecoder`/`Bitmap` xoay sẵn về upright, ép ghi `TAG_ORIENTATION = ExifInterface.ORIENTATION_NORMAL`; chỉ copy nguyên `TAG_ORIENTATION` gốc khi cắt byte nguyên bản (`extractStillOnly` không re-decode).
     - Bảo toàn ICC / Display P3 profile (qua `ColorSpace.Named.DISPLAY_P3` trên `ImageDecoder` / `Bitmap` API 29+ và copy JPEG `APP2` `ICC_PROFILE` chunk nếu đích là JPEG thiếu ICC).
   - **`stripPrivacyMetadata == true` (Privacy Stripper Mode):**
     - Xóa **100%** toàn bộ GPS tags, `TAG_MAKE`, `TAG_MODEL`, `TAG_BODY_SERIAL_NUMBER`, `TAG_CAMERA_OWNER_NAME`, `TAG_LENS_*`, `TAG_SOFTWARE`, `TAG_USER_COMMENT`, `TAG_ARTIST`, `TAG_COPYRIGHT`, `TAG_IMAGE_DESCRIPTION`, và thumbnail nhúng trong EXIF (tránh rò ảnh gốc/GPS qua thumbnail).
     - Giữ đúng `TAG_ORIENTATION` (`ORIENTATION_NORMAL` nếu đã bake pixel) và giữ nguyên ICC / Display P3 profile để ảnh không bị xoay ngược hay nhợt màu.

4. **`engine/image/PerceptualImageCompressor.kt`:**
   - **Decode anti-OOM:**
     - **API 28+ (`ImageDecoder`):** Dùng `ImageDecoder.OnHeaderDecodedListener` đọc `info.size` TRƯỚC khi cấp phát RAM, tính `targetW`/`targetH` theo preset (không bao giờ upscale), đặt `decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE` (bắt buộc để `Bitmap.compress()` đọc được pixel), giữ wide color space nếu hỗ trợ (`Display P3`).
     - **API 26–27 (`BitmapFactory`):** Pass 1 `inJustDecodeBounds = true` -> tính `inSampleSize` lũy thừa của 2 -> Pass 2 decode `ARGB_8888`, nếu vẫn lớn hơn `maxLongEdge` thì scale 1 lần và `recycle()` bitmap trung gian ngay lập tức.
     - Mọi `Bitmap` luôn được gọi `bitmap.recycle()` trong khối `finally`.
   - **Encode & Profiles:**
     - Định dạng đích: `OutputFormat.WEBP` hoặc `AUTO_OPTIMAL` (khi có kênh alpha hoặc tối ưu dung lượng) dùng `Bitmap.CompressFormat.WEBP_LOSSY` (API 30+) / `WEBP` (API 26–29); `OutputFormat.JPEG` hoặc `AUTO_OPTIMAL` cho ảnh chụp chuẩn dùng `Bitmap.CompressFormat.JPEG` (để bảo toàn tối đa tương thích EXIF + ICC APP2 trên mọi phiên bản Android). Nếu truyền `HEIC`/`HEVC`/`H264` cho `MediaType.IMAGE` trên Android thì trả `CompressionErrorCode.UNSUPPORTED_CODEC` rõ ràng (hoặc tự map nếu `AUTO_OPTIMAL`). *(Đề xuất cụ thể: `AUTO_OPTIMAL` dùng `JPEG` cho ảnh chụp thường để bảo toàn EXIF/GPS/APP2 ICC 100% ở API 26–35, và `WEBP_LOSSY`/`WEBP` khi ảnh có alpha transparency hoặc người dùng chọn `OutputFormat.WEBP`; nếu người dùng chọn `HEIC` trên Android thì fallback hoặc báo `UNSUPPORTED_CODEC` — cần xác nhận ưu tiên từ Kiến trúc sư trưởng nếu muốn `HEIC` fallback sang `JPEG`/`WEBP` hay từ chối).*
     - `maxClarity`: giữ nguyên độ phân giải gốc (hoặc `request.maxDimensionPx` nếu có), chất lượng `86%`.
     - `smartBalance`: cạnh dài tối đa `2560px` (không upscale), chất lượng `80%`.
     - `ultraSave`: cạnh dài tối đa `1600px`, chất lượng `70%`.
     - `extractStillOnly`: trích xuất ảnh tĩnh sạch từ Motion Photo (không mất chất lượng nếu là JPEG thuần), áp dụng privacy strip nếu được bật.
     - `targetSize`: Tìm kiếm nhị phân có giới hạn (**tối đa 6 vòng**) điều chỉnh quality (chặn sàn `35%`) **và áp dụng `MetadataHandler` trước khi đo kích thước file** để bảo đảm tổng dung lượng sau khi gắn EXIF/ICC nằm gọn trong **`[target * 0.85, target]`** (`[-15%, 0%]`). Nếu tại `quality = 35%` vẫn vượt `targetSizeBytes`, giảm kích thước cạnh theo tỷ lệ căn bậc hai (`scaleFactor`) và lặp tinh chỉnh, xóa ngay mọi file nháp không đạt trong vòng lặp/`finally`.
   - **Output Integrity & Smart Skip:**
     - Xác thực file đầu ra `exists && length > 0` và decode header `width > 0 && height > 0`.
     - Với các preset không phải `targetSize`, kiểm tra tiết kiệm theo số học nguyên: nếu `(originalSize - compressedSize) * 10 < originalSize` (tiết kiệm < 10%), xóa file tạm ngay lập tức và trả `CompressionStatus.SKIPPED_NO_GAIN` (`outputTempPath = null`).

---

### 2.3. iOS Engine (`ios/Runner/Engine/`)

Tất cả các lớp trong `Engine/` chỉ import `Foundation`, `ImageIO`, `CoreGraphics`, `UniformTypeIdentifiers` (tuyệt đối không import `Flutter`, `UIKit` Views, hay `SwiftUI`):

1. **`Engine/Image/ImageConcurrencyLimiter.swift`:**
   - Actor / `DispatchSemaphore` giới hạn tối đa `min(3, max(1, ProcessInfo.processInfo.processorCount / 2))`.
   - Đọc `ThermalMonitor`: `.fair` hạ xuống 1; `.serious`/`.critical` trả `.thermalPaused` + `.thermalThrottled`.

2. **`Engine/Image/LivePhotoExtractor.swift`:**
   - Xử lý `extractStillOnly` / `motionPhoto` trên đường dẫn đầu vào: bóc tách ảnh tĩnh độ phân giải cao nhất từ asset/container ảnh động (loại bỏ track MOV/video phụ trợ nếu có, đồng thời có hàm tách XMP MotionPhoto fallback nếu người dùng gửi ảnh từ Android sang iPhone), bảo toàn chất lượng HEIC/JPEG và metadata gốc.

3. **`Engine/Metadata/MetadataHandler.swift`:**
   - Thao tác trực tiếp trên metadata dictionary từ `CGImageSourceCopyPropertiesAtIndex` (không tạo `UIImage`):
   - **`stripPrivacyMetadata == false`:** Bảo toàn `{Exif}`, `{TIFF}`, `{GPS}`, `ColorModel`/`ProfileName` (Display P3 / ICC), cùng auxiliary HDR Gain Map (`kCGImageAuxiliaryDataTypeHDRGainMap` khi giữ nguyên kích thước gốc). Chuẩn hóa orientation theo trạng thái thumbnail/transform để không xoay sai ảnh.
   - **`stripPrivacyMetadata == true`:** Xóa sạch `{GPS}`, `{MakerApple}`, `{IPTC}`, `{XMP}`, `{8BIM}`; xóa `Make`, `Model`, `Software`, `Artist`, `Copyright`, `UserComment`, `LensMake`, `LensModel`, `LensSerialNumber`, `BodySerialNumber`, `CameraOwnerName`, `ImageUniqueID` khỏi `{TIFF}`/`{Exif}`; giữ nguyên `Orientation` trực quan và `ProfileName`/`ColorModel` (Display P3 / sRGB).

4. **`Engine/Image/PerceptualImageCompressor.swift`:**
   - Đọc header qua `CGImageSourceCreateWithURL` (`kCGImageSourceShouldCache: false`).
   - Downsample trực tiếp bằng `CGImageSourceCreateThumbnailAtIndex` (`kCGImageSourceCreateThumbnailFromImageAlways: true`, `kCGImageSourceThumbnailMaxPixelSize`) trong `autoreleasepool { ... }` — không cấp phát full-res bitmap `UIImage` trong RAM.
   - Encode qua `CGImageDestinationCreateWithURL`: ưu tiên `UTType.heic` khi hệ thống hỗ trợ (kiểm tra `CGImageDestinationCopyTypeIdentifiers()`), tự động fallback `UTType.jpeg` nếu thiếu encoder HEIC hoặc ảnh nguồn không phù hợp / người dùng chọn `.jpeg`.
   - Triển khai đầy đủ 5 preset (`maxClarity`, `smartBalance`, `ultraSave`, `extractStillOnly`, `targetSize` binary search tối đa 6 vòng + downscale fallback nằm gọn trong `[-15%, 0%]`), kiểm tra integrity (`width > 0 && height > 0 && size > 0`), và Smart Skip `< 10%` xóa ngay file tạm.

---

### 2.4. Cập nhật Bridge Nền, Cleanup Lifecycle & Debug Harness
- **`MediaEngineBridge.kt` & `MediaEngineBridge.swift`:**
  - Chạy `compressMedia` bất đồng bộ trên background executor/queue (không block UI thread), giữ nguyên thứ tự kiểm tra đầu vào từ R00:
    1. Cancelled -> `CANCELLED` + `NONE`
    2. Blank / missing / directory / `0`-byte -> `CORRUPTED_INPUT`; unreadable / Cocoa no-permission -> `PERMISSION_DENIED`
    3. `StorageGuard.checkPreflight()` fail -> `INSUFFICIENT_STORAGE`
    4. Route `MediaType.IMAGE` / `MediaType.MOTION_PHOTO` vào `PerceptualImageCompressor` (có hỗ trợ hủy giữa chừng qua `cancelTask(taskId)` và đẩy tiến độ `0.0 -> 1.0` qua `MediaEngineProgressApi.onProgress` trên Main Looper / `DispatchQueue.main`).
    5. `MediaType.VIDEO` vẫn trả `UNSUPPORTED_CODEC` cho tới Prompt 02.
  - **Cải tiến Lifecycle File Tạm (Rất quan trọng):**
    - Nếu kết quả là `SUCCESS`: xóa toàn bộ file nháp trung gian của `taskId` **ngoại trừ** `outputTempPath` hợp lệ trả về cho Flutter.
    - Nếu là `SKIPPED_NO_GAIN`, `CANCELLED`, `THERMAL_PAUSED`, `FAILED`, hoặc exception: `try/finally` (Kotlin) / `defer` (Swift) dọn sạch 100% thư mục `aeroshrink_work/<taskId>/`.
- **iOS `project.pbxproj`:** Đăng ký đầy đủ các file `.swift` mới vào target `Runner` và `RunnerTests`.
- **Flutter (`EngineDebugScreen` / `EngineDebugController`):** Cho phép chọn `MediaType.motionPhoto` / `extractStillOnly` trực tiếp trên màn debug (đã có sẵn dropdown từ R00; chỉ tinh chỉnh nhỏ nếu cần hiển thị rõ thêm thông tin ảnh test, không đổi hợp đồng Pigeon).

---

## 3. Kế hoạch Kiểm thử Bắt buộc (6 Kịch bản Bắt buộc + Biên)
1. **Android (`src/test/` JVM + Robolectric `ExifInterface` & `src/androidTest/` Instrumentation):**
   - `MotionPhotoExtractorTest.kt` (JVM): test XMP `Container:Directory` + `GCamera:MicroVideoOffset` + JPEG không phải Motion Photo + file cắt cụt lỗi.
   - `MetadataHandlerTest.kt` (JVM + Robolectric): test giữ 100% `DateTimeOriginal` + GPS khi `stripPrivacyMetadata = false`; xóa sạch GPS, Make/Model, Lens, Software khi `stripPrivacyMetadata = true` và giữ `ORIENTATION_NORMAL` + màu chuẩn.
   - `PerceptualImageCompressorTest.kt` (JVM + AndroidTest):
     - Target-size `100 KB` hạ cánh chuẩn trong `[85 KB, 100 KB]` với ảnh lớn + dọn sạch toàn bộ file nháp binary search.
     - Smart Skip kích hoạt (`skippedNoGain`) khi file đã nén sẵn và xóa file tạm.
     - File `0-byte` / header hỏng trả `corruptedInput` với `0` file rác trong `aeroshrink_work/`.
     - Hủy ngang giữa chừng (`cancelTask`) + kiểm tra concurrency cap (`<= 3` hoặc `1` khi thermal `FAIR`, `THERMAL_PAUSED` khi `SEVERE`).
2. **iOS (`ios/RunnerTests/`):**
   - `PerceptualImageCompressorTests.swift`, `MetadataHandlerTests.swift`, `MotionAndLivePhotoExtractorTests.swift` với đủ 6 kịch bản bắt buộc trên (đăng ký vào `RunnerTests` trong `project.pbxproj`; sẽ chạy thực tế trên macOS/Xcode nếu có, nếu không ghi rõ `NOT_AVAILABLE_IN_ENV` / `PENDING_DEVICE_VERIFICATION`).
3. **Cross-Audit & Báo cáo:**
   - Chạy `flutter analyze`, `flutter test`, `gradlew.bat :app:testDebugUnitTest assembleDebug`, `gradlew.bat compileDebugAndroidTestKotlin` (xác minh test instrumentation biên dịch sạch).
   - Thực hiện cross-audit bằng `qa-auditor-runner` và nộp `report/R01_image_motion_metadata_engine.md`.

---

## 4. Điểm cần Kiến trúc sư trưởng xác nhận trước khi code
1. **Lựa chọn định dạng `OutputFormat.AUTO_OPTIMAL` trên Android:** Đề xuất mặc định encode **JPEG** cho ảnh không có alpha (nhằm bảo toàn 100% EXIF + GPS + Display P3 ICC APP2 ở mọi máy Android 8–15) và **WebP (`WEBP_LOSSY` / `WEBP`)** khi ảnh nguồn có kênh alpha (ví dụ PNG trong suốt) hoặc khi người dùng chọn tường minh `OutputFormat.webp`. Còn nếu người dùng chọn `OutputFormat.heic` trên Android (vốn `Bitmap.CompressFormat` không hỗ trợ ghi HEIC trực tiếp ở API 26–35), bạn muốn fallback sang `JPEG` hay trả `UNSUPPORTED_CODEC`?
2. **Test `androidx.exifinterface` trên Windows:** Bạn có duyệt thêm `testImplementation("org.robolectric:robolectric:4.14.1")` (chỉ nằm trong test JVM, **0 byte** trong APK/AAB release) để kiểm chứng đọc/ghi EXIF thật trong `testDebugUnitTest` ngay trên Windows, song song với bộ `androidTest`?
