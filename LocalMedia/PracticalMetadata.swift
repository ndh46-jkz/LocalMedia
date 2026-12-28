import Foundation
@preconcurrency import Photos

/// The UI summary is about user-visible essentials, never a percentage of arbitrary keys.
enum EssentialKind: String, CaseIterable, Identifiable, Sendable {
    case captureTime, timezone, location, orientation, color, audiovisual
    var id: String { rawValue }
    var titleVI: String {
        switch self {
        case .captureTime: "Ngày giờ chụp"
        case .timezone: "Múi giờ / offset"
        case .location: "Vị trí chụp"
        case .orientation: "Hướng hiển thị"
        case .color: "Đặc tính màu"
        case .audiovisual: "Thời lượng, hình và tiếng"
        }
    }
    func contains(_ key: String) -> Bool {
        let key = key.lowercased()
        switch self {
        case .captureTime: return key.contains("datetimeoriginal") || key.contains("quicktime.creationdate") || key.contains("common/creationdate")
        case .timezone: return key.contains("offsettime") || key.contains("timezone")
        case .location:
            let coordinates = ["latitude", "latituderef", "longitude", "longituderef", "altitude", "altituderef", "mapdatum"]
            return ((key.contains("{gps}") || key.hasPrefix("gps.")) && coordinates.contains(where: { key.hasSuffix("." + $0) })) || key.contains("location.iso6709") || key == "timed.location"
        case .orientation: return key == "orientation" || key == "essential.orientation"
        case .color: return ["profilename", "colormodel", "depth", "essential.color"].contains(key)
        case .audiovisual: return key == "essential.audiovisual"
        }
    }
}
struct EssentialSummary: Identifiable, Sendable {
    let kind: EssentialKind
    let message: String
    let verified: Bool
    let needsAttention: Bool
    var id: String { kind.id }
}
enum PracticalMetadataPolicy {
    static func essential(_ field: MetadataField) -> Bool { EssentialKind.allCases.contains { $0.contains(field.key) } }
    static func needsAcknowledgment(fields: [MetadataField], hasSavings: Bool) -> Bool {
        !hasSavings || fields.contains { essential($0) && ($0.state == .unsupported || $0.state == .unverified) }
    }
    static func summary(_ kind: EssentialKind, fields: [MetadataField]) -> EssentialSummary {
        let matching = fields.filter { kind.contains($0.key) }
        let present = matching.filter { $0.state != .missing }
        let attention = present.contains { $0.state == .unsupported || $0.state == .unverified }
        let verified = !present.isEmpty && !attention && present.allSatisfy { $0.state == .preserved || $0.state == .transformed }
        let message = attention ? "Chưa bảo toàn / chưa xác minh đầy đủ — xem chi tiết" : (verified ? "Đã đối chiếu bản gốc và bản nén" : "Không có thông tin đọc được trong tệp")
        return EssentialSummary(kind: kind, message: message, verified: verified, needsAttention: attention)
    }
}

struct PhotosPropertySnapshot: Sendable {
    let creationDate: Date?
    let latitude: Double?, longitude: Double?
    let favorite: Bool
    init(creationDate: Date?, latitude: Double?, longitude: Double?, favorite: Bool) {
        self.creationDate = creationDate; self.latitude = latitude; self.longitude = longitude; self.favorite = favorite
    }
    init(_ asset: PHAsset) {
        creationDate = asset.creationDate
        latitude = asset.location?.coordinate.latitude; longitude = asset.location?.coordinate.longitude
        favorite = asset.isFavorite
    }
}
struct PhotosPropertyVerification: Sendable {
    let dateMatches: Bool, locationMatches: Bool, favoriteMatches: Bool
    let hasDate: Bool, hasLocation: Bool, hasSource: Bool
    var essentialsMatch: Bool { dateMatches && locationMatches }
    var messageVI: String {
        guard hasSource else { return "Không có thuộc tính thư viện nguồn để đối chiếu; không tuyên bố đã giữ ngày chụp/vị trí trong Ảnh." }
        let date = hasDate ? (dateMatches ? "Ngày chụp đã đọc lại và xác minh." : "Ngày chụp chưa khớp.") : "Nguồn không có ngày chụp trong Ảnh."
        let location = hasLocation ? (locationMatches ? "Vị trí đã đọc lại và xác minh." : "Vị trí chưa khớp.") : "Nguồn không có vị trí trong Ảnh."
        return "\(date) \(location) \(favoriteMatches ? "" : "Yêu thích chưa chép được.") Ngày thêm vào thư viện là mới."
    }
}
enum PhotosPropertyPolicy {
    static func verify(source: PhotosPropertySnapshot?, target: PhotosPropertySnapshot) -> PhotosPropertyVerification {
        guard let source else { return PhotosPropertyVerification(dateMatches: true, locationMatches: true, favoriteMatches: true, hasDate: false, hasLocation: false, hasSource: false) }
        let date = source.creationDate.map { before in target.creationDate.map { abs($0.timeIntervalSince(before)) <= 0.001 } ?? false } ?? true
        let location: Bool
        if let lat = source.latitude, let lon = source.longitude {
            location = target.latitude.map { abs($0 - lat) <= 0.0000001 } == true && target.longitude.map { abs($0 - lon) <= 0.0000001 } == true
        } else { location = true }
        return PhotosPropertyVerification(dateMatches: date, locationMatches: location, favoriteMatches: source.favorite == target.favorite,
                                          hasDate: source.creationDate != nil, hasLocation: source.latitude != nil, hasSource: true)
    }
}
