import XCTest
import UIKit
@testable import LocalMedia

private actor ReplacementTrace {
    var events: [String] = []
    func add(_ event: String) { events.append(event) }
}
final class PracticalEngineTests: XCTestCase {
    private func copy(_ id: String, saved: String? = nil, output: Int64 = 5000) -> VerifiedPhotoCopy {
        VerifiedPhotoCopy(sourceID: id, destinationID: saved ?? "saved-" + id, sourceDigest: "source-digest", outputDigest: "output-digest", sourceBytes: 20000, outputBytes: output, sourceModified: nil, destinationModified: nil)
    }
    func testBatchDeletesOnlyVerifiedCopiesAfterAllReadsAndJournaling() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: storage.root) }
        let trace = ReplacementTrace()
        let message = await PhotosAdapter.replace([copy("one"), copy("unreadable"), copy("no-savings", output: 19999), copy("self", saved: "self")], storage: storage, verify: { receipt, job in
            XCTAssertTrue(FileManager.default.fileExists(atPath: job.appendingPathComponent("journal.json").path))
            await trace.add("verify." + receipt.sourceID)
            if receipt.sourceID == "unreadable" { throw MediaFailure.invalid("simulated read failure") }
            return true
        }, remove: { receipts in
            XCTAssertEqual(receipts.map(\.sourceID), ["one"])
            for job in try FileManager.default.contentsOfDirectory(at: storage.root, includingPropertiesForKeys: nil) {
                let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: job.appendingPathComponent("journal.json")))
                XCTAssertTrue(["inspecting", "deleting"].contains(journal.state))
            }
            await trace.add("delete.one")
        })
        let events = await trace.events
        XCTAssertEqual(events, ["verify.one", "verify.unreadable", "delete.one"])
        XCTAssertTrue(message.contains("Đã thay thế 1"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: storage.root.path).isEmpty)
    }
    func testUnverifiedOrChangedCopiesNeverReachDeleteAndDeniedDeleteIsNotRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: storage.root) }
        _ = await PhotosAdapter.replace([copy("changed")], storage: storage, verify: { _, _ in false }, remove: { _ in XCTFail("A mismatch must prevent all deletion") })
        _ = await PhotosAdapter.replace([], storage: storage, verify: { _, _ in XCTFail("No receipt after save failure"); return false }, remove: { _ in XCTFail("Unverified save must never delete") })
        let stop = StopFlag()
        _ = await PhotosAdapter.replace([copy("cancelled")], storage: storage, stop: stop, verify: { _, _ in stop.cancel(); return true }, remove: { _ in XCTFail("Cancel before native delete must prevent the request") })
        let backgroundStop = StopFlag()
        _ = await PhotosAdapter.replace([copy("background")], storage: storage, stop: backgroundStop, willDelete: { backgroundStop.cancel() }, verify: { _, _ in true }, remove: { _ in XCTFail("Background/cancel at the last boundary must prevent deletion") })
        let trace = ReplacementTrace()
        let message = await PhotosAdapter.replace([copy("denied")], storage: storage, verify: { _, _ in true }, remove: { _ in
            await trace.add("delete-once")
            throw NSError(domain: "PHPhotosErrorDomain", code: 3072)
        })
        let events = await trace.events
        XCTAssertEqual(events, ["delete-once"])
        XCTAssertTrue(message.contains("giữ cả bản gốc và bản nén"))
        XCTAssertFalse(message.hasPrefix("Đã thay thế"))
    }
    func testRecoveryNeverReplaysPendingDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = try storage.make()
        try storage.state(job, "deleting")
        let message = try XCTUnwrap(storage.recover())
        XCTAssertTrue(message.contains("1 replacement operation"))
        XCTAssertTrue(message.contains("No save or deletion is automatically replayed"))
        XCTAssertNil(storage.recover())
    }
    func testMinimalImageMetadataOmitsMakerNotesLensAndXMP() {
        let fields = ImageEngine.snapshot(["{Exif}": ["DateTimeOriginal": "2026:01:01 00:00:00", "MakerNote": "private", "LensModel": "lens"], "{XMP}": ["private": "value"], "Orientation": 6])
        XCTAssertEqual(Set(fields.keys), ["{Exif}.DateTimeOriginal", "Orientation"])
        let source: [String: MetadataValue] = ["{GPS}.Latitude": .number(21.123456789)]
        XCTAssertEqual(MetadataDiff.compare(source, ["{GPS}.Latitude": .number(21.12345679)]).first?.state, .preserved)
        XCTAssertEqual(MetadataDiff.compare(source, ["{GPS}.Latitude": .number(21.12445679)]).first?.state, .unsupported)
    }
    @MainActor func testNativeImagePreviewFitsZoomResetsAndKeepsViewportAcrossAB() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.png"), target = root.appendingPathComponent("target.png")
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800))
        let image = renderer.image { context in UIColor.gray.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800)) }
        try image.pngData()!.write(to: source); try image.pngData()!.write(to: target)
        let view = ImageZoomScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        view.setImage(source); view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale, 1)
        XCTAssertLessThanOrEqual(view.imageView.frame.width, 320.01)
        XCTAssertLessThanOrEqual(view.imageView.frame.height, 480.01)
        view.setZoomScale(2, animated: false)
        let center = view.normalizedCenter()
        view.setImage(target); view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(view.normalizedCenter().x, center.x, accuracy: 0.01)
        XCTAssertEqual(view.normalizedCenter().y, center.y, accuracy: 0.01)
        view.toggleZoom(at: CGPoint(x: 100, y: 100), animated: false)
        XCTAssertEqual(view.zoomScale, 1, accuracy: 0.01)
        view.toggleZoom(at: CGPoint(x: 100, y: 100), animated: false)
        XCTAssertGreaterThan(view.zoomScale, 1)
        XCTAssertEqual(view.minimumZoomScale, 1)
    }
}
