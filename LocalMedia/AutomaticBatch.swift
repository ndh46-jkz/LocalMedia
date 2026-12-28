import Foundation
import SwiftUI
@preconcurrency import Photos
import UIKit

enum BatchAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case copy, replace, review
    var id: String { rawValue }
    var title: String { switch self { case .copy: "Tự lưu bản sao"; case .replace: "Lưu, cuối phiên xác nhận thay thế"; case .review: "Lưu, cuối phiên chọn nguồn để xóa" } }
}
enum BatchMedia: String, Codable, Sendable, CaseIterable, Identifiable {
    case both, photos, videos
    var id: String { rawValue }
    var title: String { switch self { case .both: "Ảnh và video"; case .photos: "Ảnh"; case .videos: "Video" } }
    func accepts(video: Bool) -> Bool { self == .both || (video ? self == .videos : self == .photos) }
}
struct BatchConfiguration: Codable, Sendable {
    let preset: Preset, threshold: Int, action: BatchAction, cloud: Bool, wifiOnly: Bool
    var format: ImageOutputFormat = .automatic
}
enum BatchItemState: String, Codable, Sendable { case pending, processing, saving, saved, low, skipped, failed, needsReview }
enum BatchDeletion: String, Codable, Sendable { case none, pending, deleted, kept, uncertain }
struct BatchItem: Codable, Identifiable, Sendable {
    let id: String
    var state: BatchItemState = .pending
    var outputID: String?, sourceBytes: Int64?, outputBytes: Int64?, sourceDigest: String?, outputDigest: String?, sourceModified: Date?
    var copy: VerifiedPhotoCopy?
    var deletion: BatchDeletion = .none
    var note: String?
}
struct BatchSession: Codable, Sendable {
    let id: UUID, configuration: BatchConfiguration
    var items: [BatchItem]
    var ended = false
    init(ids: [String], configuration: BatchConfiguration) {
        id = UUID(); self.configuration = configuration
        var seen = Set<String>(); items = ids.filter { seen.insert($0).inserted }.map { BatchItem(id: $0) }
    }
    mutating func beginNext() -> Int? {
        guard let index = items.firstIndex(where: { $0.state == .pending }) else { return nil }
        items[index].state = .processing
        return index
    }
    var processed: Int { items.filter { ![.pending, .processing, .saving].contains($0.state) }.count }
    var saved: Int { items.filter { $0.state == .saved }.count }
    var potential: Int64 { items.filter { $0.state == .saved && $0.deletion != .deleted }.reduce(0) { $0 + max(0, ($1.sourceBytes ?? 0) - ($1.outputBytes ?? 0)) } }
    var replacedSavings: Int64 { items.filter { $0.deletion == .deleted }.reduce(0) { $0 + max(0, ($1.sourceBytes ?? 0) - ($1.outputBytes ?? 0)) } }
    var addedBytes: Int64 { items.filter { $0.state == .saved && $0.deletion != .deleted }.reduce(0) { $0 + ($1.outputBytes ?? 0) } }
    var eligibleIDs: Set<String> { Set(items.filter { $0.state == .saved && $0.copy?.canReplace == true && [.none, .kept].contains($0.deletion) }.map(\.id)) }
    mutating func recoverInterruptedItems() {
        for index in items.indices {
            if items[index].state == .processing { items[index].state = .pending }
            if items[index].state == .saving { items[index].state = .needsReview }
            if items[index].deletion == .pending { items[index].deletion = .uncertain }
        }
    }
}
struct BatchCommitRecord: Codable, Sendable { let session: UUID, index: Int, outputID: String; var verifiedDigest: String? = nil; var verifiedBytes: Int64? = nil }
enum BatchPersistence {
    static var root: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalMedia/automatic") }
    static var sessionURL: URL { root.appendingPathComponent("session.json") }
    static var commitURL: URL { root.appendingPathComponent("pending-commit.json") }
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
    static func load() -> BatchSession? {
        guard let data = try? Data(contentsOf: sessionURL), data.count < 64 * 1024 * 1024 else { return nil }
        return try? JSONDecoder().decode(BatchSession.self, from: data)
    }
    static func commit(for session: UUID, index: Int, url: URL = commitURL) -> String? {
        guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(BatchCommitRecord.self, from: data), record.session == session, record.index == index else { return nil }
        return record.outputID
    }
}
enum BatchWork {
    static func stage(_ choice: PhotoChoice, in job: URL, config: BatchConfiguration, stop: StopFlag, progress: @escaping @Sendable (Double) -> Void) throws -> URL {
        let local = job.appendingPathComponent("local-source")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
        do { return try PhotosAdapter.stage(choice, dir: local, stop: stop) }
        catch {
            guard config.cloud, PhotoCloudPolicy.requiresDownload(error) else { throw error }
            try FileManager.default.removeItem(at: local) // Only this closed, owned staging attempt.
            let cloud = job.appendingPathComponent("cloud-source")
            try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: false)
            return try PhotosAdapter.stage(choice, dir: cloud, stop: stop, consent: PhotoDownloadConsent(wifiOnly: config.wifiOnly), progress: progress)
        }
    }
}
@MainActor final class AutomaticBatch: ObservableObject {
    @Published var session: BatchSession?
    @Published private(set) var running = false
    @Published private(set) var phase = "Sẵn sàng"
    @Published var message: String?
    @Published var recoveryChoice = false
    private var loaded = false
    private var pauseRequested = false, endRequested = false
    private var flag = StopFlag()
    private var committing = false
    private var lastProgress = Date.distantPast
    private let storage = JobStorage()
    init() {
        Task {
            if var recovered = await Task.detached(operation: { BatchPersistence.load() }).value {
                recovered.recoverInterruptedItems(); session = recovered; recoveryChoice = !recovered.ended
                phase = recovered.ended ? "Phiên đã kết thúc" : "Có phiên cần tiếp tục hoặc kết thúc"
            }
            loaded = true
        }
    }
    func start(ids: [String], configuration: BatchConfiguration) {
        guard loaded, !running else { return }
        session = BatchSession(ids: ids, configuration: configuration); recoveryChoice = false
        resume()
    }
    var awaitingPause: Bool { pauseRequested && running }
    func pause() { pauseRequested = true; phase = "Đang tạm dừng… Hoàn tất mục hiện tại tại điểm an toàn." }
    func end() {
        endRequested = true
        if running { pause() }
        else { session?.ended = true; phase = "Phiên đã kết thúc"; Task { await checkpointOrPause() } }
    }
    func background() {
        guard running else { return }; pauseRequested = true
        if !committing { flag.cancel() }
    }
    private func checkpoint() async throws {
        guard let session else { return }
        do { try await Task.detached { try BatchPersistence.write(session, to: BatchPersistence.sessionURL) }.value }
        catch { pauseRequested = true; message = "Không ghi được checkpoint; phiên đã tạm dừng."; throw error }
    }
    @discardableResult private func checkpointOrPause() async -> Bool {
        do { try await checkpoint(); return true }
        catch { pauseRequested = true; message = "Không ghi được checkpoint; đã dừng để tránh lưu/xóa không rõ trạng thái."; return false }
    }
    func resume() {
        guard !running, session != nil, session?.ended == false else { return }
        recoveryChoice = false; running = true; pauseRequested = false; endRequested = false
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            guard await checkpointOrPause() else { running = false; UIApplication.shared.isIdleTimerDisabled = false; return }
            await reconcileUncertainSaves()
            while !pauseRequested {
                guard UIApplication.shared.applicationState == .active else { pauseRequested = true; break }
                let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                guard permission == .authorized || permission == .limited else { message = "Mất quyền Ảnh; cấp lại quyền rồi tiếp tục."; break }
                guard ![.serious, .critical].contains(ProcessInfo.processInfo.thermalState) else { message = "Thiết bị đang nóng; phiên đã tạm dừng."; break }
                guard let index = session?.beginNext() else { break }
                flag = StopFlag()
                await process(index)
            }
            if endRequested || session?.items.contains(where: { $0.state == .pending }) == false { session?.ended = true }
            running = false; committing = false; UIApplication.shared.isIdleTimerDisabled = false
            phase = session?.ended == true ? "Phiên đã kết thúc" : "Đã tạm dừng"
            _ = await checkpointOrPause()
        }
    }
    private func process(_ index: Int) async {
        guard let config = session?.configuration, let sourceID = session?.items[index].id, let sessionID = session?.id else { return }
        var activeJob: URL?
        defer { if let activeJob { try? storage.clean(activeJob) }; committing = false }
        do {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [sourceID], options: nil).firstObject else { session?.items[index].state = .skipped; session?.items[index].note = "Nguồn không còn truy cập được"; _ = await checkpointOrPause(); return }
            if CompressionIndex.shared.record(for: asset)?.preset != nil { session?.items[index].state = .skipped; session?.items[index].note = "Đã được LocalMedia nhận diện"; _ = await checkpointOrPause(); return }
            let choice = PhotoChoice(asset: asset), job = try storage.make(); activeJob = job
            session?.items[index].state = .processing; phase = "Đang đọc nguồn / tải nếu được phép"
            let stop = flag
            let staged = try await Task.detached { [weak self] in
                try BatchWork.stage(choice, in: job, config: config, stop: stop, progress: { [weak self] value in
                    Task { @MainActor [weak self] in self?.downloadProgress(value) }
                })
            }.value
            let bytes = try StagingFile.currentSize(staged)
            let marker = await CompressionMarker.read(staged)
            CompressionIndex.shared.update(id: sourceID, bytes: bytes, modified: asset.modificationDate, preset: marker)
            if marker != nil { session?.items[index].state = .skipped; session?.items[index].note = "Đã có marker LocalMedia"; _ = await checkpointOrPause(); return }
            phase = "Đang nén và kiểm tra bản nén"
            let result = try await Task.detached { try await CompressionJob.run(source: staged, dir: job, preset: config.preset, threshold: config.threshold, hint: .auto, format: config.format, stop: stop) }.value
            session?.items[index].sourceBytes = result.sourceBytes; session?.items[index].outputBytes = result.outputBytes
            guard result.meetsThreshold else { session?.items[index].state = .low; session?.items[index].note = "Không đạt ngưỡng; giữ nguyên nguồn"; _ = await checkpointOrPause(); return }
            // Basic metadata issues need human attention; automatic mode never silently consents.
            guard !result.requiresWarningAcknowledgment else { session?.items[index].state = .skipped; session?.items[index].note = "Thông tin cơ bản cần duyệt thủ công"; _ = await checkpointOrPause(); return }
            try stop.check()
            session?.items[index].sourceDigest = result.sourceDigest
            session?.items[index].outputDigest = try JobStorage.hash(result.output, stop: stop)
            session?.items[index].sourceModified = asset.modificationDate
            session?.items[index].state = .saving
            try await checkpoint() // Durable intent BEFORE PhotoKit can commit.
            guard UIApplication.shared.applicationState == .active else { session?.items[index].state = .pending; throw MediaFailure.cancelled }
            committing = true; phase = "Đang lưu và xác minh trong Ảnh"
            let outcome = try await PhotosAdapter.save(result, original: choice, dir: job, storage: storage, basename: "LocalMedia", recordDestination: { id in
                try BatchPersistence.write(BatchCommitRecord(session: sessionID, index: index, outputID: id), to: BatchPersistence.commitURL)
            }, recordVerification: { id, hash, bytes in
                try BatchPersistence.write(BatchCommitRecord(session: sessionID, index: index, outputID: id, verifiedDigest: hash, verifiedBytes: bytes), to: BatchPersistence.commitURL)
            })
            session?.items[index].outputDigest = outcome.savedDigest ?? session?.items[index].outputDigest
            session?.items[index].outputBytes = outcome.savedBytes ?? session?.items[index].outputBytes
            session?.items[index].outputID = outcome.destinationID ?? BatchPersistence.commit(for: sessionID, index: index)
            if outcome.verified, let outputID = outcome.destinationID, let output = PHAsset.fetchAssets(withLocalIdentifiers: [outputID], options: nil).firstObject {
                session?.items[index].state = .saved; session?.items[index].copy = outcome.copy
                CompressionIndex.shared.update(id: outputID, bytes: outcome.savedBytes ?? result.outputBytes, modified: output.modificationDate, preset: config.preset)
            } else { session?.items[index].state = .needsReview; session?.items[index].note = "Đã yêu cầu lưu nhưng chưa xác minh; không tự lưu lại" }
        } catch MediaFailure.cancelled {
            if session?.items[index].state != .saving { session?.items[index].state = .pending }
            pauseRequested = true
        } catch {
            if session?.items[index].state == .saving {
                session?.items[index].outputID = BatchPersistence.commit(for: sessionID, index: index)
                session?.items[index].state = .needsReview
                session?.items[index].note = "Lần lưu cần kiểm tra; không tự tạo bản sao trùng"
            } else {
                session?.items[index].state = PhotoCloudPolicy.requiresDownload(error) ? .skipped : .failed
                session?.items[index].note = PhotoCloudPolicy.requiresDownload(error) ? "Cần iCloud; phiên không cho phép tải" : "Không xử lý được mục này; nguồn giữ nguyên"
            }
            let codes = (error as? CompatibilityIssue)?.facts.nativeErrors ?? NativeErrorCode.chain(error)
            if codes.contains(where: { $0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError }) || (error as? MediaFailure).map({ if case .disk = $0 { return true }; return false }) == true || codes.contains(where: { $0.domain == PHPhotosErrorDomain && [3305, 3310, 3311].contains($0.code) }) {
                pauseRequested = true; message = "Thiếu dung lượng hoặc quyền Ảnh; khắc phục rồi tiếp tục phiên."
            }
        }
        _ = await checkpointOrPause()
    }
    private func downloadProgress(_ value: Double) {
        guard Date().timeIntervalSince(lastProgress) > 0.25 else { return }; lastProgress = Date()
        phase = "Đang tải bản gốc: \(Int(value * 100))%"
    }
    func reconcileUncertainSaves() async {
        guard let count = session?.items.count else { return }
        for index in 0..<count where [.saving, .needsReview].contains(session!.items[index].state) {
            if let data = try? Data(contentsOf: BatchPersistence.commitURL), let record = try? JSONDecoder().decode(BatchCommitRecord.self, from: data), record.session == session?.id, record.index == index {
                session?.items[index].outputDigest = record.verifiedDigest ?? session?.items[index].outputDigest
                session?.items[index].outputBytes = record.verifiedBytes ?? session?.items[index].outputBytes
            }
            guard let sid = session?.id, let hash = session?.items[index].outputDigest,
                  let outputID = session?.items[index].outputID ?? BatchPersistence.commit(for: sid, index: index),
                  let output = PHAsset.fetchAssets(withLocalIdentifiers: [outputID], options: nil).firstObject else { session?.items[index].state = .needsReview; continue }
            do {
                let job = try storage.make(); defer { try? storage.clean(job) }
                let digest = try await Task.detached {
                    let url = try PhotosAdapter.stage(PhotoChoice(asset: output), dir: job, stop: StopFlag())
                    return try JobStorage.hash(url, stop: StopFlag())
                }.value
                guard digest == hash else { session?.items[index].state = .needsReview; continue }
                session?.items[index].outputID = outputID; session?.items[index].state = .saved
                let item = session!.items[index]
                if let source = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject, source.modificationDate == item.sourceModified,
                   PhotosPropertyPolicy.verify(source: PhotosPropertySnapshot(source), target: PhotosPropertySnapshot(output)).essentialsMatch,
                   let sourceHash = item.sourceDigest, let sourceBytes = item.sourceBytes, let outputBytes = item.outputBytes {
                    session?.items[index].copy = VerifiedPhotoCopy(sourceID: item.id, destinationID: outputID, sourceDigest: sourceHash, outputDigest: hash, sourceBytes: sourceBytes, outputBytes: outputBytes, sourceModified: source.modificationDate, destinationModified: output.modificationDate, minimumSavings: session!.configuration.threshold)
                }
                CompressionIndex.shared.update(id: outputID, bytes: item.outputBytes ?? 0, modified: output.modificationDate, preset: session!.configuration.preset)
            } catch { session?.items[index].state = .needsReview }
        }
        _ = await checkpointOrPause()
    }
    func deleteOriginals(_ selected: Set<String>) {
        guard !running, let session, session.ended else { return }
        let eligible = session.eligibleIDs
        let copies = session.items.filter { selected.contains($0.id) && eligible.contains($0.id) }.compactMap(\.copy)
        guard !copies.isEmpty else { return }
        running = true; phase = "Đang xác minh lại nguồn và bản nén"; flag = StopFlag(); let stop = flag
        Task {
            message = await PhotosAdapter.replace(copies, storage: storage, stop: stop, willDelete: {
                if await UIApplication.shared.applicationState != .active { stop.cancel() }
            }, remove: { [weak self] eligible in
                guard let self else { throw MediaFailure.cancelled }
                let ids = Set(eligible.map(\.sourceID))
                try await self.setDeletion(ids, .pending)
                do {
                    try await PhotosAdapter.deleteSources(eligible)
                    try await self.setDeletion(ids, .deleted)
                    await CompressionIndex.shared.remove(Array(ids))
                } catch {
                    let e = error as NSError
                    let knownDenied = e.domain == PHPhotosErrorDomain && [3072, 3311].contains(e.code)
                    try await self.setDeletion(ids, knownDenied ? .kept : .uncertain)
                    throw error
                }
            })
            running = false; phase = "Kết quả phiên"; _ = await checkpointOrPause()
        }
    }
    private func setDeletion(_ ids: Set<String>, _ state: BatchDeletion) async throws {
        guard let count = session?.items.count else { return }
        for index in 0..<count where ids.contains(session!.items[index].id) { session?.items[index].deletion = state }
        try await checkpoint()
    }
    func recheckDeletion() {
        guard !running else { return }; running = true
        Task {
            guard let count = session?.items.count else { running = false; return }
            for index in 0..<count where session!.items[index].deletion == .uncertain {
                guard let copy = session?.items[index].copy else { continue }
                do {
                    let job = try storage.make(); defer { try? storage.clean(job) }
                    if try await PhotosAdapter.verifyReplacement(copy, in: job, stop: StopFlag()) { session?.items[index].deletion = .kept }
                } catch { }
            }
            running = false; _ = await checkpointOrPause()
        }
    }
}
