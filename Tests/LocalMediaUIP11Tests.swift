import XCTest
@preconcurrency import Photos
@testable import LocalMedia

final class LocalMediaUIP11Tests: XCTestCase {
    func testVietnamesePresetsAndHintsMatchP1Capabilities() {
        XCTAssertEqual(Preset.allCases.map(\.displayNameVI), [
            "Giữ chất lượng",
            "Cân bằng",
            "Gọn",
            "Nén mạnh"
        ])
        for preset in Preset.allCases {
            XCTAssertFalse(preset.shortDescriptionVI.isEmpty)
            XCTAssertFalse(preset.shortDescriptionVI.lowercased().contains("giảm fps"))
            XCTAssertFalse(preset.shortDescriptionVI.lowercased().contains("giảm độ phân giải"))
        }
        XCTAssertEqual(ContentHint.allCases.map(\.displayNameVI), [
            "Tự động",
            "Màn hình / chữ",
            "Camera / chuyển động"
        ])
    }

    func testByteAndSavingsFormattingForNoSavingsCase() {
        let source: Int64 = 1_776_000
        let output: Int64 = 1_762_000
        XCTAssertFalse(Planner.hasSavings(source: source, output: output))
        let pct = UIFormat.savingsPercent(source: source, output: output)
        XCTAssertGreaterThan(pct, 0.7)
        XCTAssertLessThan(pct, 0.9)
        let text = UIFormat.savingsText(source: source, output: output)
        XCTAssertTrue(text.contains("Tiết kiệm"))

        let bigger = UIFormat.savingsText(source: 100_000, output: 120_000)
        XCTAssertTrue(bigger.contains("Tăng +"))

        XCTAssertEqual(UIFormat.savingsText(source: 50_000, output: 50_000), "Không đổi dung lượng (0%)")
        XCTAssertFalse(UIFormat.bytes(1_776_000).isEmpty)
    }

    func testVideoTrackErrorMappingPreservesTechnicalDetailAndUncertainty() {
        let raw = "Unsupported: Encrypted, missing, multiple or auxiliary tracks"
        let mapped = ErrorPresenter.map(raw)
        XCTAssertTrue(mapped.isUnverifiedOrUnsupported)
        XCTAssertEqual(mapped.technicalDetail, raw)
        XCTAssertTrue(mapped.title.contains("track"))
        XCTAssertTrue(mapped.suggestion.lowercased().contains("chưa được xác minh"))
    }

    func testOtherErrorMappingsPreserveUnsupportedAndOfflineContract() {
        let cases: [(String, Bool)] = [
            ("Unsupported: Only explicitly tagged SDR Rec.709 video is verified; HDR/unknown color skipped", true),
            ("Unsupported: Photos resource unavailable locally or permission denied. Download independently, or use local Files.", true),
            ("Insufficient local disk space. Source is unchanged.", false),
            ("Interrupted. Source is unchanged.", false),
            ("Device is too warm. Wait before starting another job.", false),
            ("EXPORT_UNKNOWN/FAILED: check Photos before retrying; commit may be uncertain.", true),
            ("Unsupported: Image contains depth, matte or HDR gain-map data", true)
        ]
        for (raw, expectedFlag) in cases {
            let mapped = ErrorPresenter.map(raw)
            XCTAssertEqual(mapped.isUnverifiedOrUnsupported, expectedFlag, "Mismatch for: \(raw)")
            XCTAssertEqual(mapped.technicalDetail, raw)
            XCTAssertFalse(mapped.title.isEmpty)
            XCTAssertFalse(mapped.message.isEmpty)
        }
    }

    func testMetadataSummaryCountsCorrectly() {
        let fields = [
            MetadataField(key: "Exif.DateTimeOriginal", source: "2026:12:28", target: "2026:12:28", state: .preserved),
            MetadataField(key: "GPS.Latitude", source: "21.0", target: "Absent", state: .unsupported),
            MetadataField(key: "MakerNotes", source: "Unreadable", target: "Unreadable", state: .unverified),
            MetadataField(key: "NewKey", source: "Absent", target: "val", state: .missing)
        ]
        let summary = MetadataSummary.summarize(fields)
        XCTAssertEqual(summary.preservedCount, 1)
        XCTAssertEqual(summary.warningCount, 2)
        XCTAssertEqual(summary.missingCount, 1)
        XCTAssertEqual(summary.totalCount, 4)
        XCTAssertFalse(summary.headlineVI.contains("1/4"))
        XCTAssertTrue(summary.headlineVI.contains("không phải thước đo"))

        let empty = MetadataSummary.summarize([])
        XCTAssertEqual(empty.totalCount, 0)
        XCTAssertTrue(empty.headlineVI.contains("chưa xác minh"))
    }

    func testSelectionPolicyEnforcesMax20Queue() {
        let nineteen = Set((0..<19).map { "id-\($0)" })
        XCTAssertEqual(SelectionPolicy.remainingSlots(pendingCount: 0, selectedCount: 19), 1)
        XCTAssertTrue(SelectionPolicy.canToggleOn(id: "id-19", currentSelected: nineteen, pendingCount: 0))

        let twenty = Set((0..<20).map { "id-\($0)" })
        XCTAssertEqual(SelectionPolicy.remainingSlots(pendingCount: 0, selectedCount: 20), 0)
        XCTAssertFalse(SelectionPolicy.canToggleOn(id: "id-20", currentSelected: twenty, pendingCount: 0))
        XCTAssertTrue(SelectionPolicy.canToggleOn(id: "id-0", currentSelected: twenty, pendingCount: 0))

        XCTAssertEqual(SelectionPolicy.remainingSlots(pendingCount: 15, selectedCount: 5), 0)
        XCTAssertFalse(SelectionPolicy.canToggleOn(id: "new", currentSelected: Set(["a", "b", "c", "d", "e"]), pendingCount: 15))
    }

