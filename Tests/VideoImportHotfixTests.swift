import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import VideoToolbox
@preconcurrency import AVFoundation
@preconcurrency import Photos
@preconcurrency import UIKit
@testable import LocalMedia

final class VideoImportHotfixTests: XCTestCase {
    func testScreenRecordingBitIsVideoOnlyAndOtherUnknownBitsStillFail() {
        let known = PHAssetMediaSubtype.videoTimelapse.rawValue
        XCTAssertEqual(PhotoSubtypeCompatibility.unknownBits(524288, video: true, knownBenign: known), 0)
        XCTAssertEqual(PhotoSubtypeCompatibility.unknownBits(524288 | known, video: true, knownBenign: known), 0)
        XCTAssertNotEqual(PhotoSubtypeCompatibility.unknownBits(524288, video: false, knownBenign: known), 0)
        XCTAssertNotEqual(PhotoSubtypeCompatibility.unknownBits(524288 | (1 << 30), video: true, knownBenign: known), 0)
    }
    func testTrackLoadFailurePreservesCodesWithoutPrivateUserInfo() async {
        let underlying = NSError(domain: "NSOSStatusErrorDomain", code: -12780, userInfo: [NSLocalizedDescriptionKey: "/private/personal-video.mov GPS=secret"])
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: underlying, NSURLErrorKey: URL(fileURLWithPath: "/private/personal-video.mov")])
        do { _ = try await AssetTrackLoading.load(facts: StructureDiagnostic()) { throw error }; XCTFail("Must propagate load failure") }
        catch let issue as CompatibilityIssue {
            XCTAssertEqual(issue.code, "V_TRACKS_LOAD")
            XCTAssertEqual(issue.facts.nativeErrors, [NativeErrorCode(domain: "AVFoundationErrorDomain", code: -11800), NativeErrorCode(domain: "NSOSStatusErrorDomain", code: -12780)])
            XCTAssertFalse(issue.localizedDescription.contains("personal-video"))
            XCTAssertFalse(issue.localizedDescription.contains("GPS=secret"))
            XCTAssertEqual(issue.facts.loadState, "tracks_load_failed")
        } catch { XCTFail("Unexpected error type") }
        do { _ = try await AssetTrackLoading.load(facts: StructureDiagnostic()) { [] }; XCTFail("Empty load must be distinct") }
        catch let issue as CompatibilityIssue {
            XCTAssertEqual(issue.code, "V_TRACKS_EMPTY")
            XCTAssertEqual(issue.facts.loadedTrackCount, 0)
            XCTAssertNil(issue.facts.nativeErrors)
            XCTAssertNil(issue.facts.protectedContent)
        } catch { XCTFail("Unexpected error type") }
    }
    func testResourceStreamCompletionThenAsyncInspectionEncodeAndValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        for codec in [AVVideoCodecType.h264, .hevc] {
            let job = try storage.make(), source = root.appendingPathComponent(UUID().uuidString) // No extension, matching the legacy ambiguity.
            try await ImportVideoFixture.make(source, codec: codec, container: .mov)
            let originalHash = try JobStorage.hash(source, stop: StopFlag()), flag = StopFlag()
            let roles = [PhotoResourceFact(role: "video", isRaw: false)]
            let facts = StructureDiagnostic(resources: ["video"], selectedResource: "video", assetSubtypeBits: 524288)
            XCTAssertEqual(try PhotoResourcePolicy.select(roles, video: true, facts: facts), 0)
            XCTAssertEqual(PhotoSubtypeCompatibility.unknownBits(524288, video: true, knownBenign: 0), 0)
            let staged = try await Task.detached {
                try PhotoResourceCopy.stage(in: job, expectedVideo: true, stop: flag, facts: facts) { receive, complete in
                    DispatchQueue.global().async {
                        do {
                            let input = try FileHandle(forReadingFrom: source); defer { try? input.close() }
                            while let data = try input.read(upToCount: 512), !data.isEmpty { receive(data) }
                            XCTAssertFalse(FileManager.default.fileExists(atPath: job.appendingPathComponent("source.mov").path), "No final staging URL before resource completion")
                            complete(nil)
                        } catch { complete(error) }
                    }
                    return { flag.cancel() }
                }
            }.value
            XCTAssertEqual(staged.pathExtension, "mov")
            XCTAssertEqual(try JobStorage.hash(staged, stop: flag), originalHash)
            let info = try await VideoEngine.inspect(staged)
            XCTAssertEqual(info.diagnostic.loadState, "tracks_loaded")
            XCTAssertEqual(info.diagnostic.loadedTrackCount, 1)
            let result = try await VideoEngine.run(source: staged, dir: job, info: info, plan: Planner.video(info.facts, preset: .balanced, hint: .auto), stop: flag)
            let decoded = try await VideoEngine.inspect(result.output)
            XCTAssertGreaterThan(try VideoEngine.decode(asset: decoded.asset, track: decoded.video, stop: flag).count, 0)
            try storage.clean(job)
            XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), originalHash)
        }
    }
    func testFilesMP4StagingToFullOutputValidationAndScopeBalance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = try storage.make(), source = root.appendingPathComponent("fixture.unhelpful-extension")
        try await ImportVideoFixture.make(source, codec: .h264, container: .mp4)
        let before = try JobStorage.hash(source, stop: StopFlag())
        let lease = ScopedURLLease(source)
        let staged = try FilesAdapter.stage(source, dir: job, stop: StopFlag(), scopeAlreadyHeld: lease.acquired)
        lease.finish(); lease.finish() // Idempotent; owned staged bytes remain valid after selection scope ends.
        XCTAssertEqual(staged.pathExtension, "mp4")
        let info = try await VideoEngine.inspect(staged)
        let result = try await VideoEngine.run(source: staged, dir: job, info: info, plan: Planner.video(info.facts, preset: .compact, hint: .auto), stop: StopFlag())
        XCTAssertGreaterThan(result.outputBytes, 0)
        XCTAssertTrue(result.evidence.contains { $0.key == "essential.audiovisual" && $0.state == .preserved })
        try storage.clean(job)
        XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), before)
    }
    func testSuccessfullyLoadedMetadataOnlyMovieIsActualNoVideo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = try storage.make(), url = job.appendingPathComponent("metadata-only.mov")
        var description: CMFormatDescription?
        let identifier = "mdta/com.apple.quicktime.camera.identifier"
        let specifications: [[String: Any]] = [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: identifier, kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_UTF8 as String]]
        XCTAssertEqual(CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: specifications as CFArray, formatDescriptionOut: &description), noErr)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input); XCTAssertTrue(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        let item = AVMutableMetadataItem(); item.identifier = AVMetadataIdentifier(rawValue: identifier)
        item.dataType = kCMMetadataBaseDataType_UTF8 as String; item.value = "fixture" as NSString
        XCTAssertTrue(adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 10)))))
        input.markAsFinished(); writer.finishWriting {}
        let deadline = Date().addingTimeInterval(20)
        while writer.status == .writing {
            guard Date() < deadline else { writer.cancelWriting(); throw MediaFailure.invalid("Metadata fixture timeout") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(writer.status, .completed)
        do { _ = try await VideoEngine.inspect(url); XCTFail("Metadata-only movie must not become video") }
        catch let issue as CompatibilityIssue {
            XCTAssertEqual(issue.code, "V_NO_VIDEO")
            XCTAssertEqual(issue.facts.loadState, "tracks_loaded")
            XCTAssertEqual(issue.facts.loadedTrackCount, 1)
        }
    }
    func testIncompleteRoleMismatchedAndMissingStagingFailBeforeAssetLoad() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = try storage.make(), pending = job.appendingPathComponent("source.pending")
        FileManager.default.createFile(atPath: pending.path, contents: Data())
        XCTAssertThrowsError(try StagingFile.finalize(pending, in: job, expectedVideo: true, stop: StopFlag())) { XCTAssertEqual(($0 as? CompatibilityIssue)?.code, "I_STAGE_FILE") }
        try Data([0xff, 0xd8, 0xff, 0x00]).write(to: pending)
        XCTAssertThrowsError(try StagingFile.finalize(pending, in: job, expectedVideo: true, stop: StopFlag())) { XCTAssertEqual(($0 as? CompatibilityIssue)?.code, "I_STAGE_ROLE") }
        do { _ = try await VideoEngine.inspect(job.appendingPathComponent("missing.mov")); XCTFail("Missing staging must fail preflight") }
        catch { XCTAssertEqual((error as? CompatibilityIssue)?.code, "V_STAGE_FILE") }
        let native = NSError(domain: "PHPhotosErrorDomain", code: 3164)
        let failedJob = try storage.make()
        XCTAssertThrowsError(try PhotoResourceCopy.stage(in: failedJob, expectedVideo: true, stop: StopFlag(), facts: StructureDiagnostic()) { _, complete in complete(native); return {} }) {
            XCTAssertEqual(($0 as? CompatibilityIssue)?.code, "P_RESOURCE_READ")
            XCTAssertEqual(($0 as? CompatibilityIssue)?.facts.nativeErrors?.first?.code, 3164)
        }
    }
    func testFilesJPEGAndHEICStageThenCompressWithOriginalUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        for type in [UTType.jpeg, .heic] {
            let job = try storage.make(), source = root.appendingPathComponent(UUID().uuidString)
            let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            let destination = CGImageDestinationCreateWithURL(source as CFURL, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let hash = try JobStorage.hash(source, stop: StopFlag())
            let staged = try FilesAdapter.stage(source, dir: job, stop: StopFlag())
            XCTAssertEqual(staged.pathExtension, type == .jpeg ? "jpg" : "heic")
            let result = try ImageEngine.run(source: staged, dir: job, preset: .balanced, stop: StopFlag())
            XCTAssertGreaterThan(result.outputBytes, 0)
            try storage.clean(job)
            XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), hash)
        }
    }
    func testNativePickerConfirmationDismissalCancelReopenAndDestinationRoute() async throws {
        let harness = try await MainActor.run { try PickerHarness() }
        for kind in [DocumentPickerRequest.Kind.input, .input, .destination] {
            let shown = expectation(description: "picker presented"), finished = expectation(description: "picker cancelled and dismissed")
            await harness.open(kind, shown: shown, finished: finished)
            await fulfillment(of: [shown], timeout: 10)
            await harness.cancel()
            await fulfillment(of: [finished], timeout: 10)
        }
        await harness.close()
    }
}

