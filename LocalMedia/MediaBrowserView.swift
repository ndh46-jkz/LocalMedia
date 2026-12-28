import SwiftUI
@preconcurrency import Photos
import UIKit

struct MediaBrowserView: View {
    @ObservedObject var library: PhotoLibraryModel
    let pendingCount: Int
    var manualBusy = false
    @ObservedObject var batch: AutomaticBatch
    let onQueue: ([PhotoChoice]) -> Void

    @State private var visible = true
    @State private var selectedIDs: [String] = []
    @State private var selectedMap: [String: Bool] = [:]
    @State private var previewItem: PhotoChoice?
    @State private var openBatch = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var columns: [GridItem] {
        let count = sizeClass == .regular ? 4 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 2), count: count)
    }

    private var remainingSlots: Int {
        SelectionPolicy.remainingSlots(pendingCount: pendingCount, selectedCount: selectedIDs.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            HStack {
                Picker("Trạng thái", selection: Binding(get: { library.compressionFilter }, set: { clearSelection(); library.selectCompression($0) })) { ForEach(GalleryCompressionFilter.allCases) { Text($0.title).tag($0) } }
                Picker("Sắp xếp", selection: Binding(get: { library.sortOrder }, set: { clearSelection(); library.selectSort($0) })) { ForEach(GallerySort.allCases) { Text($0.title).tag($0) } }
            }.font(.caption)
            HStack(spacing: 10) {
                Button("Chọn tất cả") {
                    selectedIDs = library.orderedIDs
                    selectedMap = Dictionary(uniqueKeysWithValues: selectedIDs.map { ($0, true) })
                    library.setSelecting(!selectedIDs.isEmpty)
                }
                .disabled(library.orderedIDs.isEmpty)
                Button("Bỏ chọn") { clearSelection() }
                    .disabled(selectedIDs.isEmpty)
                Spacer()
                if library.measuringSizes {
                    Button("Dừng quét") { library.pauseOrCancelSizeScan() }
                        .foregroundStyle(.orange)
                } else {
                    Button {
                        library.measureCurrentScopeSizes()
                    } label: {
                        Label("Quét dung lượng", systemImage: "internaldrive")
                    }
                    .disabled(library.orderedIDs.isEmpty || batch.running || manualBusy)
                }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            if let sizeMessage = library.sizeMessage {
                HStack(spacing: 8) {
                    if library.measuringSizes && library.scanTotal > 0 {
                        ProgressView(value: Double(library.scanProgress), total: Double(library.scanTotal))
                            .frame(width: 72)
                    }
                    Text(sizeMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
            if library.selectedAlbum != nil {
                Picker("Loại trong album", selection: $library.albumMedia) { ForEach(BatchMedia.allCases) { Text($0.title).tag($0) } }.onChange(of: library.albumMedia) { _ in clearSelection(); library.reloadCurrentFilter() }
            }
            if library.isLimitedAccess {
                limitedBanner
            }
            contentArea
            if !selectedIDs.isEmpty {
                selectionBar
            }
        }
        .background(Color(.systemGroupedBackground))
        .task {
            if library.authorization == .notDetermined || library.visibleItems.isEmpty {
                await library.requestAccessAndLoad()
            } else {
                library.refreshAuthorization()
            }
        }
        .onAppear { visible = true; pruneRevokedSelection() }
        .onChange(of: batch.running) { running in library.setSelecting(running || !selectedIDs.isEmpty) }
        .onDisappear {
            visible = false
            library.cancelAllThumbnails()
        }
        .onChange(of: library.libraryRevision) { _ in
            if visible { pruneRevokedSelection() }
        }
        .sheet(item: $previewItem) { item in
            PhotoAssetPreviewSheet(choice: item, library: library)
        }
        .navigationDestination(isPresented: $openBatch) {
            AutomaticBatchView(batch: batch, library: library, selected: selectedIDs)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            if library.filter == .albums && library.selectedAlbum != nil {
                Button {
                    clearSelection(); library.closeAlbum()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Album")
                    }
                    .font(.subheadline.weight(.semibold))
                }
                .padding(.trailing, 4)
            }

            Picker("Lọc thư viện", selection: Binding(
                get: { library.filter },
                set: { clearSelection(); library.selectFilter($0) }
            )) {
                ForEach(LibraryFilter.allCases) { f in
                    Text(f.titleVI).tag(f)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private var limitedBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "photo.badge.plus")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Đang dùng quyền truy cập giới hạn")
                    .font(.subheadline.weight(.semibold))
                Text("Chỉ hiển thị các mục bạn đã cho phép. Nhấn để chọn thêm ảnh/video cục bộ.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Chọn thêm") {
                library.presentLimitedPicker()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(12)
        .background(Color.orange.opacity(0.10))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var contentArea: some View {
        if !library.isAuthorizedOrLimited {
            deniedView
        } else if library.filter == .albums && library.selectedAlbum == nil {
            albumListView
        } else if library.visibleItems.isEmpty && !library.isLoading {
            emptyLibraryView
        } else {
            gridView
        }
    }

    private var deniedView: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text("Chưa có quyền truy cập Ảnh")
                    .font(.headline)
                Text("Nén hoàn toàn trên thiết bị. Có thể tải bản gốc từ iCloud khi cần. Bạn có thể cấp quyền giới hạn hoặc toàn bộ trong Cài đặt.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("Cấp quyền") {
                        Task { await library.requestAccessAndLoad() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Mở Cài đặt") {
                        library.openAppSettings()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(28)
        }
    }

    private var emptyLibraryView: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "tray")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("Không có mục nào")
                    .font(.headline)
                Text(library.isLimitedAccess
                     ? "Chưa có ảnh/video phù hợp trong danh sách quyền giới hạn."
                     : "Không tìm thấy ảnh hoặc video được cấp quyền cho bộ lọc hiện tại.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if library.isLimitedAccess {
                    Button("Chọn thêm ảnh") {
                        library.presentLimitedPicker()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(28)
        }
    }

    private var albumListView: some View {
        List {
            if library.albums.isEmpty {
                Text("Chưa có album nào có thể truy cập.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.albums) { album in
                    Button {
                        clearSelection(); library.openAlbum(album)
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.stack")
                                .foregroundStyle(.tint)
                            Text(album.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(album.count)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(album.title), \(album.count) mục")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var gridView: some View {
        let ranks = Dictionary(uniqueKeysWithValues: selectedIDs.enumerated().map { ($0.element, $0.offset + 1) })
        return ScrollView {
            if let album = library.selectedAlbum {
                HStack {
                    Text(album.title)
                        .font(.headline)
                    Spacer()
                    Text("\(library.totalCount) mục")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            } else {
                HStack {
                    Text("\(library.totalCount) mục được cấp quyền")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Thumbnail cục bộ (chưa kiểm chứng bản gốc)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(library.visibleItems) { item in
                    let isSelected = selectedMap[item.id] != nil
                    let orderIndex = ranks[item.id]
                    PhotoGridCell(
                        choice: item,
                        library: library,
                        isSelected: isSelected,
                        selectionOrder: orderIndex,
                        onTap: { toggleSelection(item) },
                        onPreview: { previewItem = item }
                    )
                    .id("\(item.id)-\(library.libraryRevision)")
                    .onAppear {
                        if item.id == library.visibleItems.last?.id && library.hasMorePages {
                            library.loadNextPage()
                        }
                    }
                }
            }
            .padding(.bottom, selectedIDs.isEmpty ? 20 : 88)

            if library.hasMorePages {
                Button("Tải thêm (\(library.totalCount - library.visibleItems.count) mục còn lại)") {
                    library.loadNextPage()
                }
                .font(.subheadline.weight(.medium))
                .padding(.vertical, 14)
            }
        }
    }

    private var selectionBar: some View {
        let canManual = selectedIDs.count + pendingCount <= SelectionPolicy.maxQueueCount
        return VStack(spacing: 8) {
            HStack {
                Text("Đã chọn \(selectedIDs.count) mục")
                    .font(.subheadline.weight(.semibold))
                if selectedIDs.count >= 50 {
                    Text("· số lượng lớn (Nén tự động)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if !canManual {
                    Text("· dùng Nén tự động (>20)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Bỏ chọn") {
                    clearSelection()
                }
                .font(.caption.weight(.medium))
            }
            HStack(spacing: 10) {
                Button {
                    CompressionPreferences.shared.setMode("manual")
                    let ordered = library.choices(for: selectedIDs)
                    clearSelection()
                    onQueue(ordered)
                } label: {
                    Text("Nén từng mục")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canManual || batch.running || manualBusy)

                Button {
                    CompressionPreferences.shared.setMode("auto")
                    openBatch = true
                } label: {
                    Text("Nén tự động (\(selectedIDs.count))")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(batch.running || manualBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func clearSelection() { selectedIDs = []; selectedMap = [:]; library.setSelecting(false) }
    private func pruneRevokedSelection() {
        var idsToCheck = selectedIDs
        if let activePreviewID = previewItem?.id, !idsToCheck.contains(activePreviewID) {
            idsToCheck.append(activePreviewID)
        }
        guard !idsToCheck.isEmpty else { return }
        let granted = library.grantedAssetIDs(among: idsToCheck)
        if !selectedIDs.isEmpty {
            let kept = PhotoLibraryModel.pruneSelection(selectedIDs, grantedIDs: granted)
            if kept.count != selectedIDs.count {
                let keptSet = Set(kept)
                selectedIDs = kept
                library.setSelecting(!kept.isEmpty)
                selectedMap = selectedMap.filter { keptSet.contains($0.key) }
            }
        }
        if let activePreviewID = previewItem?.id, !granted.contains(activePreviewID) {
            previewItem = nil
        }
    }

    private func toggleSelection(_ item: PhotoChoice) {
        if selectedMap[item.id] != nil {
            selectedMap.removeValue(forKey: item.id)
            selectedIDs.removeAll { $0 == item.id }
            library.setSelecting(!selectedIDs.isEmpty)
            return
        }
        selectedMap[item.id] = true
        library.setSelecting(true)
        selectedIDs.append(item.id)
    }
}

private struct PhotoGridCell: View {
    let choice: PhotoChoice
    let library: PhotoLibraryModel
    let isSelected: Bool
    let selectionOrder: Int?
    let onTap: () -> Void
    let onPreview: () -> Void

    @ObservedObject private var index = CompressionIndex.shared
    @State private var thumbnail: UIImage?
    @State private var thumbnailTicket: UUID?
    @State private var isCloudOnly = false

    private var isVideo: Bool { choice.asset.mediaType == .video }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            ZStack(alignment: .topTrailing) {
                Button(action: onTap) {
                    ZStack {
                        Color(.secondarySystemFill)
                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(width: side, height: side)
                                .clipped()
                        } else if isCloudOnly {
                            VStack(spacing: 4) {
                                Image(systemName: "icloud.slash")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                Text("iCloud")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: isVideo ? "video" : "photo")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                        }

                        if isSelected {
                            Color.accentColor.opacity(0.24)
                        }
                    }
                    .frame(width: side, height: side)
                    .clipped()
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        onPreview()
                    } label: {
                        Label("Xem trước", systemImage: "eye")
                    }
                    Button {
                        onTap()
                    } label: {
                        Label(isSelected ? "Bỏ chọn" : "Chọn mục này", systemImage: isSelected ? "minus.circle" : "checkmark.circle")
                    }
                }

                VStack(alignment: .leading) {
                    if let preset = index.record(for: choice.asset)?.preset { Text(preset.displayNameVI).font(.system(size: 9, weight: .semibold)).padding(3).background(.black.opacity(0.65), in: Capsule()).foregroundStyle(.white) }
                    Spacer()
                    HStack { Spacer(); Text(index.record(for: choice.asset).map { UIFormat.bytes($0.bytes) } ?? "?").font(.system(size: 9)).padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white) }
                }.padding(.leading, 3).padding(.top, 32).allowsHitTesting(false)
                // Selection checkmark badge
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.black.opacity(0.35))
                        .frame(width: 24, height: 24)
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 1.5)
                        .frame(width: 24, height: 24)
                    if let order = selectionOrder {
                        Text("\(order)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(6)
                .allowsHitTesting(false)

                // Video duration badge (bottom-left)
                if isVideo {
                    VStack {
                        Spacer()
                        HStack {
                            HStack(spacing: 3) {
                                Image(systemName: "video.fill")
                                    .font(.system(size: 9))
                                Text(UIFormat.duration(choice.asset.duration))
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            Spacer()
                        }
                        .padding(5)
                    }
                    .allowsHitTesting(false)
                }

                // Cloud-only small indicator (bottom-right)
                if isCloudOnly && thumbnail != nil {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "icloud.slash")
                                .font(.caption2)
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.6), in: Circle())
                        }
                        .padding(5)
                    }
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                let scale = UIScreen.main.scale
                let px = CGSize(width: max(80, side * scale), height: max(80, side * scale))
                if let thumbnailTicket { library.cancelThumbnail(ticket: thumbnailTicket) }
                thumbnailTicket = library.requestThumbnail(for: choice, targetSize: px) { image, inCloud in
                    if let image { self.thumbnail = image }
                    self.isCloudOnly = inCloud
                }
            }
            .onDisappear {
                if let thumbnailTicket { library.cancelThumbnail(ticket: thumbnailTicket) }
                thumbnailTicket = nil
                thumbnail = nil
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Chạm để chọn hoặc bỏ chọn; nhấn giữ để xem trước.")
    }

    private var accessibilityLabel: String {
        let kind = isVideo ? "Video dài \(UIFormat.duration(choice.asset.duration))" : "Ảnh"
        let dim = "\(choice.asset.pixelWidth) nhân \(choice.asset.pixelHeight)"
        let sel = isSelected ? ", đã chọn" : ""
        let cloud = isCloudOnly ? ", bản gốc chưa xác minh cục bộ" : ""
        return "\(kind), \(dim)\(sel)\(cloud)"
    }
}

struct PhotoAssetPreviewSheet: View {
    let choice: PhotoChoice
    let library: PhotoLibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var thumbnailTicket: UUID?
    @State private var isCloudOnly = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ZStack {
                    Color.black
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    } else if isCloudOnly {
                        VStack(spacing: 8) {
                            Image(systemName: "icloud.slash")
                                .font(.largeTitle)
                                .foregroundStyle(.white.opacity(0.8))
                            Text("Không có bản đầy đủ trên máy")
                                .foregroundStyle(.white)
                                .font(.subheadline)
                        }
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 6) {
                    Text(choice.asset.mediaType == .video ? "Video" : "Ảnh")
                        .font(.headline)
                    Text("Kích thước: \(UIFormat.dimensions(width: choice.asset.pixelWidth, height: choice.asset.pixelHeight))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if choice.asset.mediaType == .video {
                        Text("Thời lượng: \(UIFormat.duration(choice.asset.duration))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let date = choice.asset.creationDate {
                        Text("Ngày tạo: \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
            .padding()
            .navigationTitle("Xem trước")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .onAppear {
            loadPreview()
        }
        .onChange(of: library.libraryRevision) { _ in
            image = nil
            loadPreview()
        }
        .onDisappear {
            if let thumbnailTicket { library.cancelThumbnail(ticket: thumbnailTicket) }
        }
    }

    private func loadPreview() {
        let size = CGSize(width: 900, height: 900)
        if let thumbnailTicket { library.cancelThumbnail(ticket: thumbnailTicket) }
        thumbnailTicket = library.requestThumbnail(for: choice, targetSize: size, deliveryMode: .highQualityFormat) { img, inCloud in
            if let img { self.image = img }
            self.isCloudOnly = inCloud
        }
    }
}
