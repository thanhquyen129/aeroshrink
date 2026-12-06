# AeroShrink — Kiểm kê câu chữ giao diện (rà soát tiếng Việt)

> Kiểm kê chỉ đọc, ngày 2026-12-05. Không đổi mã sản phẩm.
> Nguồn: `lib/`, `android/app/src/main/`, `ios/Runner/`, `ios/ShareExtension/`. Không lấy test, file sinh từ Pigeon (`*.g.dart` / `*.g.kt` / `*.g.swift`), log, hay MIME type.
>
> **Cách sửa cột cuối:** giữ nguyên token biến. Cột `Tiếng Việt hiệu chỉnh` đang chép đúng cột tiếng Việt hiện tại. Chuỗi người dùng tiếng Việt vẫn thấy tiếng Anh được đánh dấu `[CHƯA VIỆT HÓA]` kèm bản nháp — xóa marker và sửa câu khi chốt.
>
> **Locale `vi` chưa có file hệ thống.** `FallbackMaterialLocalizationsDelegate` khóa Material/Cupertino ở tiếng Anh. Android không có `values-vi`. iOS không có `vi.lproj/InfoPlist.strings`. Hộp thoại quyền và nút framework (ngoài chữ `OK` tự viết trong app) vì vậy vẫn tiếng Anh.

## Ký hiệu cần giữ nguyên khi sửa câu

| Trong mã | Ý nghĩa | Ví dụ |
| :--- | :--- | :--- |
| `$tên` / `${biểu_thức}` | Nội suy Dart hoặc Kotlin | `$total`, `$reclaim`, `$required`, `$available`, `$vndRange`, `$usdRange`, `$vnd`, `$usd`, `${item.displayName}` |
| `\(tên)` | Nội suy Swift | `\(images)`, `\(videos)`, `\(token)`, `\(percent)` |
| `%1$d`, `%.0f`, `%.1f`, `%.2f` | Số định dạng Android / Swift / Kotlin | `%1$d%%` là phần trăm (dấu `%` kép trong `strings.xml`) |
| `%s` / `%d` / `%@` | Không dùng trong chuỗi đã quét | Nếu thêm mới, giữ đúng kiểu nền tảng |
| `mo`, `files`, `d left`, `B` `KB` `MB` `GB` | Hậu tố đang hardcode, không phải token | Sửa cả từ, đừng để dính vào số |

Cột **Ngữ cảnh / Giới hạn độ dài** ghi bề mặt và chỗ dễ bị cắt. `Store` = người dùng cửa hàng đang thấy. `Catalog` = chuỗi còn trong repo nhưng không widget nào import. `Chưa gắn` = có getter, chưa có widget.

`EngineDebugScreen`, `engine_debug_strings.dart` và `BatchQueueDebugPanel` **không còn trong working tree** (đã gỡ lúc dọn debug). Không đưa câu của các file đã xóa vào bảng. `batch_queue_strings.dart` vẫn còn và được kê ở mục Catalog.

---

## Flutter UI

### Thanh ứng dụng và Bloat Radar

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `appTitle` | `lib/l10n/aeroshrink_strings.dart:66` | Store. Tiêu đề AppBar. Tên ứng dụng. | AeroShrink | AeroShrink | AeroShrink |
| `MaterialApp.title` | `lib/app/aeroshrink_app.dart:24` | Store. Tên tiến trình / task switcher. Không theo locale. | AeroShrink | AeroShrink | AeroShrink |
| `homeHeadlineFallback` | `lib/l10n/aeroshrink_strings.dart:67` | Chưa gắn. Thay bằng `libraryUses`. | Your library | Thư viện của bạn | Thư viện của bạn |
| `libraryUses` | `lib/l10n/aeroshrink_strings.dart:69` | Store. Headline Home. Giữ `$total`, `$reclaim`. ~2 dòng. | Library uses $total — Reclaim ~$reclaim right now | Thư viện dùng $total — Thu hồi ~$reclaim ngay | Thư viện dùng $total — Thu hồi ~$reclaim ngay |
| `bucketMostBloated` | `lib/l10n/aeroshrink_strings.dart:73` | Store. Chip lọc. ~16 ký tự. | Most Bloated | Béo phì nhất | Béo phì nhất |
| `bucketHeavyVideos` | `lib/l10n/aeroshrink_strings.dart:75` | Store. Chip. Giữ `>100MB`. | Heavy Videos (>100MB) | Video >100MB | Video >100MB |
| `bucketRaw48` | `lib/l10n/aeroshrink_strings.dart:77` | Store. Chip. Thuật ngữ kỹ thuật. | 48MP / RAW | 48MP / RAW | 48MP / RAW |
| `bucketMotionLive` | `lib/l10n/aeroshrink_strings.dart:78` | Store. Chip. | Motion / Live Photos | Motion / Live Photo | Motion / Live Photo |
| `bucketScreenshots` | `lib/l10n/aeroshrink_strings.dart:80` | Store. Chip. | Screenshots | Ảnh chụp màn hình | Ảnh chụp màn hình |
| `bucketOlder` | `lib/l10n/aeroshrink_strings.dart:81` | Store. Chip. | Older than 6 months | Cũ hơn 6 tháng | Cũ hơn 6 tháng |
| `scanning` | `lib/l10n/aeroshrink_strings.dart:115` | Store. Giữa màn khi quét. | Scanning library… | Đang quét thư viện… | Đang quét thư viện… |
| `emptyLibrary` | `lib/l10n/aeroshrink_strings.dart:113` | Store. Lưới rỗng. | No media to shrink | Không có media để rút gọn | Không có media để rút gọn |
| `onCloudBadge` | `lib/l10n/aeroshrink_strings.dart:129` | Store. Badge trên thumbnail. ~12 ký tự. | On Cloud | Trên Cloud | Trên Cloud |
| `formatBytes.units` | `lib/features/bloat_radar/format_bytes.dart:2` | Store. Hậu tố dung lượng mọi màn. Giữ số. | {n} B / {n} KB / {n} MB / {n} GB | {n} B / {n} KB / {n} MB / {n} GB | {n} B / {n} KB / {n} MB / {n} GB |

### Chọn, sắp xếp, quyền hạn chế

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `selectAllOver50Mb` | `lib/l10n/aeroshrink_strings.dart:84` | Store. Nút chữ. Giữ `>50MB`. | Select all >50 MB | Chọn tất cả >50MB | Chọn tất cả >50MB |
| `select.mode` | `lib/features/bloat_radar/bloat_radar_home_page.dart:257` | Store. Hardcode. Nút bật chế độ chọn. | Select | — | [CHƯA VIỆT HÓA] Chọn |
| `select.done` | `lib/features/bloat_radar/bloat_radar_home_page.dart:257` | Store. Hardcode. Nút thoát chế độ chọn. | Done | — | [CHƯA VIỆT HÓA] Xong |
| `select.clear` | `lib/features/bloat_radar/bloat_radar_home_page.dart:262` | Store. Hardcode. Chỉ hiện khi đã chọn. | Clear | — | [CHƯA VIỆT HÓA] Bỏ chọn hết |
| `selectedCount` | `lib/l10n/aeroshrink_strings.dart:86` | Store. Hậu tố nút đáy: `{nextPreset} · {count} {selectedCount}`. | selected | đã chọn | đã chọn |
| `nextPreset` | `lib/l10n/aeroshrink_strings.dart:87` | Store. Nút đáy. Từ Preset còn tiếng Anh trong nhánh VI. | Next: Preset | Tiếp: Preset | Tiếp: Preset |
| `sortTooltip` | `lib/l10n/aeroshrink_strings.dart:186` | Store. Tooltip nút sắp xếp. | Sort | Sắp xếp | Sắp xếp |
| `sortMostBloated` | `lib/l10n/aeroshrink_strings.dart:187` | Store. Menu. | Most bloated | Béo phì nhất | Béo phì nhất |
| `sortSizeLargeToSmall` | `lib/l10n/aeroshrink_strings.dart:189` | Store. Menu. | Size: Large → Small | Dung lượng: Lớn → Nhỏ | Dung lượng: Lớn → Nhỏ |
| `sortSizeSmallToLarge` | `lib/l10n/aeroshrink_strings.dart:191` | Store. Menu. | Size: Small → Large | Dung lượng: Nhỏ → Lớn | Dung lượng: Nhỏ → Lớn |
| `sortDateOldestFirst` | `lib/l10n/aeroshrink_strings.dart:193` | Store. Menu. | Date: Oldest → Newest | Ngày chụp: Cũ → Mới | Ngày chụp: Cũ → Mới |
| `sortDateNewestFirst` | `lib/l10n/aeroshrink_strings.dart:195` | Store. Menu. | Date: Newest → Oldest | Ngày chụp: Mới → Cũ | Ngày chụp: Mới → Cũ |
| `quickPreviewTooltip` | `lib/l10n/aeroshrink_strings.dart:198` | Store. Tooltip kính lúp. | Quick preview | Xem nhanh | Xem nhanh |
| `permissionDeniedTitle` | `lib/l10n/aeroshrink_strings.dart:100` | Store. Pane khi từ chối quyền. | Library permission required | Cần quyền Thư viện | Cần quyền Thư viện |
| `permissionDeniedBody` | `lib/l10n/aeroshrink_strings.dart:102` | Store. ~2 dòng. | AeroShrink needs photo/video access for Bloat Radar. | AeroShrink cần quyền ảnh/video để quét Bloat Radar. | AeroShrink cần quyền ảnh/video để quét Bloat Radar. |
| `grantAccess` | `lib/l10n/aeroshrink_strings.dart:105` | Store. Nút. | Grant access | Cấp quyền | Cấp quyền |
| `limitedAccessTitle` | `lib/l10n/aeroshrink_strings.dart:106` | Chưa gắn. Banner đang dùng `limitedAccessBody`. | Limited access | Quyền giới hạn | Quyền giới hạn |
| `limitedAccessBody` | `lib/l10n/aeroshrink_strings.dart:108` | Store. MaterialBanner. ~2 dòng. | Only some photos are shared. Select more to scan the full library. | Bạn đang chia sẻ một phần ảnh. Chọn thêm để quét đủ thư viện. | Bạn đang chia sẻ một phần ảnh. Chọn thêm để quét đủ thư viện. |
| `selectMore` | `lib/l10n/aeroshrink_strings.dart:111` | Chưa gắn. Banner dùng `manageSelectedPhotos`. | Select more photos | Chọn thêm ảnh | Chọn thêm ảnh |
| `manageSelectedPhotos` | `lib/l10n/aeroshrink_strings.dart:178` | Store. Nút banner quyền giới hạn. | Manage Selected Photos | Quản lý ảnh đã chọn | Quản lý ảnh đã chọn |
| `debugEntranceHint` | `lib/l10n/aeroshrink_strings.dart:126` | Chưa gắn. Không có gesture giữ 3 giây trong Home. | Long-press 3s for Debug | Giữ 3 giây để mở Debug | Giữ 3 giây để mở Debug |

### Preset, Overnight, dung lượng thấp

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `presetMaxClarity` | `lib/l10n/aeroshrink_strings.dart:89` | Store. Radio. Nhánh VI đang để tiếng Anh. | Max Clarity | Max Clarity | [CHƯA VIỆT HÓA] Rõ nhất |
| `presetSmartBalance` | `lib/l10n/aeroshrink_strings.dart:90` | Store. Radio. Tên preset còn tiếng Anh. | Smart Balance (Recommended) | Smart Balance (Khuyến nghị) | Smart Balance (Khuyến nghị) |
| `presetUltraSave` | `lib/l10n/aeroshrink_strings.dart:92` | Store. Radio. Nhánh VI đang để tiếng Anh. | Ultra Save | Ultra Save | [CHƯA VIỆT HÓA] Tiết kiệm tối đa |
| `advancedOptions` | `lib/l10n/aeroshrink_strings.dart:93` | Store. Hàng khóa Pro / ExpansionTile. | Advanced options | Tùy chọn nâng cao | Tùy chọn nâng cao |
| `advancedProLocked` | `lib/l10n/aeroshrink_strings.dart:149` | Store. Phụ đề khi chưa mua. | Advanced overrides are part of Lifetime | Tùy chọn nâng cao thuộc Lifetime | Tùy chọn nâng cao thuộc Lifetime |
| `advanced.placeholderTitle` | `lib/features/shrink_flow/preset_page.dart:82` | Store. Hardcode, chỉ khi đã mở Lifetime. | Format / max dimension / mute / target size | — | [CHƯA VIỆT HÓA] Định dạng / cạnh dài tối đa / tắt tiếng / dung lượng đích |
| `advanced.placeholderSubtitle` | `lib/features/shrink_flow/preset_page.dart:83` | Store. Hardcode kỹ thuật, người dùng Lifetime thấy. | Mapped to BatchQueue HostApi fields at enqueue | — | [CHƯA VIỆT HÓA] Các tùy chọn này được gửi khi bắt đầu lô nén. |
| `overnightToggle` | `lib/l10n/aeroshrink_strings.dart:95` | Store. Switch. Nhánh VI đang để tiếng Anh. | Overnight Smart Shrink | Overnight Smart Shrink | [CHƯA VIỆT HÓA] Nén thông minh qua đêm |
| `overnightProLocked` | `lib/l10n/aeroshrink_strings.dart:144` | Store. Phụ đề + snackbar khi bấm lúc chưa mua. | Pro lock — tap to open Lifetime | Khóa Pro — chạm để mở Lifetime | Khóa Pro — chạm để mở Lifetime |
| `overnightProUnlocked` | `lib/l10n/aeroshrink_strings.dart:147` | Store. Phụ đề khi đã mua. | Lifetime unlocked | Đã mở khóa Lifetime | Đã mở khóa Lifetime |
| `shrinkNow` | `lib/l10n/aeroshrink_strings.dart:94` | Store. Nút chính. Nhánh VI đang để tiếng Anh. | Shrink Now | Shrink Now | [CHƯA VIỆT HÓA] Nén ngay |
| `batchLimitMessage` | `lib/l10n/aeroshrink_strings.dart:175` | Store. Snackbar, rồi mở paywall. ~2 dòng. | Free shrinks up to 5 files per batch. Unlock Lifetime for unlimited batches. | Gói miễn phí nén tối đa 5 file mỗi lô. Mở Lifetime để nén không giới hạn. | Gói miễn phí nén tối đa 5 file mỗi lô. Mở Lifetime để nén không giới hạn. |
| `lowStorageTitle` | `lib/l10n/aeroshrink_strings.dart:170` | Store. Tiêu đề dialog. | Not enough free storage | Không đủ dung lượng trống | Không đủ dung lượng trống |
| `lowStorageBody` | `lib/l10n/aeroshrink_strings.dart:172` | Store. Nội dung dialog. Giữ `$required`, `$available`. | Need more than $required free (200 MB floor or 1.5× the largest file). Available: $available. Free space, then try again. | Cần hơn $required trống (sàn 200 MB hoặc 1,5 lần file lớn nhất). Hiện có $available. Giải phóng dung lượng rồi thử lại. | Cần hơn $required trống (sàn 200 MB hoặc 1,5 lần file lớn nhất). Hiện có $available. Giải phóng dung lượng rồi thử lại. |
| `closePreview` | `lib/l10n/aeroshrink_strings.dart:184` | Store. Nút đóng dialog dung lượng và preview. | Close | Đóng | Đóng |

