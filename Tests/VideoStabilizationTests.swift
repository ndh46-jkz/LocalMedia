import XCTest
@preconcurrency import AVFoundation
@preconcurrency import Photos
import VideoToolbox
import CoreVideo
import AudioToolbox
@testable import LocalMedia

final class VideoStabilizationTests: XCTestCase {
    func testCameraMetadataAndVFRResourceToEncodeFullDecodeValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: storage.root) }
        // Structural simulations only: NOT real Camera/ReplayKit files or device acceptance.
        for (codec, audio, metadata, portrait) in [(AVVideoCodecType.h264, true, true, true), (.hevc, true, true, false), (.h264, false, false, false), (.h264, true, false, true)] {
            let source = root.appendingPathComponent(UUID().uuidString + ".mov"), job = try storage.make()
            try await StabilizationFixture.make(source, codec: codec, audio: audio, metadata: metadata, portrait: portrait, unknownAssociation: metadata)
            let original = try JobStorage.hash(source, stop: StopFlag())
            let staged = try await Task.detached {
                try PhotoResourceCopy.stage(in: job, expectedVideo: true, stop: StopFlag(), facts: StructureDiagnostic(resources: ["video", "adjustmentBaseVideo"], selectedResource: "video")) { receive, complete in
                    do { receive(try Data(contentsOf: source)); complete(nil) } catch { complete(error) }; return {}
                }
            }.value
            let info = try await VideoEngine.inspect(staged)
            XCTAssertEqual(info.diagnostic.loadedTrackCount, 1 + (audio ? 1 : 0) + (metadata ? 4 : 0))
            if metadata {
                XCTAssertEqual(info.auxiliary.count, 4)
                XCTAssertEqual(info.auxiliary.filter(\.preserve).count, 2)
                XCTAssertTrue(info.diagnostic.tracks.contains { $0.classification == "keep_basic_timed_metadata" })
            }
            let plan = try Planner.video(info.facts, preset: .balanced, hint: .auto)
            let result = try await VideoEngine.run(source: staged, dir: job, info: info, plan: plan, stop: StopFlag())
            let out = try await VideoEngine.inspect(result.output)
            XCTAssertEqual(out.auxiliary.count, metadata ? 2 : 0)
            XCTAssertEqual(out.video.preferredTransform, info.video.preferredTransform)
            let originalFrames = try VideoEngine.decode(asset: info.asset, track: info.video, stop: StopFlag()).count
            XCTAssertGreaterThanOrEqual(originalFrames, 6) // AVFoundation may materialize the leading empty edit as a black frame.
            XCTAssertEqual(try VideoEngine.decode(asset: out.asset, track: out.video, stop: StopFlag()).count, originalFrames)
            if let a = out.audio { XCTAssertGreaterThan(try VideoEngine.decode(asset: out.asset, track: a, stop: StopFlag()).pcmFrames, 0) }
            XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), original)
            try storage.clean(job)
        }
    }
    func testShiftedPresentationFramesRemainBlocked() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a.mov"), b = root.appendingPathComponent("b.mov")
        try await StabilizationFixture.make(a, codec: .h264, audio: false, metadata: false, portrait: false)
        try await StabilizationFixture.make(b, codec: .h264, audio: false, metadata: false, portrait: false, offset: 0.01)
        let source = try await VideoEngine.inspect(a), target = try await VideoEngine.inspect(b)
        do {
            try VideoValidation.compare(source: source, output: target, plan: Planner.video(source.facts, preset: .balanced, hint: .auto), stop: StopFlag())
            XCTFail("A real 10ms shift cannot pass a time-quantization tolerance")
        } catch let issue as CompatibilityIssue {
            XCTAssertEqual(issue.facts.validation?.check, "track_boundary")
            XCTAssertEqual(issue.facts.validation?.side, "output.video")
            XCTAssertNotNil(issue.facts.validation?.output?.timescale)
            XCTAssertFalse(issue.localizedDescription.contains(root.path))
        }
    }
    func testMissingPresentationFrameCannotPassFullDecode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("source.mov"), b = root.appendingPathComponent("missing.mov")
        try await StabilizationFixture.make(a, codec: .h264, audio: false, metadata: false, portrait: false)
        try await StabilizationFixture.make(b, codec: .h264, audio: false, metadata: false, portrait: false, dropLast: true)
        let source = try await VideoEngine.inspect(a), target = try await VideoEngine.inspect(b)
        do {
            try VideoValidation.compare(source: source, output: target, plan: Planner.video(source.facts, preset: .balanced, hint: .auto), stop: StopFlag(), expectedFrames: try VideoEngine.decode(asset: source.asset, track: source.video, stop: StopFlag()).count)
            XCTFail("A missing presentation frame must fail")
        } catch let issue as CompatibilityIssue { XCTAssertEqual(issue.facts.validation?.check, "frame_count") }
    }
    func testCommonMovieClockRepresentsVideoAndAudioTrimsExactly() throws {
        XCTAssertEqual(try VideoClock.common([60000, 44100, 600]), 8820000)
        XCTAssertEqual(try VideoClock.common([60000, 48000, 600]), 240000)
        XCTAssertThrowsError(try VideoClock.common([Int32.max, Int32.max - 1]))
    }
    func testBasicTimedMetadataIsKeptAndUnknownAnnotationsMayBeOmitted() throws {
        XCTAssertTrue(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/com.apple.quicktime.video-orientation"], facts: StructureDiagnostic()).preserve)
        XCTAssertFalse(try TrackPolicy.auxiliary(index: 2, type: "meta", codecs: ["mebx"], identifiers: ["mdta/private.unknown"], facts: StructureDiagnostic()).preserve)
    }
    func testChangingTimedOrientationRejectsOnlyThatConcreteUnsupportedCase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("dynamic.mov")
        try await StabilizationFixture.make(url, codec: .h264, audio: true, metadata: true, portrait: true, dynamicOrientation: true)
        do { _ = try await VideoEngine.inspect(url); XCTFail("Changing display orientation needs composition") }
        catch let issue as CompatibilityIssue { XCTAssertEqual(issue.facts.validation?.check, "orientation_dynamic") }
    }
    func testOnlyDocumentedPhotoNetworkRequirementOffersDownload() {
        func error(_ domain: String, _ code: Int) -> Error {
            ImportDiagnostics.issue("P_RESOURCE_READ", stage: "photos.resource_read", reason: "test", error: NSError(domain: domain, code: code))
        }
        XCTAssertEqual(PHPhotosError.Code.networkAccessRequired.rawValue, 3164)
        XCTAssertTrue(PhotoCloudPolicy.requiresDownload(error(PHPhotosErrorDomain, 3164)))
        for code in [3169, 3303, 3311, -1] { XCTAssertFalse(PhotoCloudPolicy.requiresDownload(error(PHPhotosErrorDomain, code))) }
        XCTAssertFalse(PhotoCloudPolicy.requiresDownload(error("OtherDomain", 3164)))
        XCTAssertFalse(PhotoCloudPolicy.wifiAllowed(satisfied: true, wifi: false, expensive: true))
        XCTAssertFalse(PhotoCloudPolicy.wifiAllowed(satisfied: true, wifi: true, expensive: true))
        XCTAssertTrue(PhotoCloudPolicy.wifiAllowed(satisfied: true, wifi: true, expensive: false))
    }
    func testRoutePolicyFailureCancelsAndDrainsBeforeFinalizingStaging() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: storage.root) }
        let job = try storage.make(), route = StopFlag()
        do {
            _ = try await Task.detached {
                try PhotoResourceCopy.stage(in: job, expectedVideo: true, stop: StopFlag(), facts: StructureDiagnostic(), accessCheck: {
                    do { try route.check() }
                    catch { throw ImportDiagnostics.issue("P_WIFI_REQUIRED", stage: "photos.download_route", reason: "test route lost") }
                }) { receive, complete in
                    receive(Data([0,0,0,16])); route.cancel()
                    return { complete(NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.userCancelled.rawValue)) }
                }
            }.value
            XCTFail("Route failure must prevent staging finalization")
        } catch let issue as CompatibilityIssue { XCTAssertEqual(issue.code, "P_WIFI_REQUIRED") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.appendingPathComponent("source.mov").path))
        try storage.clean(job)
    }
    func testDownloadCancellationDrainsCompletionBeforeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage = JobStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: storage.root) }
        let job = try storage.make(), stop = StopFlag()
        do {
            _ = try await Task.detached {
                try PhotoResourceCopy.stage(in: job, expectedVideo: true, stop: stop, facts: StructureDiagnostic()) { receive, complete in
                    receive(Data([0,0,0,16])); stop.cancel()
                    return { complete(NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.userCancelled.rawValue)) }
                }
            }.value
            XCTFail("Cancel must not finalize staging")
        } catch { guard case MediaFailure.cancelled = error else { return XCTFail("Expected cancellation") } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.appendingPathComponent("source.mov").path))
        try storage.clean(job)
    }
}

