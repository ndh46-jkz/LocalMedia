import Foundation
@preconcurrency import AVFoundation

/// Older SDKs do not publish the name. Accept only the observed video bit, not all unknown bits.
enum PhotoSubtypeCompatibility {
    static let screenRecording: UInt = 1 << 19

}
struct NativeErrorCode: Codable, Sendable, Equatable {
    let domain: String
    let code: Int
    static func chain(_ error: Error) -> [NativeErrorCode] {
        var result = [NativeErrorCode](), current: NSError? = error as NSError
        for _ in 0..<5 {
            guard let value = current else { break }
            result.append(NativeErrorCode(domain: value.domain, code: value.code))
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }
}
enum ImportDiagnostics {
    static func issue(_ code: String, stage: String, reason: String, error: Error? = nil, facts: StructureDiagnostic = StructureDiagnostic()) -> CompatibilityIssue {
        var facts = facts
        facts.stage = stage
        if let error { facts.nativeErrors = NativeErrorCode.chain(error) }
        StructureLog.shared.record(code, facts)
        return CompatibilityIssue(code: code, reason: reason, facts: facts)
    }
}

enum StagedMediaKind: String, Sendable {
    case mov, mp4, jpg, heic, png
    var video: Bool { self == .mov || self == .mp4 }
    static func isVideoURL(_ url: URL) -> Bool {
        if let detected = StagingFile.detectedKind(at: url) { return detected.video }
        return StagedMediaKind(rawValue: url.pathExtension.lowercased())?.video ?? false
    }
}
enum StagingFile {
    static func currentSize(_ url: URL) throws -> Int64 {
        // NSURL resourceValues may cache an earlier size (including zero) across a write.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? NSNumber, bytes.int64Value > 0 else { throw MediaFailure.invalid("Staged file is not a nonempty regular file") }
        return bytes.int64Value
    }
    static func kind(header: Data) -> StagedMediaKind? {
        if header.count >= 3 && header.starts(with: [0xff, 0xd8, 0xff]) { return .jpg }
        if header.count >= 8 && header.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return .png }
        guard header.count >= 12, String(data: header[4..<8], encoding: .ascii) == "ftyp" else { return nil }
        let brand = String(data: header[8..<12], encoding: .ascii) ?? ""
        if brand == "qt  " { return .mov }
        if ["isom", "iso2", "mp41", "mp42", "M4V ", "avc1"].contains(brand) { return .mp4 }
        if ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"].contains(brand) { return .heic }
        return nil
    }
    static func detectedKind(at url: URL) -> StagedMediaKind? {
        guard url.isFileURL,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 32) else { return nil }
        return kind(header: header)
    }
    /// Called only after the streaming handle is closed. Rename an owned temporary copy, never its source.
    static func finalize(_ pending: URL, in directory: URL, expectedVideo: Bool?, stop: StopFlag,
                         facts initial: StructureDiagnostic = StructureDiagnostic()) throws -> URL {
        try stop.check()
        var facts = initial; facts.stage = "staging.finalize"
        guard pending.lastPathComponent == "source.pending",
              pending.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw ImportDiagnostics.issue("I_STAGE_OWNERSHIP", stage: "staging.finalize", reason: "Từ chối hoàn tất tệp tạm ngoài thư mục job.", facts: facts)
        }
        let bytes: Int64
        do { bytes = try currentSize(pending) }
        catch { throw ImportDiagnostics.issue("I_STAGE_FILE", stage: "staging.finalize", reason: "Tệp tạm thiếu, rỗng hoặc không phải file thường.", error: error, facts: facts) }
        facts.stagedBytes = bytes
        let header: Data
        do {
            let handle = try FileHandle(forReadingFrom: pending); defer { try? handle.close() }
            header = try handle.read(upToCount: 32) ?? Data()
        } catch { throw ImportDiagnostics.issue("I_STAGE_READ", stage: "staging.finalize", reason: "Không đọc lại được tệp tạm đã đóng.", error: error, facts: facts) }
        guard let type = kind(header: header) else {
            throw ImportDiagnostics.issue("I_STAGE_CONTAINER", stage: "staging.finalize", reason: "Không nhận diện được container từ nội dung tệp tạm; không đoán theo tên nguồn.", facts: facts)
        }
        facts.stagedExtension = type.rawValue
        if header.count >= 12, String(data: header[4..<8], encoding: .ascii) == "ftyp" { facts.containerBrand = String(data: header[8..<12], encoding: .ascii) }
        if let expectedVideo, expectedVideo != type.video {
            throw ImportDiagnostics.issue("I_STAGE_ROLE", stage: "staging.finalize", reason: "Nội dung tệp tạm không khớp vai trò resource đã chọn.", facts: facts)
        }
        let ready = directory.appendingPathComponent("source.\(type.rawValue)")
        do { try FileManager.default.moveItem(at: pending, to: ready) }
        catch { throw ImportDiagnostics.issue("I_STAGE_RENAME", stage: "staging.finalize", reason: "Không thể hoàn tất tên/extension tệp tạm.", error: error, facts: facts) }
        try stop.check()
        StructureLog.shared.record("I_STAGE_COMPLETE", facts)
        return ready
    }
}

