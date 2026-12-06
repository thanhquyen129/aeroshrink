# Implementation Plan: [R13] — Lỗi video >1 GB ở cửa sổ 98% + Màn báo lỗi gửi email + Ngày/Đêm theo đồng hồ

> **Author:** Dev AI  
> **For Approval by:** Product Owner + Principal Architect  
> **Date:** 2026-12-06  
> **Prompt:** Hạng mục #8 và #9 (Root Cause + Implementation Plan, chờ duyệt trước khi sửa code)  
> **Status:** `AWAITING_APPROVAL` — **PLAN ONLY** (0 byte code sản phẩm cho đến khi duyệt)  
> **Device logcat:** `PENDING_DEVICE_VERIFICATION` — máy này không có `adb`, không có điện thoại gắn, **không bịa stacktrace logcat**.

---

## 0. Quyết định đã chốt (không hỏi lại trước khi làm, trừ khi PO bác)

Hai đoạn mô tả **#9** trong cùng prompt mâu thuẫn nhau. Bản **đứng sau**, có 5 kịch bản test đánh số, là bản thi công:

| Bản đầu (bỏ) | Bản thi công |
| :--- | :--- |
| 3 trạng thái `auto → light → dark`, icon `brightness_auto` | Không dùng `ThemeMode.system`. Mặc định theo đồng hồ. Icon luôn là **hành động sắp bật**: đang tối thì hiện mặt trời, đang sáng thì hiện mặt trăng. |
| Bấm xoay vòng 3 nấc, lưu vĩnh viễn | **Một chạm:** đảo sang phía đối diện và ghi đè tạm đến mốc `06:00` hoặc `18:00` kế tiếp. **Chạm lần nữa:** nếu kết quả trùng khung giờ hiện tại thì xóa ghi đè. Qua mốc giờ, ghi đè hết hạn dù app đã tắt. |

R10 đã khóa “không có công tắc, `ThemeMode.system`”. #9 **thay** quyết định đó. Palette Midnight / Daylight giữ nguyên.

Ràng buộc giữ nguyên: **0** dependency mới (`pubspec.yaml`, `build.gradle.kts`, `Podfile`), **0** byte trên `pigeons/*.dart` và file Pigeon `*.g.kt` / `*.g.swift` / `lib/core/generated/*.g.dart`, **0** quyền `INTERNET`, **0** `AD_ID`, APK `app-armeabi-v7a-release.apk` **≤ 14.50 MiB**.

Ngoại lệ có chủ đích: thêm chuỗi 18 ngôn ngữ **bắt buộc** sinh lại `lib/l10n/aeroshrink_l10n_data.g.dart` bằng `tool/generate_l10n_dart.dart`. File này không phải contract Pigeon. Không đụng file Pigeon generated.

---

## 1. Root cause #8

### 1.1 Màn trắng `"Có lỗi"` — đã chứng minh trên code

Chuỗi tiếng Việt `"Có lỗi"` là đúng key `errGeneric` trong `lib/l10n/aeroshrink_l10n_data.g.dart`. Không có `ErrorWidget.builder` trong `lib/main.dart`. Đây không phải màn đỏ/xám của Flutter.

Khi job batch kết thúc `FAILED`:

1. `BloatRadarController._onJobSnapshot` đặt `_phase = BloatRadarPhase.error`, `_faultKey = null`, `_rawFault = snapshot.lastErrorMessage`.
2. `localizedError` không đọc `BatchErrorCode`. Nó gọi `AeroShrinkErrorMapper.sanitize`.
3. `faultKeyForThrown` chỉ nhận một allow-list ngắn (`insufficient storage`, `permission denied`, encoder busy, cloud, SQLite primary key). Câu tiếng Anh của engine (duration drift, `ExportException`, `No space left on device`, `MediaStore write mismatch`, …) rơi xuống `return 'errGeneric'`.
4. `BloatRadarHomePage._buildBody` nhánh `error` **thay cả thư viện** bằng một `Text` căn giữa: `localizedError ?? s.errGeneric`. Nền Daylight Emerald là sáng. Người dùng thấy màn gần trắng, một dòng `"Có lỗi"`. AppBar còn đó, không có nút đóng riêng cho lỗi, không có form.

`BatchProgressPage` không tự pop khi phase là `error`, nhưng cũng in cùng câu đã bị sanitize. Back trên màn tiến trình gọi `acknowledgeShrinkSession()` và **xóa** phase lỗi, nên chi tiết engine biến mất.