### Xem trước nhanh và Before / After

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `previewQuality` | `lib/l10n/aeroshrink_strings.dart:97` | Store. Tiêu đề Before/After. | Preview Quality | Xem trước chất lượng | Xem trước chất lượng |
| `before` | `lib/l10n/aeroshrink_strings.dart:182` | Store. Nhãn vạch kéo. ~8 ký tự. | Before | Trước | Trước |
| `after` | `lib/l10n/aeroshrink_strings.dart:183` | Store. Nhãn vạch kéo. ~8 ký tự. | After | Sau | Sau |
| `preview.badgeSkipped` | `lib/features/preview/before_after_preview_page.dart:169` | Store. Hardcode trên chip. `{badge}` = `{sizeTrước} → {sizeSau} ({percent}%)`. | skippedNoGain — {badge} | — | [CHƯA VIỆT HÓA] Không đáng nén — {badge} |
| `preview.badgeSizes` | `lib/features/preview/before_after_preview_page.dart:159` | Store. Chip khi nén được. Giữ `{percent}`. | {sizeBefore} → {sizeAfter} ({percent}%) | {sizeBefore} → {sizeAfter} ({percent}%) | {sizeBefore} → {sizeAfter} ({percent}%) |
| `selectItem` | `lib/l10n/aeroshrink_strings.dart:200` | Store. Nút lightbox. | Select | Chọn | Chọn |
| `deselectItem` | `lib/l10n/aeroshrink_strings.dart:201` | Store. Nút lightbox. | Deselect | Bỏ chọn | Bỏ chọn |
| `compareBeforeAfter` | `lib/l10n/aeroshrink_strings.dart:202` | Store. Nút lightbox. | Compare Before/After | So sánh nén Trước/Sau | So sánh nén Trước/Sau |
| `lightboxResolution` | `lib/l10n/aeroshrink_strings.dart:204` | Store. Nhãn meta. Ghép `{nhãn}: {giá trị}`. | Resolution | Độ phân giải | Độ phân giải |
| `lightboxCaptured` | `lib/l10n/aeroshrink_strings.dart:205` | Store. Nhãn meta. | Captured | Ngày chụp | Ngày chụp |
| `lightboxAlbum` | `lib/l10n/aeroshrink_strings.dart:206` | Store. Nhãn meta. Nhánh VI đang để tiếng Anh. | Album | Album | [CHƯA VIỆT HÓA] Album |
| `lightboxDuration` | `lib/l10n/aeroshrink_strings.dart:207` | Store. Nhãn thời lượng video `{nhãn} mm:ss`. | Duration | Thời lượng | Thời lượng |
| `lightboxUnknownDate` | `lib/l10n/aeroshrink_strings.dart:208` | Store. Khi không có ngày. | Unknown | Không rõ | Không rõ |
| `lightbox.missingValue` | `lib/features/preview/quick_lightbox_page.dart:247` | Store. Hardcode khi thiếu độ phân giải hoặc album. | — | — | — |
| `preview.unavailable` | `lib/features/preview/quick_lightbox_page.dart:72` | Store. Hardcode giữa màn. | Preview unavailable | — | [CHƯA VIỆT HÓA] Không xem trước được |
| `preview.failed` | `lib/features/preview/before_after_preview_page.dart:61` | Store. Hardcode khi native không trả `errorMessage`. | Preview failed | — | [CHƯA VIỆT HÓA] Xem trước thất bại |

### Hoàn tất, hóa đơn cloud, Safety Net thương mại

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `completionFreed` | `lib/l10n/aeroshrink_strings.dart:117` | Store. AppBar + câu `{size} {completionFreed}`. | freed | đã giải phóng | đã giải phóng |
| `cloudSavings` | `lib/l10n/aeroshrink_strings.dart:118` | Store. Chỉ khi chưa có estimate (`—`). Giữ `$vndRange`, `$usdRange`. | Saves ~$vndRange / ~$usdRange/yr on iCloud / Google One | Tiết kiệm ~$vndRange / ~$usdRange mỗi năm trên iCloud / Google One | Tiết kiệm ~$vndRange / ~$usdRange mỗi năm trên iCloud / Google One |
| `cloud.none` | `lib/features/cloud_bill/cloud_savings_calculator.dart:82` | Store. Paywall và hoàn tất khi tiết kiệm ≤ 0. | No cloud-bill estimate for this shrink yet. | Chưa có ước tính hóa đơn cloud cho lần rút gọn này. | Chưa có ước tính hóa đơn cloud cho lần rút gọn này. |
| `cloud.under50` | `lib/features/cloud_bill/cloud_savings_calculator.dart:87` | Store. Dưới 50 MB. Giữ `$0.01`. | Under 50 MB saved — cloud bill estimate under $0.01/yr (iCloud / Google One). | Tiết kiệm nhỏ hơn 50 MB — ước tính hóa đơn cloud dưới $0.01/năm (iCloud / Google One). | Tiết kiệm nhỏ hơn 50 MB — ước tính hóa đơn cloud dưới $0.01/năm (iCloud / Google One). |
| `cloud.material` | `lib/features/cloud_bill/cloud_savings_calculator.dart:94` | Store. Khi ước tính đủ lớn. Giữ `$vnd`, `$usd`. | Saves ~$vnd / ~$usd/yr on iCloud / Google One | Tiết kiệm ~$vnd / ~$usd mỗi năm trên iCloud / Google One | Tiết kiệm ~$vnd / ~$usd mỗi năm trên iCloud / Google One |
| `moveToTrashCta` | `lib/l10n/aeroshrink_strings.dart:121` | Store. Nút chính màn hoàn tất. Có thể xuống 2 dòng. | Move Originals to Trash (30-Day Safe Recovery) | Chuyển bản gốc vào Thùng rác (Khôi phục an toàn 30 ngày) | Chuyển bản gốc vào Thùng rác (Khôi phục an toàn 30 ngày) |
| `safetyNetTitle` | `lib/l10n/aeroshrink_strings.dart:124` | Store. Tooltip lịch sử + tiêu đề sheet + nút màn hoàn tất. | 30-Day Safety Net History | Lịch sử Safety Net 30 ngày | Lịch sử Safety Net 30 ngày |
| `safety.rowTitle` | `lib/features/safety_net/safety_net_history_sheet.dart:48` | Store. Hardcode. Giữ `{size}`, `{count}`. Từ `files` chưa Việt hóa. | {size} · {count} files | — | [CHƯA VIỆT HÓA] {size} · {count} tệp |
| `safety.rowSubtitle` | `lib/features/safety_net/safety_net_history_sheet.dart:51` | Store. Hardcode. Giữ `{days}`. `d left` chưa Việt hóa. | {status} · {days}d left | — | [CHƯA VIỆT HÓA] {status} · còn {days} ngày |
| `safety.empty` | `lib/features/safety_net/safety_net_history_sheet.dart:36` | Store. Sheet rỗng. Chỉ một gạch. | — | — | — |
| `safety.status.pending` | `lib/features/safety_net/safety_net_history_sheet.dart:102` | Store. Khác chuỗi debug `Pending Trash`. | Pending trash | — | [CHƯA VIỆT HÓA] Chờ chuyển thùng rác |
| `safety.status.trashed` | `lib/features/safety_net/safety_net_history_sheet.dart:103` | Store. | Trashed | — | [CHƯA VIỆT HÓA] Đã vào thùng rác |
| `safety.status.partial` | `lib/features/safety_net/safety_net_history_sheet.dart:104` | Store. | Partial | — | [CHƯA VIỆT HÓA] Một phần |
| `safety.status.userCancelled` | `lib/features/safety_net/safety_net_history_sheet.dart:105` | Store. | Cancelled | — | [CHƯA VIỆT HÓA] Đã hủy |
| `safety.status.manualRequired` | `lib/features/safety_net/safety_net_history_sheet.dart:106` | Store. | Manual required | — | [CHƯA VIỆT HÓA] Cần dọn tay |
| `safety.mappingOk` | `lib/features/safety_net/safety_net_history_sheet.dart:83` | Store. Nút dialog ánh xạ. | OK | — | [CHƯA VIỆT HÓA] Đóng |

### Cloud-only

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `cloudOnlyTitle` | `lib/l10n/aeroshrink_strings.dart:130` | Store. Tiêu đề bottom sheet. | Some files are still in the cloud | Một số file đang trên Cloud | Một số file đang trên Cloud |
| `cloudOnlyBody` | `lib/l10n/aeroshrink_strings.dart:132` | Store. Thân sheet. ~4 dòng. | AeroShrink does not download in the background. Skip cloud files and shrink only what is on this device, or download them in Photos / Google Photos first. | AeroShrink không tải ngầm. Bạn có thể bỏ qua file Cloud và chỉ nén file đã có trên máy, hoặc tự tải về trong Photos / Google Photos rồi nén sau. | AeroShrink không tải ngầm. Bạn có thể bỏ qua file Cloud và chỉ nén file đã có trên máy, hoặc tự tải về trong Photos / Google Photos rồi nén sau. |
| `cloudOnlySkip` | `lib/l10n/aeroshrink_strings.dart:135` | Store. Nút chính. Có thể 2 dòng. | Skip cloud files and shrink on-device files | Bỏ qua file Cloud và chỉ nén file trên máy | Bỏ qua file Cloud và chỉ nén file trên máy |
| `cloudOnlyHelp` | `lib/l10n/aeroshrink_strings.dart:138` | Store. Nút phụ + tiêu đề dialog hướng dẫn. | How to download to this device | Xem hướng dẫn tải về máy | Xem hướng dẫn tải về máy |
| `cloudOnlyHelpBody` | `lib/l10n/aeroshrink_strings.dart:141` | Store. Dialog. ~5 dòng. | iPhone: open Photos, tap the cloud badge, and wait until the file is local. Android: open Google Photos and download the original. Then return to AeroShrink. There is no network wait inside the app. | iPhone: mở Photos, chạm file có biểu tượng mây, chờ tải xong. Android: mở Google Photos, tải bản gốc về thiết bị. Sau đó quay lại AeroShrink và nén. Không có vòng chờ mạng. | iPhone: mở Photos, chạm file có biểu tượng mây, chờ tải xong. Android: mở Google Photos, tải bản gốc về thiết bị. Sau đó quay lại AeroShrink và nén. Không có vòng chờ mạng. |

### Lifetime Paywall

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `paywallTitle` | `lib/l10n/aeroshrink_strings.dart:152` | Store. AppBar. Nhánh VI đang để tiếng Anh. | Lifetime | Lifetime | [CHƯA VIỆT HÓA] Trọn đời |
| `lifetimeCta` | `lib/l10n/aeroshrink_strings.dart:169` | Store. Tooltip ổ khóa trên Home khi chưa mua. | Lifetime | Lifetime | [CHƯA VIỆT HÓA] Trọn đời |
| `paywallHeadline` | `lib/l10n/aeroshrink_strings.dart:153` | Store. Headline. ~2 dòng. | Pay once, own forever — no subscriptions | Trả một lần, sở hữu mãi — không đăng ký | Trả một lần, sở hữu mãi — không đăng ký |
| `paywallOnce` | `lib/l10n/aeroshrink_strings.dart:156` | Store. Đoạn dưới headline. | No ads. No watermark. Compression stays on this device. | Không quảng cáo. Không watermark. Nén vẫn chạy trên máy. | Không quảng cáo. Không watermark. Nén vẫn chạy trên máy. |
| `paywall.priceFallback` | `lib/features/monetization/monetization_controller.dart:91` | Store. Khi cửa hàng chưa trả giá. Giá thật lấy từ store (`formattedPrice`), không hardcode số tiền. | Price appears when the store is online — pay once, own forever. | Giá hiện khi cửa hàng trực tuyến — mua một lần, dùng mãi. | Giá hiện khi cửa hàng trực tuyến — mua một lần, dùng mãi. |
| `paywallFreeKeeps` | `lib/l10n/aeroshrink_strings.dart:159` | Store. ~3 dòng. | Always free: EXIF, OS Trash, batches up to 5 files, Share Sheet, and preview. | Miễn phí mãi: giữ EXIF, Thùng rác hệ thống, lô tối đa 5 file, Share Sheet và xem trước. | Miễn phí mãi: giữ EXIF, Thùng rác hệ thống, lô tối đa 5 file, Share Sheet và xem trước. |
| `paywallProGets` | `lib/l10n/aeroshrink_strings.dart:162` | Store. ~3 dòng. Overnight / Bedside / Bloat Radar còn tiếng Anh trong nhánh VI. | Lifetime: unlimited batches, Overnight, Bedside, 1-tap Bloat Radar cleanup, and codec overrides. | Lifetime: lô không giới hạn, Overnight, Bedside, dọn Bloat Radar 1 chạm, và tùy chọn codec. | Lifetime: lô không giới hạn, Overnight, Bedside, dọn Bloat Radar 1 chạm, và tùy chọn codec. |
| `paywallBuy` | `lib/l10n/aeroshrink_strings.dart:165` | Store. Nút mua. | Buy Lifetime | Mua Lifetime | Mua Lifetime |
| `restorePurchases` | `lib/l10n/aeroshrink_strings.dart:166` | Store. Nút phụ. | Restore Purchases | Khôi phục giao dịch | Khôi phục giao dịch |
| `lifetimeOwned` | `lib/l10n/aeroshrink_strings.dart:168` | Store. Nút đã mua + tooltip Home. | Lifetime unlocked | Đã mở Lifetime | Đã mở Lifetime |

### Catalog Batch Queue — file còn, chưa có màn

