# Kế hoạch Triển khai Chi tiết: [R02] — Phase 1 (T1.1): Commercial Hardware Video Compression Engine (Media3 Transformer & VideoToolbox)

> **Người lập:** Dev AI (Antigravity)  
> **Đối tượng duyệt:** Kiến trúc sư trưởng (Principal Architect)  
> **Ngày:** 2026-12-02  
> **Prompt tham chiếu:** `prompts/02_phase1_hardware_video_engine.md`  
> **Baseline Git hiện tại:** `20022ce` (`feat(r01): implement hardware image engine, motion/live photo still extractor, and metadata privacy handler`)  
> **Trạng thái hiện tại:** `APPROVED_WITH_ADJUSTMENTS` *(Đã cập nhật đầy đủ các chốt kỹ thuật bắt buộc của Kiến trúc sư trưởng trước khi triển khai)*

---

## 1. Mục tiêu Thương mại & Phạm vi Triển khai
Kích hoạt nhánh `MediaType.video` trên toàn tuyến Android (`Media3 Transformer` + `MediaCodec`) và iOS (`AVAssetReader` + `AVAssetWriter` / `VideoToolbox`) đạt chuẩn thương mại sẵn sàng phát hành:
- Tốc độ encode phần cứng mục tiêu **`< 20 giây`** cho video `4K60` dài 1 phút trên thiết bị tầm trung; **0% FFmpeg / 0% software x264/x265**.
- Streaming theo luồng sample buffer có backpressure, không nạp toàn bộ video vào RAM (**Peak RAM `< 250 MB`** trên app chính và sẵn sàng kiến trúc **`< 90 MB`** cho iOS Share Extension ở Phase 3).
- Giữ chuẩn **100% đồng bộ hình-tiếng (A/V sync)** kể cả với video VFR (Variable Frame Rate) quay từ iPhone, xử lý chuẩn **rotation matrix** (không méo tỷ lệ, không xoay ngang) và **10-bit HDR (HLG / PQ HDR10)** (không bạc màu / sai không gian màu).
- Bảo toàn `creationDate` + tọa độ GPS `ISO 6709` ở chế độ Library (`stripPrivacyMetadata = false`) và xóa sạch **100%** GPS + thông tin thiết bị ở chế độ Privacy (`stripPrivacyMetadata = true`).
- Khóa đồng thời cứng **`maxConcurrentVideos = 1`** (từ chối ngay yêu cầu video chồng lấn trực tiếp bằng `CompressionErrorCode.hardwareEncoderBusy`), hủy tức thời (`cancelTask`), báo tiến độ mượt `0.0 -> 1.0` có tiết lưu (`~8 Hz`), hậu kiểm container + độ lệch thời lượng `±0.5s`, và áp dụng quy tắc **Smart Skip `< 10%`**.

---

## 2. Giải trình 5 Điểm Kiến trúc Trọng yếu (Theo Yêu cầu Duyệt của Kiến trúc sư trưởng)

### 2.1. Phiên bản `androidx.media3`, Tương thích AGP 8.9.1 + Kotlin 2.0.21 & Ước tính Dung lượng APK Release
- **Phiên bản đề xuất chốt:** **`1.6.1`** (chỉ thêm đúng 2 artifact tối giản trong `android/app/build.gradle.kts`):
  ```kotlin
  val media3Version = "1.6.1"
  implementation("androidx.media3:media3-transformer:$media3Version")
  implementation("androidx.media3:media3-effect:$media3Version")
  ```
- **Lý do chọn `1.6.1` và ma trận tương thích:**
  1. **`compileSdk = 35` & AGP `8.9.1`:** `media3:1.6.1` được phát hành cho Android 15 (`minCompileSdk = 35`, `minSdk = 21` <= dự án `minSdk = 26`), tương thích 100% với cấu hình hiện tại mà **không** ép nâng `compileSdk` lên `36` preview/mới hơn như nhánh `1.8.x`.
  2. **Kotlin `2.0.21` & Coroutines `1.9.0`:** Nhánh `1.6.x` của Jetpack Media3 được biên dịch trên Kotlin `2.0.20` và `kotlinx-coroutines 1.9.0` — khớp ABI metadata trực tiếp với Kotlin `2.0.21` của dự án.
  3. **Kiến trúc `InAppMp4Muxer` chuẩn hóa:** Từ `1.6.0+`, Media3 tách rõ `InAppMp4Muxer` (hỗ trợ `InAppMp4Muxer.MetadataProvider` để kiểm soát `Mp4LocationData`, `Mp4TimestampData`, `MdtaMetadataEntry`) và tích hợp `CodecDB` tối ưu cấu hình hardware encoder.
  4. **Tuyệt đối không kéo bloat:** Không thêm `media3-ui`, không thêm `media3-exoplayer-dash`/`hls`/`rtsp`, không chứa bất kỳ thư viện `.so` JNI/FFmpeg nào (`0 byte` native `.so` tăng thêm).
- **Ước tính tác động dung lượng Binary Release:**
  - **Android APK/AAB (`isMinifyEnabled = true`, `isShrinkResources = true`):** Toàn bộ `media3-transformer` + `media3-effect` (cùng transitive `media3-common`, `media3-muxer`, `media3-extractor` phần MP4/MOV) là thuần Kotlin/Java DEX. Sau khi R8 cắt bỏ các extractor/effect không dùng tới, dung lượng DEX nén tăng ước tính **`+0.35 MB` đến `+0.55 MB` (`~360–560 KiB`)**:
    - `app-armeabi-v7a-release.apk`: từ `12.94 MiB` (R01) -> ước tính **`~13.30–13.50 MiB`** (**ĐẠT `< 15 MB`**).
    - `app-arm64-v8a-release.apk` / Play Store AAB: tăng tương ứng `~0.4–0.5 MiB` (phần dôi `0.5 MiB` của raw APK `arm64-v8a` do `libflutter.so` 16KB page-aligned không nén và plugin tạm `file_picker` sẽ được gỡ ở Phase 4 như đã ghi nhận tại R00/R01; bản AAB phân phối thực tế trên Play Store giữ vững **`< 15 MB`**).
  - **iOS (`Podfile` / `Runner`) & Flutter (`pubspec.yaml`):** **`0` dependency mới (`+0.00 MB`)** — chỉ dùng các framework hệ thống có sẵn của iOS (`AVFoundation`, `VideoToolbox`, `CoreMedia`, `CoreVideo`).
  - **R8 / ProGuard (`android/app/proguard-rules.pro`):** Media3 `1.6.1` đã đóng gói sẵn `consumer-proguard-rules` trong AAR; chúng tôi sẽ kiểm tra thực tế bằng `flutter build apk --release --split-per-abi` để bảo đảm R8 không strip nhầm bất kỳ constructor phản xạ nội bộ nào của `DefaultEncoderFactory` / `DefaultVideoFrameProcessor`.

