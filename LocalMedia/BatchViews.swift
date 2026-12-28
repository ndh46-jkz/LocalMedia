import SwiftUI
@preconcurrency import Photos

struct CompressionSettingsView: View {
    @ObservedObject var preferences = CompressionPreferences.shared
    var body: some View {
        Form {
            Section("Tiết kiệm tối thiểu sau nén") {
                ForEach(Preset.allCases) { preset in
                    Stepper("\(preset.displayNameVI): \(preferences.threshold(preset))%", value: Binding(get: { preferences.threshold(preset) }, set: { preferences.setThreshold($0, preset: preset) }), in: 0...100, step: 5)
                }
                Button("Khôi phục 15 / 30 / 45 / 60%") { preferences.resetThresholds() }
                Text("Chỉ đánh giá sau encoding. Không thay đổi chất lượng hoặc nén lại để đạt ngưỡng.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Tải bản gốc iCloud") {
                Toggle("Tự tải mục đã chọn khi cần", isOn: Binding(
                    get: { preferences.cloudAutoDownload() },
                    set: { preferences.setCloudAutoDownload($0) }
                ))
                Text("Chỉ áp dụng cho đúng ảnh/video bạn chọn nén. Thumbnail và Quét dung lượng không bao giờ tải iCloud.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }.navigationTitle("Cài đặt nén")
    }
}

struct AutomaticBatchView: View {
    @ObservedObject var batch: AutomaticBatch
    @ObservedObject var library: PhotoLibraryModel
    @ObservedObject private var preferences = CompressionPreferences.shared
    let selected: [String]
    @State private var reviewItem: PhotoChoice?
    @State private var scope: Int = 0
    @State private var scopeInitialized = false
    @State private var media: BatchMedia = .both
    @State private var preset: Preset = CompressionPreferences.shared.lastBatchPreset()
    @State private var action: BatchAction = CompressionPreferences.shared.lastBatchAction()
    @State private var cloud: Bool = CompressionPreferences.shared.cloudAutoDownload()
    @AppStorage("download.wifiOnly") private var wifi = true
    @State private var showAdvanced = false
    @State private var confirmLarge = false
    @State private var confirmDelete = false
    @State private var snapshot: [String] = []
    @State private var chosen = Set<String>()

    private var canConfigureNewSession: Bool {
        !batch.running && (batch.session == nil || batch.session?.ended == true)
    }

    private var liveCandidateIDs: [String] {
        if scope == 2 && library.selectedAlbum == nil { return [] }
        return library.snapshotIDs(selected: scope == 0 ? selected : nil, uncompressedOnly: true, media: media)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if batch.session == nil, let message = batch.message {
                    Section { Text(message).font(.subheadline) }
                }
                if let session = batch.session {
                    let eligible = session.eligibleIDs
                    Section("Phiên \(session.configuration.preset.displayNameVI) · ngưỡng \(session.configuration.threshold)%") {
                        ProgressView(value: Double(session.processed), total: Double(max(1, session.items.count)))
                        Text("\(session.processed)/\(session.items.count) · đã lưu \(session.saved)")
                            .font(.subheadline.weight(.semibold))
                        Text("Dưới ngưỡng: \(session.items.filter { $0.state == .low }.count) · bỏ qua: \(session.items.filter { $0.state == .skipped }.count) · lỗi/cần kiểm tra: \(session.items.filter { $0.state == .failed || $0.state == .needsReview }.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(batch.awaitingPause ? "Đang tạm dừng… Hoàn tất mục hiện tại tại điểm an toàn." : batch.phase)
                            .font(.caption)
                        if let message = batch.message {
                            Text(message).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Section("Dung lượng theo trạng thái đã xác minh") {
                        Text("Có thể tiết kiệm: \(UIFormat.bytes(session.potential))")
                        Text("Giảm ròng các mục đã thay thế: \(UIFormat.bytes(session.replacedSavings))")
                        Text("Phát sinh khi giữ cả hai: \(UIFormat.bytes(session.addedBytes))")
                        Text("Không đồng nghĩa đã giải phóng dung lượng vật lý: Đã xóa gần đây và iCloud có thể còn giữ dữ liệu.").font(.caption).foregroundStyle(.secondary)
                    }
                    if !batch.running && session.ended && session.configuration.action != .copy {
                        Section("\(session.saved) bản nén đã lưu; \(eligible.count) nguồn đủ điều kiện xác minh lại") {
                            if session.configuration.action == .review {
                                ForEach(session.items.filter { eligible.contains($0.id) }) { item in
                                    Toggle("Mục \((session.items.firstIndex(where: { $0.id == item.id }) ?? 0) + 1) · \(UIFormat.bytes(item.sourceBytes ?? 0)) → \(UIFormat.bytes(item.outputBytes ?? 0))", isOn: Binding(get: { chosen.contains(item.id) }, set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } }))
                                    if let id = item.outputID {
                                        Button("Xem bản nén") { if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject { reviewItem = PhotoChoice(asset: asset) } }
                                    }
                                }
                            }
                            Button("Xóa các bản gốc đủ điều kiện", role: .destructive) { confirmDelete = true }
                            Button("Giữ cả hai bản") { chosen = []; batch.message = "Đã chọn giữ cả hai bản; không yêu cầu xóa nguồn." }
                            if session.items.contains(where: { $0.deletion == .uncertain }) { Button("Xác minh lại trạng thái xóa chưa rõ") { batch.recheckDeletion() } }
                        }
                    }
                }
                if canConfigureNewSession {
                    Section("Thiết lập phiên nén tự động") {
                        if batch.session != nil {
                            Text("Phiên mới sẽ thay thế tổng kết hiện tại. Hoàn tất duyệt/xóa nguồn trước nếu cần.").font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Phạm vi", selection: $scope) {
                            Text("Đã chọn (\(selected.count))").tag(0)
                            Text("Chưa nén hiện tại").tag(1)
                            if library.selectedAlbum != nil {
                                Text("Album đang xem").tag(2)
                            }
                        }
                        Picker("Media", selection: $media) {
                            ForEach(BatchMedia.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Mức nén", selection: $preset) {
                            ForEach(Preset.allCases) { Text($0.displayNameVI).tag($0) }
                        }
                        .onChange(of: preset) { preferences.setBatchPreset($0) }
                        HStack {
                            Text("Ngưỡng tiết kiệm")
                            Spacer()
                            Text("\(preferences.threshold(preset))%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Picker("Sau nén", selection: $action) {
                            ForEach(BatchAction.allCases) { Text($0.title).tag($0) }
                        }
                        .onChange(of: action) { preferences.setBatchAction($0) }
                    }

                    Section {
                        DisclosureGroup("Tùy chọn iCloud & ngưỡng", isExpanded: $showAdvanced) {
                            Toggle("Tự tải bản gốc đã chọn từ iCloud", isOn: $cloud)
                                .onChange(of: cloud) { preferences.setCloudAutoDownload($0) }
                            Toggle("Chỉ tải qua Wi-Fi (best-effort)", isOn: $wifi)
                            NavigationLink("Chỉnh ngưỡng 15 / 30 / 45 / 60%") { CompressionSettingsView() }
                            Text("Bản nén đạt ngưỡng được lưu trong khi chạy. Xóa nguồn luôn là quyết định sau phiên; không giữ hàng loạt tệp tạm.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            bottomActionBar
        }
        .navigationTitle("Nén tự động")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !scopeInitialized {
                scopeInitialized = true
                if !selected.isEmpty {
                    scope = 0
                } else if library.selectedAlbum != nil {
                    scope = 2
                } else {
                    scope = 1
                }
            }
            library.setSelecting(true)
        }
        .onDisappear { library.setSelecting(batch.running || !selected.isEmpty) }
        .sheet(item: $reviewItem) { PhotoAssetPreviewSheet(choice: $0, library: library) }
        .confirmationDialog("Nén số lượng lớn (\(snapshot.count) mục)", isPresented: $confirmLarge, titleVisibility: .visible) {
            Button("Vẫn tiếp tục") { begin() }
            Button("Quay lại", role: .cancel) {}
        } message: {
            Text("Phiên có từ 50 mục trở lên có thể chạy lâu, nóng máy và hao pin. Nên cắm sạc và giữ ứng dụng mở; có thể tạm dừng bất cứ lúc nào.")
        }
        .confirmationDialog("Xóa nguồn đã có bản nén được xác minh?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Xác minh lại và yêu cầu iOS xóa", role: .destructive) {
                batch.deleteOriginals(batch.session?.configuration.action == .review ? chosen : (batch.session?.eligibleIDs ?? []))
            }
            Button("Giữ cả hai", role: .cancel) {}
        } message: {
            Text("Chỉ xóa nguồn có bản nén đạt ngưỡng, đã lưu và xác minh lại. Nếu bật iCloud Photos, việc xóa có thể đồng bộ sang thiết bị khác. Không xóa vĩnh viễn hoặc can thiệp Đã xóa gần đây.")
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 8) {
            if batch.running {
                HStack(spacing: 10) {
                    Button {
                        batch.pause()
                    } label: {
                        Label("Tạm dừng", systemImage: "pause.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(batch.awaitingPause)

                    Button(role: .destructive) {
                        batch.end()
                    } label: {
                        Text("Kết thúc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else if let session = batch.session, !session.ended {
                HStack(spacing: 10) {
                    Button {
                        batch.resume()
                    } label: {
                        Label("Tiếp tục phiên", systemImage: "play.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button(role: .destructive) {
                        batch.end()
                    } label: {
                        Text("Kết thúc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else {
                let count = liveCandidateIDs.count
                Button {
                    snapshot = liveCandidateIDs
                    if snapshot.count >= 50 { confirmLarge = true } else { begin() }
                } label: {
                    Label(
                        count > 0 ? "Bắt đầu nén tự động (\(count) mục)" : "Không có mục phù hợp",
                        systemImage: "bolt.circle.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(count == 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func begin() {
        guard !snapshot.isEmpty else {
            batch.message = "Không có mục chưa được nhận diện phù hợp trong phạm vi này."
            return
        }
        preferences.setMode("auto")
        batch.start(ids: snapshot, configuration: BatchConfiguration(preset: preset, threshold: preferences.threshold(preset), action: action, cloud: cloud, wifiOnly: wifi))
    }
}
