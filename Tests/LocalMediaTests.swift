import XCTest
import VideoToolbox
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics
import CryptoKit
@preconcurrency import AVFoundation
@testable import LocalMedia

final class LocalMediaTests: XCTestCase {
    func testPlannerMonotonicAndBounds() throws {
        let f = VideoFacts(width: 3840, height: 2160, fps: 60, duration: 10, bitrate: 80_000_000, audioRate: 128000)
        let plans = try Preset.allCases.map { try Planner.video(f, preset: $0, hint: .auto) }
        XCTAssertEqual(plans.map(\.bitrate), plans.map(\.bitrate).sorted(by: >))
        XCTAssertTrue(plans.allSatisfy { $0.estimatedBytes > Int64(128000 * 10 / 8) && $0.bitrate < 80_000_000 })
        let text = try Planner.video(f, preset: .balanced, hint: .text)
        XCTAssertGreaterThan(text.bitrate, plans[1].bitrate)
        XCTAssertThrowsError(try Planner.video(VideoFacts(width: 0, height: 1, fps: .nan, duration: 0, bitrate: 0, audioRate: 0), preset: .balanced, hint: .auto))
    }
    func testSavingsAndBudgetOverflow() throws {
        XCTAssertFalse(Planner.hasSavings(source: 100, output: 99))
        XCTAssertFalse(Planner.hasSavings(source: 100000, output: 110000))
        XCTAssertTrue(Planner.hasSavings(source: 100000, output: 90000))
        XCTAssertThrowsError(try Planner.diskRequired(stage: .max, output: .max, destinationCopy: true))
        XCTAssertEqual(try Planner.diskRequired(stage: 100, output: 200, destinationCopy: true), 500 + 64 * 1024 * 1024)
    }
    func testTypedMetadataDoesNotConfuseTextAndNumberOrUnknown() {
        let a: [String: MetadataValue] = ["latitude": .number(-10.5), "unknown": .unreadable]
        let b: [String: MetadataValue] = ["latitude": .text("-10.5"), "unknown": .unreadable]
        let result = MetadataDiff.compare(a, b)
        XCTAssertEqual(result.first { $0.key == "latitude" }?.state, .unsupported)
        XCTAssertEqual(result.first { $0.key == "unknown" }?.state, .unverified)
        XCTAssertEqual(MetadataValue.capture(NSNumber(value: -10.5)), .number(-10.5))
    }
    func testMetadataMismatchIsNotMissingOrTransformed() {
        let fields = MetadataDiff.compare(["GPS.LatitudeRef": "S", "date": "2026:12:28 +07:00"], ["GPS.LatitudeRef": "N"])
        XCTAssertEqual(fields.filter { $0.state == .unsupported }.count, 2)
        XCTAssertEqual(MetadataDiff.compare(["date": "2026:12:28 +07:00"], ["date": "2026:12:28 +07:00"]).first?.state, .preserved)
    }
    func testOwnedCleanupAndCancellation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = JobStorage(root: root)
        let dir = try storage.make()
        XCTAssertThrowsError(try storage.clean(root))
        let symlink = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: dir)
        XCTAssertFalse(storage.isOwnedPath(symlink))
        XCTAssertThrowsError(try storage.clean(symlink))
        let flag = StopFlag(); flag.cancel()
        XCTAssertThrowsError(try flag.check())
        try storage.state(dir, "exporting")
        XCTAssertTrue(storage.recover()?.contains("may have committed") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
    func testDiskFailureBeforeWritePreservesSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), source = root.appendingPathComponent("fixture.bin")
        try Data("immutable fixture".utf8).write(to: source)
        let before = try JobStorage.hash(source, stop: StopFlag())
        XCTAssertThrowsError(try JobStorage.budget(at: dir, bytes: .max)) { error in
            guard let failure = error as? MediaFailure, case .disk = failure else { return XCTFail("Expected a disk budget failure") }
        }
        XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ready.mov").path))
    }
    func testCleanupRejectsSymlinkJournalAndUnownedTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), outside = root.appendingPathComponent("unowned.json")
        let journal = dir.appendingPathComponent("journal.json")
        let contents = try Data(contentsOf: journal)
        try contents.write(to: outside)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: outside)
        XCTAssertThrowsError(try storage.clean(dir))
        XCTAssertThrowsError(try storage.clean(dir.appendingPathComponent("..")))
        XCTAssertEqual(try Data(contentsOf: outside), contents)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }
    func testExclusiveCopyNeverOverwrites() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try Data("source".utf8).write(to: source); try Data("existing".utf8).write(to: target)
        XCTAssertThrowsError(try JobStorage.copy(source, to: target, stop: StopFlag()))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "existing")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "source")
    }
    func testJPEGOrientationAndDateRoundTripSourceImmutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        for orientation in [1, 6, 8] {
            let dir = try storage.make(), src = dir.appendingPathComponent("source.jpg")
            let ctx = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            let dst = CGImageDestinationCreateWithURL(src as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation, kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 106.75, kCGImagePropertyGPSLongitudeRef: "E", kCGImagePropertyGPSAltitude: 8.5, kCGImagePropertyGPSAltitudeRef: 0], kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:28 10:00:00", "OffsetTimeOriginal": "+07:00"], kCGImageDestinationLossyCompressionQuality: 0.99] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dst))
            let before = try JobStorage.hash(src, stop: StopFlag())
            let result = try ImageEngine.run(source: src, dir: dir, preset: .balanced, stop: StopFlag())
            XCTAssertEqual(try JobStorage.hash(src, stop: StopFlag()), before)
            XCTAssertGreaterThan(result.outputBytes, 0)
            XCTAssertEqual(try ImageEngine.inspect(result.output).properties["Orientation"] as? Int ?? 1, orientation)
            XCTAssertTrue(result.fields.contains { $0.key.contains("DateTimeOriginal") && $0.state == .preserved })
            XCTAssertTrue(result.fields.contains { $0.key.contains("OffsetTimeOriginal") && $0.source == "+07:00" && $0.state == .preserved })
            XCTAssertTrue(result.fields.contains { $0.key.contains("LatitudeRef") && $0.source == "S" && $0.state == .preserved })
            XCTAssertTrue(result.fields.contains { $0.key.hasSuffix("Latitude") && $0.state == .preserved })
            try storage.clean(dir)
        }
    }
    func testHEICRecompressionAndSourceImmutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), src = dir.appendingPathComponent("source.heic")
        let ctx = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.4, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        guard let dst = CGImageDestinationCreateWithURL(src as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw XCTSkip("Runtime HEIC destination unavailable") }
        CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.99] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw XCTSkip("Runtime HEIC encoder unavailable") }
        let before = try JobStorage.hash(src, stop: StopFlag())
        let result = try ImageEngine.run(source: src, dir: dir, preset: .compact, stop: StopFlag())
        XCTAssertGreaterThan(result.outputBytes, 0)
        XCTAssertEqual(result.output.pathExtension, "heic")
        XCTAssertEqual(try JobStorage.hash(src, stop: StopFlag()), before)
    }
    func testTruncatedImageRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0xff, 0xd8, 0xff]).write(to: url)
        XCTAssertThrowsError(try ImageEngine.inspect(url))
    }
    func testContainerReferencesRejectExternalAndFragments() throws {
        func atom(_ type: String, _ payload: Data) -> Data {
            let size = UInt32(payload.count + 8)
            return Data([UInt8(size >> 24), UInt8((size >> 16) & 255), UInt8((size >> 8) & 255), UInt8(size & 255)]) + Data(type.utf8) + payload
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let external = atom("dref", Data([0,0,0,0, 0,0,0,1]) + atom("url ", Data([0,0,0,0])))
        try external.write(to: url)
        XCTAssertThrowsError(try ContainerGate.verify(url))
        try atom("moof", Data()).write(to: url)
        XCTAssertThrowsError(try ContainerGate.verify(url))
        let local = atom("dref", Data([0,0,0,0, 0,0,0,1]) + atom("url ", Data([0,0,0,1])))
        try local.write(to: url)
        XCTAssertNoThrow(try ContainerGate.verify(url))
    }
    func testNativeCancellationKeepsSourceAndScopedCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), source = root.appendingPathComponent("fixture.mov")
        try await makeVideo(source, points: Array(0..<60), rotated: false)
        let before = try JobStorage.hash(source, stop: StopFlag())
        let info = try await VideoEngine.inspect(source), flag = StopFlag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { flag.cancel() }
        do {
            _ = try await VideoEngine.run(source: source, dir: dir, info: info, plan: Planner.video(info.facts, preset: .balanced, hint: .auto), stop: flag)
            XCTFail("Cancellation must not produce a ready export")
        } catch MediaFailure.cancelled { }
        try storage.clean(dir)
        XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
    func testVFRPortraitAndAACOffsetRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make()
        let movie = dir.appendingPathComponent("video.mov"), audioURL = dir.appendingPathComponent("audio.m4a")
        try await makeVideo(movie, points: [0, 1, 2, 4, 6, 7, 10, 12, 15, 18, 20, 23], rotated: true)
        try autoreleasepool {
            let audio = try AVAudioFile(forWriting: audioURL, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000])
            let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 33600)!
            buffer.frameLength = buffer.frameCapacity
            let samples = buffer.floatChannelData![0]
            for i in 0..<Int(buffer.frameLength) {
                let time = Double(i) / 48000
                let marker = [0.01, 0.34, 0.66].contains { abs(time - $0) < 0.01 }
                samples[i] = marker ? Float(sin(Double(i) * 2 * .pi * 440 / 48000) * 0.25) : 0
            }
            try audio.write(from: buffer)
        }
        let composition = AVMutableComposition()
        let video = AVURLAsset(url: movie), audio = AVURLAsset(url: audioURL)
        let vt = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        let sourceTrack = video.tracks(withMediaType: .video)[0]
        try vt.insertTimeRange(CMTimeRange(start: .zero, duration: video.duration), of: sourceTrack, at: .zero)
        vt.preferredTransform = sourceTrack.preferredTransform
        let at = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try at.insertTimeRange(CMTimeRange(start: .zero, duration: audio.duration), of: audio.tracks(withMediaType: .audio)[0], at: CMTime(value: 960, timescale: 48000))
        let combined = dir.appendingPathComponent("combined.mov")
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        export.outputURL = combined; export.outputFileType = .mov
        export.exportAsynchronously { }
        let deadline = Date().addingTimeInterval(30)
        while export.status == .waiting || export.status == .exporting || export.status == .unknown {
            guard Date() < deadline else { export.cancelExport(); throw MediaFailure.invalid("Fixture composition export timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(export.status, .completed)
        let info = try await VideoEngine.inspect(combined)
        XCTAssertNotNil(info.audio)
        let result = try await VideoEngine.run(source: combined, dir: dir, info: info, plan: Planner.video(info.facts, preset: .balanced, hint: .text), stop: StopFlag())
        let output = try await VideoEngine.inspect(result.output)
        XCTAssertEqual(output.video.preferredTransform, info.video.preferredTransform)
        XCTAssertNotNil(output.audio)
        // AAC passthrough must preserve decoded marker PCM exactly, not merely endpoints.
        XCTAssertEqual(try pcmHash(info.asset, track: info.audio!), try pcmHash(output.asset, track: output.audio!))
        let a = try markerLuma(info.asset, track: info.video), b = try markerLuma(output.asset, track: output.video)
        for (x, y) in zip(a, b) { XCTAssertLessThanOrEqual(abs(x - y), 12, "Head/mid/tail video markers changed beyond fixture tolerance") }
    }
    private func markerLuma(_ asset: AVAsset, track: AVAssetTrack) throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        reader.add(output); XCTAssertTrue(reader.startReading())
        var values = [Double](), count = 0
        while let sample = output.copyNextSampleBuffer() {
            if [0, 6, 11].contains(count), let pixel = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(pixel, .readOnly)
                let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
                let pointer = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!.assumingMemoryBound(to: UInt8.self)
                values.append(Double(pointer[240 * stride + 320]))
                CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
            }
            count += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(values.count, 3)
        return values
    }
    private func pcmHash(_ asset: AVAsset, track: AVAssetTrack) throws -> String {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output); XCTAssertTrue(reader.startReading())
        var hash = SHA256()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw MediaFailure.invalid("PCM block missing") }
            let length = CMBlockBufferGetDataLength(block)
            var bytes = Data(count: length)
            let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            XCTAssertEqual(status, kCMBlockBufferNoErr)
            hash.update(data: bytes)
        }
        XCTAssertEqual(reader.status, .completed)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func makeVideo(_ source: URL, points: [Int], rotated: Bool, codec: AVVideoCodecType = .h264, container: AVFileType = .mov, metadataID: String? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: source, fileType: container)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: codec == .hevc ? (kVTProfileLevel_HEVC_Main_AutoLevel as String) : AVVideoProfileLevelH264HighAutoLevel],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 480, ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
        writer.add(input)
        var metadataInput: AVAssetWriterInput?, metadataAdaptor: AVAssetWriterInputMetadataAdaptor?
        if let metadataID {
            var description: CMFormatDescription?
            let spec: [[String: Any]] = [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: metadataID, kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_UTF8 as String]]
            XCTAssertEqual(CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: spec as CFArray, formatDescriptionOut: &description), noErr)
            let mi = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
            XCTAssertTrue(writer.canAdd(mi)); writer.add(mi)
            metadataInput = mi; metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: mi)
        }
        XCTAssertTrue(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        if let metadataID, let metadataAdaptor {
            let item = AVMutableMetadataItem(); item.identifier = AVMetadataIdentifier(rawValue: metadataID)
            item.dataType = kCMMetadataBaseDataType_UTF8 as String; item.value = "synthetic-fixture" as NSString
            XCTAssertTrue(metadataAdaptor.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 10)))))
            metadataInput?.markAsFinished()
        }
        let deadline = Date().addingTimeInterval(30)
        for (index, pts) in points.enumerated() {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else { throw MediaFailure.invalid("Fixture writer timed out") }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel), kCVReturnSuccess)
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!), Int32(index * 12), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            XCTAssertTrue(adaptor.append(pixel!, withPresentationTime: CMTime(value: Int64(pts), timescale: 30)))
        }
        input.markAsFinished(); writer.finishWriting { }
        let finishDeadline = Date().addingTimeInterval(30)
        while writer.status == .writing {
            guard Date() < finishDeadline else { writer.cancelWriting(); throw MediaFailure.invalid("Fixture writer finish timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(writer.status, .completed)
    }
    /// Synthetic camera/screen-style containers, not iPhone Camera acceptance evidence.
    func testH264HEVCMOVAndScreenStyleMP4WithKnownTimedMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        for (codec, container, metadata) in [(AVVideoCodecType.h264, AVFileType.mov, true), (.hevc, .mov, false), (.h264, .mp4, false)] {
            let dir = try storage.make(), source = dir.appendingPathComponent("fixture.\(container == .mov ? "mov" : "mp4")")
            try await makeVideo(source, points: Array(0..<12), rotated: codec == .hevc, codec: codec, container: container,
                                metadataID: metadata ? "mdta/com.apple.quicktime.camera.identifier" : nil)
            let hash = try JobStorage.hash(source, stop: StopFlag())
            let info = try await VideoEngine.inspect(source)
            XCTAssertEqual(info.auxiliary.count, metadata ? 1 : 0)
            let output = try await VideoEngine.run(source: source, dir: dir, info: info, plan: Planner.video(info.facts, preset: .balanced, hint: .auto), stop: StopFlag())
            XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), hash)
            XCTAssertEqual(output.output.pathExtension, container == .mov ? "mov" : "mp4")
            XCTAssertEqual(output.technicalNotes.count, metadata ? 1 : 0)
            XCTAssertFalse(output.evidence.isEmpty)
            try storage.clean(dir)
        }
    }
    func testUnknownAnnotationDoesNotBlockActualEncode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), source = dir.appendingPathComponent("fixture.mov")
        try await makeVideo(source, points: Array(0..<6), rotated: false, metadataID: "mdta/custom.unknown")
        let info = try await VideoEngine.inspect(source)
        XCTAssertFalse(info.auxiliary[0].preserve)
        let output = try await VideoEngine.run(source: source, dir: dir, info: info, plan: Planner.video(info.facts, preset: .balanced, hint: .auto), stop: StopFlag())
        XCTAssertGreaterThan(output.outputBytes, 0)
    }
    func testJPEGToJPEGHEICAndAutomaticPreserveEssentialsAndSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDir = try storage.make(), source = sourceDir.appendingPathComponent("fixture.jpg")
        let ctx = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        let destination = CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, ctx.makeImage()!, [kCGImagePropertyOrientation: 6, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:28 10:00:00", "OffsetTimeOriginal": "+07:00"], kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 106.75, kCGImagePropertyGPSLongitudeRef: "E"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let before = try JobStorage.hash(source, stop: StopFlag())
        for format in ImageOutputFormat.allCases {
            let dir = try storage.make()
            let result = try ImageEngine.run(source: source, dir: dir, preset: .compact, stop: StopFlag(), format: format)
            XCTAssertEqual(result.output.pathExtension, format == .jpeg || format == .original ? "jpg" : "heic")
            for key in ["DateTimeOriginal", "OffsetTimeOriginal", "LatitudeRef"] {
                XCTAssertTrue(result.fields.contains { $0.key.contains(key) && $0.state == .preserved }, "Lost \(key) during \(format)")
            }
            XCTAssertTrue(PracticalMetadataPolicy.summary(.orientation, fields: result.comparisonFields).verified)
            XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), before)
            try storage.clean(dir)
        }
    }
    func testSilentVideoEncodeAndFullDecode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = JobStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try storage.make(), source = dir.appendingPathComponent("source.mov")
        let writer = try AVAssetWriter(outputURL: source, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
        writer.add(input); XCTAssertTrue(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        for index in 0..<12 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 10_000_000) }
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel), kCVReturnSuccess)
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!), Int32(index * 12), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            XCTAssertTrue(adaptor.append(pixel!, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        input.markAsFinished(); writer.finishWriting { }
        let finishDeadline = Date().addingTimeInterval(30)
        while writer.status == .writing {
            guard Date() < finishDeadline else { writer.cancelWriting(); throw MediaFailure.invalid("Fixture writer finish timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(writer.status, .completed)
        let info = try await VideoEngine.inspect(source)
        let plan = try Planner.video(info.facts, preset: .balanced, hint: .auto)
        let before = try JobStorage.hash(source, stop: StopFlag())
        let result = try await VideoEngine.run(source: source, dir: dir, info: info, plan: plan, stop: StopFlag())
        XCTAssertTrue(result.isVideo)
        XCTAssertGreaterThan(result.outputBytes, 0)
        XCTAssertEqual(try JobStorage.hash(source, stop: StopFlag()), before)
    }
}
