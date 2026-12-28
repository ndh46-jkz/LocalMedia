import SwiftUI
@preconcurrency import Photos
import PhotosUI
import UIKit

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

        fetchResult = result
        totalCount = result.count
        let desired = min(totalCount, max(pageSize, loadedCount))
        loadedCount = 0
        visibleItems = []
        while loadedCount < desired { loadNextPage() }
        isLoading = false
    }

    func loadNextPage() {
        guard let fetchResult, loadedCount < totalCount else { return }
        let nextEnd = min(totalCount, loadedCount + pageSize)
        var batch: [PhotoChoice] = []
        batch.reserveCapacity(nextEnd - loadedCount)
        for index in loadedCount..<nextEnd {
            let asset = fetchResult.object(at: index)
            batch.append(PhotoChoice(asset: asset))
        }
        loadedCount = nextEnd
        visibleItems.append(contentsOf: batch)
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
        visibleItems = []
        albums = []
        selectedAlbum = nil
        totalCount = 0
        loadedCount = 0
    }
}