`lib/features/batch_queue/batch_queue_strings.dart` không được file Dart nào import. Người dùng cửa hàng chưa thấy các câu này. Sheet Safety Net trên Home dùng bảng riêng ở trên.

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `BatchQueueStrings.sectionTitle` | `lib/features/batch_queue/batch_queue_strings.dart:4` | Catalog. | Phase 2 Batch Queue & Safety Net | — | [CHƯA VIỆT HÓA] Hàng đợi lô và Safety Net |
| `BatchQueueStrings.jobsSectionTitle` | `lib/features/batch_queue/batch_queue_strings.dart:5` | Catalog. | Active & Recent Batch Jobs | — | [CHƯA VIỆT HÓA] Lô đang chạy và vừa xong |
| `BatchQueueStrings.overnightSectionTitle` | `lib/features/batch_queue/batch_queue_strings.dart:6` | Catalog. | Overnight Smart Shrink | — | [CHƯA VIỆT HÓA] Nén thông minh qua đêm |
| `BatchQueueStrings.bedsideSectionTitle` | `lib/features/batch_queue/batch_queue_strings.dart:7` | Catalog. | Bedside Mode (iOS Large Batches) | — | [CHƯA VIỆT HÓA] Chế độ đầu giường (lô lớn trên iOS) |
| `BatchQueueStrings.safetyNetSectionTitle` | `lib/features/batch_queue/batch_queue_strings.dart:8` | Catalog. | 30-Day Safety Net History | — | [CHƯA VIỆT HÓA] Lịch sử Safety Net 30 ngày |
| `BatchQueueStrings.refreshRecoverButton` | `lib/features/batch_queue/batch_queue_strings.dart:10` | Catalog. | Recover & Refresh | — | [CHƯA VIỆT HÓA] Khôi phục và làm mới |
| `BatchQueueStrings.enqueueSelectedButton` | `lib/features/batch_queue/batch_queue_strings.dart:11` | Catalog. | Enqueue Selected File | — | [CHƯA VIỆT HÓA] Đưa tệp đã chọn vào hàng |
| `BatchQueueStrings.enqueueFolderButton` | `lib/features/batch_queue/batch_queue_strings.dart:12` | Catalog. | Enqueue Folder Batch | — | [CHƯA VIỆT HÓA] Đưa cả thư mục vào hàng |
| `BatchQueueStrings.folderPathLabel` | `lib/features/batch_queue/batch_queue_strings.dart:13` | Catalog. Nhãn ô nhập. | Stress Folder Path (Gallery Album) | — | [CHƯA VIỆT HÓA] Đường dẫn thư mục (album thư viện) |
| `BatchQueueStrings.defaultStressFolderPath` | `lib/features/batch_queue/batch_queue_strings.dart:14` | Catalog. Giá trị sẵn trong ô. Không dịch đường dẫn. | /storage/emulated/0/DCIM/AeroShrinkStress | — | /storage/emulated/0/DCIM/AeroShrinkStress |
| `BatchQueueStrings.folderMissingError` | `lib/features/batch_queue/batch_queue_strings.dart:15` | Catalog. | Folder does not exist or cannot be read. | — | [CHƯA VIỆT HÓA] Thư mục không tồn tại hoặc không đọc được. |
| `BatchQueueStrings.folderEmptyError` | `lib/features/batch_queue/batch_queue_strings.dart:16` | Catalog. | No eligible image/video files found in folder. | — | [CHƯA VIỆT HÓA] Thư mục không có ảnh hoặc video hợp lệ. |
| `BatchQueueStrings.pauseButton` | `lib/features/batch_queue/batch_queue_strings.dart:17` | Catalog. | Pause | — | [CHƯA VIỆT HÓA] Tạm dừng |
| `BatchQueueStrings.resumeButton` | `lib/features/batch_queue/batch_queue_strings.dart:18` | Catalog. | Resume | — | [CHƯA VIỆT HÓA] Tiếp tục |
| `BatchQueueStrings.cancelButton` | `lib/features/batch_queue/batch_queue_strings.dart:19` | Catalog. | Cancel | — | [CHƯA VIỆT HÓA] Hủy |
| `BatchQueueStrings.viewItemsButton` | `lib/features/batch_queue/batch_queue_strings.dart:20` | Catalog. | Items | — | [CHƯA VIỆT HÓA] Tệp |
| `BatchQueueStrings.moveOriginalsToTrashButton` | `lib/features/batch_queue/batch_queue_strings.dart:21` | Catalog. Có thể ghép `({count})`. | Move Originals to Trash | — | [CHƯA VIỆT HÓA] Chuyển bản gốc vào thùng rác |
| `BatchQueueStrings.movingToTrashLabel` | `lib/features/batch_queue/batch_queue_strings.dart:22` | Catalog. | Waiting for OS Trash Confirmation... | — | [CHƯA VIỆT HÓA] Đang chờ hệ thống xác nhận thùng rác... |
| `BatchQueueStrings.dismissErrorButton` | `lib/features/batch_queue/batch_queue_strings.dart:23` | Catalog. | Dismiss | — | [CHƯA VIỆT HÓA] Đóng |
| `BatchQueueStrings.noJobsYet` | `lib/features/batch_queue/batch_queue_strings.dart:25` | Catalog. | No active or recent batch jobs. | — | [CHƯA VIỆT HÓA] Chưa có lô nào. |
| `BatchQueueStrings.noSafetyNetHistoryYet` | `lib/features/batch_queue/batch_queue_strings.dart:26` | Catalog. | No 30-day Safety Net records yet. Committed batches appear here. | — | [CHƯA VIỆT HÓA] Chưa có bản ghi Safety Net 30 ngày. Lô đã ghi vào thư viện sẽ hiện ở đây. |
| `BatchQueueStrings.noSelectedFileForBatch` | `lib/features/batch_queue/batch_queue_strings.dart:28` | Catalog. | Select a media file in the runner above before enqueuing a batch job. | — | [CHƯA VIỆT HÓA] Hãy chọn tệp ở phần chạy thử phía trên trước khi đưa vào hàng. |
| `BatchQueueStrings.totalSavedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:31` | Catalog. | Total Saved | — | [CHƯA VIỆT HÓA] Tổng đã giảm |
| `BatchQueueStrings.recoveredJobsLabel` | `lib/features/batch_queue/batch_queue_strings.dart:32` | Catalog. | Recovered on Startup | — | [CHƯA VIỆT HÓA] Khôi phục khi mở app |
| `BatchQueueStrings.pendingTrashBannerPrefix` | `lib/features/batch_queue/batch_queue_strings.dart:33` | Chưa gắn widget. | Originals Ready for OS Trash | — | [CHƯA VIỆT HÓA] Bản gốc sẵn sàng chuyển vào thùng rác |
| `BatchQueueStrings.jobStatusQueued` | `lib/features/batch_queue/batch_queue_strings.dart:36` | Catalog. | Queued | — | [CHƯA VIỆT HÓA] Trong hàng |
| `BatchQueueStrings.jobStatusRunning` | `lib/features/batch_queue/batch_queue_strings.dart:37` | Catalog. | Running | — | [CHƯA VIỆT HÓA] Đang chạy |
| `BatchQueueStrings.jobStatusPaused` | `lib/features/batch_queue/batch_queue_strings.dart:38` | Catalog. | Paused | — | [CHƯA VIỆT HÓA] Tạm dừng |
| `BatchQueueStrings.jobStatusThermalPaused` | `lib/features/batch_queue/batch_queue_strings.dart:39` | Catalog. Trạng thái `THERMAL_PAUSED`. | Paused (Thermal Guard) | — | [CHƯA VIỆT HÓA] Tạm dừng (máy nóng) |
| `BatchQueueStrings.jobStatusAwaitingTrash` | `lib/features/batch_queue/batch_queue_strings.dart:40` | Catalog. | Awaiting Trash Confirmation | — | [CHƯA VIỆT HÓA] Chờ xác nhận thùng rác |
| `BatchQueueStrings.jobStatusCompleted` | `lib/features/batch_queue/batch_queue_strings.dart:41` | Catalog. | Completed | — | [CHƯA VIỆT HÓA] Hoàn tất |
| `BatchQueueStrings.jobStatusCancelled` | `lib/features/batch_queue/batch_queue_strings.dart:42` | Catalog. | Cancelled | — | [CHƯA VIỆT HÓA] Đã hủy |
| `BatchQueueStrings.jobStatusFailed` | `lib/features/batch_queue/batch_queue_strings.dart:43` | Catalog. | Failed | — | [CHƯA VIỆT HÓA] Thất bại |
| `BatchQueueStrings.itemStatusQueued` | `lib/features/batch_queue/batch_queue_strings.dart:46` | Catalog. | Queued | — | [CHƯA VIỆT HÓA] Trong hàng |
| `BatchQueueStrings.itemStatusRunning` | `lib/features/batch_queue/batch_queue_strings.dart:47` | Catalog. | Compressing | — | [CHƯA VIỆT HÓA] Đang nén |
| `BatchQueueStrings.itemStatusCommitted` | `lib/features/batch_queue/batch_queue_strings.dart:48` | Catalog. | Committed to Gallery | — | [CHƯA VIỆT HÓA] Đã ghi vào thư viện |
| `BatchQueueStrings.itemStatusSkippedNoGain` | `lib/features/batch_queue/batch_queue_strings.dart:49` | Catalog. | Skipped (< 10% Gain) | — | [CHƯA VIỆT HÓA] Bỏ qua (giảm dưới 10%) |
| `BatchQueueStrings.itemStatusFailed` | `lib/features/batch_queue/batch_queue_strings.dart:50` | Catalog. | Failed | — | [CHƯA VIỆT HÓA] Thất bại |
| `BatchQueueStrings.itemStatusCancelled` | `lib/features/batch_queue/batch_queue_strings.dart:51` | Catalog. | Cancelled | — | [CHƯA VIỆT HÓA] Đã hủy |
| `BatchQueueStrings.triggerManual` | `lib/features/batch_queue/batch_queue_strings.dart:54` | Catalog. | Manual | — | [CHƯA VIỆT HÓA] Thủ công |
| `BatchQueueStrings.triggerOvernight` | `lib/features/batch_queue/batch_queue_strings.dart:55` | Catalog. | Overnight | — | [CHƯA VIỆT HÓA] Qua đêm |
| `BatchQueueStrings.triggerBedside` | `lib/features/batch_queue/batch_queue_strings.dart:56` | Catalog. | Bedside | — | [CHƯA VIỆT HÓA] Đầu giường |
| `BatchQueueStrings.thermalNominal` | `lib/features/batch_queue/batch_queue_strings.dart:59` | Catalog. | Thermal: Nominal | — | [CHƯA VIỆT HÓA] Nhiệt: bình thường |
| `BatchQueueStrings.thermalFair` | `lib/features/batch_queue/batch_queue_strings.dart:60` | Catalog. | Thermal: Fair (1x Images) | — | [CHƯA VIỆT HÓA] Nhiệt: ấm (1 ảnh một lúc) |
| `BatchQueueStrings.thermalSerious` | `lib/features/batch_queue/batch_queue_strings.dart:61` | Catalog. | Thermal: Serious (Cooling) | — | [CHƯA VIỆT HÓA] Nhiệt: nóng (đang hạ nhiệt) |
| `BatchQueueStrings.thermalCritical` | `lib/features/batch_queue/batch_queue_strings.dart:62` | Catalog. | Thermal: Critical (Paused) | — | [CHƯA VIỆT HÓA] Nhiệt: rất nóng (đã tạm dừng) |
| `BatchQueueStrings.thermalCooldownSuffix` | `lib/features/batch_queue/batch_queue_strings.dart:63` | Catalog. Ghép `{giây}s cooldown`. | s cooldown | — | [CHƯA VIỆT HÓA] giây hạ nhiệt |
| `BatchQueueStrings.trashOutcomeTrashed` | `lib/features/batch_queue/batch_queue_strings.dart:66` | Catalog. | Originals moved to system Trash / Recently Deleted. Recoverable for 30 days. | — | [CHƯA VIỆT HÓA] Bản gốc đã vào Thùng rác / Xóa gần đây. Khôi phục được trong 30 ngày. |
| `BatchQueueStrings.trashOutcomeUserCancelled` | `lib/features/batch_queue/batch_queue_strings.dart:68` | Catalog. | Trash cancelled — all original files were kept safely untouched. | — | [CHƯA VIỆT HÓA] Đã hủy chuyển thùng rác — mọi bản gốc được giữ nguyên. |
| `BatchQueueStrings.trashOutcomeRequiresManualConfirmation` | `lib/features/batch_queue/batch_queue_strings.dart:70` | Catalog. Hai câu. | Android 10 and earlier do not support a 30-day system Trash API. Originals were kept untouched so nothing is permanently deleted without your explicit confirmation. | — | [CHƯA VIỆT HÓA] Android 10 trở về trước không có thùng rác hệ thống 30 ngày. Bản gốc được giữ nguyên, không xóa vĩnh viễn nếu bạn chưa xác nhận. |
| `BatchQueueStrings.trashOutcomePermissionDenied` | `lib/features/batch_queue/batch_queue_strings.dart:73` | Catalog. | Gallery permission is required to move originals to system Trash. | — | [CHƯA VIỆT HÓA] Cần quyền thư viện để chuyển bản gốc vào thùng rác hệ thống. |
| `BatchQueueStrings.trashOutcomeNothingToTrash` | `lib/features/batch_queue/batch_queue_strings.dart:75` | Catalog. | No eligible gallery originals remain to move to Trash. | — | [CHƯA VIỆT HÓA] Không còn bản gốc nào trong thư viện để chuyển vào thùng rác. |
| `BatchQueueStrings.trashOutcomeFailed` | `lib/features/batch_queue/batch_queue_strings.dart:77` | Catalog. | Unable to move originals to Trash. All originals remain safely untouched. | — | [CHƯA VIỆT HÓA] Không chuyển được bản gốc vào thùng rác. Mọi bản gốc vẫn được giữ nguyên. |
| `BatchQueueStrings.safetyNetStatusPending` | `lib/features/batch_queue/batch_queue_strings.dart:81` | Catalog. Khác nhãn sheet thương mại. | Pending Trash | — | [CHƯA VIỆT HÓA] Chờ chuyển thùng rác |
| `BatchQueueStrings.safetyNetStatusTrashed` | `lib/features/batch_queue/batch_queue_strings.dart:82` | Catalog. | In 30-Day Trash | — | [CHƯA VIỆT HÓA] Trong thùng rác 30 ngày |
| `BatchQueueStrings.safetyNetStatusPartial` | `lib/features/batch_queue/batch_queue_strings.dart:83` | Catalog. | Partially Trashed | — | [CHƯA VIỆT HÓA] Đã chuyển một phần |
| `BatchQueueStrings.safetyNetStatusUserCancelled` | `lib/features/batch_queue/batch_queue_strings.dart:84` | Catalog. | Trash Cancelled (Originals Kept) | — | [CHƯA VIỆT HÓA] Đã hủy (giữ bản gốc) |
| `BatchQueueStrings.safetyNetStatusManualRequired` | `lib/features/batch_queue/batch_queue_strings.dart:85` | Catalog. | Manual Cleanup Required (Android < 11) | — | [CHƯA VIỆT HÓA] Cần dọn tay (Android dưới 11) |
| `BatchQueueStrings.safetyNetRecoverableUntilPrefix` | `lib/features/batch_queue/batch_queue_strings.dart:87` | Catalog. | Recoverable until | — | [CHƯA VIỆT HÓA] Khôi phục được đến |
| `BatchQueueStrings.safetyNetViewMappingsButton` | `lib/features/batch_queue/batch_queue_strings.dart:88` | Catalog. | Inspect Mappings | — | [CHƯA VIỆT HÓA] Xem ánh xạ |
| `BatchQueueStrings.safetyNetHideMappingsButton` | `lib/features/batch_queue/batch_queue_strings.dart:89` | Catalog. | Hide Mappings | — | [CHƯA VIỆT HÓA] Ẩn ánh xạ |
| `BatchQueueStrings.safetyNetNoMappings` | `lib/features/batch_queue/batch_queue_strings.dart:90` | Catalog. | No original-to-compressed mappings recorded. | — | [CHƯA VIỆT HÓA] Chưa ghi ánh xạ bản gốc sang bản nén. |
| `BatchQueueStrings.safetyNetFilesCommittedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:91` | Catalog. | Committed | — | [CHƯA VIỆT HÓA] Đã ghi |
| `BatchQueueStrings.safetyNetFilesTrashedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:92` | Catalog. | Trashed | — | [CHƯA VIỆT HÓA] Đã vào thùng rác |
| `BatchQueueStrings.safetyNetFilesSkippedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:93` | Catalog. | Skipped | — | [CHƯA VIỆT HÓA] Bỏ qua |
| `BatchQueueStrings.safetyNetFilesFailedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:94` | Catalog. | Failed | — | [CHƯA VIỆT HÓA] Thất bại |
| `BatchQueueStrings.overnightEnableLabel` | `lib/features/batch_queue/batch_queue_strings.dart:97` | Catalog. | Enable Overnight Smart Shrink | — | [CHƯA VIỆT HÓA] Bật nén thông minh qua đêm |
| `BatchQueueStrings.overnightNoAutoTrashNotice` | `lib/features/batch_queue/batch_queue_strings.dart:98` | Catalog. | Overnight mode pauses at Awaiting Trash and never deletes originals automatically. | — | [CHƯA VIỆT HÓA] Chế độ qua đêm dừng ở bước chờ thùng rác và không tự xóa bản gốc. |
| `BatchQueueStrings.overnightWindowLabel` | `lib/features/batch_queue/batch_queue_strings.dart:100` | Catalog. | Overnight Window | — | [CHƯA VIỆT HÓA] Khung giờ đêm |
| `BatchQueueStrings.overnightMinAgeLabel` | `lib/features/batch_queue/batch_queue_strings.dart:101` | Catalog. | Min Media Age | — | [CHƯA VIỆT HÓA] Tuổi tệp tối thiểu |
| `BatchQueueStrings.overnightMaxFilesLabel` | `lib/features/batch_queue/batch_queue_strings.dart:102` | Catalog. | Max Files / Night | — | [CHƯA VIỆT HÓA] Tối đa tệp / đêm |
| `BatchQueueStrings.overnightMinBatteryLabel` | `lib/features/batch_queue/batch_queue_strings.dart:103` | Catalog. Ghép `{n}%`. | Min Battery | — | [CHƯA VIỆT HÓA] Pin tối thiểu |
| `BatchQueueStrings.overnightSaveButton` | `lib/features/batch_queue/batch_queue_strings.dart:104` | Catalog. | Save Schedule | — | [CHƯA VIỆT HÓA] Lưu lịch |
| `BatchQueueStrings.overnightCancelButton` | `lib/features/batch_queue/batch_queue_strings.dart:105` | Catalog. | Cancel Schedule | — | [CHƯA VIỆT HÓA] Hủy lịch |
| `BatchQueueStrings.overnightNotLoaded` | `lib/features/batch_queue/batch_queue_strings.dart:106` | Catalog. | Overnight schedule not loaded yet. | — | [CHƯA VIỆT HÓA] Chưa tải được lịch qua đêm. |
| `BatchQueueStrings.bedsideActiveLabel` | `lib/features/batch_queue/batch_queue_strings.dart:109` | Catalog. | Bedside Mode Active | — | [CHƯA VIỆT HÓA] Đang ở chế độ đầu giường |
| `BatchQueueStrings.bedsideInactiveLabel` | `lib/features/batch_queue/batch_queue_strings.dart:110` | Catalog. | Bedside Mode Inactive | — | [CHƯA VIỆT HÓA] Chưa bật chế độ đầu giường |
| `BatchQueueStrings.bedsideStartButton` | `lib/features/batch_queue/batch_queue_strings.dart:111` | Catalog. | Start Bedside Mode | — | [CHƯA VIỆT HÓA] Bật chế độ đầu giường |
| `BatchQueueStrings.bedsideStopButton` | `lib/features/batch_queue/batch_queue_strings.dart:112` | Catalog. | Stop Bedside Mode | — | [CHƯA VIỆT HÓA] Tắt chế độ đầu giường |
| `BatchQueueStrings.bedsideChargingYes` | `lib/features/batch_queue/batch_queue_strings.dart:113` | Catalog. | Charging | — | [CHƯA VIỆT HÓA] Đang sạc |
| `BatchQueueStrings.bedsideChargingNo` | `lib/features/batch_queue/batch_queue_strings.dart:114` | Catalog. | Unplugged | — | [CHƯA VIỆT HÓA] Đã rút sạc |
| `BatchQueueStrings.bedsideBatteryLabel` | `lib/features/batch_queue/batch_queue_strings.dart:115` | Catalog. | Battery | — | [CHƯA VIỆT HÓA] Pin |
| `BatchQueueStrings.bedsideDimmedLabel` | `lib/features/batch_queue/batch_queue_strings.dart:116` | Catalog. | Screen Dimmed (1% OLED) | — | [CHƯA VIỆT HÓA] Màn hình tối (1% OLED) |
| `BatchQueueStrings.bedsideKeepAwakeLabel` | `lib/features/batch_queue/batch_queue_strings.dart:117` | Catalog. | Keep-Awake Active | — | [CHƯA VIỆT HÓA] Đang giữ máy thức |
| `BatchQueueStrings.bedsideStopReasonPrefix` | `lib/features/batch_queue/batch_queue_strings.dart:118` | Catalog. Ghép lý do từ Swift. | Stop Reason | — | [CHƯA VIỆT HÓA] Lý do dừng |
| `BatchQueueStrings.bedsideNoJobHint` | `lib/features/batch_queue/batch_queue_strings.dart:119` | Catalog. | Enqueue or select an active job to start Bedside Mode. | — | [CHƯA VIỆT HÓA] Hãy đưa vào hàng hoặc chọn một lô đang chạy trước khi bật chế độ đầu giường. |