`last_error_message` trên job có được ghi (`BatchQueueDatabase.markItemFailed`), nhưng UI vứt nội dung đó.

### 1.2 Vì sao người dùng thấy quanh 98% — đã chứng minh trên code

Encode **không** được phép báo 100% trước khi hậu kiểm xong.

- Android `ThrottledMonotonicProgressEmitter.emitBounded` kẹp `0.99`. Chỉ `emitFinalComplete()` gửi `1.0`, và chỉ gọi sau `validateEncodedOutput` thành công (`HardwareVideoCompressor.kt`).
- Media3 `Transformer.getProgress` trả số nguyên 0–100 theo thời lượng đã xử lý. Muxer chốt `moov` ở cuối, nên mẫu tiến độ cuối thường đứng ở **98 hoặc 99** rồi mới `onCompleted` / `onError`.
- iOS đặt trần pass 1 đúng `0.98` (`HardwareVideoCompressor.swift`, `pass1ProgressEnd`) rồi mới `validateOutputVideo`.
- Hàng đợi còn kẹp lần nữa `fraction.coerceIn(0.0, 0.95)` (`BatchQueueCoordinator.kt` và bản Swift). Nhãn Flutter của batch đang chạy vì vậy **tối đa 95%** cho đến khi item `COMMITTED` nhảy thẳng 1.0. Commit gallery **không** phát tiến độ trung gian: copy file lớn xảy ra trong lúc thanh vẫn đứng ở mức kẹp.

“98%” trong báo cáo người dùng khớp cửa sổ **sau frame cuối, trước `emitFinalComplete` / trước commit** (số Media3/iOS), không phải một hằng `0.98` trên nhãn batch Android. Plan không bịa một dòng logcat.

Đã đọc `Mp4Writer.getMdatExtensionAmount` của **media3-muxer 1.6.1**: trần `1_000_000_000` byte là **bước nới `mdat`**, không phải từ chối file > 1 GB. Không lấy đó làm root cause.

### 1.3 Lỗi engine trong đúng cửa sổ đó — hai nhánh đã chứng minh, một nhánh chờ máy

**Nhánh A — hậu kiểm nuốt track đã đọc được (sửa trong đợt này).**

`AndroidVideoOutputValidator.inspect`:

- `MediaExtractor` nằm trong `runCatching`.
- `MediaMetadataRetriever.setDataSource` nằm **ngoài** khối đó. Mọi exception (kể cả khi extractor đã thấy video track, kích thước, duration) rơi vào `catch (_: Throwable) { return null }`.
- `validateEncodedOutput` đổi `null` thành `OUTPUT_VALIDATION_FAILED` với câu tiếng Anh, **xóa file nén**, không tới `emitFinalComplete`.
- Duration lấy retriever trước, extractor chỉ là fallback: `if (durationMeta > 0L) durationMeta else trackDurationMs`. Video dài / VFR hay lệch container duration (đuôi audio, edit list) với duration track video **quá ±500 ms**. Iron Rule 5 vẫn là ±0.5 s (2% chỉ cho clip rất ngắn). Không nới luật. Sửa cách đo cho cùng một đồng hồ: **track video của MediaExtractor** ở cả file gốc và file ra. Retriever chỉ bổ sung khi extractor không có duration. Nếu retriever ném exception mà extractor đã hợp lệ và lệch ≤ 500 ms so với track nguồn, **coi là đạt**.

iOS `validateOutputVideo` cùng trần 0.5 s sau mốc 0.98. Làm tương đương: so duration track video, không fail chỉ vì `AVAsset.load(.duration)` ném lỗi trong khi track đã đọc được và khớp ±0.5 s.

**Nhánh B — hết dung lượng lúc copy gallery, nhưng mã trả về sai (sửa trong đợt này).**

Preflight chỉ chạy **một lần** lúc mở input: 1.5× (file path) hoặc ~2.5× (content URI, vì có bản stage). Sau đó đĩa còn thêm file nén. Copy sang `MediaStore` (`copyStream64K`) là bản sao thứ hai và **không** kiểm lại chỗ trống.

`AndroidGalleryCommitter.commitScopedStorageApi29Plus` nuốt mọi `Throwable` thành `GalleryCommitOutcome(success = false, errorMessage = t.message)`. Coordinator luôn ghi `BatchErrorCode.GALLERY_COMMIT_FAILED`, kể cả `ENOSPC` / `No space left on device`. Mapper không nhận cụm `"no space left"`, nên UI vẫn ra `errGeneric`.

