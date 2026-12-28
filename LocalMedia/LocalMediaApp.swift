import SwiftUI
import UniformTypeIdentifiers
import AVKit
@preconcurrency import Photos

enum HomeTab: String, CaseIterable, Identifiable {
    case photos = "photos"
    case files = "files"
    var id: String { rawValue }
    var titleVI: String {
        switch self {
        case .photos: "Thư viện ảnh"
        case .files: "Tệp"
        }
    }
}

@main struct LocalMediaApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
        }
    }
}

struct HomeView: View {
    @StateObject private var model = Coordinator()
    @StateObject private var library = PhotoLibraryModel()
    @StateObject private var batch = AutomaticBatch()
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: HomeTab = .photos
    @State private var pickerRequest: DocumentPickerRequest?
    @State private var confirmExtreme = false
    @State private var confirmBatchReplacement = false
    @State private var showPrivacySheet = false
    @State private var transferredBatchIDs: [String] = []
    @State private var showTransferredBatch = false

    var body: some View {
        NavigationStack {
            Group {
                if let result = model.result {
                    ResultReviewView(
                        model: model,
                        result: result,
                        onRequestFilesExport: { pickerRequest = DocumentPickerRequest(kind: .destination) },
                        onDismiss: {
                            model.lastSavedMessage = nil
                            model.release()
                        }
                    )
                } else if model.source != nil {
                    CompressionSetupView(
                        model: model,
                        onStartTap: handleStartTap,
                        onCloseTap: { model.release() }
                    )
                } else {
                    mainPickerView
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { NavigationLink { CompressionSettingsView() } label: { Image(systemName: "gearshape") } }
                if model.result == nil && model.source == nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showPrivacySheet = true
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .accessibilityLabel("Quyền riêng tư và chẩn đoán cục bộ")
                    }
                }
            }
            .onChange(of: model.preset) { _ in model.planText = ""; model.planSummary = nil }
            .onChange(of: model.imageOutputFormat) { _ in model.planText = ""; model.planSummary = nil }
            .onChange(of: model.hint) { _ in model.planText = ""; model.planSummary = nil }
            .onChange(of: scenePhase) { phase in
                if phase != .active {
                    batch.background()
                    model.background()
                } else {
                    library.refreshAuthorization()
                    library.refreshVisibleThumbnails()
                }
            }
            .confirmationDialog(
                "Xác nhận dùng mức Nén mạnh",
                isPresented: $confirmExtreme,
                titleVisibility: .visible
            ) {
                Button("Tiếp tục nén mạnh", role: .destructive) { model.startCompression() }
                Button("Chọn mức khác", role: .cancel) {}
            } message: {
                Text("Mức Nén mạnh là nén có mất dữ liệu cao và có thể làm giảm rõ độ nét chữ và chi tiết chuyển động.")
            }
            .confirmationDialog("Thay thế \(model.replacementCopies.count) bản gốc đã có bản nén?", isPresented: $confirmBatchReplacement, titleVisibility: .visible) {
                Button("Xác minh và yêu cầu xóa các bản gốc này", role: .destructive) { model.replaceSavedCopies() }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Chỉ áp dụng cho bản nén đã xem, lưu và xác minh trong phiên này. Mục chưa xử lý, lỗi, không tiết kiệm hoặc không xác minh lại được sẽ không bị xóa. iOS sẽ hỏi quyền xóa.")
            }
            .sheet(isPresented: $showPrivacySheet) {
                PrivacyDiagnosticsSheet()
            }
            .navigationDestination(isPresented: $showTransferredBatch) {
                AutomaticBatchView(batch: batch, library: library, selected: transferredBatchIDs)
            }
        }
        .background(DocumentPickerBridge(request: $pickerRequest, onSelection: { kind, urls in
            switch kind {
            case .input: model.enqueueFiles(urls)
            case .destination: if let folder = urls.first { model.saveFiles(folder) }
            }
        }, onFailure: { issue in
            model.stage = issue.localizedDescription
            model.friendlyError = ErrorPresenter.map(issue.localizedDescription)
        }).frame(width: 0, height: 0))
    }

    private var mainPickerView: some View {
        VStack(spacing: 0) {
            // Subtle offline status & saved confirmation banner
            if let saved = model.lastSavedMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text(saved)
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button {
                        model.lastSavedMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Ẩn thông báo")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.green.opacity(0.12))
            }

            if let error = model.friendlyError {
                VStack(spacing: 6) {
                    ErrorBannerView(error: error)
                    HStack {
                        Spacer()
                        Button("Ẩn") { model.resetError() }
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            if !model.replacementCopies.isEmpty {
                Button(role: .destructive) { confirmBatchReplacement = true } label: {
                    Label("Thay thế \(model.replacementCopies.count) bản gốc đã lưu bản nén", systemImage: "arrow.triangle.2.circlepath")
                }.buttonStyle(.bordered).padding(.horizontal).disabled(model.busy)
            }
            if model.cloudChoice != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tải bản gốc đã chọn từ iCloud?").font(.headline)
                    Text("Ảnh báo cần truy cập mạng. Chỉ tải mục đã chọn sau khi bạn đồng ý. Nén và kiểm tra vẫn trên thiết bị.").font(.caption)
                    Toggle("Chỉ tải qua Wi-Fi", isOn: $model.downloadWiFiOnly)
                    Text("Khi bật, ứng dụng kiểm tra Wi-Fi và hủy yêu cầu nếu phát hiện đổi mạng. PhotoKit không có khóa cấm dữ liệu di động riêng cho từng yêu cầu.").font(.caption2).foregroundStyle(.secondary)
                    HStack {
                        Button("Tải bản gốc") { model.confirmCloudDownload() }.buttonStyle(.borderedProminent)
                        Button("Bỏ qua") { model.dismissCloudChoice() }.buttonStyle(.bordered)
                    }
                }.padding(14).background(Color(.secondarySystemBackground))
            }
            if model.busy {
                HStack(spacing: 10) {
                    if let progress = model.downloadProgress { ProgressView(value: progress).frame(width: 60) } else { ProgressView() }
                    Text(model.stage)
                        .font(.subheadline)
                    Spacer()
                    Button("Hủy") { model.cancel() }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
            }

            if batch.running || (batch.session != nil && batch.session?.ended == false) {
                HStack(spacing: 10) {
                    Image(systemName: batch.running ? "bolt.circle.fill" : "pause.circle.fill")
                        .foregroundStyle(batch.running ? Color.accentColor : Color.orange)
                    Text(batch.running ? "Phiên nén tự động đang chạy" : "Phiên nén tự động đang tạm dừng")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Mở") {
                        transferredBatchIDs = []
                        showTransferredBatch = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
            }

            if !model.pending.isEmpty {
                pendingQueueBanner
            }

            Picker("Nguồn media", selection: $selectedTab) {
                ForEach(HomeTab.allCases) { tab in
                    Text(tab.titleVI).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            if selectedTab == .photos {
                MediaBrowserView(
                    library: library,
                    pendingCount: model.pending.count,
                    manualBusy: model.busy,
                    batch: batch,
                    onQueue: { items in
                        model.enqueue(items.map { .photo($0) })
                    }
                )
            } else {
                filesTabView
            }
        }
        .navigationTitle("LocalMedia")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pendingQueueBanner: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hàng đợi: \(model.pending.count) / \(SelectionPolicy.maxQueueCount) mục")
                    .font(.caption.weight(.semibold))
                Text("Xử lý từng mục; chỉ thay thế sau khi bạn xác nhận và bản nén đã lưu được xác minh.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.queuedPhotoCount > 0 {
                Button("Sang tự động") {
                    let result = model.extractQueuedPhotoIDsForBatch()
                    transferredBatchIDs = result.photoIDs
                    if !transferredBatchIDs.isEmpty {
                        showTransferredBatch = true
                    } else {
                        model.friendlyError = ErrorPresenter.map("Không còn đọc được mục đã chọn trong Ảnh; kiểm tra quyền truy cập.")
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .disabled(model.busy || batch.running)
            }
            Button("Xóa") {
                model.clearPendingSelection()
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .disabled(model.busy)

            Button("Tiếp theo") {
                model.next()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || model.source != nil || batch.running)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private var filesTabView: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 46))
                        .foregroundStyle(.tint)
                    Text("Chọn tệp cục bộ")
                        .font(.title3.weight(.semibold))
                    Text("Hỗ trợ ảnh JPEG/HEIC/PNG (không trong suốt, tối đa 30 MP, 8-bit RGB) và video MOV/MP4 chuẩn SDR Rec.709. Không tải tệp từ đám mây.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 28)

                Button {
                    pickerRequest = DocumentPickerRequest(kind: .input)
                } label: {
                    Label("Chọn tệp trên máy", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.busy || model.source != nil || batch.running)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Xử lý cục bộ • chỉ lưu bản sao", systemImage: "wifi.slash")
                        .font(.subheadline.weight(.semibold))
                    Text("• Nén hoàn toàn trên thiết bị. Có thể tải bản gốc từ iCloud khi cần.\n• Để kiểm thử offline nghiêm ngặt, dùng mục Trên iPhone của tôi và bật Chế độ máy bay.\n• Không xóa hoặc ghi đè tệp gốc; hàng đợi tối đa 20 mục, xử lý từng mục một.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func handleStartTap() {
        if model.preset == .extreme {
            confirmExtreme = true
        } else {
            model.startCompression()
        }
    }
}

private struct CompressionSetupView: View {
    @ObservedObject var model: Coordinator
    let onStartTap: () -> Void
    let onCloseTap: () -> Void

    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sourceCard
                    presetSection
                    imageFormatSection
                    advancedSection
                    if model.busy {
                        progressCard
                    }
                    if let error = model.friendlyError {
                        ErrorBannerView(error: error)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            bottomActionBar
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Mức nén")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Đóng") { onCloseTap() }
                    .disabled(model.busy)
            }
        }
    }

    private var sourceCard: some View {
        HStack(spacing: 12) {
            Image(systemName: model.choice?.asset.mediaType == .video ? "video.fill" : "photo.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(model.sourceDescription ?? "Mục đã chọn")
                    .font(.subheadline.weight(.semibold))
                Text(model.pending.isEmpty
                     ? "Bản gốc an toàn — chỉ đọc bản tạm cục bộ."
                     : "Còn \(model.pending.count) mục trong hàng đợi sau mục này.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chọn mức nén")
                .font(.headline)
            Text("Giữ nguyên độ phân giải và FPS/VFR gốc. Tùy chọn giảm độ phân giải/FPS chưa có ở P1.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Preset.allCases) { p in
                let isSelected = model.preset == p
                Button {
                    model.preset = p
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(p.displayNameVI)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(p.badgeTextVI)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(p == .extreme ? .orange : (p == .balanced ? Color.accentColor : .secondary))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        (p == .extreme ? Color.orange : Color.accentColor).opacity(p == .extreme || p == .balanced ? 0.14 : 0.08),
                                        in: Capsule()
                                    )
                            }
                            Text(p.shortDescriptionVI)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var imageFormatSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Định dạng ảnh đầu ra", selection: $model.imageOutputFormat) {
                ForEach(ImageOutputFormat.allCases) { format in Text(format.titleVI).tag(format) }
            }.disabled(model.busy)
            Text("Áp dụng cho ảnh JPEG/HEIC. Tự động ưu tiên HEIC khi encoder hỗ trợ; giữ kích thước, hướng và profile màu. Định dạng thực tế hiển thị trong kết quả trước khi lưu. Đổi mức nén luôn đọc bản nguồn gốc.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(14).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
    private var advancedSection: some View {
        DisclosureGroup("Tùy chọn nâng cao (video)", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Gợi ý nội dung giúp điều chỉnh trần bitrate HEVC trong phạm vi P1:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Loại nội dung", selection: $model.hint) {
                    ForEach(ContentHint.allCases) { h in
                        Text(h.displayNameVI).tag(h)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.busy)

                Text(model.hint.shortDescriptionVI)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.medium))
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                Text(model.stage)
                    .font(.subheadline.weight(.medium))
                Spacer()
            }
            Text("Quá trình gồm kiểm tra cấu trúc, nén, giải mã kiểm chứng và đọc lại metadata. Không tắt ứng dụng khi đang xử lý.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var bottomActionBar: some View {
        VStack(spacing: 8) {
            if model.busy {
                if model.phase != .saving {
                    Button(role: .cancel) {
                        model.cancel()
                    } label: {
                        Label("Hủy an toàn", systemImage: "stop.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else {
                Button(action: onStartTap) {
                    Label("Bắt đầu nén", systemImage: "bolt.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

private struct PrivacyDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recordCount: Int = Diagnostics.read().count

    private var appVersionLabel: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(short) (build \(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Quyền riêng tư & offline") {
                    Text("Nén hoàn toàn trên thiết bị. Có thể tải bản gốc từ iCloud khi cần.")
                        .font(.subheadline)
                    Text("Chỉ tải bản gốc đã chọn từ iCloud Photos khi bạn xác nhận, có tiến trình và hủy. Không upload, máy chủ nén, analytics hoặc telemetry. Không ghi đè nguồn. Chỉ xóa khi bạn chọn thay thế và bản nén đã lưu được xác minh. iOS có thể đồng bộ ngoài app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Lưu ý cài đặt: LiveContainer dùng chung quyền hệ thống và không cô lập sandbox giữa các app con. Với dữ liệu riêng tư, nên cài độc lập qua SideStore.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Section("Nhật ký kỹ thuật cục bộ") {
                    Text("Giữ tối đa 50 bản ghi kỹ thuật tổng hợp (dung lượng, thời gian, mức nhiệt, số cảnh báo metadata). Không chứa tên tệp, ID ảnh, đường dẫn, GPS hay nội dung.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("Số bản ghi hiện có")
                        Spacer()
                        Text("\(recordCount)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button("Xóa nhật ký cục bộ", role: .destructive) {
                        Diagnostics.clear()
                        recordCount = Diagnostics.read().count
                    }
                    .disabled(recordCount == 0)
                }
                Section("Phiên bản") {
                    HStack {
                        Text("Phiên bản")
                        Spacer()
                        Text(appVersionLabel)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Phạm vi engine")
                        Spacer()
                        Text("P1 baseline")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Thông tin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