/// A picker selection keeps its grant while queued and until staging has finished.
final class ScopedURLLease: @unchecked Sendable {
    let url: URL
    let acquired: Bool
    private let lock = NSLock()
    private var finished = false
    init(_ url: URL) { self.url = url; acquired = url.isFileURL && url.startAccessingSecurityScopedResource() }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }; finished = true
        if acquired { url.stopAccessingSecurityScopedResource() }
    }
    deinit { finish() }
}

enum AssetTrackLoading {
    static func load(facts: StructureDiagnostic, operation: () async throws -> [AVAssetTrack]) async throws -> [AVAssetTrack] {
        var facts = facts
        let tracks: [AVAssetTrack]
        do { tracks = try await operation() }
        catch {
            facts.loadState = "tracks_load_failed"
            throw ImportDiagnostics.issue("V_TRACKS_LOAD", stage: "asset.load_tracks", reason: "AVFoundation không tải được tracks; không đồng nghĩa asset không có video.", error: error, facts: facts)
        }
        facts.loadState = "tracks_loaded"; facts.loadedTrackCount = tracks.count
        guard !tracks.isEmpty else { throw ImportDiagnostics.issue("V_TRACKS_EMPTY", stage: "asset.load_tracks_complete", reason: "Tải tracks thành công nhưng danh sách rỗng; cần đối chiếu staging và runtime.", facts: facts) }
        return tracks
    }
}

enum PhotoResourceCopy {
    typealias Receiver = @Sendable (Data) -> Void
    typealias Completion = @Sendable (Error?) -> Void
    typealias Cancel = @Sendable () -> Void
    /// Both PhotoKit and regression fixtures use this exact completion -> close -> finalize ordering.
    static func stage(in directory: URL, expectedVideo: Bool, stop: StopFlag, facts: StructureDiagnostic,
                      accessCheck: @Sendable () throws -> Void = {},
                      start: (_ receive: @escaping Receiver, _ complete: @escaping Completion) -> Cancel) throws -> URL {
        try accessCheck()
        let pending = directory.appendingPathComponent("source.pending")
        guard !FileManager.default.fileExists(atPath: pending.path), FileManager.default.createFile(atPath: pending.path, contents: nil) else { throw MediaFailure.disk }
        let stream = try PhotoStream(url: pending, stop: stop)
        let done = DispatchSemaphore(value: 0), result = PhotoCompletion()
        let cancel = start({ stream.receive($0) }, { result.error = $0; done.signal() })
        var accessFailure: Error?
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            do { try stop.check(); try stream.check(); try accessCheck() }
            catch { accessFailure = error; cancel() }
        }
        do { try stream.close() }
        catch let error as MediaFailure { throw error }
        catch { throw ImportDiagnostics.issue("P_STAGE_CLOSE", stage: "photos.resource_close", reason: "Không đóng/đồng bộ được tệp staging.", error: error, facts: facts) }
        try stop.check()
        if let accessFailure { throw accessFailure }
        if let error = result.error { throw ImportDiagnostics.issue("P_RESOURCE_READ", stage: "photos.resource_read", reason: "Không đọc được resource đã chọn. Xem native domain/code để phân biệt cần mạng, mất quyền, resource thiếu hoặc lỗi mạng.", error: error, facts: facts) }
        return try StagingFile.finalize(pending, in: directory, expectedVideo: expectedVideo, stop: stop, facts: facts)
    }
}