Sửa: ngay trước copy, `availableBytes` phải lớn hơn kích thước output (cộng sàn an toàn đang có). Thiếu thì `INSUFFICIENT_STORAGE`, không xóa bản gốc, không tăng attempt poison-pill. `IOException` có `enospc` / `no space left` trong commit cũng map sang mã đó, không phải `GALLERY_COMMIT_FAILED`.

**Nhánh C — `ExportException` lúc đóng muxer Media3.** Đã có `mapExportException` (`ERROR_CODE_MUXING_FAILED`, OOM, ENOSPC). Không đoán thêm bug muxer. Nếu máy thật vẫn fail sau nhánh A/B, logcat `AeroShrinkVideoCtrl` + `ExportException.errorCode` là bằng chứng; không nới dependency Media3 trong đợt này.

Không có stacktrace logcat để dán. Chuỗi điều khiển đã đọc:

`Media3 onCompleted/onError` → `validateEncodedOutput` → (fail thì dừng ở ~98/99 engine, UI batch ≤ 95) → nếu pass thì copy `MediaStore` trong lúc UI vẫn kẹp → `markItemFailed` → `sanitize` → `"Có lỗi"`.

---

## 2. Plan thi công #8

### 2.1 Engine (Android + iOS, không đụng Pigeon)

1. Validator Android: tách kết quả extractor và retriever. Retriever lỗi không xóa kết quả extractor. Duration so sánh là duration **track video** nguồn và đích, ngưỡng `MAX_DURATION_DRIFT_MS = 500` (clip nguồn &lt; 25 s vẫn cho phép 2% như Iron Rule 5). Lệch thật thì `OUTPUT_VALIDATION_FAILED` kèm câu có mã, không `UNKNOWN`.
2. iOS: cùng quy tắc trên `validateOutputVideo`.
3. `AndroidGalleryCommitter` / coordinator: re-check chỗ trống trước copy; ENOSPC → `INSUFFICIENT_STORAGE`, `incrementAttempt = false`. iOS gallery commit: cùng map nếu `NSFileWriteOutOfSpaceError` / ENOSPC.
4. Giữ Smart Skip, không ghi đè bản gốc, `finally` vẫn xóa temp khi fail.
5. Không thêm artifact Gradle/Pod. Không đổi `media3-transformer:1.6.1`.

### 2.2 Màn báo lỗi (thay nhánh home chỉ một dòng)

Widget mới `lib/features/shrink_flow/error_report_page.dart`.

- `Scaffold` + `AppBar` nút đóng + `PopScope(canPop: false)` → `acknowledgeShrinkSession()` rồi pop về home ở phase ready. Home **không** còn thay cả body bằng một `Text`.
- Nền, chữ, nút: `AeroShrinkPalette.of(context)` (Midnight và Daylight).
- Câu chính, key mới `errContactDeveloper`: tiếng Việt **"Đã có lỗi xảy ra, vui lòng liên hệ nhà phát triển"**, đủ 18 locale, RTL `ar`.
- Form:
  - Người nhận, chỉ đọc: `nguyenthanhbinh110812@gmail.com`
  - Tiêu đề, sửa được, mặc định key `errMailSubject` (vi: `Lỗi từ app AeroShrink`, en: `Error report from AeroShrink`, đủ 18)
  - Mã / stacktrace, chỉ đọc, tự điền
  - Chi tiết, sửa được, tự điền ngữ cảnh
  - Nút Gửi, nút Sao chép chi tiết
- Mã lỗi lấy từ dữ liệu **đã có** trên Pigeon, không sửa schema: `listJobItems` → `BatchErrorCode` + `errorMessage` của item `FAILED`. Thêm tên lớp nếu message đã chứa `Exception`. Không có job (lỗi Dart) thì dùng `faultKey` + `error.toString()`.
- Cắt an toàn **3.200 ký tự** (trong khoảng 2.500–3.500) sau khi đã ghép. Xóa đường dẫn `/data/user/0/...`, `/storage/emulated/...`, `content://` để lại scheme + id cuối, không để path tuyệt đối.
- Ngữ cảnh tự điền, không package mới: `version+build` và model máy qua method mới trên channel sẵn `com.tbapp.aeroshrink/locale` (`getDeviceSummary` → Android `PackageManager` + `Build.MODEL` / iOS `Bundle` + `utsname`). OS và locale lấy `Platform` + `LocaleController.effectiveTag`. Bước lỗi: phần trăm item cuối, `mediaType`, `originalSizeBytes` từ item snapshot.

