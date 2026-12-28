import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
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
    @MainActor func testIndexPersistsOnlyVerifiedOutputAndInvalidatesEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), url = root.appendingPathComponent("index.json")
        defer { try? FileManager.default.removeItem(at:root) }
        let index = CompressionIndex(url:url), date = Date(timeIntervalSince1970:1000)
        index.update(id:"source",bytes:1000,modified:date)
        index.update(id:"verified-output",bytes:300,modified:date,preset:.extreme)
        await index.flush()
        let restored = CompressionIndex(url:url)
        XCTAssertNil(restored.records["source"]?.preset)
        XCTAssertEqual(restored.records["verified-output"]?.preset,.extreme)
        restored.reconcile([:],fullAccess:false)
        XCTAssertEqual(restored.records.count,2)
        restored.reconcile(["verified-output": .some(date.addingTimeInterval(1))],fullAccess:false)
        XCTAssertNil(restored.records["verified-output"])
        restored.reconcile([:],fullAccess:true); XCTAssertTrue(restored.records.isEmpty)
        await restored.flush()
    }
    func testJPEGMarkerAndMetadataRemovalDoNotChangeValidatedContent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = root.appendingPathComponent("source.jpg")
        let ctx = CGContext(data:nil,width:640,height:480,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red:0.2,green:0.5,blue:0.7,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:640,height:480))
        let destination = CGImageDestinationCreateWithURL(source as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,ctx.makeImage()!,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let result = try ImageEngine.run(source:source,dir:root,preset:.balanced,stop:StopFlag(),format:.jpeg)
        let marker = await CompressionMarker.read(result.output)
        XCTAssertEqual(marker,.balanced)
        let data = try Data(contentsOf:result.output)
        var stripped = Data(data.prefix(2)), offset = 2
        while offset + 4 <= data.count {
            guard data[offset] == 255 else { XCTFail("Invalid generated JPEG"); break }
            let kind = data[offset+1]
            if kind == 218 || kind == 217 { stripped.append(data[offset...]); break }
            let length = Int(data[offset+2]) * 256 + Int(data[offset+3])
            guard length >= 2, offset + length + 2 <= data.count else { XCTFail("JPEG segment bounds"); break }
            if kind != 237 && kind != 225 { stripped.append(data[offset..<(offset + length + 2)]) }
            offset += length + 2
        }
        let copy = root.appendingPathComponent("photos-copy.jpg"); try stripped.write(to:copy)
        let removedMarker = await CompressionMarker.read(copy)
        XCTAssertNil(removedMarker)
        let same = try await SavedPayload.matches(result.output,copy,video:false)
        XCTAssertTrue(same)
    }
    func testUnknownSizesStayLastBothDirectionsAndFilteringUsesIndexOnly() {
        let rows = [GalleryItemInfo(id:"unknown",date:nil,bytes:nil,preset:nil), GalleryItemInfo(id:"small",date:nil,bytes:100,preset:.compact), GalleryItemInfo(id:"large",date:nil,bytes:200,preset:nil)]
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.all, sort:.largest), ["large","small","unknown"])
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.all, sort:.smallest), ["small","large","unknown"])
        XCTAssertEqual(GalleryOrdering.ordered(rows, filter:.compressed, sort:.largest), ["small"])
        var large: [GalleryItemInfo] = []
        for i in 0..<5000 {
            let bytes: Int64? = i % 3 == 0 ? nil : Int64(i + 1)
            large.append(GalleryItemInfo(id:String(i),date:nil,bytes:bytes,preset:nil))
        }
        let ordered = GalleryOrdering.ordered(large,filter:.all,sort:.largest)
        XCTAssertEqual(ordered.count,5000)
        let knownCount = large.filter { $0.bytes != nil }.count
        let known = Set(large.filter { $0.bytes != nil }.map(\.id))
        XCTAssertTrue(ordered.prefix(knownCount).allSatisfy { known.contains($0) })
        XCTAssertTrue(ordered.dropFirst(knownCount).allSatisfy { !known.contains($0) })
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