---

## Lỗi & Cảnh báo

Không có lớp dịch lỗi. Câu dưới đây gán vào `errorMessage` / `statusMessage` / giữa màn lỗi và hiện nguyên văn. `localizedDescription` và `t.message` của hệ điều hành là câu động, không có bản cố định trong repo — không liệt kê từng biến thể OS.

### Flutter

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `bloat.errorFallback` | `lib/features/bloat_radar/bloat_radar_home_page.dart:158` | Store. Khi quét lỗi mà không có message. | Error | — | [CHƯA VIỆT HÓA] Có lỗi |
| `bloat.assetNotInIndex` | `lib/features/bloat_radar/bloat_radar_controller.dart:354` | Store. Gán `errorMessage`, có thể hiện giữa Home. | Asset not in index. | — | [CHƯA VIỆT HÓA] Không thấy mục này trong thư viện vừa quét. |
| `bloat.scanException` | `lib/features/bloat_radar/bloat_radar_controller.dart:226` | Store. `e.toString()` — câu động, thường là lỗi nền tảng. | {exception text} | — | [CHƯA VIỆT HÓA] Không quét được thư viện. Hãy thử lại. |
| `billing.statusPassthrough` | `lib/features/monetization/monetization_controller.dart:83` | Store. Paywall in `snapshot.errorMessage` hoặc `error.toString()`. | {native billing message} | — | [CHƯA VIỆT HÓA] Xem các câu Billing bên dưới — paywall in nguyên văn. |

### Billing — hiện trên paywall (Android và iOS cùng ý, hai file)

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `billing.storeUnreachable` | `android/.../LifetimeEntitlementPolicy.kt:63` | Store. Paywall. Cùng câu iOS `LifetimeEntitlementPolicy.swift:43`. | Store is unreachable. Lifetime status was not changed. | — | [CHƯA VIỆT HÓA] Không kết nối được cửa hàng. Trạng thái Trọn đời không đổi. |
| `billing.storeUnreachable.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:43` | Store. Paywall. | Store is unreachable. Lifetime status was not changed. | — | [CHƯA VIỆT HÓA] Không kết nối được cửa hàng. Trạng thái Trọn đời không đổi. |
| `billing.notOwned` | `android/.../LifetimeEntitlementPolicy.kt:78` | Store. Paywall khi từng có cache. Cùng câu iOS dòng 52. | Store confirmed the Lifetime purchase is no longer owned. | — | [CHƯA VIỆT HÓA] Cửa hàng xác nhận giao dịch Trọn đời không còn hiệu lực. |
| `billing.notOwned.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:52` | Store. Paywall. | Store confirmed the Lifetime purchase is no longer owned. | — | [CHƯA VIỆT HÓA] Cửa hàng xác nhận giao dịch Trọn đời không còn hiệu lực. |
| `billing.revoked` | `android/.../LifetimeEntitlementPolicy.kt:90` | Store. Cùng câu iOS dòng 61. | Lifetime purchase was revoked or refunded. | — | [CHƯA VIỆT HÓA] Giao dịch Trọn đời đã bị thu hồi hoặc hoàn tiền. |
| `billing.revoked.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:61` | Store. | Lifetime purchase was revoked or refunded. | — | [CHƯA VIỆT HÓA] Giao dịch Trọn đời đã bị thu hồi hoặc hoàn tiền. |
| `billing.pending` | `android/.../LifetimeEntitlementPolicy.kt:99` | Store. Cùng câu iOS dòng 70. | Payment is pending. Lifetime stays locked until the store acknowledges it. | — | [CHƯA VIỆT HÓA] Thanh toán đang chờ. Trọn đời vẫn khóa cho đến khi cửa hàng xác nhận. |
| `billing.pending.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:70` | Store. | Payment is pending. Lifetime stays locked until the store acknowledges it. | — | [CHƯA VIỆT HÓA] Thanh toán đang chờ. Trọn đời vẫn khóa cho đến khi cửa hàng xác nhận. |
| `billing.cancelled` | `android/.../LifetimeEntitlementPolicy.kt:117` | Store. Cùng câu iOS dòng 88. | Purchase cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy mua. |
| `billing.cancelled.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:88` | Store. | Purchase cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy mua. |
| `billing.productMissing` | `android/.../LifetimeEntitlementPolicy.kt:130` | Store. Cùng câu iOS dòng 97. | Lifetime product is not available from the store. | — | [CHƯA VIỆT HÓA] Cửa hàng chưa có gói Trọn đời. |
| `billing.productMissing.ios` | `ios/Runner/Billing/LifetimeEntitlementPolicy.swift:97` | Store. | Lifetime product is not available from the store. | — | [CHƯA VIỆT HÓA] Cửa hàng chưa có gói Trọn đời. |
| `billing.activityDetached` | `android/.../LifetimeEntitlementPolicy.kt:139` | Store. Chỉ Android. | Purchase screen is no longer available. | — | [CHƯA VIỆT HÓA] Màn thanh toán không còn mở. |