---

### 2.2. Kiểm tra Phần cứng HEVC (`MediaCodecList`), Fallback H.264, Xử lý 10-bit HDR (HLG/PQ) & Rotation Matrix

#### A. Cơ chế dò tìm Encoder Phần cứng (`HardwareCodecCapabilityDetector.kt` & iOS `VideoToolbox`)
- **Tránh bẫy Software HEVC trên Android:** Nhiều máy giá rẻ/cũ đăng ký `c2.android.hevc.encoder` hoặc `OMX.google.hevc.encoder` (chạy bằng CPU, cực chậm và gây nóng máy). Chúng tôi duyệt `MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos` và lọc nghiêm ngặt:
  1. `codecInfo.isEncoder == true` và hỗ trợ đúng MIME (`MimeTypes.VIDEO_H265` = `"video/hevc"` hoặc `MimeTypes.VIDEO_H264` = `"video/avc"`).
  2. **Xác nhận 100% Hardware-Accelerated:**
     - Trên **API 29+ (`Build.VERSION.SDK_INT >= 29`)**: bắt buộc `codecInfo.isHardwareAccelerated && !codecInfo.isSoftwareOnly`.
     - Trên **API 26–28**: loại trừ toàn bộ tiền tố/hậu tố phần mềm (`OMX.google.*`, `c2.android.*`, `OMX.ffmpeg.*`, tên chứa `.sw.` hoặc `swvdec`).
  3. **Kiểm tra khung kích thước phần cứng (`VideoCapabilities`):** Kiểm tra `videoCapabilities.isSizeSupported(w, h)` (hoặc `isSizeSupported(h, w)` theo chiều buffer) và lấy `widthAlignment` / `heightAlignment` (mặc định căn chẵn bội số của `2`, hoặc bội số alignment của chip) để không bao giờ truyền kích thước lẻ (ví dụ `607x1080`) làm `MediaCodec.configure()` văng lỗi.
- **Chuỗi lựa chọn Codec & Fallback hai tầng:**
  - Nếu `OutputFormat` là định dạng ảnh (`JPEG`, `WEBP`, `HEIC`) hoặc `Preset == EXTRACT_STILL_ONLY` cho `MediaType.VIDEO` -> trả ngay `FAILED` + `UNSUPPORTED_CODEC`.
  - Khi `OutputFormat.AUTO_OPTIMAL`:
    - **Tầng 1 (Pre-flight probe):** Ưu tiên `video/hevc` phần cứng; nếu máy không có HEVC phần cứng hoặc không hỗ trợ độ phân giải đích -> tự động chuyển mượt sang `video/avc` (H.264) phần cứng.
    - **Tầng 2 (Runtime resilience):** Nếu `Transformer` văng `ExportException` do lỗi khởi tạo encoder HEVC của OEM (`ERROR_CODE_ENCODER_INIT_FAILED` / `ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED`), động cơ tự động xóa file nháp lỗi và **fallback chạy lại 1 lần sang H.264 + SDR tone-map** trước khi báo lỗi.
  - Trên **iOS**: Kiểm tra khả năng encode phần cứng `AVVideoCodecType.hevc` (qua `VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)` / `AVAssetExportSession.allExportPresets()` chứa `AVAssetExportPresetHEVCHighestQuality` và `writer.canApply(outputSettings:forMediaType:.video)`), mặc định dùng `.hevc` và tự động fallback sang `.h264` trên thiết bị cũ.

#### B. Xử lý Video 10-bit HDR (HLG / PQ HDR10 / Dolby Vision) Không Bạc Màu
- **Nguyên nhân lệch/bạc màu phổ biến:** Đưa luồng pixel 10-bit `BT.2020` (`HLG` / `PQ ST2084`) vào encoder 8-bit `BT.709` mà không chuyển đổi hàm truyền sáng (transfer function) hoặc không gắn tag màu đầu ra.
- **Giải pháp trên Android (`Media3 Composition.HdrMode`):**
  - Đọc `METADATA_KEY_COLOR_TRANSFER` (`COLOR_TRANSFER_HLG = 7`, `COLOR_TRANSFER_ST2084 = 6`) và `METADATA_KEY_COLOR_STANDARD` (`COLOR_STANDARD_BT2020 = 6`) từ `MediaMetadataRetriever`.
  - **Chế độ giữ nguyên HDR (`maxClarity` / `smartBalance` + đích là `HEVC` + encoder phần cứng hỗ trợ 10-bit `HEVCProfileMain10` / `HEVCProfileMain10HDR10` trên API 29+):** Đặt `Composition.Builder.setHdrMode(Composition.HDR_MODE_KEEP_HDR)`. Nếu OEM encoder từ chối cấu hình 10-bit lúc khởi chạy, tự động fallback sang tone-map SDR.
  - **Chế độ Tone-map sang SDR chuẩn màu (`ultraSave`, `targetSize`, hoặc khi fallback sang `H.264` 8-bit / thiếu encoder 10-bit):**
    - Trên **API 29+**: Đặt `Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL` để shader OpenGL của `media3-effect` ánh xạ dải sáng `BT.2020 HLG/PQ -> BT.709 SDR` chính xác, giữ màu da và vùng cháy sáng tự nhiên.
    - Trên **API 26–28** (Android chưa hỗ trợ OpenGL HDR tone-mapping): nếu gặp nguồn 10-bit HDR mà phần cứng không hỗ trợ, bắt gọn `ExportException` và trả `UNSUPPORTED_CODEC` minh bạch thay vì xuất video sai màu/xanh hình.
