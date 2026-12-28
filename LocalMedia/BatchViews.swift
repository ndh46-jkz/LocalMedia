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
            }
        }.navigationTitle("Ngưỡng tiết kiệm")
    }
}
struct AutomaticBatchView: View {
    @ObservedObject var batch: AutomaticBatch
    @ObservedObject var library: PhotoLibraryModel
    @ObservedObject private var preferences = CompressionPreferences.shared
    let selected: [String]
    @State private var reviewItem: PhotoChoice?
    @State private var scope = 0
    @State private var media: BatchMedia = .both
    @State private var preset: Preset = .extreme
    @State private var action: BatchAction = .replace
    @State private var cloud = false
    @AppStorage("download.wifiOnly") private var wifi = true
    @State private var confirmLarge = false
    @State private var confirmDelete = false
    @State private var snapshot: [String] = []
    @State private var chosen = Set<String>()
    var body: some View {
        Form {
            if batch.session == nil, let message = batch.message { Text(message) }
            if let session = batch.session {
                let eligible = session.eligibleIDs
                Section("Phiên \(session.configuration.preset.displayNameVI) · ngưỡng \(session.configuration.threshold)%") {
                    ProgressView(value: Double(session.processed), total: Double(max(1, session.items.count)))
                    Text("\(session.processed)/\(session.items.count) · đã lưu \(session.saved)")
                    Text("Dưới ngưỡng: \(session.items.filter { $0.state == .low }.count) · bỏ qua: \(session.items.filter { $0.state == .skipped }.count) · lỗi/cần kiểm tra: \(session.items.filter { $0.state == .failed || $0.state == .needsReview }.count)")
                    Text(batch.awaitingPause ? "Đang tạm dừng… Hoàn tất mục hiện tại tại điểm an toàn." : batch.phase)
                    if let message = batch.message { Text(message) }
                    if batch.running { Button("Tạm dừng") { batch.pause() }.disabled(batch.awaitingPause) }
                    else if !session.ended { Button("Tiếp tục đúng phiên") { batch.resume() } }
                    Button("Kết thúc phiên") { batch.end() }.disabled(batch.running && session.ended)
                }
                Section("Dung lượng theo trạng thái đã xác minh") {
                    Text("Có thể tiết kiệm: \(UIFormat.bytes(session.potential))")
                    Text("Giảm ròng các mục đã thay thế: \(UIFormat.bytes(session.replacedSavings))")
                    Text("Phát sinh khi giữ cả hai: \(UIFormat.bytes(session.addedBytes))")
                    Text("Không đồng nghĩa đã giải phóng dung lượng vật lý: Đã xóa gần đây và iCloud có thể còn giữ dữ liệu.").font(.caption)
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
            if !batch.running && (batch.session == nil || batch.session?.ended == true) {
                Section("Phiên mới") {
                    if batch.session != nil { Text("Phiên mới sẽ thay thế tổng kết hiện tại. Hoàn tất duyệt/xóa nguồn trước; nếu chưa xóa, cả hai bản vẫn được giữ.").font(.caption) }
                    Picker("Phạm vi", selection: $scope) { Text("Đã chọn").tag(0); Text("Chưa nén trong phạm vi hiện tại").tag(1); Text("Album đang xem").tag(2) }
                    Picker("Media", selection: $media) { ForEach(BatchMedia.allCases) { Text($0.title).tag($0) } }
                    Picker("Preset cố định", selection: $preset) { ForEach(Preset.allCases) { Text($0.displayNameVI).tag($0) } }
                    Text("Ngưỡng: \(preferences.threshold(preset))%")
                    Picker("Sau nén", selection: $action) { ForEach(BatchAction.allCases) { Text($0.title).tag($0) } }
                    Toggle("Cho phép tải từng bản gốc từ iCloud", isOn: $cloud)
                    Toggle("Chỉ Wi-Fi (theo giới hạn PhotoKit hiện có)", isOn: $wifi)
                    Text("Bản nén đạt ngưỡng được lưu trong khi chạy. Xóa nguồn luôn là quyết định sau phiên; không giữ hàng loạt tệp tạm.")
                    Button("Bắt đầu nén tự động") {
                        snapshot = library.snapshotIDs(selected: scope == 0 ? selected : nil, uncompressedOnly: true, media: media)
                        if scope == 2 && library.selectedAlbum == nil { snapshot = [] }
                        if snapshot.count >= 50 { confirmLarge = true } else { begin() }
                    }
                }
            }
            NavigationLink("Cài đặt ngưỡng") { CompressionSettingsView() }
        }.navigationTitle("Nén tự động")
            .onAppear { library.setSelecting(true) }
            .onDisappear { library.setSelecting(batch.running || !selected.isEmpty) }
            .sheet(item: $reviewItem) { PhotoAssetPreviewSheet(choice: $0, library: library) }
            .confirmationDialog("Nén số lượng lớn", isPresented: $confirmLarge, titleVisibility: .visible) {
                Button("Vẫn tiếp tục") { begin() }; Button("Quay lại", role: .cancel) {}
            } message: {
                Text("Bạn đang chuẩn bị nén số lượng lớn media. Quá trình có thể kéo dài, làm nóng thiết bị và tiêu hao pin. Nên cắm sạc và giữ ứng dụng mở. Nếu dừng giữa chừng, thư viện có thể tạm thời chứa cả bản gốc và bản nén.")
            }
            .confirmationDialog("Xóa nguồn đã có bản nén được xác minh?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Xác minh lại và yêu cầu iOS xóa", role: .destructive) {
                    batch.deleteOriginals(batch.session?.configuration.action == .review ? chosen : (batch.session?.eligibleIDs ?? []))
                }; Button("Giữ cả hai", role: .cancel) {}
            } message: { Text("Chỉ xóa nguồn có bản nén đạt ngưỡng, đã lưu và xác minh lại. Nếu bật iCloud Photos, việc xóa có thể đồng bộ sang thiết bị khác. Không xóa vĩnh viễn hoặc can thiệp Đã xóa gần đây.") }
    }
    private func begin() {
        guard !snapshot.isEmpty else { batch.message = "Không có mục chưa được nhận diện phù hợp trong phạm vi này."; return }
        batch.start(ids: snapshot, configuration: BatchConfiguration(preset: preset, threshold: preferences.threshold(preset), action: action, cloud: cloud, wifiOnly: wifi))
    }
}
