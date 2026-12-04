import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Lightweight EN/VI delegate — avoids pulling heavy `flutter_localizations` binaries.
/// Material/Cupertino widgets fall back to English localizations for `vi`.
enum AppLanguage { en, vi }

/// English Material strings for any app locale (keeps APK free of flutter_localizations).
class FallbackMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const FallbackMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      DefaultMaterialLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(
    covariant LocalizationsDelegate<MaterialLocalizations> old,
  ) =>
      false;
}

/// English Cupertino strings for any app locale.
class FallbackCupertinoLocalizationsDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const FallbackCupertinoLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      DefaultCupertinoLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(
    covariant LocalizationsDelegate<CupertinoLocalizations> old,
  ) =>
      false;
}

/// App localization delegates used by [MaterialApp] and widget tests.
List<LocalizationsDelegate<dynamic>> get aeroshrinkLocalizationDelegates =>
    const [
      AeroShrinkStringsDelegate(),
      FallbackMaterialLocalizationsDelegate(),
      FallbackCupertinoLocalizationsDelegate(),
    ];

class AeroShrinkStrings {
  const AeroShrinkStrings(this.language);

  final AppLanguage language;

  static AeroShrinkStrings of(BuildContext context) {
    return Localizations.of<AeroShrinkStrings>(context, AeroShrinkStrings) ??
        const AeroShrinkStrings(AppLanguage.en);
  }

  bool get isVi => language == AppLanguage.vi;

  String get appTitle => isVi ? 'AeroShrink' : 'AeroShrink';
  String get homeHeadlineFallback =>
      isVi ? 'Thư viện của bạn' : 'Your library';
  String libraryUses(String total, String reclaim) => isVi
      ? 'Thư viện dùng $total — Thu hồi ~$reclaim ngay'
      : 'Library uses $total — Reclaim ~$reclaim right now';

  String get bucketMostBloated =>
      isVi ? 'Béo phì nhất' : 'Most Bloated';
  String get bucketHeavyVideos =>
      isVi ? 'Video >100MB' : 'Heavy Videos (>100MB)';
  String get bucketRaw48 => isVi ? '48MP / RAW' : '48MP / RAW';
  String get bucketMotionLive =>
      isVi ? 'Motion / Live Photo' : 'Motion / Live Photos';
  String get bucketScreenshots => isVi ? 'Ảnh chụp màn hình' : 'Screenshots';
  String get bucketOlder =>
      isVi ? 'Cũ hơn 6 tháng' : 'Older than 6 months';

  String get selectAllOver50Mb =>
      isVi ? 'Chọn tất cả >50MB' : 'Select all >50 MB';
  String get selectedCount => isVi ? 'đã chọn' : 'selected';
  String get nextPreset => isVi ? 'Tiếp: Preset' : 'Next: Preset';

  String get presetMaxClarity => isVi ? 'Max Clarity' : 'Max Clarity';
  String get presetSmartBalance =>
      isVi ? 'Smart Balance (Khuyến nghị)' : 'Smart Balance (Recommended)';
  String get presetUltraSave => isVi ? 'Ultra Save' : 'Ultra Save';
  String get advancedOptions => isVi ? 'Tùy chọn nâng cao' : 'Advanced options';
  String get shrinkNow => isVi ? 'Shrink Now' : 'Shrink Now';
  String get overnightToggle =>
      isVi ? 'Overnight Smart Shrink' : 'Overnight Smart Shrink';
  String get previewQuality =>
      isVi ? 'Xem trước chất lượng' : 'Preview Quality';

  String get permissionDeniedTitle =>
      isVi ? 'Cần quyền Thư viện' : 'Library permission required';
  String get permissionDeniedBody => isVi
      ? 'AeroShrink cần quyền ảnh/video để quét Bloat Radar.'
      : 'AeroShrink needs photo/video access for Bloat Radar.';
  String get grantAccess => isVi ? 'Cấp quyền' : 'Grant access';
  String get limitedAccessTitle =>
      isVi ? 'Quyền giới hạn' : 'Limited access';
  String get limitedAccessBody => isVi
      ? 'Bạn đang chia sẻ một phần ảnh. Chọn thêm để quét đủ thư viện.'
      : 'Only some photos are shared. Select more to scan the full library.';
  String get selectMore => isVi ? 'Chọn thêm ảnh' : 'Select more photos';

  String get emptyLibrary =>
      isVi ? 'Không có media để rút gọn' : 'No media to shrink';
  String get scanning => isVi ? 'Đang quét thư viện…' : 'Scanning library…';

  String get completionFreed => isVi ? 'đã giải phóng' : 'freed';
  String cloudSavings(String vndRange, String usdRange) => isVi
      ? 'Tiết kiệm ~$vndRange / ~$usdRange mỗi năm trên iCloud / Google One'
      : 'Saves ~$vndRange / ~$usdRange/yr on iCloud / Google One';
  String get moveToTrashCta => isVi
      ? 'Chuyển bản gốc vào Thùng rác (Khôi phục an toàn 30 ngày)'
      : 'Move Originals to Trash (30-Day Safe Recovery)';
  String get safetyNetTitle =>
      isVi ? 'Lịch sử Safety Net 30 ngày' : '30-Day Safety Net History';
  String get debugEntranceHint =>
      isVi ? 'Giữ 3 giây để mở Debug' : 'Long-press 3s for Debug';

  String get before => isVi ? 'Trước' : 'Before';
  String get after => isVi ? 'Sau' : 'After';
  String get closePreview => isVi ? 'Đóng' : 'Close';

  String get sortTooltip => isVi ? 'Sắp xếp' : 'Sort';
  String get sortMostBloated =>
      isVi ? 'Béo phì nhất' : 'Most bloated';
  String get sortSizeLargeToSmall =>
      isVi ? 'Dung lượng: Lớn → Nhỏ' : 'Size: Large → Small';
  String get sortSizeSmallToLarge =>
      isVi ? 'Dung lượng: Nhỏ → Lớn' : 'Size: Small → Large';
  String get sortDateOldestFirst =>
      isVi ? 'Ngày chụp: Cũ → Mới' : 'Date: Oldest → Newest';
  String get sortDateNewestFirst =>
      isVi ? 'Ngày chụp: Mới → Cũ' : 'Date: Newest → Oldest';

  String get quickPreviewTooltip =>
      isVi ? 'Xem nhanh' : 'Quick preview';
  String get selectItem => isVi ? 'Chọn' : 'Select';
  String get deselectItem => isVi ? 'Bỏ chọn' : 'Deselect';
  String get compareBeforeAfter =>
      isVi ? 'So sánh nén Trước/Sau' : 'Compare Before/After';
  String get lightboxResolution => isVi ? 'Độ phân giải' : 'Resolution';
  String get lightboxCaptured => isVi ? 'Ngày chụp' : 'Captured';
  String get lightboxAlbum => isVi ? 'Album' : 'Album';
  String get lightboxDuration => isVi ? 'Thời lượng' : 'Duration';
  String get lightboxUnknownDate => isVi ? 'Không rõ' : 'Unknown';
}

class AeroShrinkStringsDelegate
    extends LocalizationsDelegate<AeroShrinkStrings> {
  const AeroShrinkStringsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'en' || locale.languageCode == 'vi';

  @override
  Future<AeroShrinkStrings> load(Locale locale) async {
    final lang =
        locale.languageCode == 'vi' ? AppLanguage.vi : AppLanguage.en;
    return AeroShrinkStrings(lang);
  }

  @override
  bool shouldReload(covariant LocalizationsDelegate<AeroShrinkStrings> old) =>
      false;
}
