import XCTest
@testable import LocalMedia
final class BatchTrackingTests: XCTestCase {
    func testThresholdBoundariesWithoutUIRounding() {
        for threshold in [0, 15, 30, 45, 60, 100] {
            let output = Int64(10000 - threshold * 100)
            if output > 0 && threshold > 0 { XCTAssertEqual(SavingsAssessment(source: 10000, output: output, threshold: threshold).status, .meets) }
            XCTAssertNotEqual(SavingsAssessment(source: 10000, output: max(1, output + 1), threshold: threshold).status, threshold == 0 ? .low : .meets)
        }
        XCTAssertEqual(SavingsAssessment(source: 0, output: 1, threshold: 0).status, .unknown)
        XCTAssertNil(SavingsAssessment(source: nil, output: 1, threshold: 60).percent)
        XCTAssertEqual(SavingsAssessment(source: 100, output: 100, threshold: 0).status, .noSavings)
        XCTAssertEqual(SavingsAssessment(source: 100, output: 101, threshold: 0).status, .noSavings)
        XCTAssertEqual(SavingsAssessment(source: 10000, output: 4001, threshold: 60).status, .low)
    }
    func testLargeSnapshotDeduplicatesAndDoesNotIncludeNewOutputs() throws {
        for count in [1,20,49,50,51,100,1000] {
            let ids = (0..<count).map(String.init)
            let config = BatchConfiguration(preset: .extreme, threshold: 60, action: .replace, cloud: false, wifiOnly: true)
            var session = BatchSession(ids: ids + ids, configuration: config)
            XCTAssertEqual(session.items.count, count)
            session.items[0].state = .processing
            if count > 1 { session.items[1].state = .saving }
            session.recoverInterruptedItems()
            XCTAssertEqual(session.items[0].state, .pending)
            if count > 1 { XCTAssertEqual(session.items[1].state, .needsReview) }
            XCTAssertFalse(session.items.contains { $0.id == "new-output" })
            let restored = try JSONDecoder().decode(BatchSession.self, from: JSONEncoder().encode(session))
            XCTAssertEqual(restored.configuration.threshold, 60)
            XCTAssertEqual(restored.items.count, count)
        }
    }
    func testThousandMixedOutcomesResumeAndCommitCrashWindow() throws {
        let config = BatchConfiguration(preset:.compact, threshold:45, action:.review, cloud:true, wifiOnly:true)
        var session = BatchSession(ids:(0..<1000).map(String.init), configuration:config)
        for n in 0..<1000 {
            let i = try XCTUnwrap(session.beginNext())
            XCTAssertEqual(i,n)
            session.items[i].state = [.saved,.low,.failed,.skipped][n % 4]
            if n == 49 {
                var roundTrip = try JSONDecoder().decode(BatchSession.self, from:JSONEncoder().encode(session))
                roundTrip.recoverInterruptedItems(); session = roundTrip
            }
        }
        XCTAssertNil(session.beginNext()); XCTAssertEqual(session.processed,1000); XCTAssertEqual(session.saved,250)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try BatchPersistence.write(BatchCommitRecord(session:session.id,index:5,outputID:"saved-output"),to:url)
        XCTAssertEqual(BatchPersistence.commit(for:session.id,index:5,url:url),"saved-output")
        XCTAssertNil(BatchPersistence.commit(for:session.id,index:6,url:url))
        XCTAssertNil(BatchPersistence.commit(for:UUID(),index:5,url:url))
        session.items[5].state = .saving; session.items[5].deletion = .pending
        session.recoverInterruptedItems()
        XCTAssertEqual(session.items[5].state,.needsReview); XCTAssertEqual(session.items[5].deletion,.uncertain)
    }
    func testUnknownSizesStayLastBothDirectionsAndFilteringUsesIndexOnly() {
        let rows = [GalleryItemInfo(id:"unknown",date:nil,bytes:nil,preset:nil), GalleryItemInfo(id:"small",date:nil,bytes:100,preset:.compact), GalleryItemInfo(id:"large",date:nil,bytes:200,preset:nil)]
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.all, sort:.largest), ["large","small","unknown"])
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.all, sort:.smallest), ["small","large","unknown"])
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.compressed, sort:.largest), ["small"])
    }
    @MainActor func testPreferencesPersistAndSessionConfigurationIsFrozen() async {
        let suite = "LocalMedia-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = CompressionPreferences(defaults: defaults)
        XCTAssertEqual(Preset.allCases.map(preferences.threshold), [15,30,45,60])
        let config = BatchConfiguration(preset:.extreme, threshold:preferences.threshold(.extreme), action:.copy, cloud:false, wifiOnly:true)
        preferences.setThreshold(5, preset:.extreme)
        XCTAssertEqual(config.threshold,60)
        XCTAssertEqual(CompressionPreferences(defaults:defaults).threshold(.extreme),5)
        preferences.setPreset(.compact, video:true); preferences.setPreset(.preserve, video:false)
        XCTAssertEqual(preferences.lastPreset(video:true),.compact)
        XCTAssertEqual(preferences.lastPreset(video:false),.preserve)
        preferences.resetThresholds(); XCTAssertEqual(preferences.threshold(.extreme),60)
    }
}
