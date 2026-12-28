import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@preconcurrency import Photos
@testable import LocalMedia

final class Practical031Tests: XCTestCase {
    func testPNGMagicHeaderAndMediaKindClassification() {
        let pngHeader = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d])
        XCTAssertEqual(StagingFile.kind(header: pngHeader), .png)
        XCTAssertFalse(StagedMediaKind.png.video)

        let jpgHeader = Data([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10])
        XCTAssertEqual(StagingFile.kind(header: jpgHeader), .jpg)

        let mp4Header = Data([0x00, 0x00, 0x00, 0x20]) + Data("ftypisom".utf8)
        XCTAssertEqual(StagingFile.kind(header: mp4Header), .mp4)
        XCTAssertTrue(StagedMediaKind.mp4.video)

        let movHeader = Data([0x00, 0x00, 0x00, 0x14]) + Data("ftypqt  ".utf8)
        XCTAssertEqual(StagingFile.kind(header: movHeader), .mov)
        XCTAssertTrue(StagedMediaKind.mov.video)

        let heicHeader = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypheic".utf8)
        XCTAssertEqual(StagingFile.kind(header: heicHeader), .heic)
        XCTAssertFalse(StagedMediaKind.heic.video)
    }

    func testStagedMP4NeverClassifiedAsImageByURL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pending = root.appendingPathComponent("source.pending")
        var bytes = Data([0x00, 0x00, 0x00, 0x20])
        bytes.append(Data("ftypmp42".utf8))
        bytes.append(Data(repeating: 0, count: 64))
        try bytes.write(to: pending)

        let finalized = try StagingFile.finalize(pending, in: root, expectedVideo: true, stop: StopFlag())
        XCTAssertEqual(finalized.pathExtension, "mp4")
        XCTAssertTrue(StagedMediaKind.isVideoURL(finalized))
    }

    func testOpaquePNGFinalizeAndImageEngineRunAndAlphaRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Opaque RGB PNG screenshot fixture
        let opaqueURL = root.appendingPathComponent("opaque.png")
        let opaqueCtx = CGContext(
            data: nil,
            width: 320,
            height: 240,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        opaqueCtx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1))
        opaqueCtx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let dst = CGImageDestinationCreateWithURL(opaqueURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, opaqueCtx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))

        // Stage via StagingFile.finalize
        let pending = root.appendingPathComponent("source.pending")
        try FileManager.default.copyItem(at: opaqueURL, to: pending)
        let staged = try StagingFile.finalize(pending, in: root, expectedVideo: false, stop: StopFlag())
        XCTAssertEqual(staged.pathExtension, "png")
        XCTAssertFalse(StagedMediaKind.isVideoURL(staged))

        // Keep original PNG format
        let outDir = root.appendingPathComponent("out-png")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let result = try ImageEngine.run(source: staged, dir: outDir, preset: .balanced, stop: StopFlag(), format: .original)
        XCTAssertEqual(result.output.pathExtension, "png")
        XCTAssertEqual(result.inputFormat, "PNG")
        XCTAssertFalse(result.isVideo)

        // PNG with actual alpha channel must be rejected rather than silently dropping alpha
        let alphaURL = root.appendingPathComponent("alpha.png")
        let alphaCtx = CGContext(
            data: nil,
            width: 100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        alphaCtx.clear(CGRect(x: 0, y: 0, width: 100, height: 100))
        let alphaDst = CGImageDestinationCreateWithURL(alphaURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(alphaDst, alphaCtx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(alphaDst))

        XCTAssertThrowsError(try ImageEngine.inspect(alphaURL)) { error in
            let friendly = ErrorPresenter.map(error.localizedDescription)
            XCTAssertTrue(friendly.title.contains("alpha") || friendly.message.contains("alpha"))
        }

        // RGBA8 PNG screenshot whose alpha channel is 100% opaque (alpha == 255) must be ACCEPTED
        let opaqueAlphaURL = root.appendingPathComponent("opaque-rgba-screenshot.png")
        let opaqueAlphaCtx = CGContext(
            data: nil,
            width: 120,
            height: 80,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        opaqueAlphaCtx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1.0))
        opaqueAlphaCtx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let oaDst = CGImageDestinationCreateWithURL(opaqueAlphaURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(oaDst, opaqueAlphaCtx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(oaDst))

        XCTAssertNoThrow(try ImageEngine.inspect(opaqueAlphaURL))
        let oaOutDir = root.appendingPathComponent("out-opaque-rgba")
        try FileManager.default.createDirectory(at: oaOutDir, withIntermediateDirectories: true)
        let oaResult = try ImageEngine.run(source: opaqueAlphaURL, dir: oaOutDir, preset: .balanced, stop: StopFlag(), format: .original)
        XCTAssertEqual(oaResult.output.pathExtension, "png")
        XCTAssertEqual(oaResult.inputFormat, "PNG")
    }

    func testSelectionCounts12_20_50_3138NoAutoCap() {
        for count in [12, 20, 50, 3138] {
            let ids = (0..<count).map { "asset-\($0)" }
            let config = BatchConfiguration(preset: .balanced, threshold: 30, action: .replace, cloud: true, wifiOnly: true)
            let session = BatchSession(ids: ids + Array(ids.prefix(min(5, count))), configuration: config)
            XCTAssertEqual(session.items.count, count)
        }
        // Manual cap remains 20
        XCTAssertEqual(SelectionPolicy.maxQueueCount, 20)
        XCTAssertEqual(SelectionPolicy.remainingSlots(pendingCount: 12, selectedCount: 0), 8)
        XCTAssertEqual(SelectionPolicy.remainingSlots(pendingCount: 20, selectedCount: 0), 0)
    }

    func testScanOrderingOver3141ItemsKeepsUnknownLast() {
        var rows: [GalleryItemInfo] = []
        rows.reserveCapacity(3141)
        for i in 0..<3141 {
            let bytes: Int64? = (i % 4 == 0) ? nil : Int64((i + 1) * 1024)
            rows.append(GalleryItemInfo(id: "id-\(i)", date: Date(timeIntervalSince1970: Double(i)), bytes: bytes, preset: nil))
        }
        let orderedLargest = GalleryOrdering.ordered(rows, filter: .all, sort: .largest)
        XCTAssertEqual(orderedLargest.count, 3141)
        let knownCount = rows.filter { $0.bytes != nil }.count
        let knownSet = Set(rows.filter { $0.bytes != nil }.map(\.id))
        XCTAssertTrue(orderedLargest.prefix(knownCount).allSatisfy { knownSet.contains($0) })
        XCTAssertTrue(orderedLargest.dropFirst(knownCount).allSatisfy { !knownSet.contains($0) })
    }

    @MainActor func testPreferencesPersist031Options() {
        let suite = "LocalMedia-031-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = CompressionPreferences(defaults: defaults)
        XCTAssertEqual(prefs.lastImageFormat(), .automatic)
        XCTAssertEqual(prefs.lastVideoHint(), .auto)
        XCTAssertEqual(prefs.lastMode(), "manual")
        XCTAssertEqual(prefs.lastBatchPreset(), .balanced)
        XCTAssertEqual(prefs.lastBatchAction(), .replace)
        XCTAssertTrue(prefs.cloudAutoDownload())

        prefs.setImageFormat(.heic)
        prefs.setVideoHint(.text)
        prefs.setMode("auto")
        prefs.setBatchPreset(.extreme)
        prefs.setBatchAction(.copy)
        prefs.setCloudAutoDownload(false)

        let reloaded = CompressionPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.lastImageFormat(), .heic)
        XCTAssertEqual(reloaded.lastVideoHint(), .text)
        XCTAssertEqual(reloaded.lastMode(), "auto")
        XCTAssertEqual(reloaded.lastBatchPreset(), .extreme)
        XCTAssertEqual(reloaded.lastBatchAction(), .copy)
        XCTAssertFalse(reloaded.cloudAutoDownload())
    }

    func testCloudPolicyIgnoresContainerErrors() {
        let containerError = CompatibilityIssue(code: "I_STAGE_CONTAINER", reason: "Unknown container", facts: StructureDiagnostic())
        XCTAssertFalse(PhotoCloudPolicy.requiresDownload(containerError))

        var netFacts = StructureDiagnostic()
        netFacts.nativeErrors = [NativeErrorCode(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.networkAccessRequired.rawValue)]
        let cloudError = CompatibilityIssue(code: "P_RESOURCE_READ", reason: "Cloud required", facts: netFacts)
        XCTAssertTrue(PhotoCloudPolicy.requiresDownload(cloudError))
    }

    @MainActor func testExtractQueuedPhotoIDsLeavesFilesUntouched() {
        let coordinator = Coordinator()
        let fileURL = URL(fileURLWithPath: "/tmp/local-hold-fixture.mp4")
        coordinator.pending = [.file(fileURL)]
        let extracted = coordinator.extractQueuedPhotoIDsForBatch()
        XCTAssertTrue(extracted.photoIDs.isEmpty)
        XCTAssertEqual(extracted.keptFilesCount, 1)
        XCTAssertEqual(coordinator.pending.count, 1)
    }
}