### Android — lỗi engine hiện khi UI in errorMessage

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `and.bridge.blankPath` | `android/.../MediaEngineBridge.kt:170` | Preview / debug. | Input file path is blank. | — | [CHƯA VIỆT HÓA] Đường dẫn tệp trống. |
| `and.bridge.missingFile` | `android/.../MediaEngineBridge.kt:188` | Giữ `${request.inputPath}`. | Input file does not exist or is not a file: ${request.inputPath} | — | [CHƯA VIỆT HÓA] Không thấy tệp: ${request.inputPath} |
| `and.bridge.deniedPath` | `android/.../MediaEngineBridge.kt:202` | Giữ đường dẫn. | Permission denied reading input file: ${request.inputPath} | — | [CHƯA VIỆT HÓA] Không có quyền đọc tệp: ${request.inputPath} |
| `and.bridge.denied` | `android/.../MediaEngineBridge.kt:217` | | Permission denied reading input file. | — | [CHƯA VIỆT HÓA] Không có quyền đọc tệp. |
| `and.bridge.empty` | `android/.../MediaEngineBridge.kt:232` | | Input file is empty (0 bytes). | — | [CHƯA VIỆT HÓA] Tệp rỗng (0 byte). |
| `and.bridge.space` | `android/.../MediaEngineBridge.kt:248` | Giữ hai số byte. | Insufficient free space: need > ${preflight.requiredBytes} bytes, available ${preflight.availableBytes} bytes. | — | [CHƯA VIỆT HÓA] Không đủ chỗ trống: cần hơn ${preflight.requiredBytes} byte, hiện có ${preflight.availableBytes} byte. |
| `and.bridge.thermalImage` | `android/.../MediaEngineBridge.kt:312` | | Paused image compression due to severe device thermal state. | — | [CHƯA VIỆT HÓA] Máy quá nóng. Đã tạm dừng nén ảnh. |
| `and.bridge.oomImage` | `android/.../MediaEngineBridge.kt:334` | | Out of memory during image compression. | — | [CHƯA VIỆT HÓA] Hết bộ nhớ khi nén ảnh. |
| `and.bridge.unexpectedImage` | `android/.../MediaEngineBridge.kt:345` | | Unexpected image compression error. | — | [CHƯA VIỆT HÓA] Nén ảnh gặp lỗi bất ngờ. |
| `and.bridge.encoderBusy` | `android/.../MediaEngineBridge.kt:386` | Cùng ý `VideoConcurrencyGate.kt:69`. | Hardware video encoder is busy with another active task. | — | [CHƯA VIỆT HÓA] Bộ mã hóa video đang bận tác vụ khác. |
| `and.bridge.thermalVideo` | `android/.../MediaEngineBridge.kt:407` | Cùng câu `HardwareVideoCompressor.kt:1470` và `VideoConcurrencyGate.kt:84`. | Paused hardware video compression due to severe device thermal state. | — | [CHƯA VIỆT HÓA] Máy quá nóng. Đã tạm dừng nén video. |
| `and.bridge.oomVideo` | `android/.../MediaEngineBridge.kt:465` | | Out of memory during video compression. | — | [CHƯA VIỆT HÓA] Hết bộ nhớ khi nén video. |
| `and.bridge.unexpectedVideo` | `android/.../MediaEngineBridge.kt:476` | | Unexpected video compression error. | — | [CHƯA VIỆT HÓA] Nén video gặp lỗi bất ngờ. |
| `and.scan.encoderBusy` | `android/.../MediaScannerBridge.kt:403` | Preview. Mã thô, không phải câu. | hardwareEncoderBusy | — | [CHƯA VIỆT HÓA] Bộ mã hóa video đang bận. |
| `and.image.target` | `android/.../PerceptualImageCompressor.kt:337` | | targetSizeBytes must be > 0 for targetSize preset. | — | [CHƯA VIỆT HÓA] Dung lượng đích phải lớn hơn 0. |
| `and.image.format` | `android/.../PerceptualImageCompressor.kt:347` | Giữ tên format. Lặp dòng 450. | OutputFormat ${request.outputFormat.name} is not supported for Android images. | — | [CHƯA VIỆT HÓA] Định dạng ${request.outputFormat.name} không dùng được cho ảnh Android. |
| `and.image.motion` | `android/.../PerceptualImageCompressor.kt:369` | | Unable to extract primary still from Motion Photo. | — | [CHƯA VIỆT HÓA] Không tách được ảnh tĩnh từ Motion Photo. |
| `and.image.motionHeader` | `android/.../PerceptualImageCompressor.kt:388` | | Extracted Motion Photo still failed header validation. | — | [CHƯA VIỆT HÓA] Ảnh tĩnh tách ra không hợp lệ. |
| `and.image.header` | `android/.../PerceptualImageCompressor.kt:441` | | Unable to decode input image header. | — | [CHƯA VIỆT HÓA] Không đọc được phần đầu của ảnh. |
| `and.image.integrity` | `android/.../PerceptualImageCompressor.kt:501` | | Compressed image output failed integrity validation. | — | [CHƯA VIỆT HÓA] Ảnh sau nén không qua được bước kiểm tra. |
| `and.image.fit` | `android/.../PerceptualImageCompressor.kt:757` | Giữ `$targetBytes`. | Unable to fit image under targetSizeBytes=$targetBytes within quality/scale floor. | — | [CHƯA VIỆT HÓA] Không nén ảnh xuống dưới $targetBytes byte mà vẫn giữ mức chất lượng tối thiểu. |
| `and.image.noGain` | `android/.../PerceptualImageCompressor.kt:913` | Có thể hiện khi preview báo lỗi thay vì skip im lặng. | Savings below 10% threshold; keeping original untouched. | — | [CHƯA VIỆT HÓA] Giảm chưa tới 10%. Giữ nguyên bản gốc. |
| `and.image.cancelled` | `android/.../PerceptualImageCompressor.kt:931` | | Task cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy. |
| `and.video.target` | `android/.../HardwareVideoCompressor.kt:712` | | targetSizeBytes must be > 0 for TARGET_SIZE video preset. | — | [CHƯA VIỆT HÓA] Dung lượng đích của video phải lớn hơn 0. |
| `and.video.unreadable` | `android/.../HardwareVideoCompressor.kt:724` | | Input file has no readable video track or valid duration/dimensions. | — | [CHƯA VIỆT HÓA] Tệp không có video đọc được, hoặc thiếu thời lượng / kích thước. |
| `and.video.pass2` | `android/.../HardwareVideoCompressor.kt:916` | Giữ `$overshootBytes`, `$targetBytes`. | TargetSize Pass 2 output ($overshootBytes bytes) still exceeded target ($targetBytes bytes). | — | [CHƯA VIỆT HÓA] Lần nén thứ hai ($overshootBytes byte) vẫn lớn hơn mức đích ($targetBytes byte). |
| `and.video.noGain` | `android/.../HardwareVideoCompressor.kt:975` | | Savings below 10% threshold; keeping original video untouched. | — | [CHƯA VIỆT HÓA] Giảm chưa tới 10%. Giữ nguyên video gốc. |
| `and.video.denied` | `android/.../HardwareVideoCompressor.kt:1005` | | Permission denied during video compression. | — | [CHƯA VIỆT HÓA] Không có quyền khi nén video. |
| `and.video.io` | `android/.../HardwareVideoCompressor.kt:1019` | | I/O failure during video compression. | — | [CHƯA VIỆT HÓA] Lỗi đọc/ghi khi nén video. |
| `and.video.oom` | `android/.../HardwareVideoCompressor.kt:1027` | | Out of memory during video compression. | — | [CHƯA VIỆT HÓA] Hết bộ nhớ khi nén video. |
| `and.video.unexpected` | `android/.../HardwareVideoCompressor.kt:1035` | | Unexpected error during video compression. | — | [CHƯA VIỆT HÓA] Nén video gặp lỗi bất ngờ. |
| `and.video.hdr` | `android/.../HardwareVideoCompressor.kt:1120` | | 10-bit HDR transcoding/tone-mapping requires Android 10+ (API 29+) hardware support. | — | [CHƯA VIỆT HÓA] Nén HDR 10-bit cần Android 10 trở lên. |
| `and.video.preset` | `android/.../HardwareVideoCompressor.kt:1264` | Giữ tên preset / format. | Unsupported preset/outputFormat (${request.preset.name} / ${request.outputFormat.name}) for video. | — | [CHƯA VIỆT HÓA] Video không hỗ trợ mức nén / định dạng ${request.preset.name} / ${request.outputFormat.name}. |
| `and.video.noEncoder` | `android/.../HardwareVideoCompressor.kt:1268` | | No compatible hardware video encoder available. | — | [CHƯA VIỆT HÓA] Máy không có bộ mã hóa video phần cứng phù hợp. |
| `and.video.noMime` | `android/.../HardwareVideoCompressor.kt:1322` | Giữ `$mimeType`. | No hardware encoder available for $mimeType. | — | [CHƯA VIỆT HÓA] Không có bộ mã hóa phần cứng cho $mimeType. |
| `and.video.dimensions` | `android/.../HardwareVideoCompressor.kt:1362` | Giữ `$mimeType`. | Hardware $mimeType encoder does not support target video dimensions. | — | [CHƯA VIỆT HÓA] Bộ mã hóa $mimeType không hỗ trợ kích thước video này. |
| `and.video.emptyOut` | `android/.../HardwareVideoCompressor.kt:1393` | | Encoded output file is missing or empty (0 bytes). | — | [CHƯA VIỆT HÓA] Tệp video sau nén bị thiếu hoặc rỗng. |
| `and.video.container` | `android/.../HardwareVideoCompressor.kt:1396` | | Encoded MP4 container failed MediaMetadataRetriever/MediaExtractor validation. | — | [CHƯA VIỆT HÓA] Tệp MP4 sau nén không mở được. |
| `and.video.noTrack` | `android/.../HardwareVideoCompressor.kt:1398` | Giữ kích thước. | Encoded MP4 container is missing a valid video track (${inspection.width}x${inspection.height}). | — | [CHƯA VIỆT HÓA] MP4 sau nén không có video hợp lệ (${inspection.width}x${inspection.height}). |
| `and.video.mute` | `android/.../HardwareVideoCompressor.kt:1401` | | Encoded MP4 retained an audio track despite muteAudio=true. | — | [CHƯA VIỆT HÓA] Đã yêu cầu tắt tiếng nhưng tệp vẫn còn tiếng. |
| `and.video.drift` | `android/.../HardwareVideoCompressor.kt:1405` | Giữ các số mili-giây. | Encoded duration (${inspection.durationMs}ms) drifted by ${driftMs}ms from source (${originalDurationMs}ms), exceeding ±${MAX_DURATION_DRIFT_MS}ms. | — | [CHƯA VIỆT HÓA] Thời lượng sau nén lệch quá mức cho phép. |
| `and.video.cancelled` | `android/.../HardwareVideoCompressor.kt:1452` | | Video compression cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy nén video. |
| `and.video.needContext` | `android/.../HardwareVideoCompressor.kt:335` | Kỹ thuật, có thể lọt ra `errorMessage`. | Media3TransformerBackend requires an Android application Context. | — | [CHƯA VIỆT HÓA] Không bắt đầu được bộ nén video. |
| `and.gallery.missingTemp` | `android/.../AndroidGalleryCommitter.kt:480` | Debug / lỗi lô. | Compressed temp output is missing or empty before gallery commit. | — | [CHƯA VIỆT HÓA] Tệp nén tạm bị thiếu trước khi ghi vào thư viện. |
| `and.gallery.emptyExif` | `android/.../AndroidGalleryCommitter.kt:520` | | Compressed temp became empty after EXIF stamp. | — | [CHƯA VIỆT HÓA] Tệp bị rỗng sau khi gắn siêu dữ liệu. |
| `and.gallery.insert` | `android/.../AndroidGalleryCommitter.kt:645` | Giữ thông báo hệ thống nếu có. | MediaStore insert failed: ${t.message} | — | [CHƯA VIỆT HÓA] Không ghi được vào thư viện. |
| `and.gallery.nullUri` | `android/.../AndroidGalleryCommitter.kt:649` | | MediaStore insert returned null URI. | — | [CHƯA VIỆT HÓA] Thư viện không trả về mục vừa ghi. |
| `and.gallery.atomic` | `android/.../AndroidGalleryCommitter.kt:686` | | Atomic gallery commit failed. | — | [CHƯA VIỆT HÓA] Ghi vào thư viện thất bại. |
| `and.gallery.legacyNull` | `android/.../AndroidGalleryCommitter.kt:719` | | Legacy MediaStore registration returned null URI. | — | [CHƯA VIỆT HÓA] Thư viện không nhận tệp vừa ghi. |
| `and.gallery.legacy` | `android/.../AndroidGalleryCommitter.kt:733` | | Legacy gallery commit failed. | — | [CHƯA VIỆT HÓA] Ghi vào thư viện thất bại. |
| `and.batch.missing` | `android/.../BatchQueueCoordinator.kt:116` | Giữ `$filePath`. | Input file does not exist: $filePath | — | [CHƯA VIỆT HÓA] Không thấy tệp: $filePath |
| `and.batch.denied` | `android/.../BatchQueueCoordinator.kt:122` | | Permission denied reading file: $filePath | — | [CHƯA VIỆT HÓA] Không có quyền đọc: $filePath |
| `and.batch.empty` | `android/.../BatchQueueCoordinator.kt:129` | | Input file is empty (0 bytes). | — | [CHƯA VIỆT HÓA] Tệp rỗng (0 byte). |
| `and.batch.space` | `android/.../BatchQueueCoordinator.kt:136` | Giữ số byte. | Insufficient storage: need > ${preflight.requiredBytes} bytes, available ${preflight.availableBytes} bytes. | — | [CHƯA VIỆT HÓA] Không đủ chỗ trống. |
| `and.batch.uriSize` | `android/.../BatchQueueCoordinator.kt:155` | | Unable to determine non-zero size for content URI: $rawUri | — | [CHƯA VIỆT HÓA] Không đọc được dung lượng của mục này. |
| `and.batch.stageSpace` | `android/.../BatchQueueCoordinator.kt:163` | | Insufficient storage for staged content copy (need > 2.5x of $originalSize bytes). | — | [CHƯA VIỆT HÓA] Không đủ chỗ để chuẩn bị tệp (cần hơn 2,5 lần dung lượng gốc). |
| `and.batch.stageCreate` | `android/.../BatchQueueCoordinator.kt:173` | | Unable to create staging file. | — | [CHƯA VIỆT HÓA] Không tạo được tệp tạm. |
| `and.batch.stream` | `android/.../BatchQueueCoordinator.kt:196` | | Unable to open input stream for $rawUri | — | [CHƯA VIỆT HÓA] Không mở được tệp nguồn. |
| `and.batch.zeroStage` | `android/.../BatchQueueCoordinator.kt:209` | | Staged content URI produced 0 bytes: $rawUri | — | [CHƯA VIỆT HÓA] Bản sao tạm bị rỗng. |
| `and.batch.uriDenied` | `android/.../BatchQueueCoordinator.kt:223` | | Permission denied reading content URI. | — | [CHƯA VIỆT HÓA] Không có quyền đọc mục này. |
| `and.batch.stageFail` | `android/.../BatchQueueCoordinator.kt:229` | | Failed to stage content URI. | — | [CHƯA VIỆT HÓA] Không chuẩn bị được tệp để nén. |
| `and.batch.window` | `android/.../BatchQueueCoordinator.kt:646` | Có thể thành lý do dừng. | Background execution window or constraint ended. | — | [CHƯA VIỆT HÓA] Hết khung chạy nền. Tiến độ đã được lưu. |
| `and.batch.heatFallback` | `android/.../BatchQueueCoordinator.kt:765` | Big text thông báo nhiệt khi không có lý do riêng. | AeroShrink paused due to device heat — progress saved safely. | — | [CHƯA VIỆT HÓA] Máy nóng. AeroShrink đã tạm dừng và giữ nguyên tiến độ. |
| `and.batch.interrupted` | `android/.../BatchQueueCoordinator.kt:794` | | Batch execution interrupted. | — | [CHƯA VIỆT HÓA] Lô nén bị gián đoạn. |
| `and.batch.lowSpace` | `android/.../BatchQueueCoordinator.kt:956` | | Insufficient storage space. | — | [CHƯA VIỆT HÓA] Không đủ dung lượng trống. |
| `and.batch.nullOut` | `android/.../BatchQueueCoordinator.kt:978` | | Compression returned SUCCESS with null outputTempPath. | — | [CHƯA VIỆT HÓA] Nén xong nhưng không có tệp kết quả. |
| `and.batch.commit` | `android/.../BatchQueueCoordinator.kt:1014` | | Gallery commit failed. | — | [CHƯA VIỆT HÓA] Không ghi được vào thư viện. |
| `and.thermal.critical` | `android/.../BatchThermalController.kt:111` | Big text `THERMAL_PAUSED`. | Device entered CRITICAL thermal state — paused immediately. | — | [CHƯA VIỆT HÓA] Máy quá nóng. Đã tạm dừng ngay. |
| `and.thermal.serious` | `android/.../BatchThermalController.kt:121` | Big text `THERMAL_PAUSED`. | Device remained in SERIOUS thermal state after 5s and 15s cooldowns. | — | [CHƯA VIỆT HÓA] Máy vẫn nóng sau hai lần hạ nhiệt. Đã tạm dừng. |
| `and.notify.pauseReason` | `android/.../BatchProcessingService.kt:78` | Lý do lưu khi bấm Tạm dừng trên thông báo. Có thể hiện ở debug. | Paused from notification. | — | [CHƯA VIỆT HÓA] Đã tạm dừng từ thông báo. |
| `and.overnight.stopped` | `android/.../OvernightShrinkWorker.kt:405` | Lý do dừng, không phải thân thông báo sáng. | Overnight WorkManager stopped by OS constraints. | — | [CHƯA VIỆT HÓA] Hệ thống đã dừng lượt nén qua đêm. |

