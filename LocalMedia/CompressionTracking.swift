import Foundation
import ImageIO
@preconcurrency import AVFoundation
@preconcurrency import Photos

struct SavingsAssessment: Equatable, Sendable {
    enum Status: String { case unknown, noSavings, low, meets }
    let status: Status
    let percent: Double?
    init(source: Int64?, output: Int64, threshold: Int) {
        guard let source, source > 0, output > 0 else { status = .unknown; percent = nil; return }
        let difference = source - output
        percent = Double(difference) / Double(source) * 100
        if difference <= 0 { status = .noSavings }
        else { status = Decimal(difference) * 100 >= Decimal(source) * Decimal(min(100, max(0, threshold))) ? .meets : .low }
    }
}
@MainActor final class CompressionPreferences: ObservableObject {
    static let shared = CompressionPreferences()
    let defaults: UserDefaults
    @Published private(set) var revision = 0
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func threshold(_ preset: Preset) -> Int {
        let key = "savings." + preset.rawValue
        if defaults.object(forKey: key) != nil { return min(100, max(0, defaults.integer(forKey: key) / 5 * 5)) }
        return [Preset.preserve: 15, .balanced: 30, .compact: 45, .extreme: 60][preset]!
    }
    func setThreshold(_ value: Int, preset: Preset) { defaults.set(min(100, max(0, value / 5 * 5)), forKey: "savings." + preset.rawValue); revision += 1 }
    func resetThresholds() { for preset in Preset.allCases { defaults.removeObject(forKey: "savings." + preset.rawValue) }; revision += 1 }
    func lastPreset(video: Bool) -> Preset { defaults.string(forKey: video ? "preset.video" : "preset.image").flatMap(Preset.init(rawValue:)) ?? .balanced }
    func setPreset(_ preset: Preset, video: Bool) { defaults.set(preset.rawValue, forKey: video ? "preset.video" : "preset.image") }
    func lastImageFormat() -> ImageOutputFormat { defaults.string(forKey: "image.outputFormat").flatMap(ImageOutputFormat.init(rawValue:)) ?? .automatic }
    func setImageFormat(_ format: ImageOutputFormat) { defaults.set(format.rawValue, forKey: "image.outputFormat") }
    func lastVideoHint() -> ContentHint { defaults.string(forKey: "video.contentHint").flatMap(ContentHint.init(rawValue:)) ?? .auto }
    func setVideoHint(_ hint: ContentHint) { defaults.set(hint.rawValue, forKey: "video.contentHint") }
    func lastMode() -> String { defaults.string(forKey: "ui.lastMode") ?? "manual" }
    func setMode(_ mode: String) { defaults.set(mode, forKey: "ui.lastMode") }
    func lastBatchPreset() -> Preset { defaults.string(forKey: "batch.preset").flatMap(Preset.init(rawValue:)) ?? .balanced }
    func setBatchPreset(_ preset: Preset) { defaults.set(preset.rawValue, forKey: "batch.preset") }
    func lastBatchAction() -> BatchAction { defaults.string(forKey: "batch.action").flatMap(BatchAction.init(rawValue:)) ?? .replace }
    func setBatchAction(_ action: BatchAction) { defaults.set(action.rawValue, forKey: "batch.action") }
    func cloudAutoDownload() -> Bool { defaults.object(forKey: "download.autoSelected") as? Bool ?? true }
    func setCloudAutoDownload(_ enabled: Bool) { defaults.set(enabled, forKey: "download.autoSelected") }
}
struct CompressionRecord: Codable, Sendable {
    var preset: Preset?
    let bytes: Int64
    let modified: Date?
}
@MainActor final class CompressionIndex: ObservableObject {
    static let shared = CompressionIndex()
    @Published private(set) var records: [String: CompressionRecord] = [:]
    private let url: URL
    private let writer = DispatchQueue(label: "LocalMedia.index.persistence")
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalMedia/compression-index.json")
        if let data = try? Data(contentsOf: self.url), data.count < 32 * 1024 * 1024 { records = (try? JSONDecoder().decode([String: CompressionRecord].self, from: data)) ?? [:] }
    }
    func record(for asset: PHAsset) -> CompressionRecord? { records[asset.localIdentifier].flatMap { $0.modified == asset.modificationDate ? $0 : nil } }
    func update(id: String, bytes: Int64, modified: Date?, preset: Preset? = nil) {
        guard bytes > 0 else { return }
        let previous = records[id]
        records[id] = CompressionRecord(preset: preset ?? (previous?.modified == modified ? previous?.preset : nil), bytes: bytes, modified: modified)
        persist()
    }
    func remove(_ ids: [String]) { for id in ids { records.removeValue(forKey: id) }; persist() }
    func reconcile(_ versions: [String: Date?], fullAccess: Bool) {
        var changed = false
        for (id, record) in records {
            if let version = versions[id] { if version != record.modified { records.removeValue(forKey: id); changed = true } }
            else if fullAccess { records.removeValue(forKey: id); changed = true }
        }
        if changed { persist() }
    }
    func flush() async { await withCheckedContinuation { continuation in writer.async { continuation.resume() } } }
    private func persist() {
        let snapshot = records, url = url
        writer.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
enum CompressionMarker {
    static let prefix = "LocalMedia/1/"
    static func value(_ preset: Preset) -> String { prefix + preset.rawValue }
    static func preset(_ value: String) -> Preset? { value.hasPrefix(prefix) ? Preset(rawValue: String(value.dropFirst(prefix.count))) : nil }
    static func videoItem(_ preset: Preset) -> AVMetadataItem {
        let item = AVMutableMetadataItem(); item.identifier = .quickTimeMetadataDescription
        item.dataType = "com.apple.metadata.datatype.UTF-8"; item.value = value(preset) as NSString
        return item
    }
    static func read(_ url: URL) async -> Preset? {
        guard url.isFileURL else { return nil }
        if !StagedMediaKind.isVideoURL(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let iptc = p[kCGImagePropertyIPTCDictionary as String] as? [String: Any], let keywords = iptc[kCGImagePropertyIPTCKeywords as String] as? [String] {
            return keywords.compactMap(preset).first
        }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items where item.identifier == .quickTimeMetadataDescription {
            if let text = item.stringValue, let preset = preset(text) { return preset }
        }
        return nil
    }
}
/// Common encode/validation path for manual and automatic callers. Preset constants remain in the existing engines.
enum CompressionJob {
    static func run(source: URL, dir: URL, preset: Preset, threshold: Int, hint: ContentHint, format: ImageOutputFormat, stop: StopFlag,
                    videoInfo: VideoInfo? = nil, videoPlan: Plan? = nil) async throws -> MediaResult {
        let before = try JobStorage.hash(source, stop: stop)
        var result: MediaResult
        if !StagedMediaKind.isVideoURL(source) {
            result = try ImageEngine.run(source: source, dir: dir, preset: preset, stop: stop, format: format)
        } else {
            let info: VideoInfo
            if let videoInfo { info = videoInfo } else { info = try await VideoEngine.inspect(source, stop: stop) }
            let plan = try videoPlan ?? Planner.video(info.facts, preset: preset, hint: hint)
            result = try await VideoEngine.run(source: source, dir: dir, info: info, plan: plan, stop: stop)
        }
        guard try JobStorage.hash(source, stop: stop) == before else { throw MediaFailure.invalid("Source immutability validation failed") }
        result.sourceDigest = before; result.usedPreset = preset; result.minimumSavings = threshold
        return result
    }
}
