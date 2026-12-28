import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

enum ImageOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic, original, heic, jpeg
    var id: String { rawValue }
    var titleVI: String { switch self { case .automatic: "Tự động"; case .original: "Giữ định dạng gốc"; case .heic: "HEIC"; case .jpeg: "JPEG" } }
}
struct ImageInfo {
    let type: CFString
    let properties: [String: Any]
    let width: Int, height: Int
}
struct MediaResult: Sendable {
    let source: URL, output: URL
    let sourceBytes: Int64, outputBytes: Int64
    let fields: [MetadataField]
    let warning: String
    let isVideo: Bool
    var stats: TechnicalStats? = nil
    var evidence: [MetadataField] = []
    var technicalNotes: [String] = []
    var inputFormat: String? = nil
    var sourceDigest: String? = nil
    var usedPreset: Preset = .balanced
    var minimumSavings: Int = 30
    var assessment: SavingsAssessment { SavingsAssessment(source: sourceBytes, output: outputBytes, threshold: minimumSavings) }
    var meetsThreshold: Bool { assessment.status == .meets }
    var comparisonFields: [MetadataField] { fields + evidence }
    var requiresWarningAcknowledgment: Bool { PracticalMetadataPolicy.needsAcknowledgment(fields: comparisonFields, hasSavings: hasSavings) }
    var hasSavings: Bool { Planner.hasSavings(source: sourceBytes, output: outputBytes) }
}
enum ImageEngine {
    static func outputType(_ info: ImageInfo, format: ImageOutputFormat) throws -> CFString {
        let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let target: String
        switch format {
        case .automatic: target = supported.contains(UTType.heic.identifier) ? UTType.heic.identifier : info.type as String
        case .original: target = info.type as String
        case .heic: target = UTType.heic.identifier
        case .jpeg: target = UTType.jpeg.identifier
        }
        guard supported.contains(target) else { throw MediaFailure.unsupported("Native image encoder unavailable for selected format") }
        return target as CFString
    }
    static func formatName(_ type: CFString) -> String {
        switch type as String {
        case UTType.heic.identifier: "HEIC"
        case UTType.png.identifier: "PNG"
        default: "JPEG"
        }
    }
    static func isOpaqueAlphaInfo(_ info: CGImageAlphaInfo) -> Bool {
        [.none, .noneSkipFirst, .noneSkipLast].contains(info)
    }
    /// Returns true when the image has no alpha channel or when every single pixel has alpha == 255.
    /// Avoids rejecting real iOS RGBA8 screenshots that carry an unused opaque alpha channel.
    static func isEffectivelyOpaque(_ image: CGImage) -> Bool {
        if isOpaqueAlphaInfo(image.alphaInfo) { return true }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return false }
        let bytesPerRow = width * 4
        var buffer = Data(count: bytesPerRow * height)
        let rendered = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return false }
        return buffer.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 3
            while index < bytes.count {
                if bytes[index] != 255 { return false }
                index += 4
            }
            return true
        }
    }
    private static func opaqueCopy(of image: CGImage) -> CGImage? {
        guard let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
    static func inspect(_ url: URL) throws -> ImageInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(src), [UTType.jpeg.identifier, UTType.heic.identifier, UTType.png.identifier].contains(type as String),
              CGImageSourceGetCount(src) == 1,
              CGImageSourceGetStatus(src) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int,
              let h = props[kCGImagePropertyPixelHeight as String] as? Int,
              w > 0, h > 0, w <= 16000, h <= 16000, Int64(w) * Int64(h) <= 30_000_000,
              (props[kCGImagePropertyDepth as String] as? Int ?? 0) == 8,
              (props[kCGImagePropertyColorModel as String] as? String) == "RGB" else {
            throw MediaFailure.unsupported("Only single opaque 8-bit RGB JPEG/HEIC/PNG up to 30 MP is supported")
        }
        // Known SDK auxiliary identifiers; absence is not a proof about proprietary fields.
        let auxiliary = ["urn:com:apple:photo:2017:aux:depth", "urn:com:apple:photo:2017:aux:disparity",
                         "urn:com:apple:photo:2018:aux:portraiteffectsmatte", "urn:com:apple:photo:2020:aux:hdrgainmap",
                         "urn:iso:std:iso:ts:21496:-1"]
        for key in auxiliary where CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, key as CFString) != nil {
            throw MediaFailure.unsupported("Image contains depth, matte or HDR gain-map data")
        }
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil), image.bitsPerComponent == 8,
              let space = image.colorSpace, space.model == .rgb,
              [CGColorSpace.sRGB, CGColorSpace.displayP3].contains(space.name ?? "" as CFString) else {
            throw MediaFailure.unsupported("Unknown color profile or image decoder")
        }
        let reportsAlpha = (props[kCGImagePropertyHasAlpha as String] as? Bool ?? false)
        if reportsAlpha || !isOpaqueAlphaInfo(image.alphaInfo) {
            guard isEffectivelyOpaque(image) else {
                throw MediaFailure.unsupported("Image contains transparency (alpha channel); LocalMedia does not drop alpha silently")
            }
        }
        let orientation = props[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard (1...8).contains(orientation) else { throw MediaFailure.unsupported("Invalid orientation") }
        return ImageInfo(type: type, properties: props, width: w, height: h)
    }
    static let allowed: [String: Set<String>] = [
        "{Exif}": ["DateTimeOriginal", "OffsetTimeOriginal", "SubsecTimeOriginal"],
        "{TIFF}": ["DateTime"],
        "{GPS}": ["Latitude", "LatitudeRef", "Longitude", "LongitudeRef", "Altitude", "AltitudeRef", "TimeStamp", "DateStamp"]
    ]
    static func snapshot(_ props: [String: Any]) -> [String: MetadataValue] {
        var flat = [String: MetadataValue]()
        for (group, keys) in allowed {
            if let values = props[group] as? [String: Any] {
                for key in keys { if let value = values[key] { flat["\(group).\(key)"] = MetadataValue.capture(value) } }
            }
        }
        for key in ["Orientation", "ProfileName", "ColorModel", "Depth"] {
            if let value = props[key] { flat[key] = MetadataValue.capture(value) }
        }
        return flat
    }
    static func run(source: URL, dir: URL, preset: Preset, stop: StopFlag, format: ImageOutputFormat = .original) throws -> MediaResult {
        let info = try inspect(source)
        try stop.check()
        let bytes = try JobStorage.size(source)
        try JobStorage.budget(at: dir, bytes: try Planner.diskRequired(stage: 0, output: max(bytes, 32 * 1024 * 1024), destinationCopy: true))
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw MediaFailure.invalid("Image decode failed") }
        let targetType = try outputType(info, format: format)
        let ext: String
        switch targetType as String {
        case UTType.jpeg.identifier: ext = "jpg"
        case UTType.png.identifier: ext = "png"
        default: ext = "heic"
        }
        let partial = dir.appendingPathComponent("output.partial.\(ext)")
        guard let dst = CGImageDestinationCreateWithURL(partial as CFURL, targetType, 1, nil) else { throw MediaFailure.unsupported("Native image encoder unavailable") }
        var properties: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: preset.quality,
            kCGImagePropertyOrientation as String: info.properties[kCGImagePropertyOrientation as String] ?? 1]
        for (group, keys) in allowed {
            if let dictionary = info.properties[group] as? [String: Any] { properties[group] = dictionary.filter { keys.contains($0.key) } }
        }
        properties[kCGImagePropertyIPTCDictionary as String] = [kCGImagePropertyIPTCKeywords as String: [CompressionMarker.value(preset)]]
        let outputImage = isOpaqueAlphaInfo(image.alphaInfo) ? image : (opaqueCopy(of: image) ?? image)
        CGImageDestinationAddImage(dst, outputImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw MediaFailure.invalid("Image finalization failed") }
        try stop.check()
        let out = try inspect(partial)
        guard targetType as String == out.type as String, info.width == out.width, info.height == out.height,
              (info.properties["Orientation"] as? Int ?? 1) == (out.properties["Orientation"] as? Int ?? 1),
              let read = CGImageSourceCreateWithURL(partial as CFURL, nil),
              let decoded = CGImageSourceCreateImageAtIndex(read, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              decoded.colorSpace?.name == image.colorSpace?.name,
              let context = CGContext(data: nil, width: out.width, height: out.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: decoded.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MediaFailure.invalid("Image geometry, color or full decode validation failed")
        }
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
        try stop.check()
        let fields = MetadataDiff.compare(snapshot(info.properties), snapshot(out.properties)).map { field in
            field.key == "ProfileName" && field.state == .unsupported ? MetadataField(key: field.key, source: field.source, target: field.target, state: .transformed) : field
        }
        let ready = dir.appendingPathComponent("ready.\(ext)")
        try FileManager.default.moveItem(at: partial, to: ready)
        return MediaResult(source: source, output: ready, sourceBytes: bytes, outputBytes: try JobStorage.size(ready), fields: fields,
            warning: "Giữ thông tin cơ bản; metadata máy ảnh chuyên sâu không được chép.", isVideo: false, stats: TechnicalStats(width: info.width, height: info.height, duration: 0, requestedBitrate: nil), evidence: [
                MetadataField(key: "essential.orientation", source: "Hướng xoay gốc", target: "Đã đối chiếu kích thước và orientation", state: .preserved),
                MetadataField(key: "essential.color", source: "Profile màu gốc", target: "Đã giải mã và đối chiếu profile", state: .preserved)
            ], inputFormat: formatName(info.type))
    }
}
