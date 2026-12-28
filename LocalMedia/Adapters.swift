@preconcurrency import Photos
import Foundation
import UniformTypeIdentifiers

struct PhotoChoice: Identifiable, @unchecked Sendable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
    var title: String { "\(asset.mediaType == .video ? "Video" : "Photo") · \(asset.pixelWidth)×\(asset.pixelHeight) · \(asset.creationDate?.formatted() ?? "Unknown date")" }
}
/// Issued only after a new Photos resource matches the already validated ready file.
/// Session-only: never replay deletion after relaunch or an uncertain completion.
struct VerifiedPhotoCopy: Codable, Sendable {
    let sourceID: String, destinationID: String
    let sourceDigest: String, outputDigest: String
    let sourceBytes: Int64, outputBytes: Int64
    let sourceModified: Date?, destinationModified: Date?
    var minimumSavings: Int = 30
    var canReplace: Bool { sourceID != destinationID && SavingsAssessment(source: sourceBytes, output: outputBytes, threshold: minimumSavings).status == .meets }
}
struct PhotoSaveOutcome: Sendable {
    let message: String
    var copy: VerifiedPhotoCopy? = nil
    var destinationID: String? = nil
    var savedDigest: String? = nil
    var savedBytes: Int64? = nil
    var verified: Bool { message.hasPrefix("EXPORTED_VERIFIED") }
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
    static func save(_ result: MediaResult, original: PhotoChoice?, dir: URL, storage: JobStorage, basename: String, recordDestination: @escaping @Sendable (String) throws -> Void = { _ in }, recordVerification: @escaping @Sendable (String, String, Int64) throws -> Void = { _, _, _ in }) async throws -> PhotoSaveOutcome {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw MediaFailure.invalid("Photos permission denied. Save to local Files instead.") }
        try storage.state(dir, "exporting")
        let pending = PhotoCompletion()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            pending.identifier = request.placeholderForCreatedAsset?.localIdentifier
            if let id = pending.identifier {
                do { try recordDestination(id) } catch { pending.error = error; return }
            }
            let options = PHAssetResourceCreationOptions(); options.shouldMoveFile = false
            options.originalFilename = "\(basename)-LocalMedia-\(UUID().uuidString).\(result.output.pathExtension)"
            request.addResource(with: result.isVideo ? .video : .photo, fileURL: result.output, options: options)
            request.creationDate = original?.asset.creationDate
            request.location = original?.asset.location
            request.isFavorite = original?.asset.isFavorite ?? false
            pending.identifier = request.placeholderForCreatedAsset?.localIdentifier
            if let id = pending.identifier {
                do { try recordDestination(id) } catch { pending.error = error }
            }
            // Destination identifier only, stored privately while commit is uncertain.
            // Recovery never automatically repeats the creation request.
            try? storage.state(dir, "exporting", destinationID: pending.identifier)
        }
        if let error = pending.error { throw error }
        guard let id = pending.identifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            try storage.state(dir, "unverified")
            return PhotoSaveOutcome(message: "EXPORTED_UNVERIFIED: Đã lưu nhưng chưa truy xuất được bản mới với quyền hiện có.")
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
            let contentMatches: Bool
            if expected == actual { contentMatches = true }
            else { contentMatches = try await SavedPayload.matches(result.output, copy, video: result.isVideo) }
            try storage.state(dir, contentMatches && propsMatch ? "verified" : "unverified")
            guard contentMatches && propsMatch else { return PhotoSaveOutcome(message: "EXPORTED_UNVERIFIED: \(propertyDetail) Tệp hoặc thuộc tính chưa khớp; giữ bản gốc.") }
            let savedBytes = try StagingFile.currentSize(copy)
            try recordVerification(id, actual, savedBytes)
            var outcome = PhotoSaveOutcome(message: "EXPORTED_VERIFIED: \(propertyDetail) Đã đọc lại và xác minh bản nén.", destinationID: id, savedDigest: actual, savedBytes: savedBytes)
            if let original, result.meetsThreshold {
                let sourceHash = try await Task.detached { try result.sourceDigest ?? JobStorage.hash(result.source, stop: StopFlag()) }.value
                outcome.copy = VerifiedPhotoCopy(sourceID: original.id, destinationID: id, sourceDigest: sourceHash, outputDigest: actual,
                    sourceBytes: result.sourceBytes, outputBytes: savedBytes, sourceModified: original.asset.modificationDate, destinationModified: asset.modificationDate, minimumSavings: result.minimumSavings)
            }
            return outcome
        } catch {
            try storage.state(dir, "unverified")
            return PhotoSaveOutcome(message: "EXPORTED_UNVERIFIED: \(propertyDetail) Đã lưu nhưng chưa đọc lại được. Giữ bản gốc; kiểm tra Ảnh trước khi lưu lại.")
        }
    }
    static func verifyReplacement(_ copy: VerifiedPhotoCopy, in job: URL, stop: StopFlag) async throws -> Bool {
        guard copy.canReplace,
              let source = PHAsset.fetchAssets(withLocalIdentifiers: [copy.sourceID], options: nil).firstObject,
              let saved = PHAsset.fetchAssets(withLocalIdentifiers: [copy.destinationID], options: nil).firstObject,
              source.modificationDate == copy.sourceModified, saved.modificationDate == copy.destinationModified,
              PhotosPropertyPolicy.verify(source: PhotosPropertySnapshot(source), target: PhotosPropertySnapshot(saved)).essentialsMatch else { return false }
        for (asset, hash, folder) in [(source, copy.sourceDigest, "original-check"), (saved, copy.outputDigest, "saved-check")] {
            let dir = job.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let actual = try await Task.detached {
                let url = try stage(PhotoChoice(asset: asset), dir: dir, stop: stop) // Local only; no implicit iCloud consent.
                return try JobStorage.hash(url, stop: stop)
            }.value
            guard actual == hash else { return false }
        }
        return true
    }
    static func deleteSources(_ copies: [VerifiedPhotoCopy]) async throws {
        let submission = PhotoCompletion()
        try await PHPhotoLibrary.shared().performChanges {
            var sources = [PHAsset]()
            for copy in copies {
                guard let source = PHAsset.fetchAssets(withLocalIdentifiers: [copy.sourceID], options: nil).firstObject,
                      let destination = PHAsset.fetchAssets(withLocalIdentifiers: [copy.destinationID], options: nil).firstObject,
                      source.modificationDate == copy.sourceModified, destination.modificationDate == copy.destinationModified else { submission.error = MediaFailure.invalid("Nguồn hoặc bản nén đã đổi quyền/nội dung; không gửi yêu cầu xóa."); return }
                sources.append(source)
            }
            PHAssetChangeRequest.deleteAssets(sources as NSArray) // iOS owns confirmation/authorization. Never touch Recently Deleted.
        }
        if let error = submission.error { throw error }
        guard PHAsset.fetchAssets(withLocalIdentifiers: copies.map(\.sourceID), options: nil).count == 0,
              PHAsset.fetchAssets(withLocalIdentifiers: copies.map(\.destinationID), options: nil).count == copies.count else {
            throw MediaFailure.invalid("Chưa xác nhận thay thế trong Ảnh; không tự thử xóa lại.")
        }
    }
    /// One verify-then-delete boundary, shared by single and batch actions. Injectable I/O
    /// lets regression tests prove that failures never reach PhotoKit's destructive call.
    static func replace(_ copies: [VerifiedPhotoCopy], storage: JobStorage, stop: StopFlag = StopFlag(),
                        willDelete: @Sendable () async -> Void = {},
                        verify: (@Sendable (VerifiedPhotoCopy, URL) async throws -> Bool)? = nil,
                        remove: @Sendable ([VerifiedPhotoCopy]) async throws -> Void = { try await deleteSources($0) }) async -> String {
        let sourceIDs = Set(copies.map(\.sourceID))
        var eligible = [VerifiedPhotoCopy](), jobs = [URL](), seen = Set<String>()
        defer { for job in jobs { try? storage.clean(job) } }
        for copy in copies where copy.canReplace && !sourceIDs.contains(copy.destinationID) && seen.insert(copy.sourceID).inserted {
            do {
                let job = try storage.make(); defer { try? storage.clean(job) }
                try stop.check()
                let matches: Bool
                if let verify { matches = try await verify(copy, job) }
                else { matches = try await verifyReplacement(copy, in: job, stop: stop) }
                if matches { eligible.append(copy) }
            } catch { /* Any inability to re-read/hash the exact original and saved copy vetoes deletion. */ }
        }
        guard !eligible.isEmpty else { return "Đã giữ bản gốc: chưa có bản nén đủ điều kiện và được xác minh lại để thay thế." }
        do {
            try stop.check()
            let deletionJob = try storage.make(); jobs.append(deletionJob)
            try storage.state(deletionJob, "deleting")
            await willDelete()
            try stop.check()
            try await remove(eligible)
            return "Đã thay thế \(eligible.count) bản gốc. \(copies.count - eligible.count) mục không đủ điều kiện được giữ lại."
        } catch MediaFailure.cancelled {
            return "Đã hủy thay thế. Bản nén đã lưu; bản gốc được giữ lại."
        } catch {
            let native = error as NSError
            if native.domain == PHPhotosErrorDomain && [PHPhotosError.Code.userCancelled.rawValue, PHPhotosError.Code.accessUserDenied.rawValue].contains(native.code) {
                return "Đã lưu bản nén. Yêu cầu xóa bị hủy hoặc từ chối quyền; giữ cả bản gốc và bản nén."
            }
            return "Bản nén đã lưu. Chưa xác nhận xóa bản gốc (có thể đã hủy hoặc thiếu quyền). Kiểm tra Ảnh; LocalMedia không tự thử xóa lại."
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
