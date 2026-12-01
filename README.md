# AeroShrink (`com.tbapp.aeroshrink`)

**Smart Gallery Shrinker — Nén siêu tốc bằng phần cứng, giữ trọn ký ức, 100% Offline, bộ cài < 15MB.**

Repo khởi tạo này chứa toàn bộ khung kiến trúc Clean Architecture, luật sắt cho AI Agent (`AGENTS.md`, `.agent/`), hợp đồng giao tiếp Native-Flutter (`pigeons/`), bộ đặc tả kỹ thuật (`docs/`), chuỗi Prompt triển khai chuẩn Commercial-Ready (`prompts/`) và thư mục báo cáo nghiệm thu (`report/`).

---

## 1. Quy trình Khởi tạo Repo (Chạy 1 lần duy nhất)

Sau khi giải nén file ZIP thành thư mục `aeroshrink/`:

```bash
cd aeroshrink

# 1. Sinh khung dự án Flutter chuẩn package com.tbapp.aeroshrink (giữ nguyên toàn bộ file có sẵn trong repo)
flutter create --org com.tbapp --project-name aeroshrink --platforms=android,ios .

# 2. Khởi tạo Git và commit trạng thái gốc
git init
git add .
git commit -m "chore: kickoff com.tbapp.aeroshrink architecture & agent directives"
```

> **Lưu ý kiểm tra sau lệnh `flutter create`:** Mở `android/app/build.gradle.kts` kiểm tra `applicationId = "com.tbapp.aeroshrink"` và mở `ios/Runner.xcodeproj` kiểm tra Bundle Identifier là `com.tbapp.aeroshrink`.

---

## 2. Quy trình Giao việc cho Dev AI (VS Code + Antigravity)

Mở thư mục `aeroshrink/` trong **VS Code (đã cài Antigravity)** cùng với **Android Studio** và **Xcode** sẵn sàng để chạy Profiler đo RAM/nhiệt trên máy thật.

Chạy tuần tự từng file trong thư mục `prompts/` từ `00` đến `06`:

| Thứ tự | File Prompt | Mục tiêu | File báo cáo Dev AI phải nộp |
| :--- | :--- | :--- | :--- |
| 0 | `prompts/00_bootstrap_and_contract_lock.md` | Khóa cấu hình, Pigeon codegen, `StorageGuard`, Debug Harness | `report/R00_bootstrap_and_contract_lock.md` |
| 1 | `prompts/01_phase1_image_motion_metadata_engine.md` | Image Engine, Motion/Live Photo, EXIF Copier & Privacy Stripper | `report/R01_image_motion_metadata_engine.md` |
| 2 | `prompts/02_phase1_hardware_video_engine.md` | Hardware Video Engine (Media3 + VideoToolbox) & Target Size | `report/R02_hardware_video_engine.md` |
| 3 | `prompts/03_phase2_batch_queue_thermal_overnight.md` | Persistent Queue, Anti-OOM, Thermal, Overnight & Safe Trash | `report/R03_batch_queue_thermal_overnight.md` |
| 4 | `prompts/04_phase3_bloat_radar_ui_preview.md` | Bloat Radar, Minimal 3-Tap UI, Cloud Counter, Before/After Slider | `report/R04_bloat_radar_ui_preview.md` |
| 5 | `prompts/05_phase3_zero_trash_share_sheet.md` | Zero-Trash Share Sheet (Android Activity + iOS <90MB Extension) | `report/R05_zero_trash_share_sheet.md` |
| 6 | `prompts/06_phase4_monetization_hardening_release.md` | Lifetime IAP, Edge-Case Hardening, <15MB Bundle & Privacy Audit | `report/R06_monetization_hardening_release.md` |

---

## 3. Quy trình Kiểm tra chéo (Cross-Audit Gate)

1. Nạp nội dung file `prompts/0X_...md` vào Antigravity.
2. **Duyệt Implementation Plan:** Bắt buộc đọc kỹ bản kế hoạch AI xuất ra trước khi bấm phê duyệt ghi code.
3. Sau khi Dev AI hoàn thành code, chạy test và xuất file báo cáo vào `report/R0X_...md`.
4. **Gửi file `report/R0X_...md`** (kèm log lỗi nếu có) lại cho **Kiến trúc sư trưởng** để kiểm tra chéo (Audit).
5. Chỉ `git commit` và chuyển sang Prompt tiếp theo sau khi đã có xác nhận **PASS** từ bước kiểm tra chéo.