    func testPhotoThumbnailConfigIsStrictlyLocalOnly() {
        let options = PhotoThumbnailConfig.localOptions()
        XCTAssertFalse(options.isNetworkAccessAllowed)
        XCTAssertFalse(options.isSynchronous)
        XCTAssertEqual(options.resizeMode, .fast)
    }

    func testDurationFormatting() {
        XCTAssertEqual(UIFormat.duration(14), "0:14")
        XCTAssertEqual(UIFormat.duration(65.9), "1:05")
        XCTAssertEqual(UIFormat.duration(3723), "1:02:03")
        XCTAssertEqual(UIFormat.duration(.nan), "0:00")
        XCTAssertEqual(UIFormat.duration(-5), "0:00")
    }

    @MainActor func testCoordinatorQueueLimitAndRetryGuard() {
        let model = Coordinator()
        let tooMany = (0..<21).map { PendingSource.file(URL(fileURLWithPath: "/tmp/nonexistent-\($0).jpg")) }
        model.enqueue(tooMany)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertNotNil(model.friendlyError)

        model.resetError()
        XCTAssertNil(model.friendlyError)
        XCTAssertEqual(model.phase, .idle)

        // Retry must be blocked when exportAttempted is true.
        model.source = URL(fileURLWithPath: "/tmp/source.jpg")
        model.dir = URL(fileURLWithPath: "/tmp/job")
        model.exportAttempted = true
        XCTAssertFalse(model.canRetryOnCurrentSource)
        model.exportAttempted = false
        XCTAssertTrue(model.canRetryOnCurrentSource)
    }

    func testPruneSelectionRemovesRevokedAssets() {
        let selected = ["a", "b", "c", "d"]
        let granted: Set<String> = ["b", "d", "z"]
        XCTAssertEqual(PhotoLibraryModel.pruneSelection(selected, grantedIDs: granted), ["b", "d"])
        XCTAssertEqual(PhotoLibraryModel.pruneSelection(selected, grantedIDs: []), [])
    }

    @MainActor func testVerifiedReadyOutputForRetryChecksJournalAndPathSafety() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = JobStorage(root: root)
        let dir = try storage.make()
        let source = dir.appendingPathComponent("source")
        let ready = dir.appendingPathComponent("ready.jpg")
        let other = dir.appendingPathComponent("other.jpg")
        let outside = root.appendingPathComponent("ready.jpg")
        let symlink = dir.appendingPathComponent("ready.link.jpg")

        try Data("src".utf8).write(to: source)
        try Data("out".utf8).write(to: ready)
        try Data("oth".utf8).write(to: other)
        try Data("ext".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)

        func makeResult(_ out: URL) -> MediaResult {
            MediaResult(source: source, output: out, sourceBytes: 3, outputBytes: 3, fields: [], warning: "", isVideo: false)
        }

        // State is "inspecting" (not "ready") -> must fail closed.
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(ready), dir: dir, storage: storage))

        // State "ready" + valid owned ready.jpg -> allowed.
        try storage.state(dir, "ready")
        XCTAssertEqual(
            Coordinator.verifiedReadyOutputForRetry(result: makeResult(ready), dir: dir, storage: storage)?.standardizedFileURL,
            ready.standardizedFileURL
        )

        // Wrong filename (source or non-ready prefix) -> rejected.
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(source), dir: dir, storage: storage))
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(other), dir: dir, storage: storage))
        // Outside job dir -> rejected.
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(outside), dir: dir, storage: storage))
        // Symlink output -> rejected.
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(symlink), dir: dir, storage: storage))

        // State "exporting" -> rejected.
        try storage.state(dir, "exporting")
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(ready), dir: dir, storage: storage))

        // Symlink journal.json -> rejected.
        try storage.state(dir, "ready")
        let journal = dir.appendingPathComponent("journal.json")
        let outsideJournal = root.appendingPathComponent("journal.json")
        try Data(contentsOf: journal).write(to: outsideJournal)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: outsideJournal)
        XCTAssertNil(Coordinator.verifiedReadyOutputForRetry(result: makeResult(ready), dir: dir, storage: storage))
    }

    @MainActor func testRetryCompressionFailsClosedAndKeepsResultAndSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = JobStorage(root: root)
        let dir = try storage.make()
        let source = dir.appendingPathComponent("source")
        let invalidOutput = root.appendingPathComponent("ready.jpg")
        try Data("immutable".utf8).write(to: source)
        try Data("external".utf8).write(to: invalidOutput)
        try storage.state(dir, "ready")

        let model = Coordinator()
        model.dir = dir
        model.source = source
        model.result = MediaResult(source: source, output: invalidOutput, sourceBytes: 9, outputBytes: 8, fields: [], warning: "", isVideo: false)
        model.warningAcknowledged = true

        // Must fail closed because invalidOutput is outside the owned job dir.
        model.retryCompression(preset: .compact, hint: .auto)
        XCTAssertNotNil(model.result)
        XCTAssertNotNil(model.friendlyError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidOutput.path))
        XCTAssertEqual(try Data(contentsOf: source), Data("immutable".utf8))
        XCTAssertFalse(model.busy)
    }
}