### iOS — lỗi engine hiện khi UI in errorMessage

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ios.bridge.emptyPath` | `ios/Runner/Bridge/MediaEngineBridge.swift:169` | | Input file path is empty. | — | [CHƯA VIỆT HÓA] Đường dẫn tệp trống. |
| `ios.bridge.missing` | `ios/Runner/Bridge/MediaEngineBridge.swift:184` | Giữ đường dẫn. | Input media file does not exist: \(trimmedPath) | — | [CHƯA VIỆT HÓA] Không thấy tệp: \(trimmedPath) |
| `ios.bridge.denied` | `ios/Runner/Bridge/MediaEngineBridge.swift:201` | | Permission denied reading input media file. | — | [CHƯA VIỆT HÓA] Không có quyền đọc tệp. |
| `ios.bridge.empty` | `ios/Runner/Bridge/MediaEngineBridge.swift:230` | | Input media file is empty (0 bytes). | — | [CHƯA VIỆT HÓA] Tệp rỗng (0 byte). |
| `ios.bridge.space` | `ios/Runner/Bridge/MediaEngineBridge.swift:244` | Giữ số byte. | Insufficient storage: need > \(preflight.requiredBytes) bytes, available \(preflight.availableBytes) bytes. | — | [CHƯA VIỆT HÓA] Không đủ chỗ trống. |
| `ios.bridge.busy` | `ios/Runner/Bridge/MediaEngineBridge.swift:260` | | Hardware video encoder is currently busy with another task. | — | [CHƯA VIỆT HÓA] Bộ mã hóa video đang bận tác vụ khác. |
| `ios.bridge.thermal` | `ios/Runner/Bridge/MediaEngineBridge.swift:298` | Giữ mức nhiệt. | Device thermal state (\(currentThermal)) is too high for hardware video encoding. | — | [CHƯA VIỆT HÓA] Máy quá nóng để nén video. |
| `ios.scan.busy` | `ios/Runner/Bridge/MediaScannerBridge.swift:355` | Preview. Mã thô. | hardwareEncoderBusy | — | [CHƯA VIỆT HÓA] Bộ mã hóa video đang bận. |
| `ios.scan.timeout` | `ios/Runner/Bridge/MediaScannerBridge.swift:452` | Preview Before/After. | Video preview compress timed out. | — | [CHƯA VIỆT HÓA] Xem trước video quá lâu và đã dừng. |
| `ios.image.target` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:107` | | targetSizeBytes must be > 0 for targetSize preset. | — | [CHƯA VIỆT HÓA] Dung lượng đích phải lớn hơn 0. |
| `ios.image.format` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:117` | Giữ tên format. | EngineOutputFormat \(request.outputFormat) is not supported for iOS images. | — | [CHƯA VIỆT HÓA] Định dạng này không dùng được cho ảnh iOS. |
| `ios.image.scratchStill` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:141` | | Failed to allocate scratch file for still extraction. | — | [CHƯA VIỆT HÓA] Không tạo được tệp tạm để tách ảnh. |
| `ios.image.still` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:156` | | Unable to extract primary still from media container. | — | [CHƯA VIỆT HÓA] Không tách được ảnh tĩnh. |
| `ios.image.stillHeader` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:166` | | Extracted still failed image header validation. | — | [CHƯA VIỆT HÓA] Ảnh tĩnh tách ra không hợp lệ. |
| `ios.image.header` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:225` | | Unable to decode input image header. | — | [CHƯA VIỆT HÓA] Không đọc được phần đầu của ảnh. |
| `ios.image.scratch` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:266` | | Unable to create scratch output file. | — | [CHƯA VIỆT HÓA] Không tạo được tệp tạm. |
| `ios.image.integrity` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:295` | | Compressed iOS image output failed integrity validation. | — | [CHƯA VIỆT HÓA] Ảnh sau nén không qua được bước kiểm tra. |
| `ios.image.fit` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:554` | Giữ số byte. | Unable to fit image under targetSizeBytes=\(targetBytes) within quality/scale floor. | — | [CHƯA VIỆT HÓA] Không nén ảnh xuống mức đích mà vẫn giữ chất lượng tối thiểu. |
| `ios.image.noGain` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:814` | | Savings below 10% threshold; keeping original untouched. | — | [CHƯA VIỆT HÓA] Giảm chưa tới 10%. Giữ nguyên bản gốc. |
| `ios.image.cancelled` | `ios/Runner/Engine/Image/PerceptualImageCompressor.swift:832` | | Task cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy. |
| `ios.video.preset` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:201` | | Preset \(request.preset) or EngineMediaType \(request.mediaType) is unsupported by HardwareVideoCompressor. | — | [CHƯA VIỆT HÓA] Mức nén hoặc loại tệp này không được hỗ trợ. |
| `ios.video.format` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:211` | | Image EngineOutputFormat \(request.outputFormat) is unsupported for EngineMediaType.video. | — | [CHƯA VIỆT HÓA] Định dạng ảnh không dùng cho video. |
| `ios.video.target` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:223` | | targetSizeBytes must be > 0 for EngineCompressionPreset.targetSize. | — | [CHƯA VIỆT HÓA] Dung lượng đích của video phải lớn hơn 0. |
| `ios.video.cancelInspect` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:190` | | Task cancelled before video inspection. | — | [CHƯA VIỆT HÓA] Đã hủy trước khi kiểm tra video. |
| `ios.video.cancelDuring` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:245` | | Task cancelled during asset inspection. | — | [CHƯA VIỆT HÓA] Đã hủy khi đang kiểm tra video. |
| `ios.video.scratch` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:318` | Có thể ghép câu OS. | Failed to allocate scratch video output file. | — | [CHƯA VIỆT HÓA] Không tạo được tệp video tạm. |
| `ios.video.cancelPass1` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:404` | | Task cancelled after Pass-1 video encoding. | — | [CHƯA VIỆT HÓA] Đã hủy sau lần nén đầu. |
| `ios.video.validation` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:419` | | Compressed video output failed validation. | — | [CHƯA VIỆT HÓA] Video sau nén không qua được bước kiểm tra. |
| `ios.video.cancelPass2` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:443` | | Task cancelled prior to targetSize Pass-2 retry. | — | [CHƯA VIỆT HÓA] Đã hủy trước lần nén thứ hai. |
| `ios.video.scratch2` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:495` | | Failed to allocate scratch file for targetSize Pass 2. | — | [CHƯA VIỆT HÓA] Không tạo được tệp cho lần nén thứ hai. |
| `ios.video.pass2validation` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:553` | | Pass-2 video output failed validation. | — | [CHƯA VIỆT HÓA] Lần nén thứ hai không qua được bước kiểm tra. |
| `ios.video.fit` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:571` | Giữ số byte. | Unable to fit video under targetSizeBytes=\(targetBytes) after Pass-2 adjustment (got \(pass2SizeBytes) B). | — | [CHƯA VIỆT HÓA] Không nén video xuống mức đích sau lần thứ hai. |
| `ios.video.noGain` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:611` | | Savings below 10% threshold; keeping original video untouched. | — | [CHƯA VIỆT HÓA] Giảm chưa tới 10%. Giữ nguyên video gốc. |
| `ios.video.cancelReturn` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:621` | | Task cancelled prior to returning compressed video. | — | [CHƯA VIỆT HÓA] Đã hủy trước khi trả video đã nén. |
| `ios.video.cancelReader` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:654` | | Task cancelled before initializing AVAssetReader/AVAssetWriter. | — | [CHƯA VIỆT HÓA] Đã hủy trước khi bắt đầu nén. |
| `ios.video.placeholder` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:663` | | Unable to clear 0-byte placeholder before AVAssetWriter. | — | [CHƯA VIỆT HÓA] Không chuẩn bị được tệp video đầu ra. |
| `ios.video.readerStart` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:724` | | AVAssetReader failed to start reading input video. | — | [CHƯA VIỆT HÓA] Không đọc được video nguồn. |
| `ios.video.writerStart` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:731` | | AVAssetWriter failed to start writing MP4 output. | — | [CHƯA VIỆT HÓA] Không ghi được video đầu ra. |
| `ios.video.zeroFrames` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:755` | | Input video track produced zero decodable frames. | — | [CHƯA VIỆT HÓA] Video nguồn không có khung hình giải mã được. |
| `ios.video.audioStart` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:771` | | AVAssetReader failed decoding initial audio sample. | — | [CHƯA VIỆT HÓA] Không giải mã được tiếng của video. |
| `ios.video.encoderReject` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:889` | Giữ codec và kích thước. | Hardware \(plan.codec) encoder rejected output settings for \(plan.dstEncodedWidth)x\(plan.dstEncodedHeight). | — | [CHƯA VIỆT HÓA] Bộ mã hóa không nhận kích thước video này. |
| `ios.video.hdr` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:906` | Giữ kích thước. | Unable to configure HDR-to-SDR hardware video pipeline. | — | [CHƯA VIỆT HÓA] Không chuyển được video HDR sang SDR trên máy này. |
| `ios.video.unreadable` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1271` | | Input file is not a readable/playable video container or has no video track. | — | [CHƯA VIỆT HÓA] Tệp không phải video đọc được. |
| `ios.video.badDuration` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1278` | | Input video has non-numeric duration. | — | [CHƯA VIỆT HÓA] Thời lượng video không hợp lệ. |
| `ios.video.zeroDuration` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1285` | | Input video duration must be > 0s. | — | [CHƯA VIỆT HÓA] Thời lượng video phải lớn hơn 0 giây. |
| `ios.video.zeroSize` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1315` | | Input video track dimensions are zero. | — | [CHƯA VIỆT HÓA] Kích thước video nguồn không hợp lệ. |
| `ios.video.outEmpty` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1493` | | Compressed video file is missing or 0 bytes. | — | [CHƯA VIỆT HÓA] Tệp video sau nén bị thiếu hoặc rỗng. |
| `ios.video.outUnplayable` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1517` | | Output MP4 container is not playable or lacks a video track. | — | [CHƯA VIỆT HÓA] Video sau nén không phát được. |
| `ios.video.outDimensions` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1527` | | Output video track has invalid dimensions. | — | [CHƯA VIỆT HÓA] Kích thước video sau nén không hợp lệ. |
| `ios.video.outMute` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1531` | Giữ số track. | muteAudio=true requested, but output container still contains audio track(s). | — | [CHƯA VIỆT HÓA] Đã yêu cầu tắt tiếng nhưng tệp vẫn còn tiếng. |
| `ios.video.outDurationNaN` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1535` | | Output video duration is non-numeric. | — | [CHƯA VIỆT HÓA] Thời lượng video sau nén không hợp lệ. |
| `ios.video.outDurationBad` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1539` | | Output video duration is invalid. | — | [CHƯA VIỆT HÓA] Thời lượng video sau nén không hợp lệ. |
| `ios.video.drift` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1545` | | Output video duration drifted > 0.5s from source. | — | [CHƯA VIỆT HÓA] Thời lượng sau nén lệch quá 0,5 giây so với bản gốc. |
| `ios.video.openOut` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1551` | | Failed opening output MP4 for validation. | — | [CHƯA VIỆT HÓA] Không mở được video sau nén để kiểm tra. |
| `ios.video.thermal` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1691` | Giữ mức nhiệt. | Hardware video compression paused due to thermal level \(level). | — | [CHƯA VIỆT HÓA] Máy quá nóng. Đã tạm dừng nén video. |
| `ios.video.appendVideo` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:2090` | | AVAssetWriterInput failed appending video sample buffer. | — | [CHƯA VIỆT HÓA] Ghi khung hình video thất bại. |
| `ios.video.appendAudio` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:2227` | | AVAssetWriterInput failed appending AAC audio sample buffer. | — | [CHƯA VIỆT HÓA] Ghi tiếng video thất bại. |
| `ios.video.readerMid` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1910` | | AVAssetReader failed mid-stream. | — | [CHƯA VIỆT HÓA] Đọc video bị lỗi giữa chừng. |
| `ios.video.writerMid` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1919` | | AVAssetWriter failed mid-stream. | — | [CHƯA VIỆT HÓA] Ghi video bị lỗi giữa chừng. |
| `ios.video.finalize` | `ios/Runner/Engine/Video/HardwareVideoCompressor.swift:1943` | | AVAssetWriter failed finalizing MP4 trailer. | — | [CHƯA VIỆT HÓA] Không hoàn tất được tệp video. |
| `ios.gallery.cancel` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:69` | Debug / lỗi lô. | Cancelled prior to staging input. | — | [CHƯA VIỆT HÓA] Đã hủy trước khi chuẩn bị tệp. |
| `ios.gallery.missing` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:77` | | Local media file does not exist. | — | [CHƯA VIỆT HÓA] Không thấy tệp trên máy. |
| `ios.gallery.denied` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:80` | | Permission denied reading input file. | — | [CHƯA VIỆT HÓA] Không có quyền đọc tệp. |
| `ios.gallery.empty` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:84` | | Input file is empty (0 bytes). | — | [CHƯA VIỆT HÓA] Tệp rỗng (0 byte). |
| `ios.gallery.space` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:90` | Giữ số byte. | Insufficient storage. | — | [CHƯA VIỆT HÓA] Không đủ chỗ trống. |
| `ios.gallery.readAuth` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:106` | | Photo Library read permission is not authorized. | — | [CHƯA VIỆT HÓA] Chưa được phép đọc thư viện ảnh. |
| `ios.gallery.noAsset` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:124` | | PHAsset or primary media resource not found. | — | [CHƯA VIỆT HÓA] Không thấy mục này trong thư viện ảnh. |
| `ios.gallery.stageSpace` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:132` | | Insufficient storage for PhotoKit staging (2.5x). | — | [CHƯA VIỆT HÓA] Không đủ chỗ để chuẩn bị tệp từ thư viện. |
| `ios.gallery.stageCreate` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:142` | | Unable to create PhotoKit staging file. | — | [CHƯA VIỆT HÓA] Không tạo được bản sao tạm từ thư viện. |
| `ios.gallery.stageEmpty` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:203` | | Staged PhotoKit resource is empty. | — | [CHƯA VIỆT HÓA] Bản sao từ thư viện bị rỗng. |
| `ios.gallery.stageCancel` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:218` | | Staging cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy bước chuẩn bị. |
| `ios.gallery.tempMissing` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:237` | | Compressed temp file missing or empty prior to gallery commit. | — | [CHƯA VIỆT HÓA] Tệp nén tạm bị thiếu trước khi ghi vào thư viện. |
| `ios.gallery.writeAuth` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:241` | | Photo Library write permission is not authorized. | — | [CHƯA VIỆT HÓA] Chưa được phép ghi vào thư viện ảnh. |
| `ios.gallery.performFalse` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:309` | | PHPhotoLibrary performChanges returned false. | — | [CHƯA VIỆT HÓA] Thư viện ảnh từ chối ghi. |
| `ios.gallery.noId` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:327` | | PHAssetCreationRequest did not yield a localIdentifier. | — | [CHƯA VIỆT HÓA] Thư viện không trả về mục vừa ghi. |
| `ios.gallery.unverified` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:333` | | Created PHAsset could not be verified after commit. | — | [CHƯA VIỆT HÓA] Không kiểm tra được mục vừa ghi vào thư viện. |
| `ios.gallery.mapRead` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:368` | | Failed to read Safety Net mappings. | — | [CHƯA VIỆT HÓA] Không đọc được danh sách Safety Net. |
| `ios.gallery.nothing` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:381` | | No untrashed original files remain for this batch. | — | [CHƯA VIỆT HÓA] Không còn bản gốc nào để chuyển vào Xóa gần đây. |
| `ios.gallery.trashAuth` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:394` | | Photo Library permission required to move originals to Recently Deleted. | — | [CHƯA VIỆT HÓA] Cần quyền thư viện để chuyển bản gốc vào Xóa gần đây. |
| `ios.gallery.noEligible` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:433` | | No verified Photo Library originals eligible for OS Trash. | — | [CHƯA VIỆT HÓA] Không có bản gốc hợp lệ để chuyển vào Xóa gần đây. |
| `ios.gallery.deleteFalse` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:448` | | Photo Library delete request did not succeed. | — | [CHƯA VIỆT HÓA] Thư viện không chuyển được bản gốc vào Xóa gần đây. |
| `ios.gallery.trashed` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:475` | Giữ số tệp. Có thể hiện như kết quả, không chỉ lỗi. | Moved \(verifiedAssets.count) originals to iOS Recently Deleted (30-day Safety Net). | — | [CHƯA VIỆT HÓA] Đã chuyển \(verifiedAssets.count) bản gốc vào Xóa gần đây (giữ 30 ngày). |
| `ios.gallery.userCancel` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:495` | | User cancelled moving originals to Recently Deleted. | — | [CHƯA VIỆT HÓA] Bạn đã hủy chuyển bản gốc vào Xóa gần đây. |
| `ios.gallery.icloud` | `ios/Runner/Engine/Queue/IOSGalleryCommitter.swift:624` | | iCloud asset is not downloaded locally (isNetworkAccessAllowed=false). | — | [CHƯA VIỆT HÓA] Mục này vẫn nằm trên iCloud và chưa tải về máy. |
| `ios.batch.nullOut` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:857` | | Compression succeeded without an outputTempPath. | — | [CHƯA VIỆT HÓA] Nén xong nhưng không có tệp kết quả. |
| `ios.batch.vanished` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:907` | | Compressed output vanished before commit. | — | [CHƯA VIỆT HÓA] Tệp nén biến mất trước khi ghi vào thư viện. |
| `ios.batch.sqlite` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:937` | | SQLite commit failed. | — | [CHƯA VIỆT HÓA] Không lưu được trạng thái lô nén. |
| `ios.batch.windowEnd` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:495` | | Background execution window ended; remaining items saved for next run. | — | [CHƯA VIỆT HÓA] Hết khung chạy nền. Phần còn lại được giữ cho lần sau. |
| `ios.batch.interrupted` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:539` | | Execution interrupted. | — | [CHƯA VIỆT HÓA] Lượt nén bị gián đoạn. |
| `ios.batch.heat` | `ios/Runner/Engine/Queue/BatchQueueCoordinator.swift:349` | | Device thermal guard paused batch. | — | [CHƯA VIỆT HÓA] Máy nóng. Đã tạm dừng lô nén. |
| `ios.thermal.critical` | `ios/Runner/Engine/Queue/BatchThermalController.swift:102` | | Device reached critical thermal state; batch paused immediately. | — | [CHƯA VIỆT HÓA] Máy quá nóng. Đã tạm dừng ngay. |
| `ios.thermal.critical5` | `ios/Runner/Engine/Queue/BatchThermalController.swift:134` | | Device escalated to critical thermal state during 5s cooldown. | — | [CHƯA VIỆT HÓA] Máy nóng hơn trong lúc hạ nhiệt. Đã tạm dừng. |
| `ios.thermal.serious` | `ios/Runner/Engine/Queue/BatchThermalController.swift:165` | | Device remained at serious thermal state after 5s + 15s cooldowns. | — | [CHƯA VIỆT HÓA] Máy vẫn nóng sau hai lần hạ nhiệt. Đã tạm dừng. |
| `ios.thermal.critical15` | `ios/Runner/Engine/Queue/BatchThermalController.swift:172` | | Device escalated to critical thermal state during 15s cooldown. | — | [CHƯA VIỆT HÓA] Máy nóng hơn trong lúc hạ nhiệt. Đã tạm dừng. |
| `ios.overnight.expired` | `ios/Runner/Engine/Queue/OvernightBackgroundTaskManager.swift:144` | Lý do dừng, không phải thân thông báo. | iOS BGProcessingTask execution window expired. | — | [CHƯA VIỆT HÓA] Hết thời gian iOS cho phép chạy nền. |