Gửi mail:

- Dart gọi `openMailto` trên **cùng** `MethodChannel('com.tbapp.aeroshrink/locale')`. Không `url_launcher`. Không quyền `INTERNET`.
- Android: `Intent(ACTION_SENDTO, Uri.parse("mailto:nguyenthanhbinh110812@gmail.com"))` + `EXTRA_SUBJECT` + `EXTRA_TEXT`, `try/catch ActivityNotFoundException`. Không gọi `resolveActivity` (Android 11 trả null nếu thiếu `<queries>`, trong khi `startActivity` vẫn mở được app mail).
- iOS: chỉ trong `AppDelegate` của Runner, `UIApplication.shared.open(mailtoURL)` và completion `success == false`. Không đưa vào Share Extension.
- Thất bại: `Clipboard.setData` toàn bộ nội dung + `SnackBar` key `errMailCopied` / `errMailUnavailable`. Nút Sao chép luôn hiện.

`BatchProgressPage` khi `phase == error` đẩy route này (`pushReplacement`), không để người dùng ngồi trên thanh % với một dòng `"Có lỗi"`. Home nếu route tiến trình không còn hiện cũng đẩy một lần (cùng kiểu completion one-shot), rồi body home vẫn là thư viện sau khi đóng báo lỗi.

### 2.3 Test #8

- Widget: bơm lỗi `OUTPUT_VALIDATION_FAILED` + message drift. Locale `vi` thấy đúng câu liên hệ nhà phát triển, **không** thấy đúng một mình `"Có lỗi"`. `en` và `ar` (RTL, `Directionality`) đúng bản dịch. Email nhận đúng địa chỉ. Tiêu đề, mã, chi tiết đã điền.
- Bấm Gửi: fake channel nhận đủ `recipient`, `subject`, `body` (body chứa mã + stack đã cắt + chi tiết).
- Channel trả `false`: clipboard có nội dung, SnackBar fallback hiện.
- Kotlin: extractor đạt + retriever ném → không `OUTPUT_VALIDATION_FAILED`. Track lệch 600 ms → vẫn fail đúng mã. Commit `IOException("No space left on device")` → `INSUFFICIENT_STORAGE`.
- Swift: cùng hai ca duration nếu target test iOS chạy được; không thì ghi `NOT_AVAILABLE_IN_ENV` đúng sự thật.

---

## 3. Plan thi công #9

### 3.1 Hành vi

`AeroShrinkThemeController` (`ChangeNotifier` + `WidgetsBindingObserver`):

- Inject `DateTime Function() now` (mặc định `DateTime.now`). Test không phụ thuộc đồng hồ máy.
- Chưa ghi đè: `06:00–17:59` → `AeroShrinkPalette.daylight` / `ThemeMode.light`. `18:00–05:59` → `midnight` / `ThemeMode.dark`. Biên: `05:59` tối, `06:00` sáng, `17:59` sáng, `18:00` tối.
- `MaterialApp.themeMode` **không** còn `ThemeMode.system`.
- `init`, `AppLifecycleState.resumed`, và `Timer` tới mốc kế (`06:00` hoặc `18:00` local) đều tính lại. `dispose` hủy Timer và gỡ observer.
- Lưu trên prefs sẵn, 0 package: Android `SharedPreferences` `aeroshrink_locale`; iOS `UserDefaults` suite `group.com.tbapp.aeroshrink`. Key `theme_override` = `light`|`dark`|rỗng, `theme_override_expires_at_ms`. Method channel hiện có: `getThemeOverride` / `setThemeOverride`. Hết hạn thì đọc như không ghi đè.
- Icon trên `_HomeBar`, cạnh nút quả địa cầu, cùng `_BarIcon` 36×36. Đang tối → `Icons.light_mode_rounded` + tooltip “Chuyển sang chế độ ban ngày”. Đang sáng → `Icons.dark_mode_rounded` + tooltip “Chuyển sang chế độ ban đêm”. Đủ 18 key, không hardcode.
- Chạm 1: đảo brightness, ghi `expiresAt` = mốc kế. Chạm 2: về đúng phía đồng hồ đang yêu cầu và **xóa** key. SnackBar một dòng, key riêng, 18 ngôn ngữ.
- `AeroShrinkApp.builder` đã bọc `AnnotatedRegion(AeroShrinkTheme.overlayFor(palette))`. Đổi `themeMode` làm palette và `SystemUiOverlayStyle` đi theo. Không nhân đôi overlay ở từng trang.

