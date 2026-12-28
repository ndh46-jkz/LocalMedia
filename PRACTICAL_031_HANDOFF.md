# LocalMedia 0.3.1 (build 7) — Bàn giao nhánh `ui/practical-031`

- **Baseline SHA**: `862be7c943745d7e04eb82dc49790748f72d7029` (`feature/tracking-auto-batch`, 0.3.0 build 6)
- **Phiên bản mới**: `0.3.1` (build `7`)
- **Trạng thái kiểm thử**: **chưa chạy Xcode / DEVICE_PENDING** (soạn thảo và kiểm tra tĩnh trên Linux sandbox; chưa chạy `xcodebuild`/Simulator/iPhone 11).

## Nguyên nhân gốc & Thay đổi chính

### 1. Tương thích PNG, phân loại MP4 và tự tải iCloud đúng mục đã chọn
- **PNG ảnh chụp màn hình (`I_STAGE_CONTAINER`)**:
  - `ImportSupport.swift`: bổ sung `.png` (`89 50 4E 47 0D 0A 1A 0A`) vào `StagedMediaKind` và `StagingFile.kind(header:)`; thêm `StagingFile.detectedKind(at:)` và `StagedMediaKind.isVideoURL(_:)`.
  - `ImageEngine.swift`: hỗ trợ PNG đơn 8-bit RGB qua public ImageIO, đúng tên định dạng/extension đầu ra (`PNG` / `HEIC` / `JPEG`), giữ orientation/profile màu; **không âm thầm bỏ alpha** — từ chối rõ ràng nếu `kCGImagePropertyHasAlpha == true`.
  - `UIPresentation.swift`: thông báo tiếng Việt rõ ràng khi ảnh PNG có kênh alpha.
- **Lỗi phân loại nhầm video (trường hợp video MP4/TikTok bị báo lỗi ảnh JPEG/HEIC)**:
  - `CompressionTracking.swift` (`CompressionJob.run`) và `Coordinator.swift` (`previewPlan`, `startCompression`, `preset.didSet`): đổi điều kiện phân nhánh từ `CGImageSourceCreateWithURL` sang `!StagedMediaKind.isVideoURL(source)` (ưu tiên magic header container thực tế).
  - Đặt lại `friendlyError = nil` khi chuyển tác vụ/release để không giữ banner lỗi cũ.
- **Tải iCloud đúng mục đã chọn**:
  - `Coordinator.swift`: khi lỗi đúng là `PhotoCloudPolicy.requiresDownload(error)` và tùy chọn tự tải mục đã chọn được bật (mặc định `true`), tự động tải đúng tài nguyên của mục đó kèm tiến trình và nút hủy (chỉ thử lại tự động 1 lần, giữ Wi-Fi-only best-effort). Không kích hoạt cho lỗi container/format/permission.

### 2. Luồng chọn thống nhất & Quét dung lượng theo yêu cầu
- **Sửa đứt gãy giữa manual queue và auto batch**:
  - `MediaBrowserView.swift`: bỏ alert chặn cứng 20 mục khi người dùng muốn nén tự động; thanh thao tác hiển thị trực tiếp số lượng thực tế và hai lựa chọn **Nén từng mục** (khóa khi `> 20`) và **Nén tự động (N)** (chuyển thẳng `selectedIDs` mà không `clearSelection()` trước).
  - `Coordinator.swift` + `LocalMediaApp.swift`: thêm nút **Sang tự động** trong banner hàng đợi thủ công để chuyển riêng các mục Photos đã xếp hàng (lọc trùng + kiểm tra lại quyền), **giữ nguyên các mục Tệp (Files HOLD)**.
- **Cảnh báo `>= 50` mục & không giới hạn 20/50 ở auto mode**:
  - Giữ xác nhận ngắn gọn ở `>= 50` mục về thời lượng/nhiệt máy; `BatchSession` không giới hạn `20`/`50`.
- **Nút "Quét dung lượng" do người dùng bấm**:
  - `PhotoLibraryModel.swift`: thêm `measureCurrentScopeSizes()`, `pauseOrCancelSizeScan()` và `localResourceByteCount(for:)` dùng public `PHAssetResourceManager.requestData` với `isNetworkAccessAllowed = false` (không private KVC, không tải iCloud, không tạo file tạm, không giữ toàn bộ dữ liệu trong RAM). Bỏ qua các mục đã có cache cùng `modificationDate`, gom cập nhật index theo lô 25 mục, throttle UI ~0.3s, và chỉ áp dụng sort lại khi không đang chọn.

### 3. UX một tay & Ghi nhớ tùy chọn
- `BatchViews.swift`: cố định thanh nút **Bắt đầu nén tự động (N mục)** / **Tạm dừng** / **Tiếp tục** ở vùng ngón cái dưới đáy màn hình; mặc định phạm vi `Đã chọn` khi có mục chọn; gom tùy chọn ít dùng (iCloud, Wi-Fi-only, link chỉnh ngưỡng `15/30/45/60%`) vào `DisclosureGroup`.
- `CompressionTracking.swift`: ghi nhớ `image.outputFormat`, `video.contentHint`, `ui.lastMode`, `batch.preset`, `batch.action`, `download.autoSelected`.
- `MediaBrowserView.swift`: rút gọn nhãn dung lượng chưa quét thành `?` để lưới 3–4 cột gọn hơn trên iPhone 11.

### 4. Phiên bản & Kiểm thử
- `LocalMedia.xcodeproj/project.pbxproj`: nâng `MARKETING_VERSION = 0.3.1`, `CURRENT_PROJECT_VERSION = 7`; đăng ký `Tests/Practical031Tests.swift`.
- Giữ nguyên toàn bộ 65 test cũ, không sửa `main`, không sửa CI workflow, không thay đổi logic xóa an toàn/verified receipt/tracking/threshold/recovery.

## Giới hạn & Cần xác minh trên Xcode / thiết bị thật
- **Chưa chạy Xcode / Simulator / iPhone 11 (`DEVICE_PENDING`)**.
- Các fixture PNG/MP4 trong `Practical031Tests` là synthetic fixture; **không** khẳng định đã tái hiện video TikTok hay ảnh Camera thật trên thiết bị.
- `PHAssetResourceManager.requestData` đếm byte cục bộ vẫn đọc stream cục bộ từ PhotoKit cho các mục chưa có cache; cần kiểm tra hiệu năng thực tế trên thư viện 3.141+ mục trên iPhone 11.
- Với ảnh PNG chụp màn hình có kênh alpha (RGBA color type 6), app sẽ từ chối an toàn thay vì tự bỏ alpha; cần xác nhận hành vi này với ảnh chụp màn hình thật trên iOS 18.7.
