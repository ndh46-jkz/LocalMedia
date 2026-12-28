@preconcurrency import Photos
import Foundation
import UniformTypeIdentifiers

struct PhotoChoice: Identifiable, @unchecked Sendable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
    var title: String { "\(asset.mediaType == .video ? "Video" : "Photo") · \(asset.pixelWidth)×\(asset.pixelHeight) · \(asset.creationDate?.formatted() ?? "Unknown date")" }
}
enum PhotosAdapter {
    static func resourceRole(_ type: PHAssetResourceType) -> String {
        if #available(iOS 17.0, *) {
            if type == .adjustmentBaseVideo { return "adjustmentBaseVideo" }
            if type == .photoProxy { return "photoProxy" }
        }
        return switch type {
        case .photo: "photo"
        case .video: "video"
        case .audio: "audio"
        case .alternatePhoto: "alternatePhoto"
        case .fullSizePhoto: "fullSizePhoto"
        case .fullSizeVideo: "fullSizeVideo"
        case .adjustmentData: "adjustmentData"
        case .adjustmentBasePhoto: "adjustmentBasePhoto"
        case .pairedVideo: "pairedVideo"
        case .fullSizePairedVideo: "pairedVideo.fullSize"
        case .adjustmentBasePairedVideo: "pairedVideo.adjustmentBase"
        default: "unknownResource"
        }
    }
    static func list() async -> [PhotoChoice] {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else { return [] }
        let options = PHFetchOptions(); options.fetchLimit = 100
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetch = PHAsset.fetchAssets(with: options)
        var result = [PhotoChoice]()
        fetch.enumerateObjects { a, _, _ in result.append(PhotoChoice(asset: a)) }
        return result
    }
    static func stage(_ choice: PhotoChoice, dir: URL, stop: StopFlag, consent: PhotoDownloadConsent? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> URL {
        let asset = choice.asset, resources = PHAssetResource.assetResources(for: choice.asset)
        var facts = StructureDiagnostic(resources: resources.map { resourceRole($0.type) }, assetSubtypeBits: UInt64(asset.mediaSubtypes.rawValue))
        func reject(_ code: String, _ reason: String) throws -> Never { throw CompatibilityIssue(code: code, reason: reason, facts: facts) }
        if asset.burstIdentifier != nil { try reject("P_BURST", "Ảnh chụp liên tiếp chưa được hỗ trợ.") }
        if asset.mediaSubtypes.contains(.photoLive) { try reject("P_LIVE", "Live Photo có ảnh/video ghép cặp; chưa hỗ trợ.") }
        if asset.mediaSubtypes.contains(.videoHighFrameRate) { try reject("P_SLOW_MOTION", "Video quay chậm/tốc độ cao cần xử lý timeline riêng.") }
        if asset.mediaSubtypes.contains(.videoCinematic) { try reject("P_CINEMATIC", "Video Điện ảnh có dữ liệu chỉnh tiêu cự chưa được hỗ trợ.") }
        let benign: PHAssetMediaSubtype = [.photoPanorama, .photoHDR, .photoScreenshot, .videoStreamed, .videoTimelapse]
        guard PhotoSubtypeCompatibility.unknownBits(asset.mediaSubtypes.rawValue, video: asset.mediaType == .video, knownBenign: benign.rawValue) == 0 else { try reject("P_SUBTYPE_UNKNOWN", "Mục có đặc tính chưa phân loại an toàn; xem mã subtype trong chi tiết kỹ thuật.") }
        guard asset.mediaType == .image || asset.mediaType == .video else { try reject("P_MEDIA_TYPE", "Mục không phải ảnh hoặc video.") }
        let descriptors = resources.map { PhotoResourceFact(role: resourceRole($0.type), isRaw: UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true) }
        let index = try PhotoResourcePolicy.select(descriptors, video: asset.mediaType == .video, facts: facts)
        let resource = resources[index]
        facts.selectedResource = descriptors[index].role
        facts.notes = resources.count > 1 ? ["primary_selected_supplemental_not_exported"] : []
        if asset.mediaType == .video && asset.mediaSubtypes.rawValue & PhotoSubtypeCompatibility.screenRecording != 0 { facts.notes.append("subtype.screen_recording_compat") }
        facts.stage = "photos.resource_selected"
        StructureLog.shared.record("P_SELECTED", facts)
        let wifiGuard = consent?.wifiOnly == true ? try PhotoWiFiGuard(stop: stop) : nil
        let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = consent != nil
        options.progressHandler = { value in if value.isFinite { progress(min(1, max(0, value))) } }
        facts.notes.append(consent == nil ? "network.local_first" : (consent!.wifiOnly ? "network.authorized_wifi_guard" : "network.authorized_selected_original"))
        let manager = PHAssetResourceManager.default()
        return try PhotoResourceCopy.stage(in: dir, expectedVideo: asset.mediaType == .video, stop: stop, facts: facts, accessCheck: { try wifiGuard?.check() }) { receive, complete in
            let request = manager.requestData(for: resource, options: options, dataReceivedHandler: receive, completionHandler: complete)
            let cancel: PhotoResourceCopy.Cancel = { manager.cancelDataRequest(request) }
            wifiGuard?.attach(cancel)
            return cancel
        }
    }
    static func save(_ result: MediaResult, original: PhotoChoice?, dir: URL, storage: JobStorage, basename: String) async throws -> String {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw MediaFailure.invalid("Photos permission denied. Save to local Files instead.") }
        try storage.state(dir, "exporting")
        let pending = PhotoCompletion()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions(); options.shouldMoveFile = false
            options.originalFilename = "\(basename)-LocalMedia-\(UUID().uuidString).\(result.output.pathExtension)"
            request.addResource(with: result.isVideo ? .video : .photo, fileURL: result.output, options: options)
            request.creationDate = original?.asset.creationDate
            request.location = original?.asset.location
            request.isFavorite = original?.asset.isFavorite ?? false
            pending.identifier = request.placeholderForCreatedAsset?.localIdentifier
            // Destination identifier only, stored privately while commit is uncertain.
            // Recovery never automatically repeats the creation request.
            try? storage.state(dir, "exporting", destinationID: pending.identifier)
        }
        guard let id = pending.identifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            try storage.state(dir, "unverified")
            return "EXPORTED_UNVERIFIED: Photos reported saved; new asset is not readable with current permission."
        }
        let properties = PhotosPropertyPolicy.verify(source: original.map { PhotosPropertySnapshot($0.asset) }, target: PhotosPropertySnapshot(asset))
        let propertyDetail = properties.messageVI
        do {
            let verification = dir.appendingPathComponent("photo-verification", isDirectory: true)
            try FileManager.default.createDirectory(at: verification, withIntermediateDirectories: false)
            let copy = try await Task.detached { try stage(PhotoChoice(asset: asset), dir: verification, stop: StopFlag()) }.value
            let expected = try JobStorage.hash(result.output, stop: StopFlag())
            let actual = try JobStorage.hash(copy, stop: StopFlag())
            let propsMatch = properties.essentialsMatch
            try storage.state(dir, expected == actual && propsMatch ? "verified" : "unverified")
            return expected == actual && propsMatch ? "EXPORTED_VERIFIED: \(propertyDetail) Đã đọc lại tệp và so khớp SHA-256." : "EXPORTED_UNVERIFIED: \(propertyDetail) Tệp hoặc thuộc tính chưa khớp đầy đủ."
        } catch {
            try storage.state(dir, "unverified")
            return "EXPORTED_UNVERIFIED: \(propertyDetail) Đã lưu, nhưng chưa đọc lại được tài nguyên cục bộ. Kiểm tra Ảnh trước khi lưu lại."
        }
    }
}
final class PhotoCompletion: @unchecked Sendable {
    var error: Error?
    var identifier: String?
}
enum FilesAdapter {
    static func stage(_ source: URL, dir: URL, stop: StopFlag, scopeAlreadyHeld: Bool = false) throws -> URL {
        do { return try copyToStage(source, dir: dir, stop: stop, scopeAlreadyHeld: scopeAlreadyHeld) }
        catch let issue as CompatibilityIssue { throw issue }
        catch let failure as MediaFailure { throw failure }
        catch { throw ImportDiagnostics.issue("F_FILE_ACCESS", stage: "files.access", reason: "Không đọc được tệp đã chọn trong phạm vi quyền hiện có.", error: error) }
    }
    private static func copyToStage(_ source: URL, dir: URL, stop: StopFlag, scopeAlreadyHeld: Bool) throws -> URL {
        guard source.isFileURL else { throw ImportDiagnostics.issue("F_NONLOCAL_URL", stage: "files.selection", reason: "Tệp được chọn không phải URL file cục bộ.") }
        let scoped = !scopeAlreadyHeld && source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isSymbolicLinkKey])
        guard values.isUbiquitousItem != true, values.isSymbolicLink != true else { throw MediaFailure.unsupported("iCloud or symbolic-link source declined. Choose a confirmed local copy.") }
        let bytes = try JobStorage.size(source)
        guard bytes <= 8 * 1024 * 1024 * 1024 else { throw MediaFailure.unsupported("Source exceeds the initial 8 GiB job limit") }
        try JobStorage.budget(at: dir, bytes: try Planner.diskRequired(stage: bytes, output: bytes, destinationCopy: true))
        let output = dir.appendingPathComponent("source.pending")
        var coordinationError: NSError?, failure: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do { try JobStorage.copy(url, to: output, stop: stop) } catch { failure = error }
        }
        if let error = coordinationError { throw ImportDiagnostics.issue("F_COORDINATE_READ", stage: "files.coordination", reason: "Không điều phối được đọc tệp đã chọn.", error: error) }
        if let failure = failure as? MediaFailure { throw failure }
        if let failure { throw ImportDiagnostics.issue("F_STAGE_WRITE", stage: "files.staging", reason: "Không sao chép hoàn tất tệp đã chọn.", error: failure) }
        return try StagingFile.finalize(output, in: dir, expectedVideo: nil, stop: stop)
    }
    static func save(_ ready: URL, folder: URL, stop: StopFlag, basename: String = "LocalMedia", scopeAlreadyHeld: Bool = false) throws -> String {
        let scoped = !scopeAlreadyHeld && folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let values = try folder.resourceValues(forKeys: [.isUbiquitousItemKey, .isDirectoryKey])
        guard values.isDirectory == true, values.isUbiquitousItem != true else { throw MediaFailure.unsupported("Choose a local destination folder") }
        let target = folder.appendingPathComponent("\(basename)-LocalMedia-\(UUID().uuidString).\(ready.pathExtension)")
        try JobStorage.copy(ready, to: target, stop: stop)
        guard try JobStorage.hash(ready, stop: stop) == JobStorage.hash(target, stop: stop) else { return "EXPORTED_UNVERIFIED: new copy exists but hash differs." }
        return "EXPORTED_VERIFIED: new local copy re-opened; SHA-256 matches."
    }
}

final class PhotoStream: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle, url: URL, stop: StopFlag
    private var count: Int64 = 0
    private var failure: Error?
    init(url: URL, stop: StopFlag) throws { self.url = url; self.stop = stop; handle = try FileHandle(forWritingTo: url) }
    func receive(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return }
        do {
            try stop.check()
            count += Int64(data.count)
            guard count <= 8 * 1024 * 1024 * 1024 else { throw MediaFailure.unsupported("Photos source exceeds 8 GiB limit") }
            try JobStorage.budget(at: url.deletingLastPathComponent(), bytes: Int64(data.count) + 32 * 1024 * 1024)
            try handle.write(contentsOf: data)
        } catch { failure = error }
    }
    func check() throws { lock.lock(); defer { lock.unlock() }; if let failure { throw failure } }
    func close() throws {
        lock.lock(); defer { lock.unlock() }
        defer { try? handle.close() }
        if let failure { throw failure }
        try handle.synchronize()
        try handle.close()
    }
}
