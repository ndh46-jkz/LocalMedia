import Foundation

/// Pure presentation helpers for LocalMedia UI (P1.1 Vietnamese-first).
/// Does not modify engine policy, preset constants, validators, or metadata logic.
enum UIFormat {
    static let locale = Locale(identifier: "vi_VN")

    static func bytes(_ count: Int64) -> String {
        let clamped = max(Int64(0), count)
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: clamped)
    }

    static func savingsPercent(source: Int64, output: Int64) -> Double {
        guard source > 0 else { return 0 }
        return Double(source - output) / Double(source) * 100.0
    }

    static func savingsText(source: Int64, output: Int64) -> String {
        guard source > 0 else { return "0%" }
        let delta = source - output
        let pct = abs(savingsPercent(source: source, output: output))
        let number = NumberFormatter()
        number.locale = locale
        number.minimumFractionDigits = 0
        number.maximumFractionDigits = pct < 10 ? 2 : 1
        let pctStr = number.string(from: NSNumber(value: pct)) ?? String(format: "%.1f", pct)
        if delta > 0 {
            return "Tiết kiệm \(pctStr)% (\(bytes(delta)))"
        } else if delta < 0 {
            return "Tăng +\(pctStr)% (\(bytes(abs(delta))))"
        }
        return "Không đổi dung lượng (0%)"
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func dimensions(width: Int, height: Int) -> String {
        "\(width) × \(height)"
    }
}

extension Preset {
    var displayNameVI: String {
        switch self {
        case .preserve: "Giữ chất lượng"
        case .balanced: "Cân bằng"
        case .compact: "Gọn"
        case .extreme: "Nén mạnh"
        }
    }

    var shortDescriptionVI: String {
        switch self {
        case .preserve: "Ưu tiên chi tiết cao, giảm dung lượng nhẹ. Vẫn là nén có mất dữ liệu."
        case .balanced: "Cân bằng giữa độ nét và dung lượng cho ảnh/video hằng ngày."
        case .compact: "Giảm dung lượng rõ hơn, giữ nguyên độ phân giải và FPS gốc."
        case .extreme: "Mức nén cao nhất của P1; có thể làm giảm rõ độ nét chữ và chuyển động."
        }
    }

    var badgeTextVI: String {
        switch self {
        case .preserve: "Chất lượng \(Int((quality * 100).rounded()))%"
        case .balanced: "Khuyên dùng"
        case .compact: "Tiết kiệm hơn"
        case .extreme: "Cẩn trọng"
        }
    }
}

extension ContentHint {
    var displayNameVI: String {
        switch self {
        case .auto: "Tự động"
        case .text: "Màn hình / chữ"
        case .motion: "Camera / chuyển động"
        }
    }

    var shortDescriptionVI: String {
        switch self {
        case .auto: "Dùng mức bitrate cơ bản theo preset, giữ nguyên độ phân giải và VFR."
        case .text: "Tăng trần bitrate thêm 35% để giữ chữ và nét mảnh trên video quay màn hình."
        case .motion: "Tăng trần bitrate thêm 20% cho video quay camera có nhiều chuyển động."
        }
    }
}

struct FriendlyError: Equatable, Sendable {
    let title: String
    let message: String
    let suggestion: String
    let technicalDetail: String
    let isUnverifiedOrUnsupported: Bool
}