@MainActor private final class PickerHarness {
    let window: UIWindow
    let host = DocumentPickerBridge.Host()
    let driver = DocumentPickerBridge.Driver()
    init() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { throw XCTSkip("No native window scene for picker integration") }
        window = UIWindow(windowScene: scene)
        host.driver = driver; driver.host = host; window.rootViewController = host; window.makeKeyAndVisible()
    }
    func open(_ kind: DocumentPickerRequest.Kind, shown: XCTestExpectation, finished: XCTestExpectation) {
        driver.onPresented = {
            XCTAssertNil(self.driver.confirmation)
            XCTAssertTrue(self.host.presentedViewController === self.driver.active)
            XCTAssertEqual(self.driver.active?.allowsMultipleSelection, kind == .input)
            shown.fulfill()
        }
        driver.onFailure = { issue in XCTFail(issue.localizedDescription); shown.fulfill() }
        driver.onFinish = { _ in XCTAssertNil(self.driver.active); finished.fulfill() }
        driver.onConfirmationPresented = {
            XCTAssertEqual(self.driver.confirmation?.title, DocumentPickerBridge.confirmationTitle)
            self.driver.confirmInput()
        }
        driver.request = DocumentPickerRequest(kind: kind)
        driver.drain()
    }
    func cancel() {
        if let picker = driver.active {
            driver.documentPickerWasCancelled(picker)
            driver.documentPickerWasCancelled(picker) // Repeated/double cancellation must finish exactly once.
        }
    }
    func close() { driver.onPresented = nil; driver.onConfirmationPresented = nil; driver.onFailure = nil; driver.onFinish = nil; window.isHidden = true }
}

private enum ImportVideoFixture {
    static func make(_ url: URL, codec: AVVideoCodecType, container: AVFileType) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: container)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: codec == .hevc ? (kVTProfileLevel_HEVC_Main_AutoLevel as String) : AVVideoProfileLevelH264HighAutoLevel],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
        writer.add(input); guard writer.startWriting() else { throw MediaFailure.invalid("Fixture writer start") }; writer.startSession(atSourceTime: .zero)
        let deadline = Date().addingTimeInterval(30)
        for index in 0..<6 {
            while !input.isReadyForMoreMediaData {
                guard Date() < deadline else { throw MediaFailure.invalid("Fixture timeout") }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel), kCVReturnSuccess)
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!), Int32(40 + index * 12), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            XCTAssertTrue(adaptor.append(pixel!, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        input.markAsFinished(); writer.finishWriting {}
        while writer.status == .writing {
            guard Date() < deadline else { writer.cancelWriting(); throw MediaFailure.invalid("Fixture finish timeout") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(writer.status, .completed)
    }
}
