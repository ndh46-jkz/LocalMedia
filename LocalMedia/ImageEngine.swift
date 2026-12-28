import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

enum ImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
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
    static func formatName(_ type: CFString) -> String { type as String == UTType.heic.identifier ? "HEIC" : "JPEG" }
    static func inspect(_ url: URL) throws -> ImageInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(src), [UTType.jpeg.identifier, UTType.heic.identifier].contains(type as String),
              CGImageSourceGetCount(src) == 1,
              CGImageSourceGetStatus(src) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int,
              let h = props[kCGImagePropertyPixelHeight as String] as? Int,
              w > 0, h > 0, w <= 16000, h <= 16000, Int64(w) * Int64(h) <= 30_000_000,
              (props[kCGImagePropertyDepth as String] as? Int ?? 0) == 8,
              (props[kCGImagePropertyHasAlpha as String] as? Bool ?? false) == false,
              (props[kCGImagePropertyColorModel as String] as? String) == "RGB" else {
            throw MediaFailure.unsupported("Only single opaque 8-bit RGB JPEG/HEIC up to 30 MP is supported")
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
              [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
              [CGColorSpace.sRGB, CGColorSpace.displayP3].contains(space.name ?? "" as CFString) else {
            throw MediaFailure.unsupported("Unknown color profile or image decoder")
        }
        let orientation = props[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard (1...8).contains(orientation) else { throw MediaFailure.unsupported("Invalid orientation") }
        return ImageInfo(type: type, properties: props, width: w, height: h)
    }
    static let allowed: [String: Set<String>] = [
        "{Exif}": ["DateTimeOriginal", "DateTimeDigitized", "OffsetTime", "OffsetTimeOriginal", "OffsetTimeDigitized", "SubsecTime", "SubsecTimeOriginal", "SubsecTimeDigitized", "LensMake", "LensModel", "ExposureTime", "FNumber", "ISOSpeedRatings", "FocalLength"],
        "{TIFF}": ["Make", "Model", "DateTime", "Artist", "Copyright", "ImageDescription"],
        "{GPS}": ["Latitude", "LatitudeRef", "Longitude", "LongitudeRef", "Altitude", "AltitudeRef", "TimeStamp", "DateStamp", "GPSVersion"],
        "{IPTC}": ["ObjectName", "Caption/Abstract", "CopyrightNotice", "Byline", "Keywords", "DateCreated", "TimeCreated"]
    ]
    static func snapshot(_ props: [String: Any]) -> [String: MetadataValue] {
        var flat = [String: MetadataValue]()
        for (group, values) in props {
            if let dict = values as? [String: Any] {
                for (key, value) in dict { flat["\(group).\(key)"] = MetadataValue.capture(value) }
            } else if ["Orientation", "ProfileName", "ColorModel", "Depth"].contains(group) {
                flat[group] = MetadataValue.capture(values)
            }
        }
        // Technical and stale offset fields are deliberately omitted, never copied verbatim.
        for key in flat.keys where key.contains("PixelXDimension") || key.contains("PixelYDimension") || key.contains("Thumbnail") { flat.removeValue(forKey: key) }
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
        let ext = targetType as String == UTType.jpeg.identifier ? "jpg" : "heic"
        let partial = dir.appendingPathComponent("output.partial.\(ext)")
        guard let dst = CGImageDestinationCreateWithURL(partial as CFURL, targetType, 1, nil) else { throw MediaFailure.unsupported("Native image encoder unavailable") }
        var properties: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: preset.quality,
            kCGImagePropertyOrientation as String: info.properties[kCGImagePropertyOrientation as String] ?? 1]
        for (group, keys) in allowed {
            if let dictionary = info.properties[group] as? [String: Any] { properties[group] = dictionary.filter { keys.contains($0.key) } }
        }
        CGImageDestinationAddImage(dst, image, properties as CFDictionary)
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
            warning: "Only recognized embedded fields are compared. Arbitrary XMP, MakerNotes and unknown auxiliary metadata are unverified; review before saving.", isVideo: false, stats: TechnicalStats(width: info.width, height: info.height, duration: 0, requestedBitrate: nil), evidence: [
                MetadataField(key: "essential.orientation", source: "Hướng xoay gốc", target: "Đã đối chiếu kích thước và orientation", state: .preserved),
                MetadataField(key: "essential.color", source: "Profile màu gốc", target: "Đã giải mã và đối chiếu profile", state: .preserved)
            ], inputFormat: formatName(info.type))
    }
}