- **Giải pháp trên iOS (`VideoToolbox` + `CoreVideo` Color Properties):**
  - Đọc `CMFormatDescription` của video track nguồn (`kCVImageBufferTransferFunctionKey` = `ITU_R_2100_HLG` / `SMPTE_ST_2084_PQ`, `kCVImageBufferColorPrimariesKey` = `ITU_R_2020`).
  - **Nhánh giữ HDR (`maxClarity` / `smartBalance` + `.hevc` hỗ trợ Main10):**
    - `AVAssetReaderTrackOutput` xuất trực tiếp `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`'x420'`, không qua RGB trung gian).
    - `AVAssetWriterInput` cấu hình `AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel` và gắn nguyên bộ `AVVideoColorPropertiesKey` (`ITU_R_2020` primaries + `ITU_R_2100_HLG` hoặc `SMPTE_ST_2084_PQ` transfer + `ITU_R_2020` YCbCr matrix).
  - **Nhánh chuyển về SDR (`ultraSave`, `targetSize`, hoặc fallback `.h264` 8-bit):**
    - Yêu cầu phần cứng `AVAssetReader` giải mã & chuyển đổi màu sang `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` kèm không gian màu đích `Rec.709` (`AVVideoColorPropertiesKey` = `ITU_R_709_2`), và ghi tag `ITU_R_709_2` đồng bộ trên `AVAssetWriterInput`. Với video SDR / Wide Color `P3_D65`, sao chép nguyên vẹn `P3_D65` / `ITU_R_709_2` để không bị nhợt màu.

#### C. Xử lý Rotation Matrix (`0° / 90° / 180° / 270°`) Chống Xoay Ngang & Chống Bóp Nhầm Video Dọc
- **Trên Android (`Media3 Presentation`):**
  - *Cạm bẫy cần tránh:* Video quay dọc `4K` có kích thước buffer `3840x2160` và `rotation = 90°` -> khung hiển thị thực tế là `2160x3840`. Nếu gọi `Presentation.createForHeight(1080)` của Media3 `1.6.1`, chiều cao hiển thị bị ép thành `1080` kéo theo chiều ngang tụt xuống `608` (`608x1080` — mất một nửa độ nét!).
  - *Thiết kế chuẩn:* Tính kích thước hiển thị sau xoay `(displayW, displayH)` trước; áp giới hạn cạnh ngắn / hộp bao (`smartBalance`: `shortSide <= 1080, longSide <= 1920`; `ultraSave`: `shortSide <= 720, longSide <= 1280`, làm tròn chẵn chia hết cho 2, không bao giờ upscale); sau đó truyền tường minh `Presentation.createForWidthAndHeight(targetDisplayW, targetDisplayH, Presentation.LAYOUT_SCALE_TO_FIT)`. Media3 tự động xoay khung hình về upright (`0°`) hoặc giữ metadata xoay chuẩn mà không bao giờ méo hình hay xuất nhầm `608p`.
- **Trên iOS (`preferredTransform` Matrix Normalization):**
  - *Cạm bẫy cần tránh (dịch chuyển khung hình `tx/ty` trong atom `tkhd`):* Video quay dọc iPhone lưu buffer ngang `naturalSize = 3840x2160` kèm ma trận `preferredTransform = [0, 1, -1, 0, tx=2160, ty=0]`. Nếu hạ độ phân giải buffer xuống `1920x1080` mà chép nguyên xi `tx = 2160` cũ vào `AVAssetWriterInput.transform`, tọa độ gốc của `tkhd` bị lệch khỏi `(0, 0)` trên một số trình phát! Đồng thời, nếu truyền nhầm `(1080, 1920)` vào `AVVideoWidthKey`/`AVVideoHeightKey` trong khi vẫn gán `preferredTransform` `90°`, video sẽ bị bóp méo hoặc xoay ngang.
  - *Thiết kế chuẩn:*
    1. Giữ nguyên hệ quy chiếu buffer chưa xoay `(dstEncodedW, dstEncodedH)` theo đúng tỷ lệ `naturalSize` gốc cho cả `AVAssetReaderTrackOutput` (`kCVPixelBufferWidthKey`/`HeightKey`) và `AVAssetWriterInput` (`AVVideoWidthKey`/`HeightKey`, `AVVideoScalingModeResizeAspect`) -> tận dụng 100% bộ scaler phần cứng của VideoToolbox mà không tốn RAM cho `AVMutableVideoComposition`.
    2. Tái chuẩn hóa phần tịnh tiến `(tx', ty')` của `preferredTransform` theo kích thước mới `(dstEncodedW, dstEncodedH)`: giữ nguyên 4 hệ số xoay/lật `(a, b, c, d)` của ma trận gốc, tính hình chữ nhật bao `CGRect(origin: .zero, size: CGSize(width: dstEncodedW, height: dstEncodedH)).applying(CGAffineTransform(a: a, b: b, c: c, d: d, tx: 0, ty: 0))`, và đặt `tx' = -transformedRect.minX`, `ty' = -transformedRect.minY` (ví dụ `3840x2160 -> 1920x1080` xoay `90°` sẽ ra chính xác `tx' = 1080, ty' = 0`).
  - *Lưu ý tương thích `StorageGuard` trên iOS:* `StorageGuard.createTempOutputFile` tạo sẵn file rỗng `0-byte` (`O_CREAT | O_EXCL`) để giữ chỗ an toàn trong `aeroshrink_work/<taskId>/`. Vì `AVAssetWriter(outputURL:fileType:)` sẽ báo lỗi `AVErrorFileAlreadyExists` nếu file đích đã tồn tại trên đĩa, `HardwareVideoCompressor.swift` sẽ xóa file giữ chỗ `0-byte` đó ngay trước dòng khởi tạo `AVAssetWriter` (vẫn nằm gọn bên trong thư mục cô lập `aeroshrink_work/<taskId>/`).

---

### 2.3. Kiến trúc Streaming Backpressure trên iOS (`AVAssetReader` + `AVAssetWriter`), Giữ A/V Sync (VFR) & Metadata (`creationDate` + `location`)

#### A. Pipeline Streaming Backpressure Không Tích Trữ RAM
```mermaid
flowchart LR
    A["AVURLAsset (Input)"] --> B["AVAssetReader"]
    B --> C["Video TrackOutput (420v / x420)"]
    B --> D["Audio TrackOutput (Linear PCM)"]
    C -->|"requestMediaDataWhenReady (videoSerialQueue + autoreleasepool)"| E["AVAssetWriterInput (HEVC / H.264)"]
    D -->|"requestMediaDataWhenReady (audioSerialQueue + autoreleasepool)"| F["AVAssetWriterInput (AAC)"]
    E --> G["AVAssetWriter (.mp4, shouldOptimizeForNetworkUse = true)"]
    F --> G
