import Foundation
import CoreFoundation
import CryptoKit

enum Preset: String, CaseIterable, Identifiable, Codable, Sendable {
    case preserve = "Preserve", balanced = "Balanced", compact = "Compact", extreme = "Extreme"
    var id: String { rawValue }
    var quality: Double { switch self { case .preserve: 0.92; case .balanced: 0.82; case .compact: 0.65; case .extreme: 0.45 } }
    var bpp: Double { switch self { case .preserve: 0.14; case .balanced: 0.10; case .compact: 0.065; case .extreme: 0.04 } }
}
enum ContentHint: String, CaseIterable, Identifiable, Sendable {
    case auto = "Auto", text = "Screen / text", motion = "Camera / motion"
    var id: String { rawValue }
}
struct VideoFacts: Sendable {
    let width: Int, height: Int
    let fps: Double, duration: Double, bitrate: Double, audioRate: Double
}
struct Plan: Sendable {
    let bitrate: Int
    let estimatedBytes: Int64
    let explanation: String
    let transformation = VideoTransformation()
}
enum MediaFailure: LocalizedError {
    case unsupported(String), invalid(String), disk, cancelled
    var errorDescription: String? {
        switch self {
        case .unsupported(let s): "Unsupported: \(s)"
        case .invalid(let s): s
        case .disk: "Insufficient local disk space. Source is unchanged."
        case .cancelled: "Interrupted. Source is unchanged."
        }
    }
}
enum Planner {
    static func video(_ f: VideoFacts, preset: Preset, hint: ContentHint) throws -> Plan {
        guard f.width > 0, f.height > 0, f.width <= 4096, f.height <= 4096,
              f.duration.isFinite, f.duration > 0, f.duration < 86400,
              f.fps.isFinite, f.fps > 0, f.fps <= 120,
              f.bitrate.isFinite, f.bitrate > 0, f.audioRate.isFinite, f.audioRate >= 0 else {
            throw MediaFailure.unsupported("Invalid or unknown stream statistics")
        }
        let pixels = Double(f.width) * Double(f.height)
        let factor = hint == .text ? 1.35 : (hint == .motion ? 1.2 : 1)
        let ceiling = max(250_000, pixels * f.fps * preset.bpp * factor)
        let rate = max(100_000, min(ceiling, f.bitrate * 0.95))
        let bytes = (rate + f.audioRate) * f.duration / 8 * 1.04 + 65536
        guard bytes < Double(Int64.max), bytes.isFinite else { throw MediaFailure.unsupported("Size overflow") }
        return Plan(bitrate: Int(rate), estimatedBytes: Int64(bytes), explanation: "HEVC, original resolution and VFR timestamps; audio retained. Size is an uncalibrated estimate, not a promise.")
    }
    static func hasSavings(source: Int64, output: Int64) -> Bool {
        source > 0 && output > 0 && output < source && source - output >= max(4096, Int64(Double(source) * 0.05))
    }
    static func diskRequired(stage: Int64, output: Int64, destinationCopy: Bool) throws -> Int64 {
        guard stage >= 0, output >= 0 else { throw MediaFailure.disk }
        let (copy, a) = output.multipliedReportingOverflow(by: destinationCopy ? 2 : 1)
        let (total, b) = stage.addingReportingOverflow(copy)
        let (safe, c) = total.addingReportingOverflow(64 * 1024 * 1024)
        guard !a, !b, !c else { throw MediaFailure.disk }
        return safe
    }
}
enum FieldState: String, Sendable { case preserved, transformed, unsupported, missing, unverified }
struct MetadataField: Identifiable, Sendable {
    var id: String { key }
    let key: String, source: String, target: String, state: FieldState
    var provenance: String { "Embedded file (ImageIO / AVFoundation)" }
    var unit: String? {
        if key.hasSuffix("Latitude") || key.hasSuffix("Longitude") { return "degrees; hemisphere is a separate reference field" }
        if key.hasSuffix("Altitude") { return "meters; altitude reference is separate" }
        return nil
    }
}
indirect enum MetadataValue: Equatable, Sendable {
    case text(String), number(Double), date(Date), flag(Bool), sequence([MetadataValue]), dataDigest(String), unreadable
    static func capture(_ value: Any) -> MetadataValue {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .flag(n.boolValue) }
            return n.doubleValue.isFinite ? .number(n.doubleValue) : .unreadable
        }
        if let date = value as? Date { return .date(date) }
        if let text = value as? String { return text.utf8.count <= 65536 ? .text(text) : .unreadable }
        if let data = value as? Data, data.count <= 1024 * 1024 { return .dataDigest(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()) }
        if let array = value as? [Any], array.count <= 1024 { return .sequence(array.map(capture)) }
        return .unreadable
    }
    var display: String {
        switch self {
        case .text(let s): s
        case .number(let n): String(n)
        case .date(let d): d.ISO8601Format()
        case .flag(let b): String(b)
        case .sequence(let a): a.map(\.display).joined(separator: ", ")
        case .dataDigest(let s): "Data SHA256: " + s
        case .unreadable: "Unreadable / unsupported value type"
        }
    }
}
enum MetadataDiff {
    static func compare(_ source: [String: String], _ target: [String: String]) -> [MetadataField] {
        compare(source.mapValues { .text($0) }, target.mapValues { .text($0) })
    }
    static func compare(_ source: [String: MetadataValue], _ target: [String: MetadataValue]) -> [MetadataField] {
        Set(source.keys).union(target.keys).sorted().map { key in
            let a = source[key], b = target[key]
            let state: FieldState
            if a == .unreadable || b == .unreadable { state = .unverified }
            else if a == nil { state = .missing }
            else if key.hasPrefix("{GPS}."), case .number(let x)? = a, case .number(let y)? = b,
                    ["Latitude", "Longitude", "Altitude"].contains(String(key.split(separator: ".").last ?? "")) {
                // Decimal-degree/altitude rational round trips: about 1 cm, not arbitrary field equality.
                let tolerance = key.hasSuffix("Altitude") ? 0.01 : 0.0000001
                state = abs(x - y) <= tolerance ? .preserved : .unsupported
            } else { state = a == b ? .preserved : .unsupported }
            return MetadataField(key: key, source: a?.display ?? "Absent", target: b?.display ?? "Absent", state: state)
        }
    }
}
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    func check() throws { lock.lock(); let value = stopped; lock.unlock(); if value { throw MediaFailure.cancelled } }
}

struct TechnicalStats: Codable, Sendable {
    let width: Int, height: Int
    let duration: Double, requestedBitrate: Int?
}
struct DiagnosticRecord: Codable, Sendable {
    let sourceBytes: Int64, outputBytes: Int64
    let stats: TechnicalStats?
    let elapsedSeconds: Double, thermal: Int
    let metadataWarnings: Int
}
@MainActor enum Diagnostics {
    static var url: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalMedia/diagnostics.json") }
    static func read() -> [DiagnosticRecord] {
        guard let size = try? JobStorage.size(url), size < 1024 * 1024,
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([DiagnosticRecord].self, from: data)) ?? []
    }
    static func append(_ record: DiagnosticRecord) {
        var records = Array(read().suffix(49)); records.append(record)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
        } catch { /* Diagnostic persistence must never turn an unverified job into success. */ }
    }
    static func clear() { StructureLog.shared.clear(); try? Data("[]".utf8).write(to: url, options: .atomic) }
}
enum ExportName {
    static func base(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = String(base.unicodeScalars.filter { allowed.contains($0) }.prefix(64))
        return filtered.trimmingCharacters(in: .whitespaces).isEmpty ? "LocalMedia" : filtered
    }
}