AppBar 360 dp: title đã `Flexible` + ellipsis, pill offline chỉ còn icon. Thêm một `_BarIcon` nữa. Test bắt buộc `Locale('ar')` + `TextScaler.linear(1.3)` + width 360, expect `tester.takeException()` null (không `RenderFlex overflow`). Nếu fail, thu `end` padding / giữ icon 36 chứ không bỏ title ellipsis.

### 3.2 Test #9 (đúng 5 ca trong prompt)

1. Chưa bấm: `10:00` → light, icon mặt trăng. `21:00` → dark, icon mặt trời.
2. `21:00` bấm mặt trời → light. Tạo controller mới lúc `22:00` cùng store → vẫn light.
3. `22:00` bấm mặt trăng → dark và store không còn override.
4. Light lúc `21:00`, không bấm nữa. Controller mới lúc `19:00` **hôm sau** (sau `06:00`) → dark, override đã hết hạn.
5. Widget AppBar 360 dp, `ar`, text scale 1.3, không overflow. Đổi mode cập nhật `ThemeData.brightness` và màu `SystemUiOverlayStyle`.

---

## 4. File dự kiến (sau khi duyệt)

| Action | File | Việc |
| :--- | :--- | :--- |
| MODIFY | `HardwareVideoCompressor.kt` | Validator + duration cùng đồng hồ |
| MODIFY | `AndroidGalleryCommitter.kt`, `BatchQueueCoordinator.kt` | Re-check storage, ENOSPC → `insufficientStorage` |
| MODIFY | `HardwareVideoCompressor.swift`, `IOSGalleryCommitter.swift`, `BatchQueueCoordinator.swift` | Cùng luật |
| MODIFY | `MainActivity.kt`, `AppDelegate.swift` | `openMailto`, `getDeviceSummary`, theme prefs trên channel sẵn |
| CREATE | `lib/theme/aeroshrink_theme_controller.dart` | Đồng hồ + override hết hạn + `now` |
| CREATE | `lib/features/shrink_flow/error_report_page.dart` | Màn báo lỗi + form |
| MODIFY | `lib/app/aeroshrink_app.dart`, `bloat_radar_home_page.dart`, `bloat_radar_controller.dart`, `batch_progress_page.dart`, `aeroshrink_error_mapper.dart` | Route lỗi, không còn body trắng, theme controller |
| MODIFY | JSON 18 locale + sinh lại `lib/l10n/aeroshrink_l10n_data.g.dart` | Key mới |
| CREATE | test Dart / Kotlin / Swift tương ứng | Mục 2.3 và 3.2 |

Không sửa: `pigeons/*.dart`, `lib/core/generated/*.g.dart`, `*Api.g.kt`, `*Api.g.swift`, `pubspec.yaml`, Gradle dependencies, Podfile, `AndroidManifest` permissions (`INTERNET`, `AD_ID`).

---

## 5. Nghiệm thu sau khi được duyệt code

```text
flutter analyze --no-pub
flutter test --no-pub
git diff --stat -- pigeons lib/core/generated android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge ios/Runner/Bridge
```

Diff Pigeon phải rỗng. Manifest merged: không `INTERNET`, không `AD_ID`.

APK: `flutter build apk --release --target-platform android-arm --split-per-abi` rồi đo `app-armeabi-v7a-release.apk` ≤ 14.50 MiB. Nếu môi trường không build được APK, ghi `PENDING_RELEASE_BUILD`, không bịa số.

Máy thật (người duyệt): một video **> 1 GB** đến lúc xong hoặc ra đúng câu dung lượng / màn báo lỗi có form, bấm Back về thư viện, không còn màn chỉ `"Có lỗi"`. Logcat nếu vẫn fail: `adb logcat -s AeroShrinkVideoCtrl:* AndroidRuntime:E`.

---

## 6. Ngoài phạm vi

Không đổi bitrate, không nâng Media3, không thêm `url_launcher` / `package_info_plus` / `shared_preferences`. Không nới ±0.5 s cho video dài.