```
- Khởi tạo **2 `DispatchQueue` tuần tự (serial) độc lập** cho mỗi phiên encode:
  - `com.tbapp.aeroshrink.video.encode.<taskId>` (`qos: .userInitiated`)
  - `com.tbapp.aeroshrink.audio.encode.<taskId>` (`qos: .userInitiated`)
  - Cùng một bộ điều phối trạng thái (`TranscodeSessionCoordinator` khóa bằng `NSLock`) bảo đảm `markAsFinished()` cho từng luồng và `writer.finishWriting` chỉ được gọi **đúng 1 lần duy nhất** khi cả luồng Video và Audio đều hoàn tất (hoặc chỉ Video khi `muteAudio == true` / nguồn không có tiếng).
- Bên trong callback `input.requestMediaDataWhenReady(on: serialQueue)`:
  - Vòng lặp `while input.isReadyForMoreMediaData` chỉ rút từng `CMSampleBuffer` một khi hàng đợi phần cứng VideoToolbox sẵn sàng nhận thêm frame (cơ chế backpressure tự nhiên giữ chỉ ~4–8 pixel buffer đang bay trong RAM).
  - **Mỗi vòng lặp sample buffer đều bọc kín trong `autoreleasepool { ... }`** (Iron Rule 3) để giải phóng tức thì các đối tượng Objective-C/CoreMedia cầu nối, không để dồn bộ nhớ tới cuối video.

#### B. Giữ Chuẩn A/V Sync Tuyệt Đối trên Video VFR (Variable Frame Rate) của iPhone
- iPhone tự động thay đổi tốc độ khung hình (ví dụ `60fps` tụt xuống `24fps` ở vùng thiếu sáng hoặc trong video quay màn hình). Nếu tự cộng timestamp giả định `frameIndex * (1/30)` sẽ gây lệch tiếng nghiêm trọng.
- **Giải pháp 3 chốt chặn:**
  1. **Neo mốc phiên (`startSession(atSourceTime:)`):** Lấy `min(firstVideoPTS, firstAudioPTS)` (hoặc `firstVideoPTS` nếu không có audio) làm mốc bắt đầu phiên `AVAssetWriter`, giữ nguyên **100% `CMSampleBufferGetPresentationTimeStamp` gốc** của từng mẫu hình và tiếng.
  2. **Hạ FPS không trôi nhịp (PTS-Gated Frame Dropper cho `smartBalance` / `ultraSave` `30fps`):** Khi nguồn có `nominalFrameRate > 33 fps` và preset giới hạn `30 fps`, dùng bộ lọc tích lũy thời gian thực theo PTS (`minFrameStep = 1.0 / 30.0`, dung sai jitter `1.5 ms`): chỉ bỏ qua các sample có `pts < nextKeepPTS` và cập nhật `nextKeepPTS` dựa trên lưới thời gian thực nhưng khi đẩy vào `videoInput.append(sampleBuffer)` thì **giữ nguyên `PTS` gốc của frame được giữ lại**. Nhờ đó dù video nguồn biến thiên `60 -> 24 -> 60 fps`, vị trí thời gian của mọi khung hình vẫn khớp 1:1 với sóng âm AAC.
  3. **Xử lý Audio (`kAudioFormatMPEG4AAC`):** Giải mã các định dạng âm thanh nguồn (AAC, PCM, APAC/Spatial giảm kênh an toàn về Stereo `<= 2 kênh`, tần số lấy mẫu giữ nguyên tối đa `48 kHz`) và encode sang `kAudioFormatMPEG4AAC` chuẩn hóa, đặt `writer.shouldOptimizeForNetworkUse = true` để đưa `moov` atom lên đầu file MP4. Nếu `request.muteAudio == true`, bỏ qua hoàn toàn `audioTrack` trên iOS và gọi `EditedMediaItem.Builder.setRemoveAudio(true)` trên Android.

#### C. Bảo toàn vs. Xóa Sạch Metadata (`creationDate` + `location`)
- **Chế độ Library Shrink (`stripPrivacyMetadata == false`):**
  - **iOS:** Trích xuất từ `asset.metadata` / `asset.commonMetadata` và gắn vào `writer.metadata`:
    - Ngày quay gốc: `AVMetadataIdentifier.quickTimeMetadataCreationDate` (`com.apple.quicktime.creationdate`) / `commonIdentifierCreationDate`.
    - Vị trí GPS: `AVMetadataIdentifier.quickTimeMetadataLocationISO6709` (`com.apple.quicktime.location.ISO6709`) / `commonIdentifierLocation`.
    - Hãng/dòng máy (`quickTimeMetadataMake`, `quickTimeMetadataModel`) nếu có.
  - **Android (`InAppMp4Muxer.MetadataProvider`):** Đọc `METADATA_KEY_DATE` và `METADATA_KEY_LOCATION` (chuỗi ISO 6709 dạng `+10.7626+106.6602/`) qua `MediaMetadataRetriever`; đảm bảo `InAppMp4Muxer.Factory` giữ nguyên / ghi đầy đủ `Mp4TimestampData` (thời gian tạo file chuẩn epoch MP4 1904) và `Mp4LocationData(latitude, longitude)` vào container đầu ra.
- **Chế độ Share Sheet Privacy (`stripPrivacyMetadata == true`):**
  - **iOS:** Gán tường minh `writer.metadata = []` — loại bỏ **100%** `AVMetadataCommonKeyLocation` (`ISO6709` / `©xyz`), `AVMetadataCommonKeyCreationDate`, `Make`, `Model`, `Software`, trong khi vẫn giữ nguyên `writerInput.transform` và `AVVideoColorPropertiesKey`.
  - **Android:** Cấu hình `InAppMp4Muxer.MetadataProvider` lọc bỏ **100%** `Mp4LocationData` cùng toàn bộ `MdtaMetadataEntry` định danh (`com.android.manufacturer`, `com.android.model`, `com.android.version`, `com.apple.quicktime.location.*`, `com.apple.quicktime.make`, `com.apple.quicktime.model`, `com.apple.quicktime.creationdate`), đặt lại `Mp4TimestampData` trung tính để không rò rỉ vị trí hay thiết bị.

---

### 2.4. Công thức Bitrate (`targetSize` + Sàn BPP Hạ Độ Phân Giải) & Khóa Đồng thời Cứng (`max = 1 video`)

#### A. Bảng Cấu hình Preset & Công thức Perceptual Bitrate (`VideoBitratePlanner` dùng chung logic Kotlin & Swift)
Gọi `(W, H)` là kích thước hiển thị chẵn sau khi áp trần độ phân giải (không bao giờ upscale), `fps` là tốc độ khung hình đích, `codecMultiplier = 1.0` cho `HEVC` và `1.55` cho `H.264` (bù hiệu suất nén khi fallback H.264):
- Để tránh cấp thừa gấp đôi bitrate cho video `60fps` (do độ tương quan liên khung cao), hệ số chuyển động hiệu dụng được tính bằng:
  $$\text{motionFps} = \begin{cases} \text{fps} & \text{nếu } \text{fps} \le 30 \\ 30 + (\text{fps} - 30) \times 0.60 & \text{nếu } \text{fps} > 30 \end{cases}$$
- **3 Preset Chất lượng:**
  1. **`maxClarity`:** Giữ nguyên độ phân giải gốc (hoặc trần `request.maxDimensionPx` nếu có) & giữ nguyên `fps` gốc; `videoBps = W * H * motionFps * 0.085 * codecMultiplier` (đồng thời chặn trần bởi `sourceVideoBps * 0.60` với HEVC / `0.78` với H.264 nếu đọc được bitrate gốc để bảo đảm giảm 40–60% dung lượng); `audioBps = 128_000` (`0` nếu `muteAudio`).
  2. **`smartBalance`:** Trần `1080p` (`shortSide <= 1080`, `longSide <= 1920`) & trần `30 fps`; `videoBps = W * H * motionFps * 0.068 * codecMultiplier` (~`4.2 Mbps` HEVC cho 1080p30, chặn trần bởi `sourceVideoBps * 0.50` nếu nguồn vốn thấp hơn), đạt mức tiết kiệm **65–80%**; `audioBps = 128_000` (`0` nếu `muteAudio`).
  3. **`ultraSave`:** Trần `720p` (`shortSide <= 720`, `longSide <= 1280`) & trần `30 fps`; `videoBps = W * H * motionFps * 0.052 * codecMultiplier` (~`1.44 Mbps` HEVC cho 720p30), tiết kiệm **80–90%** mà vẫn giữ trên ngưỡng sàn `0.05 bpp`; `audioBps = 96_000` (`0` nếu `muteAudio`).

#### B. Công thức `targetSize` Chính xác & Thang Hạ Độ phân giải theo Sàn `0.05 BPP`
1. **Kiểm tra đầu vào sớm:**
   - Nếu `targetSizeBytes == null || targetSizeBytes <= 0` -> trả ngay `FAILED` + `CORRUPTED_INPUT`.
   - Nếu `originalSizeBytes <= targetSizeBytes && !stripPrivacyMetadata && !muteAudio` -> trả ngay `SKIPPED_NO_GAIN` (`outputTempPath = null`).
2. **Tính tổng ngân sách Bitrate & Phân bổ Audio:**
   $$\text{totalBudgetBps} = \frac{\text{targetSizeBytes} \times 8 \times 0.92}{\text{durationSeconds}}$$
   *(Hệ số `0.92` chừa sẵn 8% biên an toàn cho bảng chỉ mục MP4 `moov`/`stbl` và dao động VBR phần cứng, giúp dung lượng đầu ra rơi gọn vào cửa sổ mục tiêu `[-15%, 0%]` mà không vượt trần 16 MB WhatsApp / 25 MB Gmail).*
   - Nếu `muteAudio == true` hoặc video nguồn không có audio track: **`audioBps = 0`** (dồn 100% ngân sách cho hình ảnh).
   - Nếu giữ âm thanh, chọn bậc `audioBps` thích ứng theo tổng ngân sách để tiếng không chiếm hết phần của hình ở các clip dài:
     - `totalBudgetBps >= 800 kbps` -> `128 kbps`
     - `400..799 kbps` -> `96 kbps`
     - `200..399 kbps` -> `64 kbps`
     - `< 200 kbps` -> `48 kbps` (tối đa không quá 25% `totalBudgetBps`)
   - Suy ra:
     $$\text{videoBps} = \text{totalBudgetBps} - \text{audioBps}$$
   - Nếu `videoBps < 64_000` (`64 kbps` — ví dụ đòi ép video dài 30 phút xuống 100 KB bất khả thi về vật lý) -> trả ngay `FAILED` + `OUTPUT_VALIDATION_FAILED` với thông báo rõ ràng thay vì để treo/vỡ codec.
3. **Thang hạ FPS & Độ phân giải tự động khi `BPP < 0.05`:**
   - Định nghĩa mật độ bit trên mỗi điểm ảnh:
     $$\text{bpp} = \frac{\text{videoBps}}{W \times H \times \text{effectiveFps}}$$
   - **Bước 1 (Hạ FPS trước khi giảm nét không gian):** Nếu `sourceFps > 30` và tại độ phân giải gốc `bpp < 0.08`, hạ `effectiveFps = 30.0` (giúp tăng gấp đôi số bit cho mỗi khung hình mà vẫn mượt).
   - **Bước 2 (Thang bậc độ phân giải bảo toàn tỷ lệ khung hình, làm tròn chẵn):** Duyệt tuần tự các nấc `<= sourceResolution` (và `<= maxDimensionPx` nếu có):
     `Source` -> `1440p (short<=1440)` -> `1080p (short<=1080)` -> `720p (short<=720)` -> `540p (short<=540)` -> `480p (short<=480)` -> `360p (short<=360)`.
     Dừng ngay tại nấc cao nhất thỏa mãn **`bpp >= 0.05`** (hoặc dùng nấc sàn `360p` nếu ngân sách cực thấp).
4. **Lưới an toàn chống vọt lố VBR phần cứng (1-Retry Overshoot Guard):**
   - Một số chip phần cứng chạy chế độ VBR/ABR có thể vọt nhẹ `5–10%` ở video nhiều chuyển động. Nếu sau lượt 1 ở chế độ `targetSize` mà `compressedSizeBytes > targetSizeBytes`, động cơ tự xóa file lượt 1, nhân hiệu chỉnh `videoBps_pass2 = videoBps * (targetSizeBytes * 0.93 / compressedSizeBytes)` (tính lại nấc độ phân giải nếu `bpp < 0.05`) và chạy **tối đa 1 lượt hiệu chỉnh duy nhất** (có kiểm tra `isCancelled()`). Nếu vẫn vượt trần sau lượt 2 thì xóa file nháp và trả `OUTPUT_VALIDATION_FAILED`.

#### C. Khóa Đồng thời Cứng `maxConcurrentVideos = 1` (`VideoConcurrencyGate`)
- Tạo lớp độc lập `engine/video/VideoConcurrencyGate.kt` và `Engine/Video/VideoConcurrencyGate.swift`:
  - Sử dụng khóa nguyên tử không chờ (`AtomicReference<String?>` trên Kotlin / `NSLock` trên Swift): `tryAcquire(taskId)`.
  - Khi đang có 1 tác vụ video `T1` giữ khóa phần cứng, mọi lời gọi `compressMedia(MediaType.video)` trực tiếp thứ 2 (`T2`) sẽ nhận `tryAcquire("T2") == false` **ngay lập tức (`< 1 ms`)**, dọn sạch thư mục tạm `T2` (nếu có) và trả về:
    - `status = CompressionStatus.failed`
    - `errorCode = CompressionErrorCode.hardwareEncoderBusy`
  - **Kiểm tra nhiệt độ (`ThermalMonitor`):** Ngay sau khi giữ khóa (và kiểm tra trong quá trình chạy), nếu `thermalLevel` đang ở mức `SERIOUS` hoặc `CRITICAL`, nhả khóa trong `finally`/`defer` và trả về `CompressionStatus.thermalPaused` + `CompressionErrorCode.thermalThrottled` (Iron Rule 7).
  - Mọi nhánh thoát (`SUCCESS`, `SKIPPED_NO_GAIN`, `CANCELLED`, `FAILED`, hay exception bất ngờ) đều giải phóng khóa trong khối `finally` / `defer` — tuyệt đối không bao giờ kẹt khóa (deadlock/leak permit).

---

### 2.5. Hủy Tác vụ Tức thời (`cancelTask`), Hậu kiểm Đầu ra (`±0.5s`) & Smart Skip (`< 10%`)

#### A. Hủy Tác vụ Giữa Chừng Tức thời (`cancelTask(taskId)`)
- Mở rộng cơ chế hủy trong `MediaEngineBridge` (cả Kotlin & Swift) từ "cờ polling thụ động" sang **Active Abort Registry (`activeCancelHooks[taskId]`)**:
  - **Android (`Media3 Transformer`):** `Transformer` bắt buộc mọi lời gọi `start()`, `getProgress()`, và `cancel()` phải thực thi trên **cùng một `Looper`**. Chúng tôi cấp một `HandlerThread("AeroShrinkVideoCtrl")` chuyên biệt (không chiếm dụng UI Main Thread của Flutter):
    - Khi `cancelTask(taskId)` được gọi từ Flutter -> ghi nhận `cancelledTaskIds.add(taskId)` và post ngay lệnh `transformer.cancel()` lên `videoCtrlHandler`, đánh thức `CancellableContinuation` ngay lập tức để giải phóng `MediaCodec` phần cứng, sau đó khối `finally` xóa sạch thư mục `aeroshrink_work/<taskId>/` sau khi muxer đã đóng file descriptor.
  - **iOS (`AVAssetReader` + `AVAssetWriter`):**
    - Khi `cancelTask(taskId)` được gọi -> đặt cờ nguyên tử `isCancelled = true` trên `TranscodeSessionCoordinator`, kích hoạt `reader.cancelReading()` và `writer.cancelWriting()` trên queue điều phối để dừng ngay VideoToolbox, đóng file nháp và xóa sạch 100% file dở dang trong `defer`.
  - Giữ nguyên **chốt chặn race condition nguyên tử cuối cùng** ngay trước khi trả `SUCCESS` (như đã kiểm chứng ở R01): nếu lệnh `cancelTask` đến đúng mili-giây cuối cùng khi vừa encode xong, xóa ngay `outputTempPath` và trả `CANCELLED`.

#### B. Tiết lưu Tiến độ Thực (`MediaEngineProgressApi.onProgress`)
- Giới hạn tần suất gửi tiến độ qua Platform Channel ở mức **`~8 lần/giây` (khoảng cách tối thiểu `125 ms` và tiến độ đơn điệu không lùi `[0.0 -> 0.99]`, đạt `1.0` khi hoàn tất)**:
  - **Android:** `Runnable` định kỳ mỗi `125 ms` trên `videoCtrlHandler` đọc `transformer.getProgress(progressHolder)` và đẩy về Main Looper khi giá trị thay đổi `>= 1%`.
  - **iOS:** Tính `CMTimeGetSeconds(currentPTS - startPTS) / durationSeconds` ngay trong vòng lặp video buffer, lọc qua đồng hồ đơn điệu `ProcessInfo.processInfo.systemUptime` (`>= 0.125s`) trước khi `DispatchQueue.main.async`.

#### C. Xác thực Đầu ra Nghiêm ngặt (`VideoOutputValidator`) & Smart Skip (`< 10%`)
1. **4 điều kiện hậu kiểm bắt buộc trước khi công nhận file nén hợp lệ:**
   - File tạm tồn tại trên đĩa và `compressedSizeBytes > 0`.
   - Container MP4 mở sạch bằng `MediaMetadataRetriever` (Android, luôn gọi `release()` trong `finally`) / `AVURLAsset` (iOS, kiểm tra `isPlayable` / tracks).
   - Có ít nhất 1 video track hợp lệ với `width > 0 && height > 0`.
   - **Độ lệch thời lượng:** `abs(outputDurationMs - originalDurationMs) <= 500L` (**sai số tối đa `±0.5s`** đúng theo Prompt 02 & Iron Rule 5).
   - Nếu vi phạm bất kỳ điều kiện nào -> xóa ngay file tạm và trả `FAILED` + `CompressionErrorCode.outputValidationFailed`.
2. **Quy tắc Smart Skip `< 10%` (Iron Rule 4):**
   - Với mọi preset **ngoại trừ `targetSize`**, kiểm tra bằng số học nguyên chống tràn `savedBytes * 10L < originalSizeBytes` (tức `compressedSize >= originalSize * 0.90`):
     - Xóa ngay file tạm đầu ra.
     - Trả `CompressionStatus.skippedNoGain`, `errorCode = CompressionErrorCode.none`, `outputTempPath = null`.

---

## 3. Danh sách File Dự kiến Tạo Mới / Chỉnh sửa & Phân công Subagent

Theo chỉ định trong `prompts/02_phase1_hardware_video_engine.md`, quy trình thực thi sau khi Kế hoạch được duyệt sẽ chạy song song **`android-media-engineer`** và **`ios-media-engineer`**, tích hợp màn hình **`EngineDebugScreen`**, sau đó kiểm toán chéo toàn diện bằng **`qa-stress-auditor`**:

| Thao tác | Đường dẫn File | Vai trò & Nội dung Triển khai |
| :--- | :--- | :--- |
| **MODIFIED** | `android/app/build.gradle.kts` | Thêm `androidx.media3:media3-transformer:1.6.1` và `androidx.media3:media3-effect:1.6.1` |
| **CREATED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/engine/video/VideoBitratePlanner.kt` | Tính độ phân giải chẵn bảo toàn hướng xoay, công thức bitrate theo preset, `targetSize` (`0.92` margin + adaptive audio + `0.05 bpp` auto-downscale ladder) |
| **CREATED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/engine/video/HardwareCodecCapabilityDetector.kt` | Dò `MediaCodecList` lọc 100% hardware HEVC/H.264 (loại bỏ software encoder), kiểm tra alignment & profile 10-bit HDR |
| **CREATED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/engine/video/VideoConcurrencyGate.kt` | Khóa nguyên tử `maxConcurrentVideos = 1` (`HARDWARE_ENCODER_BUSY`) + kiểm tra `ThermalMonitor` (`SERIOUS`/`CRITICAL`) |
| **CREATED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/engine/video/VideoMetadataHelper.kt` | Parse tọa độ ISO 6709 + ngày tạo từ `MediaMetadataRetriever` & cấu hình `InAppMp4Muxer.MetadataProvider` (Library giữ vs Privacy xóa sạch) |
| **CREATED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/engine/video/HardwareVideoCompressor.kt` | Điều phối `Media3 Transformer` trên `HandlerThread` riêng, HDR/SDR mode, progress `8 Hz`, instant cancel, overshoot retry, hậu kiểm `±0.5s`, Smart Skip `<10%` |
| **MODIFIED** | `android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaEngineBridge.kt` | Nối nhánh `MediaType.VIDEO` vào `VideoConcurrencyGate` + `HardwareVideoCompressor` và đăng ký hook hủy tức thời cho `cancelTask` |
| **CREATED** | `ios/Runner/Engine/Video/VideoBitratePlanner.swift` | Bản đối xứng chính xác của bộ tính bitrate, `0.05 bpp` floor, và chuẩn hóa tịnh tiến `tx/ty` cho ma trận xoay `preferredTransform` |
| **CREATED** | `ios/Runner/Engine/Video/VideoConcurrencyGate.swift` | Khóa `NSLock` không chờ `maxConcurrentVideos = 1` (`hardwareEncoderBusy`) + kiểm tra nhiệt độ `ThermalMonitor` |
| **CREATED** | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift` | Pipeline `AVAssetReader` + `AVAssetWriter` (`VideoToolbox` `.hevc`/`.h264`), 2 serial queue có backpressure + `autoreleasepool`, VFR PTS frame-drop, HDR 10-bit/SDR color tags, metadata `creationDate` + `location`, hậu kiểm `±0.5s`, Smart Skip |
| **MODIFIED** | `ios/Runner/Bridge/MediaEngineBridge.swift` | Nối nhánh `.video` vào `VideoConcurrencyGate` + `HardwareVideoCompressor` kèm hook hủy tức thời `cancelTask` |
| **MODIFIED** | `ios/Runner.xcodeproj/project.pbxproj` | Đăng ký đầy đủ các file `.swift` mới vào target `Runner` và các file `*Tests.swift` vào `RunnerTests` |
| **MODIFIED** | `lib/features/engine_debug/engine_debug_strings.dart` | Bổ sung chuỗi hiển thị telemetry video, quick-preset chips (`16 MB WhatsApp`, `25 MB Gmail`), và nút test đồng thời `hardwareEncoderBusy` |
| **MODIFIED** | `lib/features/engine_debug/engine_debug_controller.dart` | Cập nhật theo dõi thời gian chạy thực tế, phần trăm tiến độ mượt, tốc độ xử lý (`MB/s`), và hàm kích hoạt thử nghiệm lời gọi video chồng lấn trên màn debug |
| **MODIFIED** | `lib/features/engine_debug/engine_debug_screen.dart` | Hiển thị thanh tiến độ phần trăm trực quan + nút Cancel, chip chọn nhanh `targetSize`, nút test `hardwareEncoderBusy`, và thẻ telemetry video chi tiết *(không sửa hợp đồng Pigeon)* |
| **CREATED** | `android/app/src/test/kotlin/com/tbapp/aeroshrink/engine/video/VideoBitratePlannerTest.kt` | Unit test JVM kiểm chứng công thức bitrate & hạ bậc BPP trên `4K60`, `1080p`, `10s`, `300s`, `WhatsApp 16MB`, `Gmail 25MB`, `muteAudio`, video dọc/ngang |
| **CREATED** | `android/app/src/test/kotlin/com/tbapp/aeroshrink/engine/video/HardwareCodecCapabilityDetectorTest.kt` | Unit test JVM kiểm chứng lọc software HEVC (`c2.android.hevc.encoder`), fallback H.264, và kiểm tra kích thước/HDR10 |
| **CREATED** | `android/app/src/test/kotlin/com/tbapp/aeroshrink/engine/video/HardwareVideoCompressorTest.kt` | Unit test JVM kiểm chứng khóa `HARDWARE_ENCODER_BUSY`, hủy tức thời xóa sạch file nháp, hậu kiểm `±0.5s`, Smart Skip `<10%`, file lỗi `CORRUPTED_INPUT`, và parse/strip metadata ISO 6709 |
| **CREATED** | `android/app/src/androidTest/kotlin/com/tbapp/aeroshrink/VideoEngineInstrumentedTest.kt` | Instrumentation test chạy `Media3 Transformer` thật trên thiết bị Android kiểm tra nén MP4, tắt tiếng, `targetSize`, hủy giữa chừng và bảo toàn/xóa GPS |
| **CREATED** | `ios/RunnerTests/VideoBitratePlannerTests.swift` | XCTest kiểm chứng ma trận bitrate, sàn `0.05 bpp`, và chuẩn hóa `preferredTransform` (`0°/90°/180°/270°`) |
| **CREATED** | `ios/RunnerTests/HardwareVideoCompressorTests.swift` | XCTest sinh file MP4 mẫu bằng `AVAssetWriter` để test nén phần cứng `.hevc`/`.h264`, khóa `hardwareEncoderBusy`, hủy giữa chừng, giữ/xóa GPS + `creationDate`, hậu kiểm `±0.5s`, và Smart Skip |
| **MODIFIED** | `test/features/engine_debug/engine_debug_controller_test.dart` & `engine_debug_screen_test.dart` | Mở rộng Dart/Widget test kiểm chứng thanh tiến độ video, nút Cancel, telemetry video và kịch bản `hardwareEncoderBusy` |
| **CREATED** | `report/R02_hardware_video_engine.md` | Báo cáo nghiệm thu R02 tuân thủ 100% mẫu `docs/REPORT_TEMPLATE.md` sau khi vượt qua `qa-stress-auditor` |

*(Lưu ý: Hợp đồng `pigeons/media_engine_api.dart` và các file sinh tự động `*.g.dart` / `*.g.kt` / `*.g.swift` từ R00 được **giữ nguyên tuyệt đối**, đảm bảo tương thích ngược 100%).*

---

## 4. Kế hoạch Kiểm chứng Tự động & Đo lường

1. **Phân tích Tĩnh & Dart Tests:**
   - `flutter analyze --no-pub` -> `0 issues`.
   - `flutter test --no-pub` -> Pass 100% unit + widget tests.
2. **Android Build, Unit Tests & Binary Size:**
   - `.\android\gradlew.bat -p android :app:testDebugUnitTest --rerun-tasks assembleDebug compileDebugAndroidTestKotlin --no-daemon --console=plain` -> Pass 100% toàn bộ test R00 + R01 + R02 và xác nhận `VideoEngineInstrumentedTest` biên dịch sạch.
   - `flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64 --no-pub` -> Đo dung lượng byte chính xác của bản release sau khi gắn `media3-transformer:1.6.1` + `media3-effect:1.6.1` để đối chiếu với ước tính `+0.35..+0.55 MB`.
3. **iOS Static & XCTest Verification:**
   - Kiểm tra chéo cú pháp, kiểu dữ liệu Swift 5.9/6 concurrency, đăng ký `project.pbxproj`, quy tắc cô lập `Engine/` (0 import `Flutter`/`UIKit`/`Photos`), và ghi rõ lệnh `xcodebuild test` cho các phép đo cần phần cứng macOS/iPhone (`PENDING_DEVICE_VERIFICATION` trung thực theo Iron Rule 8).

---

## 5. Ba Điểm Nhỏ — ĐÃ CHỐT BỞI KIẾN TRÚC SƯ TRƯỞNG (Approved with mandatory adjustments)

1. **`OutputFormat.hevc` tường minh trên máy không có hardware HEVC:**
   - **CHỐT:** BẮT BUỘC trả `CompressionStatus.failed` + `CompressionErrorCode.unsupportedCodec`.
   - Chỉ `OutputFormat.autoOptimal` mới được tự động fallback sang H.264 (pre-flight + runtime Tier-2).
2. **`muteAudio == true` vs Smart Skip `< 10%`:**
   - **CHỐT:** Nếu video nguồn thực sự có audio track đã được gỡ sạch và `compressedSizeBytes <= originalSizeBytes`, cho phép bỏ qua Smart Skip `< 10%` và trả `SUCCESS`.
3. **`targetSize` Overshoot Retry (Pass 2):**
   - **CHỐT:** Duyệt tối đa 1 lượt Pass 2.
   - BẮT BUỘC xóa ngay file nháp Pass 1 trước khi chạy Pass 2 (bảo vệ biên `StorageGuard`).
   - Kiểm tra lại `isCancelled()` + `ThermalMonitor` trước Pass 2.
   - Progress đơn điệu không giật lùi: `Pass 1: 0.0..0.90`, `Pass 2: 0.90..0.99`.

### Vá bắt buộc bổ sung khi triển khai
- **iOS:** Pre-read đồng bộ `CMSampleBuffer` trước `startSession`; không gắn color/scale vào `AVAssetReaderTrackOutput`; tone-map HDR→SDR qua `AVAssetReaderVideoCompositionOutput` + `writerInput.transform = .identity`; clamp AAC `channels=1..2`, sample rate `44100`/`48000`.
- **Android:** `FrameDropEffect` khi `sourceFps > targetFps + 3f`; probe FPS từ `MediaExtractor` (+ fallback frameCount); tách `sourceVideoBps`; `DefaultEncoderFactory` + `VideoEncoderSettings`; `HandlerThread.quitSafely()`; `Mp4TimestampData(0L)` khi privacy strip.