enum ErrorPresenter {
    static func map(_ raw: String) -> FriendlyError {
        let lower = raw.lowercased()
        if raw.hasPrefix("[P_") || raw.hasPrefix("[V_") || raw.hasPrefix("[F_") || raw.hasPrefix("[I_") {
            let first = raw.components(separatedBy: "\n").first ?? raw
            return FriendlyError(title: raw.hasPrefix("[P_") ? "Không thể dùng tài nguyên Ảnh này" : ((raw.hasPrefix("[F_") || raw.hasPrefix("[I_")) ? "Không thể mở/đọc Tệp" : "Video chưa tương thích"),
                message: first, suggestion: "Bản gốc không thay đổi. Chi tiết kỹ thuật chỉ ghi loại tài nguyên/track và mã lỗi, không ghi tên tệp hoặc GPS.",
                technicalDetail: raw, isUnverifiedOrUnsupported: true)
        }

        if lower.contains("encrypted, missing, multiple or auxiliary tracks") {
            return FriendlyError(
                title: "Video không tương thích (cấu trúc track)",
                message: "Engine P1 từ chối video này vì số lượng hoặc loại track không khớp điều kiện (chỉ chấp nhận 1 track hình và tối đa 1 track tiếng, không mã hóa, không track phụ).",
                suggestion: "Nguyên nhân cụ thể (ví dụ track metadata/chuyển động của Camera iPhone, nhiều luồng âm thanh hay nội dung được bảo vệ) chưa được xác minh tự động bởi validator P1. Hãy giữ nguyên bản gốc.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("hdr") || lower.contains("rec.709") || lower.contains("color") {
            return FriendlyError(
                title: "Hệ màu chưa được hỗ trợ",
                message: "P1 chỉ xác minh video SDR gắn nhãn Rec.709 và ảnh RGB 8-bit chuẩn sRGB / Display P3.",
                suggestion: "Video HDR, Dolby Vision hoặc tệp thiếu nhãn màu rõ ràng sẽ được bỏ qua để tránh sai lệch màu.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("live, edited, burst, raw, slow-motion") || lower.contains("multiple photos resources") {
            return FriendlyError(
                title: "Loại ảnh/video chưa được hỗ trợ",
                message: "Mục này là Live Photo, ảnh đã chỉnh sửa, ảnh chụp liên tiếp, RAW, video quay chậm hoặc có nhiều tệp tài nguyên đi kèm.",
                suggestion: "Hãy chọn ảnh tĩnh (JPEG/HEIC) hoặc video thông thường chỉ có 1 tài nguyên cục bộ.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("unavailable locally") || lower.contains("icloud") || lower.contains("ubiquitous") || lower.contains("symbolic-link") {
            return FriendlyError(
                title: "Tệp không có sẵn trên máy",
                message: "LocalMedia hoạt động hoàn toàn offline và không tải tệp từ iCloud hay dịch vụ đám mây.",
                suggestion: "Hãy tải tệp về máy trước (hoặc chọn từ mục Trên iPhone của tôi) rồi thử lại.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("disk space") || lower.contains("insufficient") {
            return FriendlyError(
                title: "Không đủ dung lượng trống",
                message: "Bộ nhớ máy không đủ để chứa tệp tạm, bản nén và bản sao kiểm chứng an toàn. Tệp gốc không bị thay đổi.",
                suggestion: "Hãy giải phóng thêm dung lượng cục bộ rồi thử lại.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: false
            )
        }
        if lower.contains("interrupted") || lower.contains("cancelled") {
            return FriendlyError(
                title: "Đã hủy an toàn",
                message: "Quá trình đã dừng theo yêu cầu hoặc khi bạn chuyển khỏi ứng dụng. Tệp gốc hoàn toàn nguyên vẹn.",
                suggestion: "Bạn có thể bắt đầu lại bất cứ lúc nào.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: false
            )
        }
        if lower.contains("too warm") || lower.contains("thermal") {
            return FriendlyError(
                title: "Thiết bị đang nóng",
                message: "Máy đang ở mức nhiệt cao nên ứng dụng tạm chặn nén để bảo vệ thiết bị.",
                suggestion: "Chờ máy hạ nhiệt rồi thử lại.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: false
            )
        }
        if lower.contains("export_unknown") {
            return FriendlyError(title: "Lượt lưu chưa rõ kết quả", message: "Ứng dụng chưa xác định bản sao đã được lưu hay chưa.", suggestion: "Kiểm tra trực tiếp nơi lưu trước khi thử lại để tránh tạo bản trùng.", technicalDetail: raw, isUnverifiedOrUnsupported: true)
        }
        if lower.contains("export_unverified") {
            return FriendlyError(
                title: "Lưu xong nhưng chưa xác minh đầy đủ",
                message: "Bản sao có thể đã được ghi vào nơi lưu, nhưng ứng dụng chưa thể đọc lại để so khớp hash/thuộc tính cục bộ.",
                suggestion: "Hãy kiểm tra trực tiếp trong Ảnh hoặc Tệp trước khi thử lưu lại để tránh tạo trùng bản sao.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("depth, matte or hdr gain-map") || lower.contains("30 mp") || lower.contains("8-bit rgb") {
            return FriendlyError(
                title: "Định dạng ảnh vượt phạm vi P1",
                message: "P1 chỉ hỗ trợ ảnh JPEG/HEIC đơn, không trong suốt, 8-bit RGB tối đa 30 MP và không kèm dữ liệu depth/matte/HDR gain-map.",
                suggestion: "Giữ nguyên ảnh gốc nếu bạn cần bảo toàn dữ liệu chiều sâu hoặc HDR.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("aac") || lower.contains("audio format") {
            return FriendlyError(
                title: "Âm thanh chưa được hỗ trợ",
                message: "P1 chỉ giữ nguyên (passthrough) âm thanh AAC mono hoặc stereo.",
                suggestion: "Giữ nguyên video gốc để bảo toàn luồng âm thanh.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }
        if lower.contains("queue is limited") {
            return FriendlyError(
                title: "Vượt giới hạn hàng đợi",
                message: "Hàng đợi P1 giữ tối đa 20 mục tham chiếu nhẹ và chỉ xử lý 1 mục tại một thời điểm.",
                suggestion: "Hãy bỏ bớt mục đã chọn hoặc xử lý xong các mục hiện có trước khi thêm mới.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: false
            )
        }
        if lower.contains("permission denied") {
            return FriendlyError(
                title: "Thiếu quyền truy cập",
                message: "Ứng dụng chưa được cấp quyền truy cập Thư viện ảnh cần thiết.",
                suggestion: "Mở Cài đặt để cấp quyền (hỗ trợ cả quyền giới hạn) hoặc chọn tệp từ ứng dụng Tệp.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: false
            )
        }
        if lower.contains("unsupported") {
            return FriendlyError(
                title: "Tệp không thuộc phạm vi hỗ trợ P1",
                message: "Tệp này không đáp ứng kiểm tra an toàn của engine P1 nên đã được bỏ qua.",
                suggestion: "Xem chi tiết kỹ thuật bên dưới nếu cần đối chiếu. Tệp gốc không bị chỉnh sửa.",
                technicalDetail: raw,
                isUnverifiedOrUnsupported: true
            )
        }

        return FriendlyError(
            title: "Không thể hoàn tất thao tác",
            message: "Đã xảy ra lỗi trong quá trình kiểm tra hoặc xử lý. Tệp gốc không bị thay đổi.",
            suggestion: "Mở chi tiết kỹ thuật để xem thông báo gốc từ engine.",
            technicalDetail: raw,
            isUnverifiedOrUnsupported: true
        )
    }
}

struct MetadataSummary: Equatable, Sendable {
    let preservedCount: Int
    let warningCount: Int
    let missingCount: Int
    let transformedCount: Int
    let totalCount: Int

    var headlineVI: String {
        totalCount == 0 ? "Metadata chuyên sâu chưa xác minh." : "Chi tiết kỹ thuật; số trường không phải thước đo bảo toàn."
    }

    static func summarize(_ fields: [MetadataField]) -> MetadataSummary {
        var preserved = 0, warning = 0, missing = 0, transformed = 0
        for f in fields {
            switch f.state {
            case .preserved: preserved += 1
            case .transformed: transformed += 1
            case .unsupported, .unverified: warning += 1
            case .missing: missing += 1
            }
        }
        return MetadataSummary(
            preservedCount: preserved,
            warningCount: warning,
            missingCount: missing,
            transformedCount: transformed,
            totalCount: fields.count
        )
    }
}

extension FieldState {
    var displayNameVI: String {
        switch self {
        case .preserved: "Đã giữ nguyên"
        case .transformed: "Đã chuyển đổi"
        case .unsupported: "Chưa giữ được / khác"
        case .missing: "Mới / không có ở gốc"
        case .unverified: "Chưa xác minh"
        }
    }
}

enum SelectionPolicy {
    static let maxQueueCount = 20

    static func remainingSlots(pendingCount: Int, selectedCount: Int) -> Int {
        max(0, maxQueueCount - pendingCount - selectedCount)
    }

    static func canToggleOn(id: String, currentSelected: Set<String>, pendingCount: Int) -> Bool {
        if currentSelected.contains(id) { return true }
        return pendingCount + currentSelected.count < maxQueueCount
    }
}

enum UIStagePhase: Equatable, Sendable {
    case idle
    case staging
    case readyToCompress
    case inspecting
    case encoding
    case resultReady
    case saving
    case savedVerified
    case savedUnverified
    case failed
    case cancelled
}

struct PlanSummary: Equatable, Sendable {
    let title: String
    let subtitle: String
    let estimatedBytes: Int64?
    let requestedBitrate: Int?
    let isVideo: Bool
}