enum StabilizationFixture {
    static func make(_ url: URL, codec: AVVideoCodecType, audio: Bool, metadata: Bool, portrait: Bool, offset: Double = 0, dropLast: Bool = false, unknownAssociation: Bool = false, dynamicOrientation: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: true, AVVideoProfileLevelKey: codec == .hevc ? (kVTProfileLevel_HEVC_Main_AutoLevel as String) : AVVideoProfileLevelH264HighAutoLevel],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        input.mediaTimeScale = 60000
        if portrait { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 480, ty: 0) }
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
        writer.add(input)
        var sound: AVAssetWriterInput?
        if audio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
            writer.add(a); sound = a
        }
        let ids = metadata ? ["mdta/com.apple.quicktime.video-orientation", "mdta/com.apple.quicktime.detected-face", "mdta/com.apple.private.unknown-camera-annotation", "mdta/com.apple.quicktime.location.ISO6709"] : []
        var annotations = [(AVAssetWriterInput, AVAssetWriterInputMetadataAdaptor, String)]()
        for id in ids {
            var desc: CMFormatDescription?
            let specs: [[String: Any]] = [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: id, kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: (id.hasSuffix("video-orientation") ? kCMMetadataBaseDataType_SInt16 : kCMMetadataBaseDataType_UTF8) as String]]
            guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: specs as CFArray, formatDescriptionOut: &desc) == noErr else { throw MediaFailure.invalid("Fixture metadata description") }
            let m = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
            writer.add(m); m.addTrackAssociation(withTrackOf: input, type: AVAssetTrack.AssociationType.metadataReferent.rawValue)
            annotations.append((m, AVAssetWriterInputMetadataAdaptor(assetWriterInput: m), id))
        }
        guard writer.startWriting() else { throw MediaFailure.invalid("Fixture writer start") }
        writer.startSession(atSourceTime: .zero)
        let deadline = Date().addingTimeInterval(30)
        func ready(_ input: AVAssetWriterInput) async throws {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else { throw MediaFailure.invalid("Fixture readiness timeout") }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        for (index, time) in Array([3.0, 3.0166667, 3.0666667, 3.1, 3.35, 3.5].prefix(dropLast ? 5 : 6)).enumerated() {
            try await ready(input)
            var pixel: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &pixel) == kCVReturnSuccess else { throw MediaFailure.invalid("Fixture pixels") }
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!), Int32(40 + index * 12), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            let points = [3.0, 3.0166667, 3.0666667, 3.1, 3.35, 3.5]
            let tail = index + 1 < (dropLast ? 5 : 6) ? points[index + 1] : 3.8
            var desc: CMVideoFormatDescription?, sample: CMSampleBuffer?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel!, formatDescriptionOut: &desc)
            var timing = CMSampleTimingInfo(duration: CMTime(seconds: tail - time, preferredTimescale: 60000), presentationTimeStamp: CMTime(seconds: time + offset, preferredTimescale: 60000), decodeTimeStamp: .invalid)
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel!, formatDescription: desc!, sampleTiming: &timing, sampleBufferOut: &sample)
            guard input.append(sample!) else { throw MediaFailure.invalid("Fixture append video") }
        }
        input.markAsFinished()
        if let sound {
            var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
            var desc: CMAudioFormatDescription?
            guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc) == noErr else { throw MediaFailure.invalid("Fixture PCM description") }
            for index in 0..<16 {
                try await ready(sound)
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 2048, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 2048, flags: 0, blockBufferOut: &block)
                CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: 2048)
                var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44100), presentationTimeStamp: CMTime(value: Int64(133623 + index * 1024), timescale: 44100), decodeTimeStamp: .invalid)
                var sample: CMSampleBuffer?, size = 2
                CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: desc, sampleCount: 1024, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
                guard sound.append(sample!) else { throw MediaFailure.invalid("Fixture append audio") }
            }
            sound.markAsFinished()
        }
        for (m, adaptor, id) in annotations {
            try await ready(m)
            let item = AVMutableMetadataItem(); item.identifier = AVMetadataIdentifier(rawValue: id); item.dataType = (id.hasSuffix("video-orientation") ? kCMMetadataBaseDataType_SInt16 : kCMMetadataBaseDataType_UTF8) as String
            if id.hasSuffix("video-orientation") { item.value = NSNumber(value: portrait ? 6 : 1) }
            else { item.value = (id.hasSuffix("ISO6709") ? "+00.0000+000.0000/" : "fixture-annotation") as NSString }
            let changes = dynamicOrientation && id.hasSuffix("video-orientation")
            guard adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: CMTime(value: 3, timescale: 1), duration: CMTime(value: changes ? 2 : 4, timescale: 5)))) else { throw MediaFailure.invalid("Fixture append metadata") }
            if changes {
                let changed = AVMutableMetadataItem(); changed.identifier = item.identifier; changed.dataType = item.dataType; changed.value = NSNumber(value: portrait ? 1 : 6)
                guard adaptor.append(AVTimedMetadataGroup(items: [changed], timeRange: CMTimeRange(start: CMTime(value: 17, timescale: 5), duration: CMTime(value: 2, timescale: 5)))) else { throw MediaFailure.invalid("Fixture dynamic orientation") }
            }
            m.markAsFinished()
        }
        writer.endSession(atSourceTime: CMTime(seconds: 3.8 + offset, preferredTimescale: 60000))
        writer.finishWriting {}
        while writer.status == .writing {
            guard Date() < deadline else { writer.cancelWriting(); throw MediaFailure.invalid("Fixture finalize timeout") }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard writer.status == .completed else { throw MediaFailure.invalid("Fixture writer failed") }
        if unknownAssociation {
            var bytes = try Data(contentsOf: url)
            // Same-sized tref box edit in this generated fixture only: public cdsc → Apple-style vdep.
            guard let range = bytes.range(of: Data([0, 0, 0, 12, 99, 100, 115, 99])) else { throw MediaFailure.invalid("Fixture missing single-referent tref") }
            bytes.replaceSubrange((range.lowerBound + 4)..<(range.lowerBound + 8), with: Data("vdep".utf8))
            try bytes.write(to: url, options: .atomic)
        }
    }
}