---

## Android Share Sheet & Notification

`ShareCompressActivity` không có `android:label` riêng. Toast lỗi dùng `Toast.LENGTH_LONG`. Nút preset nằm trong `share_bottom_sheet.xml`, chữ lấy từ `strings_share.xml`. Không có `values-vi`.

### Nhãn hệ thống và preset

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `android:label` | `android/app/src/main/AndroidManifest.xml:20` | Store. Tên launcher và tên trong bảng chia sẻ. | AeroShrink | — | AeroShrink |
| `share_sheet_title` | `android/app/src/main/res/values/strings_share.xml:3` | Share. Tiêu đề sheet 18sp. Gắn layout dòng 13. | AeroShrink Share | — | [CHƯA VIỆT HÓA] Chia sẻ với AeroShrink |
| `share_preset_header` | `android/app/src/main/res/values/strings_share.xml:4` | Share. 14sp. Layout dòng 21. | Choose a preset | — | [CHƯA VIỆT HÓA] Chọn mức nén |
| `share_preset_zalo_hd` | `android/app/src/main/res/values/strings_share.xml:5` | Share. Nút. Layout dòng 27. Một dòng. | Zalo HD Sharp (default) | — | [CHƯA VIỆT HÓA] Zalo HD nét (mặc định) |
| `share_preset_whatsapp` | `android/app/src/main/res/values/strings_share.xml:6` | Share. Giữ `≤16 MB`. | WhatsApp (≤16 MB) | — | WhatsApp (≤16 MB) |
| `share_preset_messenger_gmail` | `android/app/src/main/res/values/strings_share.xml:7` | Share. Giữ `≤25 MB`. | Messenger / Gmail (≤25 MB) | — | Messenger / Gmail (≤25 MB) |
| `share_preset_gov_100` | `android/app/src/main/res/values/strings_share.xml:8` | Share. Hồ sơ. Giữ `≤100 KB`. | Gov form (≤100 KB) | — | [CHƯA VIỆT HÓA] Hồ sơ (≤100 KB) |
| `share_preset_gov_200` | `android/app/src/main/res/values/strings_share.xml:9` | Share. Hồ sơ. Giữ `≤200 KB`. | Gov form (≤200 KB) | — | [CHƯA VIỆT HÓA] Hồ sơ (≤200 KB) |
| `share_preset_custom` | `android/app/src/main/res/values/strings_share.xml:10` | Share. Nút. | Custom target size | — | [CHƯA VIỆT HÓA] Dung lượng tùy chọn |
| `share_custom_target_hint` | `android/app/src/main/res/values/strings_share.xml:11` | Share. Hint ô số. | Target size | — | [CHƯA VIỆT HÓA] Dung lượng đích |
| `share_custom_target_unit` | `android/app/src/main/res/values/strings_share.xml:12` | Share. Cạnh ô nhập. 2 ký tự. | KB | — | KB |
| `share_error_custom_target` | `android/app/src/main/res/values/strings_share.xml:13` | Sheet. `ShareBottomSheetController.kt:73`. | Enter a custom target size greater than 0 KB. | — | [CHƯA VIỆT HÓA] Nhập dung lượng đích lớn hơn 0 KB. |
| `share_strip_gps_label` | `android/app/src/main/res/values/strings_share.xml:14` | Share. Checkbox, mặc định bật. | Strip GPS and camera info | — | [CHƯA VIỆT HÓA] Xóa GPS và thông tin máy ảnh |
| `share_action_share` | `android/app/src/main/res/values/strings_share.xml:15` | Share. Nút phải. | Share | — | [CHƯA VIỆT HÓA] Chia sẻ |
| `share_action_cancel` | `android/app/src/main/res/values/strings_share.xml:16` | Share. Nút trái. | Cancel | — | [CHƯA VIỆT HÓA] Hủy |
| `share_progress_format` | `android/app/src/main/res/values/strings_share.xml:17` | Share. Giữ `%1$d%%`. | Compressing… %1$d%% | — | [CHƯA VIỆT HÓA] Đang nén… %1$d%% |
| `share_chooser_title` | `android/app/src/main/res/values/strings_share.xml:18` | Share. Tiêu đề hộp chọn app. `ShareCompressActivity.kt:159`. | Share compressed media | — | [CHƯA VIỆT HÓA] Chia sẻ bản đã nén |
| `share_error_no_content` | `android/app/src/main/res/values/strings_share.xml:19` | Toast dài rồi đóng. Activity dòng 46 và 82. | No media to share. | — | [CHƯA VIỆT HÓA] Không có ảnh hoặc video để chia sẻ. |
| `share_error_no_output` | `android/app/src/main/res/values/strings_share.xml:20` | Sheet khi không có đầu ra. Activity dòng 131. | No shareable output was produced. | — | [CHƯA VIỆT HÓA] Không tạo được bản để chia sẻ. |
| `share_error_generic` | `android/app/src/main/res/values/strings_share.xml:21` | Sheet khi exception không có message. Activity dòng 117. | Share compression failed. | — | [CHƯA VIỆT HÓA] Nén để chia sẻ thất bại. |

### Câu Kotlin hiện trực tiếp trên Toast hoặc sheet

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `share.stage.none` | `android/.../ShareUriStager.kt:38` | Toast. | No shareable content was provided. | — | [CHƯA VIỆT HÓA] Không có nội dung để chia sẻ. |
| `share.stage.spaceBefore` | `android/.../ShareUriStager.kt:53` | Toast. | Insufficient storage to stage shared media. | — | [CHƯA VIỆT HÓA] Không đủ chỗ để nhận tệp chia sẻ. |
| `share.stage.dir` | `android/.../ShareUriStager.kt:58` | Toast. | Unable to create share staging directory. | — | [CHƯA VIỆT HÓA] Không tạo được thư mục tạm. |
| `share.stage.copy` | `android/.../ShareUriStager.kt:69` | Toast. Giữ tên tệp. | Failed to copy shared file: ${meta.displayName} | — | [CHƯA VIỆT HÓA] Không sao chép được ${meta.displayName} |
| `share.stage.spaceAfter` | `android/.../ShareUriStager.kt:86` | Toast. | Insufficient storage after staging shared media. | — | [CHƯA VIỆT HÓA] Hết chỗ sau khi nhận tệp chia sẻ. |
| `share.stage.denied` | `android/.../ShareUriStager.kt:91` | Toast. | Permission denied reading shared content. | — | [CHƯA VIỆT HÓA] Không có quyền đọc nội dung được chia sẻ. |
| `share.stage.io` | `android/.../ShareUriStager.kt:94` | Toast. | I/O error while staging shared content. | — | [CHƯA VIỆT HÓA] Lỗi đọc/ghi khi nhận tệp chia sẻ. |
| `share.stage.invalid` | `android/.../ShareUriStager.kt:97` | Toast. | Invalid shared content. | — | [CHƯA VIỆT HÓA] Nội dung chia sẻ không hợp lệ. |
| `share.stage.mime` | `android/.../ShareUriStager.kt:144` | Toast. Giữ `$mime`. | Unsupported MIME type for share: $mime | — | [CHƯA VIỆT HÓA] Không hỗ trợ loại tệp này. |
| `share.limit.mix` | `android/.../ShareUriStager.kt:189` | Toast. Tối đa 10 ảnh hoặc 1 video, không trộn. | Cannot mix images and video in one share session. | — | [CHƯA VIỆT HÓA] Không thể vừa ảnh vừa video trong một lần chia sẻ. |
| `share.limit.videos` | `android/.../ShareUriStager.kt:192` | Toast. | Share one video at a time (no mixed batches). | — | [CHƯA VIỆT HÓA] Mỗi lần chỉ chia sẻ một video. |
| `share.limit.images` | `android/.../ShareUriStager.kt:195` | Toast. Giữ số. `$MAX_SHARE_IMAGES` = 10. | Too many images (max $MAX_SHARE_IMAGES per share). | — | [CHƯA VIỆT HÓA] Quá nhiều ảnh (tối đa $MAX_SHARE_IMAGES ảnh mỗi lần). |
| `share.pipe.empty` | `android/.../SharePipeline.kt:46` | Sheet. | Nothing to compress. | — | [CHƯA VIỆT HÓA] Không có gì để nén. |
| `share.pipe.dir` | `android/.../SharePipeline.kt:50` | Sheet. | Unable to create share output directory. | — | [CHƯA VIỆT HÓA] Không tạo được thư mục kết quả. |
| `share.pipe.item` | `android/.../SharePipeline.kt:99` | Sheet. Giữ tên tệp. Khi xóa GPS thất bại, người dùng thấy câu này chứ không thấy chữ GPS. | Compression failed for ${item.displayName}. | — | [CHƯA VIỆT HÓA] Nén thất bại: ${item.displayName}. |
| `share.pipe.generic` | `android/.../SharePipeline.kt:116` | Sheet. | Share compression failed. | — | [CHƯA VIỆT HÓA] Nén để chia sẻ thất bại. |

### Thông báo nền, qua đêm, nhiệt

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `notify.channel.progress` | `android/.../BatchProcessingService.kt:204` | Cài đặt hệ thống. ~40 ký tự. | Batch Compression Progress | — | [CHƯA VIỆT HÓA] Tiến độ nén |
| `notify.channel.progress.desc` | `android/.../BatchProcessingService.kt:207` | Mô tả kênh. | Shows live progress while AeroShrink compresses media in the background. | — | [CHƯA VIỆT HÓA] Hiện tiến độ khi AeroShrink nén ở nền. |
| `notify.channel.summary` | `android/.../BatchProcessingService.kt:216` | Cài đặt hệ thống. | Compression & Overnight Summaries | — | [CHƯA VIỆT HÓA] Tóm tắt nén và nén qua đêm |
| `notify.channel.summary.desc` | `android/.../BatchProcessingService.kt:219` | Mô tả kênh. | Notifies when Overnight Smart Shrink completes or pauses for thermal protection. | — | [CHƯA VIỆT HÓA] Báo khi nén qua đêm xong hoặc tạm dừng vì máy nóng. |
| `notify.title.running` | `android/.../BatchProcessingService.kt:280` | Thanh thông báo. ~40 ký tự. | AeroShrink Compressing | — | [CHƯA VIỆT HÓA] AeroShrink đang nén |
| `notify.title.paused` | `android/.../BatchProcessingService.kt:280` | Cùng dòng, nhánh tạm dừng gồm cả `THERMAL_PAUSED`. | AeroShrink Paused | — | [CHƯA VIỆT HÓA] AeroShrink đã tạm dừng |
| `notify.body.running` | `android/.../BatchProcessingService.kt:239` | Giữ số và `$savedLabel`. | $doneCount / $totalCount • Freed $savedLabel | — | [CHƯA VIỆT HÓA] $doneCount / $totalCount • Giải phóng $savedLabel |
| `notify.body.paused` | `android/.../BatchProcessingService.kt:237` | | Paused • $doneCount / $totalCount • Freed $savedLabel | — | [CHƯA VIỆT HÓA] Tạm dừng • $doneCount / $totalCount • Giải phóng $savedLabel |
| `notify.body.preparing` | `android/.../BatchProcessingService.kt:242` | Khi chưa có tổng số. | Preparing smart compression... | — | [CHƯA VIỆT HÓA] Đang chuẩn bị nén… |
| `notify.action.resume` | `android/.../BatchProcessingService.kt:246` | Nút thông báo. ~10 ký tự. | Resume | — | [CHƯA VIỆT HÓA] Tiếp tục |
| `notify.action.pause` | `android/.../BatchProcessingService.kt:246` | Nút. | Pause | — | [CHƯA VIỆT HÓA] Tạm dừng |
| `notify.action.stop` | `android/.../BatchProcessingService.kt:292` | Nút. | Stop | — | [CHƯA VIỆT HÓA] Dừng |
| `notify.thermal.title` | `android/.../BatchProcessingService.kt:305` | Thông báo `THERMAL_PAUSED`. | AeroShrink Thermal Protection | — | [CHƯA VIỆT HÓA] AeroShrink tạm dừng vì máy nóng |
| `notify.thermal.body` | `android/.../BatchProcessingService.kt:306` | Dòng ngắn. Big text là lý do ở mục Lỗi. | AeroShrink paused due to device heat — progress saved safely. | — | [CHƯA VIỆT HÓA] Máy nóng. AeroShrink đã tạm dừng và giữ nguyên tiến độ. |
| `notify.morning.title` | `android/.../BatchProcessingService.kt:332` | Thông báo sáng. | Overnight Smart Shrink Complete | — | [CHƯA VIỆT HÓA] Đã nén xong qua đêm |
| `notify.morning.body` | `android/.../OvernightWindowEvaluator.kt:95` | Giữ `%.1f` và số tệp. `1 file` khi đúng 1. | Overnight Shrink freed {gb} GB across {n} file(s) — quality preserved. | — | [CHƯA VIỆT HÓA] Nén qua đêm đã giải phóng {gb} GB trên {n} tệp — giữ nguyên chất lượng. |
| `notify.size.units` | `android/.../BatchProcessingService.kt:409` | Hậu tố trong thông báo. Locale US. | {n} GB / {n} MB / {n} KB / {n} B | — | {n} GB / {n} MB / {n} KB / {n} B |

---

## iOS Share Extension & Bedside Mode & Permissions

Không có `InfoPlist.strings`. Hộp thoại quyền và tên app dùng đúng chuỗi plist cho mọi ngôn ngữ máy.

### Quyền và tên hiển thị

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `CFBundleDisplayName` | `ios/Runner/Info.plist:8` | Store. Tên dưới icon. ~12 ký tự trước khi bị cắt. | AeroShrink | — | AeroShrink |
| `CFBundleName` | `ios/Runner/Info.plist:16` | Tên bundle. | AeroShrink | — | AeroShrink |
| `NSPhotoLibraryUsageDescription` | `ios/Runner/Info.plist:32` | Hộp thoại hệ thống. Nên dưới ~180 ký tự. | AeroShrink accesses selected photos and videos to perform on-device hardware media compression. | — | [CHƯA VIỆT HÓA] AeroShrink chỉ đọc ảnh và video bạn chọn để nén bằng phần cứng ngay trên máy. |
| `NSPhotoLibraryAddUsageDescription` | `ios/Runner/Info.plist:34` | Hộp thoại khi ghi thư viện. | AeroShrink saves compressed photos and videos back to their original albums while preserving capture dates and metadata. | — | [CHƯA VIỆT HÓA] AeroShrink lưu ảnh và video đã nén vào đúng album gốc, giữ ngày chụp và siêu dữ liệu. |
| `Share.CFBundleDisplayName` | `ios/ShareExtension/Info.plist:8` | Tên hàng trong share sheet iOS. | AeroShrink | — | AeroShrink |

### Share Extension

