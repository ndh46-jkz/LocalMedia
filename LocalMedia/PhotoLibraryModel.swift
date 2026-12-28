import SwiftUI
@preconcurrency import Photos
import PhotosUI
import UIKit
import Combine

enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case photos = "photos"
    case videos = "videos"
    case albums = "albums"

    var id: String { rawValue }
    var titleVI: String {
        switch self {
        case .all: "Tất cả"
        case .photos: "Ảnh"
        case .videos: "Video"
        case .albums: "Album"
        }
    }
}

struct AlbumSummary: Identifiable, @unchecked Sendable {
    let collection: PHAssetCollection
    let title: String
    let count: Int
    var id: String { collection.localIdentifier }
}

enum PhotoThumbnailConfig {
    /// Enforces strictly local-only thumbnail requests with zero iCloud network access.
    static func localOptions(deliveryMode: PHImageRequestOptionsDeliveryMode = .opportunistic) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = deliveryMode
        options.resizeMode = .fast
        options.isSynchronous = false
        return options
    }
}

private final class PhotoLibraryChangeBridge: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange()
    }
}

struct ThumbnailTickets {
    private(set) var generation = 0
    private(set) var active: Set<UUID> = []
    mutating func begin() -> UUID { let id = UUID(); active.insert(id); return id }
    func accepts(_ id: UUID, generation: Int) -> Bool { self.generation == generation && active.contains(id) }
    mutating func finish(_ id: UUID) { active.remove(id) }
    mutating func cancelAll() { generation += 1; active.removeAll() }
}

