import Foundation

/// Technical facts only. Never store resource names, asset IDs, paths or metadata values. Only recognized schema identifiers are logged.
struct StructureDiagnostic: Codable, Sendable {
    var resources: [String] = []
    var selectedResource: String?
    var assetSubtypeBits: UInt64?
    var tracks: [TrackDiagnostic] = []
    var protectedContent: Bool? = nil
    var notes: [String] = []
    var stage: String?
    var stagedBytes: Int64?
    var stagedExtension: String?
    var containerBrand: String?
    var loadState: String?
    var loadedTrackCount: Int?
    var nativeErrors: [NativeErrorCode]?
    var validation: ValidationDiagnostic?
}
struct TrackDiagnostic: Codable, Sendable {
    let role: String
    let codecs: [String]
    let segments: Int
    let formatCount: Int
    var identifiers: [String] = []
    var associations: [String] = []
    var classification: String?
    var start: Double?, end: Double?, duration: Double?
    var timescale: Int32?
}
struct CompatibilityIssue: LocalizedError, Sendable {
    let code: String, reason: String
    let facts: StructureDiagnostic
    var errorDescription: String? {
        let summary = (try? JSONEncoder().encode(facts)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "[\(code)] \(reason)\n\(summary)"
    }
}
final class StructureLog: @unchecked Sendable {
    static let shared = StructureLog()
    private let lock = NSLock()
    struct Event: Codable { let code: String; let facts: StructureDiagnostic }
    private var url: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalMedia/structure.json") }
    func record(_ code: String, _ facts: StructureDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        var records = [Event]()
        if let n = try? JobStorage.size(url), n < 262144, let data = try? Data(contentsOf: url) {
            records = (try? JSONDecoder().decode([Event].self, from: data)) ?? []
        }
        records = Array(records.suffix(29)); records.append(Event(code: code, facts: facts))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: url, options: .atomic) }
    }
    func clear() { lock.lock(); defer { lock.unlock() }; try? Data("[]".utf8).write(to: url, options: .atomic) }
}

struct PhotoResourceFact: Sendable {
    let role: String
    let isRaw: Bool
}
enum PhotoResourcePolicy {
    /// Select a current full-size rendering when edits exist; never silently fall back to an unedited original.
    static func select(_ resources: [PhotoResourceFact], video: Bool, facts: StructureDiagnostic) throws -> Int {
        func fail(_ code: String, _ message: String) throws -> Never { throw CompatibilityIssue(code: code, reason: message, facts: facts) }
        if resources.contains(where: { $0.isRaw }) { try fail("P_RAW", "Mục có tài nguyên RAW chưa được hỗ trợ.") }
        if resources.contains(where: { $0.role.contains("pairedVideo") }) { try fail("P_LIVE", "Live Photo có ảnh và video ghép cặp; chưa hỗ trợ nén độc lập an toàn.") }
        let primary = video ? "video" : "photo", current = video ? "fullSizeVideo" : "fullSizePhoto"
        if video && resources.contains(where: { $0.role == "audio" }) { try fail("P_EXTRA_AUDIO", "Có tài nguyên âm thanh độc lập chưa thể ghép an toàn.") }
        let rendered = resources.indices.filter { resources[$0].role == current }
        if rendered.count > 1 { try fail("P_CURRENT_AMBIGUOUS", "Có nhiều bản hiển thị đầy đủ; chưa xác định được nguồn chính.") }
        if let index = rendered.first { return index }
        if resources.contains(where: { $0.role == "adjustmentData" || $0.role.hasPrefix("adjustmentBase") }) {
            try fail("P_EDITED_NO_RENDER", "Mục có chỉnh sửa nhưng không có bản hiển thị đầy đủ để nén; không tự lấy bản chưa chỉnh sửa.")
        }
        let originals = resources.indices.filter { resources[$0].role == primary }
        guard originals.count == 1 else { try fail("P_PRIMARY_AMBIGUOUS", "Không xác định duy nhất được tài nguyên ảnh/video chính.") }
        return originals[0]
    }
}

enum AuxiliaryRole: String, Sendable { case timedMetadata, motionMetadata, timecode, presentationMetadata }
struct AuxiliaryTrack: Sendable {
    let index: Int, role: AuxiliaryRole
    let hasLocation: Bool
    var preserve = false
}
enum TrackPolicy {
    /// Metadata is annotation, not another audiovisual stream. Keep only useful timed
    /// basics; unknown Apple identifiers/associations do not veto ordinary Camera video.
    static func auxiliary(index: Int, type: String, codecs: [String], identifiers: [String], facts: StructureDiagnostic) throws -> AuxiliaryTrack {
        if type == "tmcd" { return AuxiliaryTrack(index: index, role: .timecode, hasLocation: false) }
        guard type == "meta" else {
            throw CompatibilityIssue(code: "V_AUX_CONTENT", reason: "Có track nội dung ngoài hình/tiếng chưa hỗ trợ; không tự bỏ.", facts: facts)
        }
        let ids = identifiers.map { $0.lowercased() }
        let keep = ids.contains("mdta/com.apple.quicktime.video-orientation") || ids.contains("mdta/com.apple.quicktime.location.iso6709") || ids.contains("mdta/com.apple.quicktime.creationdate")
        return AuxiliaryTrack(index: index, role: keep ? .presentationMetadata : .timedMetadata,
            hasLocation: ids.contains("mdta/com.apple.quicktime.location.iso6709"), preserve: keep)
    }
}
