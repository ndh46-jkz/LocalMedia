@preconcurrency import Photos
import Foundation

struct PhotoChoice: Identifiable, @unchecked Sendable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
    var title: String { "\(asset.mediaType == .video ? "Video" : "Photo") · \(asset.pixelWidth)×\(asset.pixelHeight) · \(asset.creationDate?.formatted() ?? "Unknown date")" }
}
enum PhotosAdapter {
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
    static func stage(_ choice: PhotoChoice, dir: URL, stop: StopFlag) throws -> URL {
        let asset = choice.asset, resources = PHAssetResource.assetResources(for: choice.asset)
        guard asset.mediaSubtypes.isEmpty, asset.burstIdentifier == nil,
              resources.count == 1, let resource = resources.first,
              resource.type == .photo || resource.type == .video else { throw MediaFailure.unsupported("Live, edited, burst, RAW, slow-motion or multiple Photos resources") }
        let output = dir.appendingPathComponent("source")
        let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = false
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw MediaFailure.disk }
        let stream = try PhotoStream(url: output, stop: stop)
        let done = DispatchSemaphore(value: 0)
        let completion = PhotoCompletion()
        let manager = PHAssetResourceManager.default()
        let request = manager.requestData(for: resource, options: options, dataReceivedHandler: { data in
            stream.receive(data)
        }, completionHandler: { error in completion.error = error; done.signal() })
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            do { try stop.check(); try stream.check() }
            catch { manager.cancelDataRequest(request) }
        }
        try stream.close()
        try stop.check()
        if completion.error != nil { throw MediaFailure.unsupported("Photos resource unavailable locally or permission denied. Download independently, or use local Files.") }
        _ = try JobStorage.size(output)
        return output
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
        do {
            let verification = dir.appendingPathComponent("photo-verification", isDirectory: true)
            try FileManager.default.createDirectory(at: verification, withIntermediateDirectories: false)
            let copy = try await Task.detached { try stage(PhotoChoice(asset: asset), dir: verification, stop: StopFlag()) }.value
            let expected = try JobStorage.hash(result.output, stop: StopFlag())
            let actual = try JobStorage.hash(copy, stop: StopFlag())
            let propsMatch = original.map { abs((asset.creationDate ?? .distantPast).timeIntervalSince($0.asset.creationDate ?? .distantPast)) < 0.001 && asset.location == $0.asset.location && asset.isFavorite == $0.asset.isFavorite } ?? true
            try storage.state(dir, expected == actual && propsMatch ? "verified" : "unverified")
            return expected == actual && propsMatch ? "EXPORTED_VERIFIED: new Photos resource hash and available library properties match." : "EXPORTED_UNVERIFIED: saved, but Photos resource or library properties differ."
        } catch {
            try storage.state(dir, "unverified")
            return "EXPORTED_UNVERIFIED: saved; local resource readback unavailable. Do not retry without checking Photos."
        }
    }
}
final class PhotoCompletion: @unchecked Sendable {
    var error: Error?
    var identifier: String?
}
enum FilesAdapter {
    static func stage(_ source: URL, dir: URL, stop: StopFlag) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isSymbolicLinkKey])
        guard values.isUbiquitousItem != true, values.isSymbolicLink != true else { throw MediaFailure.unsupported("iCloud or symbolic-link source declined. Choose a confirmed local copy.") }
        let bytes = try JobStorage.size(source)
        guard bytes <= 8 * 1024 * 1024 * 1024 else { throw MediaFailure.unsupported("Source exceeds the initial 8 GiB job limit") }
        try JobStorage.budget(at: dir, bytes: try Planner.diskRequired(stage: bytes, output: bytes, destinationCopy: true))
        let output = dir.appendingPathComponent("source")
        var coordinationError: NSError?, failure: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do { try JobStorage.copy(url, to: output, stop: stop) } catch { failure = error }
        }
        if let error = coordinationError { throw error }
        if let failure { throw failure }
        return output
    }
    static func save(_ ready: URL, folder: URL, stop: StopFlag, basename: String = "LocalMedia") throws -> String {
        let scoped = folder.startAccessingSecurityScopedResource()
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
    func close() throws { try handle.close(); try check() }
}