@MainActor final class PhotoLibraryModel: ObservableObject {
    @Published var authorization: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var filter: LibraryFilter = .all
    @Published var albums: [AlbumSummary] = []
    @Published var selectedAlbum: AlbumSummary?
    @Published var visibleItems: [PhotoChoice] = []
    @Published var totalCount: Int = 0
    @Published var isLoading = false
    @Published var compressionFilter = GalleryCompressionFilter(rawValue: UserDefaults.standard.string(forKey: "gallery.compression") ?? "all") ?? .all
    @Published var sortOrder = GallerySort(rawValue: UserDefaults.standard.string(forKey: "gallery.sort") ?? "newest") ?? .newest
    @Published var albumMedia: BatchMedia = .both
    @Published var measuringSizes = false
    @Published var sizeMessage: String?
    @Published var scanProgress: Int = 0
    @Published var scanTotal: Int = 0
    private var scanTask: Task<Void, Never>?
    private var scanCancelled = false
    private var scanStop = StopFlag()
    private(set) var scopeIDs: [String] = []
    private(set) var orderedIDs: [String] = []
    private var indexObserver: AnyCancellable?
    private var selecting = false, deferredReload = false
    init() {
        indexObserver = CompressionIndex.shared.$records.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.selecting { self.deferredReload = true } else { self.reloadCurrentFilter() }
            }
        }
    }
    func setSelecting(_ value: Bool) {
        selecting = value
        if !value && deferredReload { deferredReload = false; reloadCurrentFilter() }
    }
    func selectCompression(_ value: GalleryCompressionFilter) {
        compressionFilter = value; UserDefaults.standard.set(value.rawValue, forKey: "gallery.compression"); reloadCurrentFilter()
    }
    func selectSort(_ value: GallerySort) {
        sortOrder = value; UserDefaults.standard.set(value.rawValue, forKey: "gallery.sort"); reloadCurrentFilter()
    }
    func choices(for ids: [String]) -> [PhotoChoice] {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets = [String: PHAsset]()
        fetch.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
        return ids.compactMap { assets[$0].map(PhotoChoice.init) }
    }
    func snapshotIDs(selected: [String]? = nil, uncompressedOnly: Bool = false, media: BatchMedia = .both) -> [String] {
        let ids = selected ?? scopeIDs
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var allowed = Set<String>()
        fetch.enumerateObjects { asset, _, _ in
            if (asset.mediaType == .image || asset.mediaType == .video), media.accepts(video: asset.mediaType == .video), !uncompressedOnly || CompressionIndex.shared.record(for: asset)?.preset == nil { allowed.insert(asset.localIdentifier) }
        }
        return ids.filter { allowed.contains($0) }
    }
    func measureCurrentScopeSizes() {
        measureSizes(orderedIDs.isEmpty ? scopeIDs : orderedIDs)
    }
    func pauseOrCancelSizeScan() {
        scanCancelled = true
        scanStop.cancel()
        scanTask?.cancel()
        scanTask = nil
    }
    /// Public local-only byte count using PHAssetResourceManager streaming with network disabled.
    /// Does not use private KVC, does not download from iCloud, and does not write temp files or retain media data in RAM.
    nonisolated static func localResourceByteCount(for choice: PhotoChoice, stop: StopFlag) -> Int64? {
        let asset = choice.asset
        guard asset.mediaType == .image || asset.mediaType == .video else { return nil }
        if (try? stop.check()) == nil { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let descriptors = resources.map {
            PhotoResourceFact(role: PhotosAdapter.resourceRole($0.type), isRaw: false)
        }
        guard let index = try? PhotoResourcePolicy.select(descriptors, video: asset.mediaType == .video, facts: StructureDiagnostic()) else {
            return nil
        }
        let resource = resources[index]
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        final class ByteCounter: @unchecked Sendable {
            private let lock = NSLock()
            var total: Int64 = 0
            var failed = false
            func add(_ count: Int) { lock.lock(); total += Int64(count); lock.unlock() }
            func fail() { lock.lock(); failed = true; lock.unlock() }
            func result() -> Int64? { lock.lock(); defer { lock.unlock() }; return (!failed && total > 0) ? total : nil }
        }
        let counter = ByteCounter()
        let done = DispatchSemaphore(value: 0)
        let manager = PHAssetResourceManager.default()
        let requestID = manager.requestData(for: resource, options: options, dataReceivedHandler: { chunk in
            counter.add(chunk.count)
        }, completionHandler: { error in
            if error != nil { counter.fail() }
            done.signal()
        })
        var cancelledRequest = false
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if (try? stop.check()) == nil {
                if !cancelledRequest {
                    cancelledRequest = true
                    manager.cancelDataRequest(requestID)
                }
            }
        }
        return cancelledRequest ? nil : counter.result()
    }
    func measureSizes(_ ids: [String]) {
        guard !measuringSizes, !ids.isEmpty else { return }
        measuringSizes = true
        scanCancelled = false
        let currentStop = StopFlag()
        scanStop = currentStop
        scanProgress = 0
        scanTotal = ids.count
        sizeMessage = "Đang quét dung lượng cục bộ 0/\(ids.count)…"
        scanTask = Task {
            var lastUIUpdate = Date.distantPast
            var pendingUpdates: [(id: String, bytes: Int64, modified: Date?)] = []
            var scannedKnown = 0
            var scannedUnknown = 0
            var completedCount = 0
            for (i, id) in ids.enumerated() {
                if scanCancelled || Task.isCancelled || UIApplication.shared.applicationState != .active { break }
                if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
                    if let cached = CompressionIndex.shared.record(for: asset), cached.bytes > 0 {
                        scannedKnown += 1
                    } else {
                        let choice = PhotoChoice(asset: asset)
                        let bytes = await Task.detached(priority: .utility) {
                            PhotoLibraryModel.localResourceByteCount(for: choice, stop: currentStop)
                        }.value
                        if scanCancelled || Task.isCancelled { break }
                        if let bytes, bytes > 0 {
                            pendingUpdates.append((id: id, bytes: bytes, modified: asset.modificationDate))
                            scannedKnown += 1
                        } else {
                            scannedUnknown += 1
                        }
                    }
                }
                completedCount = i + 1
                if pendingUpdates.count >= 25 {
                    for entry in pendingUpdates {
                        CompressionIndex.shared.update(id: entry.id, bytes: entry.bytes, modified: entry.modified)
                    }
                    pendingUpdates.removeAll(keepingCapacity: true)
                }
                if completedCount == ids.count || Date().timeIntervalSince(lastUIUpdate) >= 0.3 {
                    lastUIUpdate = Date()
                    scanProgress = completedCount
                    sizeMessage = "Quét cục bộ \(completedCount)/\(ids.count) · rõ \(scannedKnown) · chưa rõ \(scannedUnknown)"
                }
            }
            for entry in pendingUpdates {
                CompressionIndex.shared.update(id: entry.id, bytes: entry.bytes, modified: entry.modified)
            }
            scanProgress = completedCount
            let wasCancelled = scanCancelled || Task.isCancelled
            measuringSizes = false
            scanTask = nil
            sizeMessage = wasCancelled
                ? "Đã dừng quét (\(completedCount)/\(ids.count)) · rõ \(scannedKnown) · giữ cache đã đọc."
                : "Hoàn tất quét: rõ \(scannedKnown) · chưa rõ \(scannedUnknown) (mục chưa rõ nằm cuối)."
            if !selecting && (sortOrder == .largest || sortOrder == .smallest) {
                reloadCurrentFilter()
            }
        }
    }
    /// Incremented whenever library permissions or contents change (including limited -> limited).
    @Published var libraryRevision: Int = 0

    let imageManager = PHCachingImageManager()
    private var fetchResult: PHFetchResult<PHAsset>?
    private var loadedCount = 0
    private let pageSize = 120
    private var activeRequests: [UUID: PHImageRequestID] = [:]
    private var requestAssets: [UUID: String] = [:]
    private var tickets = ThumbnailTickets()
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private var changeObserver: PhotoLibraryChangeBridge?



    var isAuthorizedOrLimited: Bool {
        authorization == .authorized || authorization == .limited
    }

    var isLimitedAccess: Bool {
        authorization == .limited
    }

    var hasMorePages: Bool {
        loadedCount < totalCount
    }

    func refreshAuthorization() {
        let next = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let changed = (next != authorization)
        authorization = next
        if isAuthorizedOrLimited {
            startObservingChangesIfNeeded()
            if changed {
                handleLibraryUpdated()
            }
        } else {
            stopObservingChanges()
            if changed || !visibleItems.isEmpty || !albums.isEmpty {
                clearData()
                libraryRevision += 1
            }
        }
    }

    func requestAccessAndLoad() async {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined {
            authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        } else {
            authorization = current
        }
        guard isAuthorizedOrLimited else {
            stopObservingChanges()
            clearData()
            libraryRevision += 1
            return
        }
        startObservingChangesIfNeeded()
        reloadCurrentFilter()
        libraryRevision += 1
    }

    func handleLimitedPickerCompleted() {
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard isAuthorizedOrLimited else {
            stopObservingChanges()
            clearData()
            libraryRevision += 1
            return
        }
        startObservingChangesIfNeeded()
        handleLibraryUpdated()
    }

    func handleLibraryUpdated() {
        if selecting { cancelAllThumbnails(clearCache: true); deferredReload = true; libraryRevision += 1; return }
        let ids = Array(CompressionIndex.shared.records.keys)
        if !ids.isEmpty {
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var versions = [String: Date?]()
            fetch.enumerateObjects { asset, _, _ in versions[asset.localIdentifier] = .some(asset.modificationDate) }
            CompressionIndex.shared.reconcile(versions, fullAccess: authorization == .authorized)
        }
        thumbnailCache.removeAllObjects()
        if filter == .albums {
            loadAlbums()
            if let currentAlbum = selectedAlbum {
                if let updated = albums.first(where: { $0.id == currentAlbum.id }) {
                    selectedAlbum = updated
                    reloadCurrentFilter()
                } else {
                    closeAlbum()
                }
            }
        } else {
            reloadCurrentFilter()
        }
        libraryRevision += 1
    }

    /// Revalidates only the given candidate IDs (selection + active preview) instead of enumerating the whole library.
    func grantedAssetIDs(among ids: [String]) -> Set<String> {
        guard isAuthorizedOrLimited, !ids.isEmpty else { return [] }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var granted = Set<String>()
        granted.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            granted.insert(asset.localIdentifier)
        }
        return granted
    }

    nonisolated static func pruneSelection(_ selectedIDs: [String], grantedIDs: Set<String>) -> [String] {
        selectedIDs.filter { grantedIDs.contains($0) }
    }

    func selectFilter(_ newFilter: LibraryFilter) {
        filter = newFilter
        if newFilter == .albums {
            loadAlbums()
            if selectedAlbum == nil {
                cancelAllThumbnails()
                visibleItems = []
                totalCount = 0
                loadedCount = 0
                fetchResult = nil
                return
            }
        } else {
            selectedAlbum = nil
        }
        reloadCurrentFilter()
    }

    func openAlbum(_ album: AlbumSummary) {
        selectedAlbum = album
        reloadCurrentFilter()
    }

    func closeAlbum() {
        selectedAlbum = nil
        scopeIDs = []; orderedIDs = []
        cancelAllThumbnails()
        visibleItems = []
        totalCount = 0
        loadedCount = 0
        fetchResult = nil
    }

    func reloadCurrentFilter() {
        guard isAuthorizedOrLimited else {
            clearData()
            return
        }
        if filter == .albums && selectedAlbum == nil { scopeIDs = []; orderedIDs = []; visibleItems = []; totalCount = 0; loadedCount = 0; return }
        isLoading = true
        cancelAllThumbnails()

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // Intentionally NO fetchLimit so the entire authorized library is browsable lazily.

        let result: PHFetchResult<PHAsset>
        if let album = selectedAlbum {
            result = PHAsset.fetchAssets(in: album.collection, options: options)
        } else {
            switch filter {
            case .all, .albums:
                result = PHAsset.fetchAssets(with: options)
            case .photos:
                options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
                result = PHAsset.fetchAssets(with: options)
            case .videos:
                options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
                result = PHAsset.fetchAssets(with: options)
            }
        }

        scopeIDs = []
        var entries = [GalleryItemInfo]()
        result.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            if self.selectedAlbum != nil && !self.albumMedia.accepts(video: asset.mediaType == .video) { return }
            self.scopeIDs.append(asset.localIdentifier)
            let record = CompressionIndex.shared.record(for: asset)
            entries.append(GalleryItemInfo(id: asset.localIdentifier, date: asset.creationDate, bytes: record?.bytes, preset: record?.preset))
        }
        orderedIDs = GalleryOrdering.ordered(entries, filter: compressionFilter, sort: sortOrder)
        fetchResult = nil
        totalCount = orderedIDs.count
        let desired = min(totalCount, max(pageSize, loadedCount))
        loadedCount = 0; visibleItems = []
        while loadedCount < desired { loadNextPage() }
        isLoading = false
    }
    func loadNextPage() {
        guard loadedCount < totalCount else { return }
        let next = min(totalCount, loadedCount + pageSize)
        visibleItems += choices(for: Array(orderedIDs[loadedCount..<next]))
        loadedCount = next
    }

    func loadAlbums() {
        guard isAuthorizedOrLimited else {
            albums = []
            return
        }
        var found: [AlbumSummary] = []
        let smartTypes: [PHAssetCollectionSubtype] = [
            .smartAlbumUserLibrary,
            .smartAlbumFavorites,
            .smartAlbumVideos,
            .smartAlbumSelfPortraits,
            .smartAlbumScreenshots
        ]
        for subtype in smartTypes {
            let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            collections.enumerateObjects { collection, _, _ in
                let count = PHAsset.fetchAssets(in: collection, options: nil).count
                if count > 0 {
                    let title = collection.localizedTitle ?? "Album"
                    found.append(AlbumSummary(collection: collection, title: title, count: count))
                }
            }
        }
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            let count = PHAsset.fetchAssets(in: collection, options: nil).count
            if count > 0 {
                let title = collection.localizedTitle ?? "Album"
                found.append(AlbumSummary(collection: collection, title: title, count: count))
            }
        }
        albums = found
    }

    /// Each visible consumer owns a ticket; opening a preview cannot cancel its grid cell.
    @discardableResult func requestThumbnail(
        for choice: PhotoChoice,
        targetSize: CGSize,
        deliveryMode: PHImageRequestOptionsDeliveryMode = .opportunistic,
        onImage: @escaping @MainActor (UIImage?, Bool) -> Void
    ) -> UUID {
        let id = tickets.begin(), generation = tickets.generation
        let options = PhotoThumbnailConfig.localOptions(deliveryMode: deliveryMode)
        let cacheKey = "\(choice.id):\(Int(targetSize.width))x\(Int(targetSize.height)):\(deliveryMode.rawValue)"
        thumbnailCache.countLimit = 180
        thumbnailCache.totalCostLimit = 48 * 1024 * 1024
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) { onImage(cached, false) }
        requestAssets[id] = choice.id
        let request = imageManager.requestImage(for: choice.asset, targetSize: targetSize, contentMode: .aspectFill, options: options) { [weak self] image, info in
            let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            Task { @MainActor in
                guard let self, self.tickets.accepts(id, generation: generation) else { return }
                if !cancelled {
                    if let image {
                        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                        self.thumbnailCache.setObject(image, forKey: cacheKey as NSString, cost: cost)
                    }
                    onImage(image, inCloud)
                }
                if cancelled || !degraded {
                    self.activeRequests.removeValue(forKey: id)
                    self.requestAssets.removeValue(forKey: id)
                    self.tickets.finish(id)
                }
            }
        }
        activeRequests[id] = request
        return id
    }

    func cancelThumbnail(ticket: UUID) {
        tickets.finish(ticket)
        requestAssets.removeValue(forKey: ticket)
        if let request = activeRequests.removeValue(forKey: ticket) { imageManager.cancelImageRequest(request) }
    }
    func cancelThumbnail(for id: String) {
        for ticket in requestAssets.filter({ $0.value == id }).map(\.key) { cancelThumbnail(ticket: ticket) }
    }
    func cancelAllThumbnails(clearCache: Bool = false) {
        tickets.cancelAll()
        requestAssets.removeAll()
        for request in activeRequests.values { imageManager.cancelImageRequest(request) }
        activeRequests.removeAll()
        if clearCache { thumbnailCache.removeAllObjects(); imageManager.stopCachingImagesForAllAssets() }
    }
    func refreshVisibleThumbnails() {
        guard isAuthorizedOrLimited else { return }
        cancelAllThumbnails()
        libraryRevision += 1
    }

    func presentLimitedPicker() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController
        else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { [weak self] _ in
            Task { @MainActor in
                self?.handleLimitedPickerCompleted()
            }
        }
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func startObservingChangesIfNeeded() {
        guard changeObserver == nil else { return }
        changeObserver = PhotoLibraryChangeBridge { [weak self] in
            Task { @MainActor in
                self?.handleLibraryUpdated()
            }
        }
    }

    private func stopObservingChanges() {
        changeObserver = nil
    }

    private func clearData() {
        cancelAllThumbnails(clearCache: true)
        fetchResult = nil
        scopeIDs = []; orderedIDs = []
        visibleItems = []
        albums = []
        selectedAlbum = nil
        totalCount = 0
        loadedCount = 0
    }
}