Segment chỉ khoảng 8–10 ký tự (`apportionsSegmentWidthsByContent`). Không viết câu dài vào segment.

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ios.share.title` | `ios/ShareExtension/ShareViewController.swift:25` | Share. Title 2. | AeroShrink | — | AeroShrink |
| `ios.share.segment.zalo` | `ios/ShareExtension/ShareViewController.swift:9` | Segment ≤ ~10 ký tự. | Zalo HD | — | Zalo HD |
| `ios.share.segment.wa` | `ios/ShareExtension/ShareViewController.swift:9` | Segment. | WA 16MB | — | WA 16MB |
| `ios.share.segment.mail` | `ios/ShareExtension/ShareViewController.swift:9` | Segment. Messenger/Gmail rút thành Mail. | Mail 25MB | — | Mail 25MB |
| `ios.share.segment.100` | `ios/ShareExtension/ShareViewController.swift:9` | Segment hồ sơ. Không đủ chỗ cho chữ Hồ sơ. | 100KB | — | 100KB |
| `ios.share.segment.200` | `ios/ShareExtension/ShareViewController.swift:9` | Segment hồ sơ. | 200KB | — | 200KB |
| `ios.share.strip` | `ios/ShareExtension/ShareViewController.swift:29` | Hàng cạnh switch, mặc định bật. | Strip GPS & camera info | — | [CHƯA VIỆT HÓA] Xóa GPS và thông tin máy ảnh |
| `ios.share.preparing` | `ios/ShareExtension/ShareViewController.swift:36` | Status, footnote, nhiều dòng. | Preparing… | — | [CHƯA VIỆT HÓA] Đang chuẩn bị… |
| `ios.share.button` | `ios/ShareExtension/ShareViewController.swift:40` | Nút. | Compress & Share | — | [CHƯA VIỆT HÓA] Nén và chia sẻ |
| `ios.share.noItems` | `ios/ShareExtension/ShareViewController.swift:74` | Status lỗi. | No share items. | — | [CHƯA VIỆT HÓA] Không có mục để chia sẻ. |
| `ios.share.videoLoad` | `ios/ShareExtension/ShareViewController.swift:94` | Khi OS không trả câu. | Video load failed | — | [CHƯA VIỆT HÓA] Không tải được video. |
| `ios.share.imageLoad` | `ios/ShareExtension/ShareViewController.swift:108` | | Image load failed | — | [CHƯA VIỆT HÓA] Không tải được ảnh. |
| `ios.share.unsupported` | `ios/ShareExtension/ShareViewController.swift:128` | | No supported images or videos. | — | [CHƯA VIỆT HÓA] Không có ảnh hoặc video được hỗ trợ. |
| `ios.share.mix` | `ios/ShareExtension/ShareViewController.swift:134` | | Cannot mix images and video in one share session. | — | [CHƯA VIỆT HÓA] Không thể vừa ảnh vừa video trong một lần chia sẻ. |
| `ios.share.oneVideo` | `ios/ShareExtension/ShareViewController.swift:138` | | Share one video at a time. | — | [CHƯA VIỆT HÓA] Mỗi lần chỉ chia sẻ một video. |
| `ios.share.tooMany` | `ios/ShareExtension/ShareViewController.swift:142` | Tối đa 10, khớp `Info.plist` activation. | Too many images (max 10 per share). | — | [CHƯA VIỆT HÓA] Quá nhiều ảnh (tối đa 10 ảnh mỗi lần). |
| `ios.share.ready` | `ios/ShareExtension/ShareViewController.swift:146` | Giữ `\(images)`, `\(videos)`. | Ready: \(images) image(s), \(videos) video(s). | — | [CHƯA VIỆT HÓA] Sẵn sàng: \(images) ảnh, \(videos) video. |
| `ios.share.compressing` | `ios/ShareExtension/ShareViewController.swift:173` | | Compressing… | — | [CHƯA VIỆT HÓA] Đang nén… |
| `ios.share.progress` | `ios/ShareExtension/ShareViewController.swift:184` | Giữ `%.0f%%`. | Compressing… %.0f%% | — | [CHƯA VIỆT HÓA] Đang nén… %.0f%% |
| `ios.share.handoffStatus` | `ios/ShareExtension/ShareViewController.swift:208` | | Handoff staged. Open AeroShrink main app. | — | [CHƯA VIỆT HÓA] Đã chuyển việc. Hãy mở ứng dụng AeroShrink. |
| `ios.share.stageVideo` | `ios/ShareExtension/SharePipeline.swift:62` | Status. Video luôn chuyển sang app chính. | Unable to stage video handoff. | — | [CHƯA VIỆT HÓA] Không chuẩn bị được video để chuyển sang ứng dụng chính. |
| `ios.share.outDir` | `ios/ShareExtension/SharePipeline.swift:72` | Status. | Unable to create share output directory. | — | [CHƯA VIỆT HÓA] Không tạo được thư mục kết quả. |
| `ios.share.imageFailed` | `ios/ShareExtension/SharePipeline.swift:107` | Status. Có thể thay bằng `errorMessage` của engine. | Image compression failed. | — | [CHƯA VIỆT HÓA] Nén ảnh thất bại. |
| `ios.share.gps` | `ios/ShareExtension/SharePipeline.swift:112` | Status. Từ chối chia sẻ nếu GPS còn. | Privacy strip validation failed (GPS still present). | — | [CHƯA VIỆT HÓA] Chưa xóa được GPS. Không chia sẻ để tránh lộ vị trí. |
| `ios.handoff.title` | `ios/ShareExtension/ShareHandoffPresenter.swift:25` | Panel dưới sheet. | Open AeroShrink to finish | — | [CHƯA VIỆT HÓA] Mở AeroShrink để hoàn tất |
| `ios.handoff.body` | `ios/ShareExtension/ShareHandoffPresenter.swift:31` | Nhiều dòng. Giữ `\(token)`. | This 4K / large video needs the main app (under 90 MB RAM in Share Extension). Tap Open AeroShrink, then share from the in-app sheet. Handoff ID: \(token) | — | [CHƯA VIỆT HÓA] Video lớn cần ứng dụng chính (phần chia sẻ giới hạn bộ nhớ). Hãy mở AeroShrink rồi chia sẻ từ đó. Mã chuyển việc: \(token) |

### Share Handoff trong app chính

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ios.overlay.title` | `ios/Runner/ShareHandoffOverlayViewController.swift:38` | Store. Thẻ giữa màn. | Share Handoff | — | [CHƯA VIỆT HÓA] Chuyển việc chia sẻ |
| `ios.overlay.loading` | `ios/Runner/ShareHandoffOverlayViewController.swift:43` | Status. | Loading staged media… | — | [CHƯA VIỆT HÓA] Đang tải tệp đã chuẩn bị… |
| `ios.overlay.action` | `ios/Runner/ShareHandoffOverlayViewController.swift:45` | Nút. | Compress & Share | — | [CHƯA VIỆT HÓA] Nén và chia sẻ |
| `ios.overlay.dismiss` | `ios/Runner/ShareHandoffOverlayViewController.swift:49` | Nút. | Dismiss | — | [CHƯA VIỆT HÓA] Đóng |
| `ios.overlay.compressing` | `ios/Runner/ShareHandoffOverlayViewController.swift:77` | Status. | Compressing staged files… | — | [CHƯA VIỆT HÓA] Đang nén tệp đã chuẩn bị… |
| `ios.overlay.badManifest` | `ios/Runner/ShareHandoffOverlayViewController.swift:90` | Status. | Handoff manifest missing or invalid. | — | [CHƯA VIỆT HÓA] Thiếu hoặc sai dữ liệu chuyển việc. |
| `ios.overlay.noInputs` | `ios/Runner/ShareHandoffOverlayViewController.swift:98` | Status. | No staged input files in handoff folder. | — | [CHƯA VIỆT HÓA] Không có tệp trong thư mục chuyển việc. |
| `ios.overlay.videoFail` | `ios/Runner/ShareHandoffOverlayViewController.swift:129` | Khi engine không trả câu. | Video handoff compression failed. | — | [CHƯA VIỆT HÓA] Nén video chuyển việc thất bại. |
| `ios.overlay.imageFail` | `ios/Runner/ShareHandoffOverlayViewController.swift:153` | | Image handoff compression failed. | — | [CHƯA VIỆT HÓA] Nén ảnh chuyển việc thất bại. |
| `ios.overlay.opening` | `ios/Runner/ShareHandoffOverlayViewController.swift:161` | | Opening share sheet… | — | [CHƯA VIỆT HÓA] Đang mở bảng chia sẻ… |

### Bedside Mode — lý do hiện sau prefix `Stop Reason`

Màn tối 1% không có chữ riêng. Các câu này trả về `stopReason`. Không còn màn Flutter in lý do đó (panel debug đã gỡ). `deinit` là token vòng đời, không đưa vào bảng.

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ios.bedside.lifetime` | `ios/Runner/Bridge/BedsideModeController.swift:136` | Không cho bật nếu chưa mua. | Lifetime unlock required for Bedside Mode. | — | [CHƯA VIỆT HÓA] Cần mở Trọn đời để dùng chế độ đầu giường. |
| `ios.bedside.charger` | `ios/Runner/Bridge/BedsideModeController.swift:157` | | Connect charger before starting Bedside Mode. | — | [CHƯA VIỆT HÓA] Hãy cắm sạc trước khi bật chế độ đầu giường. |
| `ios.bedside.batteryStart` | `ios/Runner/Bridge/BedsideModeController.swift:172` | Giữ `\(percent)`, `\(minPercent)`. | Battery level (\(percent)%) is below minimum threshold (\(minPercent)%). | — | [CHƯA VIỆT HÓA] Pin \(percent)% thấp hơn mức tối thiểu \(minPercent)%. |
| `ios.bedside.thermalStart` | `ios/Runner/Bridge/BedsideModeController.swift:187` | | Device thermal state is critical; cannot start Bedside Mode. | — | [CHƯA VIỆT HÓA] Máy quá nóng, chưa bật được chế độ đầu giường. |
| `ios.bedside.thermalBatch` | `ios/Runner/Bridge/BedsideModeController.swift:288` | Giữ lý do. | Thermal guard paused batch: \(reason) | — | [CHƯA VIỆT HÓA] Máy nóng, đã tạm dừng lô: \(reason) |
| `ios.bedside.completed` | `ios/Runner/Bridge/BedsideModeController.swift:300` | | Batch completed. | — | [CHƯA VIỆT HÓA] Đã nén xong. |
| `ios.bedside.thermalPause` | `ios/Runner/Bridge/BedsideModeController.swift:302` | | Batch paused due to device thermal state. | — | [CHƯA VIỆT HÓA] Máy nóng. Đã tạm dừng lô nén. |
| `ios.bedside.paused` | `ios/Runner/Bridge/BedsideModeController.swift:304` | Fallback. | Batch paused. | — | [CHƯA VIỆT HÓA] Đã tạm dừng lô nén. |
| `ios.bedside.cancelled` | `ios/Runner/Bridge/BedsideModeController.swift:306` | | Batch cancelled. | — | [CHƯA VIỆT HÓA] Đã hủy lô nén. |
| `ios.bedside.failed` | `ios/Runner/Bridge/BedsideModeController.swift:308` | Fallback. | Batch failed. | — | [CHƯA VIỆT HÓA] Lô nén thất bại. |
| `ios.bedside.unplugged` | `ios/Runner/Bridge/BedsideModeController.swift:378` | | Charger unplugged — Bedside Mode stopped safely. | — | [CHƯA VIỆT HÓA] Đã rút sạc — chế độ đầu giường dừng an toàn. |
| `ios.bedside.batteryDrop` | `ios/Runner/Bridge/BedsideModeController.swift:390` | Giữ hai phần trăm. | Battery dropped to \(percent)% (below \(minPercent)%) — Bedside Mode stopped. | — | [CHƯA VIỆT HÓA] Pin còn \(percent)% (dưới \(minPercent)%) — đã tắt chế độ đầu giường. |
| `ios.bedside.critical` | `ios/Runner/Bridge/BedsideModeController.swift:401` | | Device reached critical thermal state — Bedside Mode stopped. | — | [CHƯA VIỆT HÓA] Máy quá nóng — đã tắt chế độ đầu giường. |
| `ios.bedside.resign` | `ios/Runner/Bridge/BedsideModeController.swift:410` | | App resigned active — screen brightness and idle timer restored. | — | [CHƯA VIỆT HÓA] App không còn ở trước màn hình — đã trả lại độ sáng và chế độ ngủ. |
| `ios.bedside.background` | `ios/Runner/Bridge/BedsideModeController.swift:418` | | App entered background — screen brightness and idle timer restored. | — | [CHƯA VIỆT HÓA] App đã vào nền — đã trả lại độ sáng và chế độ ngủ. |

### Thông báo nén qua đêm trên iOS

| Key / ID | File & Dòng | Ngữ cảnh / Giới hạn độ dài | Tiếng Anh hiện tại (EN) | Tiếng Việt hiện tại (VI) | Tiếng Việt hiệu chỉnh (Sửa tại đây) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ios.morning.title` | `ios/Runner/Engine/Queue/OvernightBackgroundTaskManager.swift:339` | Thông báo. ~40 ký tự. | AeroShrink Overnight Shrink | — | [CHƯA VIỆT HÓA] AeroShrink đã nén qua đêm |
| `ios.morning.body` | `ios/Runner/Engine/Queue/OvernightBackgroundTaskManager.swift:330` | Giữ `%.1f`. `file` / `files` theo số lượng. | Overnight Shrink freed {gb} GB across {n} file(s) — quality preserved. | — | [CHƯA VIỆT HÓA] Nén qua đêm đã giải phóng {gb} GB trên {n} tệp — giữ nguyên chất lượng. |

---

## Việc PO nên nhìn trước

1. **Lọt tiếng Anh trên màn Store:** `Select` / `Done` / `Clear`, `Shrink Now`, `Max Clarity`, `Ultra Save`, `Overnight Smart Shrink`, `Lifetime`, chip Before/After `skippedNoGain`, cả sheet Safety Net thương mại (`files`, `d left`, `Pending trash`…).
2. **Share Android và iOS chưa có bản Việt**, kể cả hộp thoại quyền ảnh (`NSPhotoLibrary*UsageDescription`) và mọi thông báo nền.
3. **Cùng một ý, hai câu:** Safety Net trên Home (`Pending trash`) khác catalog `batch_queue_strings.dart` (`Pending Trash` / `In 30-Day Trash`). Catalog này chưa được màn nào import.
4. **Lỗi engine/billing in nguyên tiếng Anh** lên paywall, preview và share. Chưa có bảng mã lỗi → câu thân thiện.
5. **Segment iOS** (`Zalo HD`, `WA 16MB`, `Mail 25MB`, `100KB`, `200KB`) không chứa nổi chữ “Hồ sơ”. Tên dài chỉ an toàn trên nút Android.

## Tổng số

477 chuỗi trong các bảng 6 cột. Không tính header và không tính bảng ký hiệu ở đầu file. 388 chuỗi đang đánh dấu `[CHƯA VIỆT HÓA]`.

| Nhóm | Số chuỗi |
| :--- | ---: |
| Flutter UI — màn Store (Home, preset, preview, hoàn tất, cloud, paywall) | 97 |
| Flutter UI — catalog `batch_queue_strings.dart` (chưa có màn) | 86 |
| Lỗi và cảnh báo (Flutter, Billing, engine Android, engine iOS) | 183 |
| Android Share Sheet và thông báo | 53 |
| iOS Share Extension, quyền, Bedside, thông báo qua đêm | 58 |
| **Tổng** | **477** |
