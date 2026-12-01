# Verification & Cross-Audit Reports (`report/`)

Mỗi khi Dev AI hoàn thành 1 file trong thư mục `prompts/`, Dev AI **bắt buộc** xuất 1 file báo cáo nghiệm thu định dạng Markdown tuân theo đúng mẫu `docs/REPORT_TEMPLATE.md` vào thư mục này:

- `R00_bootstrap_and_contract_lock.md`
- `R01_image_motion_metadata_engine.md`
- `R02_hardware_video_engine.md`
- `R03_batch_queue_thermal_overnight.md`
- `R04_bloat_radar_ui_preview.md`
- `R05_zero_trash_share_sheet.md`
- `R06_monetization_hardening_release.md`

### Quy trình Kiểm tra chéo
1. Sau khi Dev AI báo xong, mở file `report/R0X_*.md` tương ứng.
2. Gửi nội dung file báo cáo này lại cho **Kiến trúc sư trưởng** để duyệt chéo (kiểm tra lỗi rò rỉ RAM, lỗi vi phạm luật phụ thuộc, lỗi mất EXIF/Metadata hoặc điểm mù edge-case).
3. Nếu có điểm `FAIL` hoặc `ACTION_REQUIRED`, giao lại cho Dev AI sửa và cập nhật chính file báo cáo đó (thêm mục `Revision 2`) trước khi bước sang Prompt tiếp theo.
