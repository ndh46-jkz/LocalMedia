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
        let known: Set<String> = Set([primary, current, "adjustmentData", "adjustmentBasePhoto", "adjustmentBaseVideo", "alternatePhoto"] + (video ? [] : ["photoProxy"]))
        if resources.contains(where: { !known.contains($0.role) }) { try fail("P_RESOURCE_UNKNOWN", "Có tài nguyên hình/tiếng hoặc thành phần chưa phân loại an toàn.") }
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
    static func auxiliary(index: Int, type: String, codecs: [String], identifiers: [String], associations: [String] = [], facts: StructureDiagnostic) throws -> AuxiliaryTrack {
        if type == "tmcd", !codecs.isEmpty, codecs.allSatisfy({ ["tmcd", "tc64", "cn32", "cn64"].contains($0) }) {
            return AuxiliaryTrack(index: index, role: .timecode, hasLocation: false)
        }
        // MetadataReferent describes an annotation's subject, not a rendering dependency.
        // All other association types require separate semantics (chapters, selections, etc.).
        guard associations.allSatisfy({ $0 == "metadataReferent.video" || $0 == "metadataReferent.audio" }) else {
            throw CompatibilityIssue(code: "V_AUX_ASSOCIATION", reason: "Track phụ có association chưa hỗ trợ; không tự bỏ.", facts: facts)
        }
        let essential: Set<String> = ["mdta/com.apple.quicktime.video-orientation", "mdta/com.apple.quicktime.location.iso6709", "mdta/com.apple.quicktime.creationdate"]
        let allowedPrefixes = ["mdta/com.apple.quicktime.camera.", "mdta/com.apple.quicktime.motion", "mdta/com.apple.quicktime.detected-face", "mdta/com.apple.quicktime.face", "mdta/com.apple.quicktime.location."]
        let allowedExact: Set<String> = ["mdta/com.apple.quicktime.make", "mdta/com.apple.quicktime.model", "mdta/com.apple.quicktime.software", "mdta/com.apple.quicktime.creationdate"]
        let forbidden = ["cinematic", "depth", "disparity", "spatial", "stereo", "hdr", "orientation", "intrinsic_matrix", "extrinsic_matrix"]
        // Camera calibration matrices describe capture, not presentation. Permit these exact known annotations.
        let annotations: Set<String> = ["mdta/com.apple.quicktime.camera.intrinsic_matrix", "mdta/com.apple.quicktime.camera.extrinsic_matrix"]
        let recognized = !identifiers.isEmpty && identifiers.allSatisfy { id in
            let lower = id.lowercased()
            if annotations.contains(lower) || essential.contains(lower) { return true }
            return !forbidden.contains(where: { lower.contains($0) }) && (allowedExact.contains(lower) || allowedPrefixes.contains(where: { lower.hasPrefix($0) }))
        }
        guard type == "meta", !codecs.isEmpty, codecs.allSatisfy({ ["mebx", "mett", "metx"].contains($0) }), recognized else {
            let code = ["text", "sbtl", "subt", "clcp"].contains(type) ? "V_AUX_CONTENT" : "V_AUX_UNKNOWN"
            throw CompatibilityIssue(code: code, reason: "Track #\(index) (\(type), codec \(codecs.joined(separator: ",")), \(identifiers.count) định danh): chưa xác minh được vai trò hoặc mang nội dung cần giữ; không tự loại bỏ.", facts: facts)
        }
        return AuxiliaryTrack(index: index, role: identifiers.contains(where: { essential.contains($0.lowercased()) }) ? .presentationMetadata : identifiers.contains(where: { $0.lowercased().contains("motion") }) ? .motionMetadata : .timedMetadata,
                              hasLocation: identifiers.contains(where: { $0.lowercased() == "mdta/com.apple.quicktime.location.iso6709" }),
                              preserve: identifiers.contains(where: { essential.contains($0.lowercased()) }))
    }
}

/// Unknown strings may embed user data. Report their count, never arbitrary identifier text.
enum MetadataSchemaDiagnostic {
    static func names(_ identifiers: [String]) -> [String] {
        identifiers.prefix(64).map { id in
            let lower = id.lowercased()
            let exact: Set<String> = [
                "mdta/com.apple.quicktime.video-orientation", "mdta/com.apple.quicktime.location.iso6709",
                "mdta/com.apple.quicktime.make", "mdta/com.apple.quicktime.model", "mdta/com.apple.quicktime.software", "mdta/com.apple.quicktime.creationdate",
                "mdta/com.apple.quicktime.detected-face", "mdta/com.apple.quicktime.face", "mdta/com.apple.quicktime.motion",
                "mdta/com.apple.quicktime.camera.identifier", "mdta/com.apple.quicktime.camera.intrinsic_matrix", "mdta/com.apple.quicktime.camera.extrinsic_matrix",
                "mdta/com.apple.quicktime.camera.framereadouttimeinmicroseconds", "mdta/com.apple.quicktime.camera.lens_stabilization_info"]
            guard exact.contains(lower) else { return "unrecognized_identifier_redacted" }
            return lower
        }
    }
}
