import SwiftUI
import AVKit
import UIKit

struct ResultReviewView: View {
    @ObservedObject var model: Coordinator
    let result: MediaResult
    let onRequestFilesExport: () -> Void
    let onDismiss: () -> Void

    @State private var showOriginal = false
    @State private var showFullScreenImage = false
    @State private var showRetrySheet = false
    @State private var retryPreset: Preset = .balanced
    @State private var retryHint: ContentHint = .auto

    private var summary: MetadataSummary {
        MetadataSummary.summarize(result.fields)
    }

    private var activeURL: URL {
        showOriginal ? result.source : result.output
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                savingsHeroCard
                previewCard
                metadataCard
                if !result.isVideo || model.canRetryOnCurrentSource {
                    retryCard
                }
                warningAckCard
                actionButtons
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Kết quả nén")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            retryPreset = model.activePresetUsed ?? model.preset
            retryHint = model.activeHintUsed ?? model.hint
        }
        .fullScreenCover(isPresented: $showFullScreenImage) {
            FullScreenImageViewer(
                url: activeURL,
                label: showOriginal ? "Bản gốc" : "Bản nén"
            )
        }
        .sheet(isPresented: $showRetrySheet) {
            RetryPresetSheet(
                preset: $retryPreset,
                hint: $retryHint,
                isVideo: result.isVideo,
                onConfirm: {
                    showRetrySheet = false
                    model.retryCompression(preset: retryPreset, hint: retryHint)
                }
            )
        }
    }

    private var savingsHeroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if result.hasSavings {
                Label("Đã nén xong — nên kiểm tra trước khi lưu", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Nên giữ bản gốc (chưa giảm đáng kể)", systemImage: "info.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("Mức giảm chưa đạt ngưỡng tối thiểu của P1 (ít nhất 5% và 4 KB). Tạo thêm bản sao sẽ không tiết kiệm dung lượng đáng kể.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                sizeTile(title: "Bản gốc", value: UIFormat.bytes(result.sourceBytes), accent: false)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                sizeTile(title: "Bản nén", value: UIFormat.bytes(result.outputBytes), accent: result.hasSavings)
            }

            HStack {
                Text(UIFormat.savingsText(source: result.sourceBytes, output: result.outputBytes))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(result.hasSavings ? .green : .orange)
                Spacer()
                if let used = model.activePresetUsed {
                    Text(used.displayNameVI)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func sizeTile(title: String, value: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(accent ? Color.accentColor : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private var previewCard: some View {
        VStack(spacing: 10) {
            Picker("Xem bản", selection: $showOriginal) {
                Text("Bản nén").tag(false)
                Text("Bản gốc").tag(true)
            }
            .pickerStyle(.segmented)

            ZStack(alignment: .bottomTrailing) {
                MediaPreviewPane(url: activeURL, isVideo: result.isVideo)
                    .id("\(showOriginal)-\(activeURL.path)")
                    .frame(height: 260)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                if !result.isVideo {
                    Button {
                        showFullScreenImage = true
                    } label: {
                        Label("Phóng to", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.65), in: Capsule())
                    }
                    .padding(10)
                    .accessibilityLabel("Mở ảnh toàn màn hình để phóng to")
                }
            }

            if result.isVideo {
                Text("Chuyển giữa Bản gốc / Bản nén sẽ phát lại từ đầu (đồng bộ A/B chưa hỗ trợ ở P1).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var metadataCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Metadata & độ an toàn", systemImage: "info.bubble")
                .font(.subheadline.weight(.semibold))
            Text(summary.headlineVI)
                .font(.subheadline)
            Text(result.isVideo
                 ? "Chỉ đọc lại các trường AVFoundation nhìn thấy. Dữ liệu riêng hoặc khoảng trống nội bộ cần kiểm chứng thêm trên thiết bị."
                 : "Chỉ đối chiếu các trường nhận diện được. Dữ liệu XMP, MakerNotes hoặc thông tin phụ không rõ nguồn gốc chưa được xác minh.")
                .font(.caption)
                .foregroundStyle(.secondary)

            DisclosureGroup("Xem chi tiết metadata (\(result.fields.count) trường)") {
                VStack(alignment: .leading, spacing: 10) {
                    if result.fields.isEmpty {
                        Text("Không phát hiện trường metadata đọc được qua ImageIO / AVFoundation.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(result.fields) { field in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(field.key)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(field.state.displayNameVI)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(fieldColor(field.state))
                                }
                                Text("Gốc: \(field.source)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                Text("Bản nén: \(field.target)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                Text(field.provenance + (field.unit.map { " • \($0)" } ?? ""))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                    Text("Giải mã toàn bộ chỉ kiểm tra khả năng đọc, không đảm bảo chất lượng thị giác. Thuộc tính thư viện Ảnh (ngày, vị trí, yêu thích) chỉ được yêu cầu chép khi tạo bản sao mới và không được đảm bảo nếu kết quả lưu chưa xác minh (EXPORTED_UNVERIFIED / EXPORT_UNKNOWN).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
            .font(.subheadline)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var retryCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Muốn thử mức nén khác?")
                    .font(.subheadline.weight(.semibold))
                Text(model.canRetryOnCurrentSource
                     ? "Nén lại an toàn từ bản tạm gốc, không cần chọn lại."
                     : "Không thể thử lại sau khi đã bắt đầu lưu để tránh ghi trùng.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Đổi preset") {
                showRetrySheet = true
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.bordered)
            .disabled(!model.canRetryOnCurrentSource)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var warningAckCard: some View {
        Toggle(isOn: $model.warningAcknowledged) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tôi đã xem kết quả và cảnh báo metadata")
                    .font(.subheadline.weight(.semibold))
                Text("LocalMedia luôn lưu thành bản sao mới, không bao giờ xóa hoặc ghi đè bản gốc.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .disabled(model.busy || model.exportAttempted)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if let error = model.friendlyError {
                ErrorBannerView(error: error)
            }

            Button {
                model.savePhotos()
            } label: {
                Label("Lưu bản nén vào Ảnh", systemImage: "photo.badge.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.warningAcknowledged || model.busy || model.exportAttempted)

            Button {
                onRequestFilesExport()
            } label: {
                Label("Lưu bản nén vào Tệp cục bộ", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!model.warningAcknowledged || model.busy || model.exportAttempted)

            Button(role: .cancel) {
                onDismiss()
            } label: {
                Text(result.hasSavings ? "Bỏ qua / Đóng" : "Giữ bản gốc & Đóng")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(model.busy)

            if model.exportAttempted && model.phase != .saving {
                Text("Đã thực hiện 1 lần lưu cho mục này. Hãy kiểm tra Ảnh/Tệp trước khi thử lại ở lượt mới.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.bottom, 16)
    }

    private func fieldColor(_ state: FieldState) -> Color {
        switch state {
        case .preserved: .green
        case .transformed: .blue
        case .unsupported, .unverified: .orange
        case .missing: .secondary
        }
    }
}

private struct MediaPreviewPane: View {
    let url: URL
    let isVideo: Bool
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if isVideo {
                VideoPlayer(player: player)
                    .onAppear {
                        player = AVPlayer(url: url)
                    }
                    .onDisappear {
                        player?.pause()
                        player = nil
                    }
            } else if let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.6))
                    Text("Không thể hiển thị xem trước")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
    }
}

struct FullScreenImageViewer: View {
    let url: URL
    let label: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image = UIImage(contentsOfFile: url.path) {
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(scale)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        scale = min(5.0, max(1.0, lastScale * value))
                                    }
                                    .onEnded { _ in
                                        lastScale = scale
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation {
                                    if scale > 1.01 {
                                        scale = 1.0
                                        lastScale = 1.0
                                    } else {
                                        scale = 2.5
                                        lastScale = 2.5
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Text("Không thể mở ảnh")
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color.black.opacity(0.85), for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

private struct RetryPresetSheet: View {
    @Binding var preset: Preset
    @Binding var hint: ContentHint
    let isVideo: Bool
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Chọn mức nén mới") {
                    ForEach(Preset.allCases) { p in
                        Button {
                            preset = p
                        } label: {
                            HStack(alignment: .top) {
                                Image(systemName: preset == p ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(preset == p ? Color.accentColor : Color.secondary)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.displayNameVI)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(p.shortDescriptionVI)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if isVideo {
                    Section("Gợi ý nội dung video") {
                        Picker("Loại nội dung", selection: $hint) {
                            ForEach(ContentHint.allCases) { h in
                                Text(h.displayNameVI).tag(h)
                            }
                        }
                        Text(hint.shortDescriptionVI)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("Thử lại sẽ giữ nguyên bản tạm gốc và ghi đè chỉ riêng tệp kết quả chưa lưu trong bộ nhớ tạm.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Đổi mức nén")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Nén lại") { onConfirm() }
                }
            }
        }
    }
}

struct ErrorBannerView: View {
    let error: FriendlyError

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: error.isUnverifiedOrUnsupported ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
                    .foregroundStyle(error.isUnverifiedOrUnsupported ? .orange : .red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(error.title)
                        .font(.subheadline.weight(.semibold))
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Text(error.suggestion)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            DisclosureGroup("Chi tiết kỹ thuật") {
                Text(error.technicalDetail)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
}
