import XCTest
@testable import LocalMedia

final class CompatibilityPolicyTests: XCTestCase {
    let facts = StructureDiagnostic()
    func testMultiplePhotoResourcesChooseCurrentRenderNotUneditedOriginal() throws {
        let inputs = [PhotoResourceFact(role: "video", isRaw: false), PhotoResourceFact(role: "adjustmentData", isRaw: false), PhotoResourceFact(role: "fullSizeVideo", isRaw: false)]
        XCTAssertEqual(try PhotoResourcePolicy.select(inputs, video: true, facts: facts), 2)
        XCTAssertThrowsError(try PhotoResourcePolicy.select(Array(inputs.prefix(2)), video: true, facts: facts)) { error in
            XCTAssertEqual((error as? CompatibilityIssue)?.code, "P_EDITED_NO_RENDER")
        }
    }
    func testPhotoPrimaryWithRecognizedSupplementIsNotRejectedByCount() throws {
        XCTAssertEqual(try PhotoResourcePolicy.select([PhotoResourceFact(role: "photo", isRaw: false), PhotoResourceFact(role: "alternatePhoto", isRaw: false)], video: false, facts: facts), 0)
        XCTAssertThrowsError(try PhotoResourcePolicy.select([PhotoResourceFact(role: "photo", isRaw: false), PhotoResourceFact(role: "alternatePhoto", isRaw: true)], video: false, facts: facts))
        XCTAssertThrowsError(try PhotoResourcePolicy.select([PhotoResourceFact(role: "photo", isRaw: false), PhotoResourceFact(role: "pairedVideo", isRaw: false)], video: false, facts: facts))
        XCTAssertThrowsError(try PhotoResourcePolicy.select([PhotoResourceFact(role: "video", isRaw: false), PhotoResourceFact(role: "audio", isRaw: false)], video: true, facts: facts))
    }
    func testIdentifiedMetadataMotionAndTimecodeCanBeOmitted() throws {
        XCTAssertEqual(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/com.apple.quicktime.camera.identifier"], facts: facts).role, .timedMetadata)
        XCTAssertEqual(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/com.apple.quicktime.motion"], facts: facts).role, .timedMetadata)
        XCTAssertEqual(try TrackPolicy.auxiliary(index: 2, type: "tmcd", codecs: ["tmcd"], identifiers: [], facts: facts).role, .timecode)
        XCTAssertTrue(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/com.apple.quicktime.location.ISO6709"], facts: facts).hasLocation)
    }
    func testUnknownMetadataDoesNotVetoEssenceButContentTracksStillBlock() throws {
        XCTAssertFalse(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: [], facts: facts).preserve)
        XCTAssertFalse(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/private.unknown"], facts: facts).preserve)
        XCTAssertThrowsError(try TrackPolicy.auxiliary(index: 2, type: "sbtl", codecs: ["tx3g"], identifiers: [], facts: facts))
    }
    func testBestEffortMetadataDoesNotRequireAcknowledgment() {
        let technical = [MetadataField(key: "{Exif}.MakerNote", source: "opaque", target: "Absent", state: .unsupported), MetadataField(key: "{Exif}.LensModel", source: "lens", target: "Absent", state: .unsupported), MetadataField(key: "{GPS}.Speed", source: "1", target: "Absent", state: .unsupported)]
        XCTAssertFalse(PracticalMetadataPolicy.needsAcknowledgment(fields: technical, hasSavings: true))
        XCTAssertFalse(PracticalMetadataPolicy.needsAcknowledgment(fields: technical, hasSavings: false))
        for key in ["{Exif}.DateTimeOriginal", "{Exif}.OffsetTimeOriginal", "{GPS}.Latitude", "Orientation", "essential.color", "timed.location"] {
            XCTAssertTrue(PracticalMetadataPolicy.needsAcknowledgment(fields: technical + [MetadataField(key: key, source: "known", target: "Absent", state: .unsupported)], hasSavings: true), key)
        }
        XCTAssertFalse(PracticalMetadataPolicy.summary(.captureTime, fields: []).verified)
    }
    func testPhotosReadbackDateMustMatchAndFavoriteIsBestEffort() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        let original = PhotosPropertySnapshot(creationDate: date, latitude: 10.5, longitude: 106.7, favorite: true)
        let matching = PhotosPropertySnapshot(creationDate: date, latitude: 10.5, longitude: 106.7, favorite: false)
        let good = PhotosPropertyPolicy.verify(source: original, target: matching)
        XCTAssertTrue(good.essentialsMatch)
        XCTAssertFalse(good.favoriteMatches)
        XCTAssertTrue(good.messageVI.contains("Ngày thêm vào thư viện là mới"))
        let addedToday = PhotosPropertySnapshot(creationDate: date.addingTimeInterval(3600), latitude: 10.5, longitude: 106.7, favorite: true)
        XCTAssertFalse(PhotosPropertyPolicy.verify(source: original, target: addedToday).dateMatches)
        XCTAssertFalse(PhotosPropertyPolicy.verify(source: nil, target: addedToday).hasSource)
    }
    func testGridAndPreviewTicketsDoNotCancelEachOtherOrAcceptStaleCallbacks() {
        var registry = ThumbnailTickets()
        let generation = registry.generation, grid = registry.begin(), preview = registry.begin()
        registry.finish(preview)
        XCTAssertTrue(registry.accepts(grid, generation: generation))
        XCTAssertFalse(registry.accepts(preview, generation: generation))
        registry.cancelAll()
        let replacement = registry.begin()
        XCTAssertFalse(registry.accepts(grid, generation: generation))
        XCTAssertTrue(registry.accepts(replacement, generation: registry.generation))
        registry.finish(replacement)
        XCTAssertTrue(registry.active.isEmpty)
    }
    func testDiagnosticContainsOnlyStructureNotMetadataValues() throws {
        let diagnostic = StructureDiagnostic(resources: ["video", "fullSizeVideo"], selectedResource: "fullSizeVideo", tracks: [TrackDiagnostic(role: "video", codecs: ["avc1"], segments: 1, formatCount: 1)])
        let json = String(data: try JSONEncoder().encode(diagnostic), encoding: .utf8)!
        for forbidden in ["filename", "latitude", "longitude", "localIdentifier", "sourceURL"] { XCTAssertFalse(json.contains(forbidden)) }
        XCTAssertTrue(CompatibilityIssue(code: "V_MULTIPLE_AUDIO", reason: "Có nhiều track tiếng", facts: diagnostic).localizedDescription.contains("V_MULTIPLE_AUDIO"))
    }
}
