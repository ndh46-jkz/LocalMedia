import Foundation

enum GalleryCompressionFilter: String, CaseIterable, Identifiable {
    case all, uncompressed, compressed
    var id: String { rawValue }
    var title: String { switch self { case .all: "Tất cả"; case .uncompressed: "Chưa nén"; case .compressed: "Đã nén" } }
}
enum GallerySort: String, CaseIterable, Identifiable {
    case newest, oldest, largest, smallest
    var id: String { rawValue }
    var title: String { switch self { case .newest: "Mới nhất"; case .oldest: "Cũ nhất"; case .largest: "Dung lượng lớn nhất"; case .smallest: "Dung lượng nhỏ nhất" } }
}
struct GalleryItemInfo: Sendable {
    let id: String, date: Date?, bytes: Int64?, preset: Preset?
}
enum GalleryOrdering {
    static func ordered(_ items: [GalleryItemInfo], filter: GalleryCompressionFilter, sort: GallerySort) -> [String] {
        items.filter { filter == .all || ($0.preset != nil ? filter == .compressed : filter == .uncompressed) }.sorted { a, b in
            if sort == .largest || sort == .smallest {
                if let x = a.bytes, let y = b.bytes, x != y { return sort == .largest ? x > y : x < y }
                if (a.bytes != nil) != (b.bytes != nil) { return a.bytes != nil }
            }
            if a.date != b.date { return sort == .oldest ? (a.date ?? .distantPast) < (b.date ?? .distantPast) : (a.date ?? .distantPast) > (b.date ?? .distantPast) }
            return a.id < b.id
        }.map(\.id)
    }
}
