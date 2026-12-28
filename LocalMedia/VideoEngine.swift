@preconcurrency import AVFoundation
import Foundation
import VideoToolbox
import CoreVideo
import AudioToolbox

// Immutable AVURLAsset/track snapshot loaded before it crosses onto the serial native writer queue.
struct VideoInfo: @unchecked Sendable {
    let asset: AVURLAsset, video: AVAssetTrack, audio: AVAssetTrack?
    let facts: VideoFacts
    let colors: [String: Any]
    let fileType: AVFileType
    let metadata: [AVMetadataItem]
    var auxiliary: [AuxiliaryTrack] = []
    var diagnostic = StructureDiagnostic()
    var pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
}
final class Pump: @unchecked Sendable {
    let input: AVAssetWriterInput, output: AVAssetReaderTrackOutput
    let stop: StopFlag, reader: AVAssetReader, writer: AVAssetWriter
    let group: DispatchGroup
    let queue = DispatchQueue(label: "LocalMedia.pump")
    var ended = false
    var failure: Error?
    var pending: CMSampleBuffer?
    let videoEnd: CMTime?
    var sentEndMarker = false
    var videoFormat: CMFormatDescription?
    init(input: AVAssetWriterInput, output: AVAssetReaderTrackOutput, stop: StopFlag, reader: AVAssetReader, writer: AVAssetWriter, group: DispatchGroup, videoEnd: CMTime? = nil) {
        self.videoEnd = videoEnd
        self.input = input; self.output = output; self.stop = stop; self.reader = reader; self.writer = writer; self.group = group
    }
    private func nextSample() throws -> CMSampleBuffer? {
        guard let videoEnd else { return output.copyNextSampleBuffer() }
        let current = pending ?? output.copyNextSampleBuffer()
        guard let current else {
            guard !sentEndMarker, let videoFormat else { return nil }
            sentEndMarker = true
            // Documented writer marker supplies the final non-audio duration; endSession
            // alone is not a substitute, and compressed encoder output may omit duration.
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: videoEnd, decodeTimeStamp: videoEnd)
            var marker: CMSampleBuffer?
            let status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: nil, formatDescription: videoFormat, sampleCount: 0, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &marker)
            guard status == noErr, let marker else { throw VideoValidation.issue(side: "encode.video", check: "tail_marker", expected: "end-duration marker", actual: "OSStatus \(status)") }
            CMSetAttachment(marker, key: kCMSampleBufferAttachmentKey_EndsPreviousSampleDuration, value: kCFBooleanTrue, attachmentMode: kCMAttachmentMode_ShouldPropagate)
            return marker
        }
        videoFormat = CMSampleBufferGetFormatDescription(current)
        // One-frame lookahead bounds memory and makes the last VFR duration explicit.
        let next = output.copyNextSampleBuffer()
        pending = next
        let pts = CMSampleBufferGetOutputPresentationTimeStamp(current)
        let end = next.map { CMSampleBufferGetOutputPresentationTimeStamp($0) } ?? videoEnd
        let duration = CMTimeSubtract(end, pts)
        guard pts.isNumeric, duration.isNumeric, duration > .zero else {
            throw VideoValidation.issue(side: "encode.video", check: "frame_duration", expected: "positive next-PTS/source-tail duration", actual: "invalid VFR sample interval")
        }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: current, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &result)
        guard status == noErr, let result else { throw VideoValidation.issue(side: "encode.video", check: "sample_timing", expected: "copied decoded sample timing", actual: "OSStatus \(status)") }
        // These durations already describe the displayed interval after source edits.
        // Leaving source trims attached would apply them a second time at the writer.
        CMRemoveAttachment(result, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart)
        CMRemoveAttachment(result, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd)
        CMRemoveAttachment(result, key: kCMSampleBufferAttachmentKey_SpeedMultiplier)
        return result
    }
    func cancelAndDrain() {
        queue.async { [self] in
            guard !ended else { return }
            ended = true
            group.leave()
        }
    }
    func start(index: Int) {
        group.enter()
        input.requestMediaDataWhenReady(on: queue) { [weak self] in
            guard let self else { return }
            guard !ended else { return }
            func end() { ended = true; input.markAsFinished(); group.leave() }
            do {
                while input.isReadyForMoreMediaData {
                    try stop.check()
                    guard writer.status == .writing else { end(); return }
                    let appended: Bool? = try autoreleasepool {
                        guard let sample = try nextSample() else { return nil }
                        return input.append(sample)
                    }
                    guard let appended else { end(); return }
                    guard appended else { reader.cancelReading(); end(); return }
                }
            } catch { failure = error; reader.cancelReading(); writer.cancelWriting(); pending = nil; end() }
        }
    }
}
enum VideoEngine {
    static func fourCC(_ value: FourCharCode) -> String {
        String(bytes: [24,16,8,0].map { shift in let byte = UInt8((value >> shift) & 255); return (32...126).contains(byte) ? byte : 63 }, encoding: .ascii) ?? "????"
    }
    static func trackRole(_ type: AVMediaType) -> String {
        switch type { case .video: "video"; case .audio: "audio"; case .metadata: "metadata"; case .timecode: "timecode"; case .text: "text"; case .subtitle: "subtitle"; case .closedCaption: "closedCaption"; default: "unknown" }
    }
    static func associationRole(_ type: AVAssetTrack.AssociationType) -> String {
        switch type {
        case .metadataReferent: "metadataReferent"
        case .chapterList: "chapterList"
        case .timecode: "timecode"
        case .audioFallback: "audioFallback"
        case .selectionFollower: "selectionFollower"
        case .forcedSubtitlesOnly: "forcedSubtitlesOnly"
        default: "unknownAssociation"
        }
    }
    static func inspect(_ url: URL, stop: StopFlag = StopFlag()) async throws -> VideoInfo {
        try stop.check()
        var diagnostic = StructureDiagnostic()
        guard url.isFileURL else { throw ImportDiagnostics.issue("V_NONLOCAL_URL", stage: "asset.preflight", reason: "Chỉ inspect bản staging cục bộ, không tải URL mạng.") }
        diagnostic.stage = "asset.preflight"
        diagnostic.stagedExtension = ["mov", "mp4"].contains(url.pathExtension.lowercased()) ? url.pathExtension.lowercased() : "other"
        let initialBytes: Int64
        do { initialBytes = try StagingFile.currentSize(url); diagnostic.stagedBytes = initialBytes }
        catch { throw ImportDiagnostics.issue("V_STAGE_FILE", stage: "asset.preflight", reason: "Tệp staging không còn tồn tại, rỗng hoặc không đọc được.", error: error, facts: diagnostic) }
        do { try ContainerGate.verify(url) }
        catch let error as MediaFailure { throw CompatibilityIssue(code: "V_CONTAINER", reason: error.localizedDescription, facts: diagnostic) }
        catch { throw ImportDiagnostics.issue("V_CONTAINER_READ", stage: "asset.preflight", reason: "Không đọc được cấu trúc container cục bộ.", error: error, facts: diagnostic) }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let header = try handle.read(upToCount: 4096) ?? Data()
        guard header.count >= 12, String(data: header[4..<8], encoding: .ascii) == "ftyp" else { throw MediaFailure.unsupported("Not a self-contained MOV/MP4 container") }
        let brand = String(data: header[8..<12], encoding: .ascii) ?? ""
        guard ["qt  ", "isom", "iso2", "mp41", "mp42", "M4V ", "avc1"].contains(brand) else { throw MediaFailure.unsupported("Unknown container brand") }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        diagnostic.containerBrand = brand
        let tracks: [AVAssetTrack]
        do { tracks = try await AssetTrackLoading.load(facts: diagnostic) { try await asset.load(.tracks) } }
        catch { try stop.check(); throw error }
        try stop.check()
        diagnostic.loadState = "tracks_loaded"
        diagnostic.loadedTrackCount = tracks.count
        let protected: Bool, duration: CMTime, assetMetadata: [AVMetadataItem]
        do {
            diagnostic.stage = "asset.load_properties"
            protected = try await asset.load(.hasProtectedContent)
            duration = try await asset.load(.duration)
            assetMetadata = try await asset.load(.metadata)
            for track in tracks {
                try stop.check()
                diagnostic.stage = "asset.load_track_properties"
                // Explicit loading prevents unloaded synchronous getters returning empty/default snapshots.
                _ = try await track.load(.formatDescriptions)
                _ = try await track.load(.segments)
                _ = try await track.load(.timeRange)
                _ = try await track.load(.availableTrackAssociationTypes)
                _ = try await track.load(.naturalTimeScale)
                if track.mediaType == .video || track.mediaType == .audio {
                    _ = try await track.load(.metadata)
                    _ = try await track.load(.estimatedDataRate)
                }
                if track.mediaType == .video {
                    _ = try await track.load(.naturalSize)
                    _ = try await track.load(.preferredTransform)
                    _ = try await track.load(.nominalFrameRate)
                }
            }
        } catch { try stop.check(); throw ImportDiagnostics.issue("V_ASSET_PROPERTIES_LOAD", stage: diagnostic.stage ?? "asset.load_properties", reason: "Không tải được thuộc tính của asset/track; không coi là không có video.", error: error, facts: diagnostic) }
        try stop.check()
        diagnostic.protectedContent = protected
        diagnostic.tracks = tracks.map { track in
            TrackDiagnostic(role: trackRole(track.mediaType), codecs: track.formatDescriptions.map { fourCC(CMFormatDescriptionGetMediaSubType($0 as! CMFormatDescription)) }, segments: track.segments.count, formatCount: track.formatDescriptions.count, start: track.timeRange.start.seconds, end: CMTimeRangeGetEnd(track.timeRange).seconds, duration: track.timeRange.duration.seconds, timescale: track.naturalTimeScale)
        }
        do {
            guard try StagingFile.currentSize(url) == initialBytes else { throw MediaFailure.invalid("Staging size changed") }
        } catch { throw ImportDiagnostics.issue("V_STAGE_CHANGED", stage: "asset.after_load", reason: "Tệp staging bị mất hoặc đổi kích thước trong lúc tải asset.", error: error, facts: diagnostic) }
        diagnostic.stage = "asset.eligibility"
        StructureLog.shared.record("V_TRACKS_LOADED", diagnostic)
        func reject(_ code: String, _ reason: String) throws -> Never { throw CompatibilityIssue(code: code, reason: reason, facts: diagnostic) }
        if protected { try reject("V_ENCRYPTED", "Video được mã hóa/bảo vệ nên không thể nén.") }
        guard !tracks.isEmpty else { try reject("V_TRACKS_EMPTY", "AVFoundation đã tải thành công nhưng trả danh sách track rỗng; xem staging/container trong diagnostic.") }
        let videos = tracks.filter { $0.mediaType == .video }, audios = tracks.filter { $0.mediaType == .audio }
        guard !videos.isEmpty else { try reject("V_NO_VIDEO", "Không có track hình để nén.") }
        guard videos.count == 1 else { try reject("V_MULTIPLE_VIDEO", "Có \(videos.count) track hình; chưa hỗ trợ ghép/chọn góc nhìn an toàn.") }
        guard audios.count <= 1 else { try reject("V_MULTIPLE_AUDIO", "Có \(audios.count) track tiếng; không tự bỏ hoặc trộn luồng âm thanh.") }
        var auxiliary = [AuxiliaryTrack]()
        var schemas = [Int: [String]]()
        for (index, track) in tracks.enumerated() where track.mediaType != .video && track.mediaType != .audio {
            let identifiers = track.formatDescriptions.flatMap { value -> [String] in
                let format = value as! CMFormatDescription
                guard track.mediaType == .metadata else { return [] }
                return (CMMetadataFormatDescriptionGetIdentifiers(format) as? [String]) ?? []
            }
            var associations = [String]()
            for type in track.availableTrackAssociationTypes {
                let targets: [AVAssetTrack]
                do { targets = try await track.loadAssociatedTracks(ofType: type) }
                catch { throw ImportDiagnostics.issue("V_ASSOCIATION_LOAD", stage: "asset.load_associations", reason: "Không đọc được association của track phụ.", error: error, facts: diagnostic) }
                for target in targets { associations.append(associationRole(type) + "." + trackRole(target.mediaType)) }
            }
            // Inbound dependencies matter too; do not drop a chapter/rendering dependency.
            for other in tracks where other.trackID != track.trackID {
                for type in other.availableTrackAssociationTypes {
                    let targets: [AVAssetTrack]
                    do { targets = try await other.loadAssociatedTracks(ofType: type) }
                    catch { throw ImportDiagnostics.issue("V_ASSOCIATION_LOAD", stage: "asset.load_associations", reason: "Không đọc được dependency tới track phụ.", error: error, facts: diagnostic) }
                    if targets.contains(where: { $0.trackID == track.trackID }) { associations.append("inbound." + associationRole(type) + "." + trackRole(other.mediaType)) }
                }
            }
            diagnostic.tracks[index].identifiers = MetadataSchemaDiagnostic.names(identifiers)
            diagnostic.tracks[index].associations = associations
            schemas[index] = identifiers
        }
        for (index, track) in tracks.enumerated() where track.mediaType != .video && track.mediaType != .audio {
            do {
                let classified = try TrackPolicy.auxiliary(index: index, type: track.mediaType.rawValue,
                    codecs: diagnostic.tracks[index].codecs, identifiers: schemas[index] ?? [], associations: diagnostic.tracks[index].associations, facts: diagnostic)
                diagnostic.tracks[index].classification = classified.preserve ? "preserve_essential_metadata" : "omit_capture_annotation"
                auxiliary.append(classified)
            } catch let issue as CompatibilityIssue {
                diagnostic.tracks[index].classification = "blocked." + issue.code
                throw CompatibilityIssue(code: issue.code, reason: issue.reason, facts: diagnostic)
            }
        }
        diagnostic.notes = auxiliary.map { ($0.preserve ? "preserve_identified_" : "omit_identified_") + $0.role.rawValue }
        let v = videos[0], a = audios.first
        guard v.formatDescriptions.count == 1, let rawFormat = v.formatDescriptions.first else { try reject("V_VIDEO_FORMAT", "Thiếu format hình hoặc có thay đổi format trong track.") }
        let format = rawFormat as! CMFormatDescription
        let codec = CMFormatDescriptionGetMediaSubType(format)
        guard codec == kCMVideoCodecType_H264 || codec == kCMVideoCodecType_HEVC else { try reject("V_CODEC", "Codec hình phải là H.264 hoặc HEVC SDR hỗ trợ.") }
        let extensions = (CMFormatDescriptionGetExtensions(format) as NSDictionary?) ?? NSDictionary()
        let atoms = extensions["SampleDescriptionExtensionAtoms"] as? [String: Data] ?? [:]
        if codec == kCMVideoCodecType_HEVC {
            guard let config = atoms["hvcC"], config.count >= 23, config[0] == 1 else { try reject("V_HEVC_CONFIG", "Thiếu hoặc hỏng cấu hình hvcC của HEVC.") }
            let profile = Int(config[1] & 31), lumaBits = Int(config[17] & 7) + 8, chromaBits = Int(config[18] & 7) + 8
            diagnostic.notes += ["hevc.profile.\(profile)", "hevc.luma_bits.\(lumaBits)", "hevc.chroma_bits.\(chromaBits)"]
            guard lumaBits == 8, chromaBits == 8 else { try reject("V_HEVC_BIT_DEPTH", "HEVC có luma/chroma \(lumaBits)/\(chromaBits)-bit; chỉ hỗ trợ SDR 8-bit, không tự tone-map.") }
            guard [1, 2].contains(profile), config[16] & 3 == 1 else { try reject("V_HEVC_PROFILE", "Profile HEVC \(profile) hoặc chroma chưa hỗ trợ (yêu cầu stream 8-bit 4:2:0).") }
        } else {
            guard let config = atoms["avcC"], config.count > 3, [66, 77, 100].contains(Int(config[1])) else { try reject("V_H264_PROFILE", "Profile H.264 chưa xác minh hoặc thiếu avcC.") }
        }
        let pixelFormat = (extensions["FullRangeVideo"] as? Bool ?? false) ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        diagnostic.notes.append(pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? "range.full" : "range.video")
        let primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String
        let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
        let matrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
        guard let primaries, let transfer, let matrix else {
            let missing = [("primaries", primaries), ("transfer", transfer), ("matrix", matrix)].filter { $0.1 == nil }.map { $0.0 }.joined(separator: ", ")
            try reject("V_COLOR_MISSING", "Thiếu nhãn màu (\(missing)); không tự gán SDR/Rec.709.")
        }
        guard [kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String, kCMFormatDescriptionColorPrimaries_P3_D65 as String].contains(primaries),
              [kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String, kCMFormatDescriptionTransferFunction_sRGB as String].contains(transfer),
              matrix == kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String else { try reject("V_COLOR_UNSUPPORTED", "Hệ màu/HDR chưa được hỗ trợ; không tự tone-map.") }
        if let aperture = extensions[kCMFormatDescriptionExtension_CleanAperture] as? [String: Any] {
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            guard (aperture["Width"] as? NSNumber)?.int32Value == dimensions.width,
                  (aperture["Height"] as? NSNumber)?.int32Value == dimensions.height,
                  (aperture["HorizontalOffset"] as? NSNumber)?.doubleValue == 0,
                  (aperture["VerticalOffset"] as? NSNumber)?.doubleValue == 0 else { try reject("V_APERTURE", "Clean aperture khác kích thước khung hình; chưa hỗ trợ crop ngầm.") }
        }
        if let aspect = extensions[kCMFormatDescriptionExtension_PixelAspectRatio] as? [String: Any] {
            guard let h = aspect["HorizontalSpacing"] as? NSNumber, let v = aspect["VerticalSpacing"] as? NSNumber,
                  h == v else { try reject("V_PIXEL_ASPECT", "Tỉ lệ pixel không vuông chưa được hỗ trợ.") }
        }
        let size = v.naturalSize, t = v.preferredTransform
        let normal = abs(t.a * t.d - t.b * t.c)
        guard abs(normal - 1) < 0.001,
              [t.a, t.b, t.c, t.d].allSatisfy({ abs($0.rounded() - $0) < 0.001 }),
              Int(size.width) % 2 == 0, Int(size.height) % 2 == 0 else { try reject("V_GEOMETRY", "Kích thước hoặc phép biến đổi hiển thị chưa hỗ trợ.") }
        for track in [v, a].compactMap({ $0 }) {
            let media = track.segments.filter { !$0.isEmpty }
            guard media.count == 1, let segment = media.first,
                  abs(segment.timeMapping.source.duration.seconds - segment.timeMapping.target.duration.seconds) <= VideoValidation.quantum(segment.timeMapping.source.duration, segment.timeMapping.target.duration),
                  track.segments.filter({ $0.isEmpty }).allSatisfy({ CMTimeRangeGetEnd($0.timeMapping.target) <= segment.timeMapping.target.start }) else { try reject("V_EDIT_TIMELINE", "Track hình/tiếng có edit, thay đổi tốc độ hoặc khoảng trống chưa hỗ trợ.") }
        }
        if let a {
            guard let raw = a.formatDescriptions.first else { try reject("V_AUDIO_FORMAT", "Thiếu mô tả format âm thanh.") }
            let af = raw as! CMAudioFormatDescription
            guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(af)?.pointee,
                  [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2].contains(asbd.mFormatID), (1...2).contains(asbd.mChannelsPerFrame) else { try reject("V_AUDIO_CODEC", "Âm thanh chưa phải AAC mono/stereo có thể giữ nguyên.") }
        }
        let essenceEnd = [v, a].compactMap { $0 }.map { CMTimeRangeGetEnd($0.timeRange).seconds }.max() ?? 0
        guard auxiliary.allSatisfy({ CMTimeRangeGetEnd(tracks[$0.index].timeRange).seconds <= essenceEnd + 1.0 / max(Double(v.nominalFrameRate), 1) }) else { try reject("V_AUX_DURATION", "Track phụ kéo dài thời gian phát vượt hình/tiếng; không tự cắt bỏ.") }
        let f = VideoFacts(width: Int(size.width), height: Int(size.height), fps: Double(v.nominalFrameRate), duration: duration.seconds, bitrate: Double(v.estimatedDataRate), audioRate: Double(a?.estimatedDataRate ?? 0))
        _ = try Planner.video(f, preset: .balanced, hint: .auto)
        StructureLog.shared.record("V_ACCEPTED", diagnostic)
        return VideoInfo(asset: asset, video: v, audio: a, facts: f,
            colors: [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix],
            fileType: brand == "qt  " ? .mov : .mp4, metadata: assetMetadata, auxiliary: auxiliary, diagnostic: diagnostic, pixelFormat: pixelFormat)
    }
    static func metadata(_ items: [AVMetadataItem]) -> [String: MetadataValue] {
        var result = [String: MetadataValue]()
        for item in items {
            let base = "\(item.identifier?.rawValue ?? String(describing: item.key)).\(item.extendedLanguageTag ?? "und")"
            var key = base, occurrence = 1
            while result[key] != nil { key = "\(base).duplicate\(occurrence)"; occurrence += 1 }
            result[key] = item.value.map { MetadataValue.capture($0) } ?? .unreadable
            if key.lowercased().contains("quicktime.creationdate"), let string = item.value as? String,
               let range = string.range(of: "(Z|[+-][0-9]{2}:?[0-9]{2})$", options: .regularExpression) {
                result[key + ".offsettime"] = .text(String(string[range]))
            }
        }
        return result
    }
    private static func writeNative(source: URL, dir: URL, info: VideoInfo, plan: Plan, stop: StopFlag) throws -> URL {
        try stop.check()
        let sourceBytes = try JobStorage.size(source)
        try JobStorage.budget(at: dir, bytes: try Planner.diskRequired(stage: 0, output: max(sourceBytes, plan.estimatedBytes), destinationCopy: true))
        let partial = dir.appendingPathComponent("output.partial.\(info.fileType == .mov ? "mov" : "mp4")")
        let reader = try AVAssetReader(asset: info.asset), writer = try AVAssetWriter(outputURL: partial, fileType: info.fileType)
        writer.metadata = info.metadata
        let videoOutput = AVAssetReaderTrackOutput(track: info.video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: info.pixelFormat])
        videoOutput.alwaysCopiesSampleData = false
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: info.facts.width, AVVideoHeightKey: info.facts.height,
            AVVideoColorPropertiesKey: info.colors,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: plan.bitrate, AVVideoAllowFrameReorderingKey: true, AVVideoProfileLevelKey: (kVTProfileLevel_HEVC_Main_AutoLevel as String)]]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw MediaFailure.unsupported("HEVC encoder/settings unavailable") }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.mediaTimeScale = info.video.naturalTimeScale
        videoInput.transform = info.video.preferredTransform; videoInput.metadata = info.video.metadata
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else { throw MediaFailure.unsupported("Video reader/writer configuration") }
        reader.add(videoOutput); writer.add(videoInput)
        let group = DispatchGroup()
        var pumps = [Pump(input: videoInput, output: videoOutput, stop: stop, reader: reader, writer: writer, group: group, videoEnd: CMTimeRangeGetEnd(info.video.timeRange))]
        var audioInput: AVAssetWriterInput?
        if let audio = info.audio {
            let out = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
            let hint = audio.formatDescriptions.first as! CMAudioFormatDescription
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.metadata = audio.metadata
            guard reader.canAdd(out), writer.canAdd(input) else { throw MediaFailure.unsupported("AAC passthrough not supported in this container") }
            reader.add(out); writer.add(input); audioInput = input
            pumps.append(Pump(input: input, output: out, stop: stop, reader: reader, writer: writer, group: group))
        }
        let allTracks = info.asset.tracks
        for auxiliary in info.auxiliary where auxiliary.preserve {
            let track = allTracks[auxiliary.index]
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: track.formatDescriptions.first as! CMFormatDescription)
            input.mediaTimeScale = track.naturalTimeScale
            guard reader.canAdd(out), writer.canAdd(input) else { throw MediaFailure.invalid("Essential metadata passthrough unavailable") }
            reader.add(out); writer.add(input)
            for association in info.diagnostic.tracks[auxiliary.index].associations {
                let target = association == "metadataReferent.video" ? videoInput : audioInput
                if let target { input.addTrackAssociation(withTrackOf: target, type: AVAssetTrack.AssociationType.metadataReferent.rawValue) }
            }
            pumps.append(Pump(input: input, output: out, stop: stop, reader: reader, writer: writer, group: group))
        }
        func failure(_ check: String) -> CompatibilityIssue {
            var error = VideoValidation.issue(side: "encode", check: check, expected: "reader/writer complete per transformation", actual: "reader \(reader.status.rawValue), writer \(writer.status.rawValue)", error: writer.error ?? reader.error, plan: plan.transformation, writerStatus: writer.status.rawValue)
            var facts = error.facts
            facts.nativeErrors = [reader.error, writer.error].compactMap { $0 }.flatMap { NativeErrorCode.chain($0) }
            error = CompatibilityIssue(code: error.code, reason: error.reason, facts: facts)
            return error
        }
        guard writer.startWriting() else { throw failure("writer_start") }
        guard reader.startReading() else {
            let error = failure("encode_reader_start")
            writer.cancelWriting()
            throw error
        }
        // One common source origin; preserve track offsets and all original PTS.
        writer.startSession(atSourceTime: .zero)
        for (i, pump) in pumps.enumerated() { pump.start(index: i) }
        do {
            let deadline = Date().addingTimeInterval(max(120, info.facts.duration * 20))
            while group.wait(timeout: .now() + 0.1) == .timedOut {
                try stop.check()
                try JobStorage.budget(at: dir, bytes: 32 * 1024 * 1024)
                guard Date() < deadline, writer.status == .writing, reader.status != .failed else { throw failure("writer_progress") }
            }
            try stop.check()
            if let error = pumps.compactMap({ $0.failure }).first { throw error }
            guard reader.status == .completed else { throw failure("encode_reader_complete") }
            // Explicitly preserve the final presentation boundary. Inferring it from nominal FPS
            // changes the tail of VFR screen recordings, especially after a long held frame.
            let end = [info.video, info.audio].compactMap { $0 }.map { CMTimeRangeGetEnd($0.timeRange) }.max() ?? .zero
            writer.endSession(atSourceTime: end)
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            while finished.wait(timeout: .now() + 0.1) == .timedOut {
                try stop.check()
                guard Date() < deadline else { throw failure("writer_finalize_timeout") }
            }
            guard writer.status == .completed else { throw failure("writer_complete") }
        } catch {
            reader.cancelReading(); writer.cancelWriting()
            // Drain callbacks before job-owned cleanup.
            pumps.forEach { $0.cancelAndDrain() }
            group.wait()
            throw error
        }
        return partial
    }
    static func run(source: URL, dir: URL, info: VideoInfo, plan: Plan, stop: StopFlag) async throws -> MediaResult {
        let sourceBytes = try JobStorage.size(source)
        let partial: URL = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try writeNative(source: source, dir: dir, info: info, plan: plan, stop: stop)) }
                catch { continuation.resume(throwing: error) }
            }
        }
        let outputInfo: VideoInfo
        do { outputInfo = try await inspect(partial, stop: stop) }
        catch let issue as CompatibilityIssue {
            var facts = issue.facts; facts.notes.append("inspection.output")
            throw CompatibilityIssue(code: issue.code, reason: issue.reason, facts: facts)
        }
        guard NSDictionary(dictionary: outputInfo.colors).isEqual(NSDictionary(dictionary: info.colors)), outputInfo.pixelFormat == info.pixelFormat else {
            throw CompatibilityIssue(code: "V_OUTPUT_COLOR", reason: "Đầu ra đổi nhãn màu hoặc range; validator chặn xuất.", facts: outputInfo.diagnostic)
        }
        guard outputInfo.facts.width == info.facts.width, outputInfo.facts.height == info.facts.height,
              outputInfo.video.preferredTransform == info.video.preferredTransform,
              (outputInfo.audio != nil) == (info.audio != nil) else { throw MediaFailure.invalid("Output geometry/orientation/track mismatch") }
        try VideoValidation.compare(source: info, output: outputInfo, plan: plan, stop: stop)
        var fields = MetadataDiff.compare(metadata(info.metadata), metadata(outputInfo.metadata))
        if info.auxiliary.contains(where: { $0.hasLocation && !$0.preserve }) { fields.append(MetadataField(key: "timed.location", source: "Vị trí theo thời gian", target: "Track phụ không chép sang bản nén", state: .unsupported)) }
        fields += MetadataDiff.compare(metadata(info.video.metadata), metadata(outputInfo.video.metadata)).map { MetadataField(key: "video.\($0.key)", source: $0.source, target: $0.target, state: $0.state) }
        if let a = info.audio, let b = outputInfo.audio { fields += MetadataDiff.compare(metadata(a.metadata), metadata(b.metadata)).map { MetadataField(key: "audio.\($0.key)", source: $0.source, target: $0.target, state: $0.state) } }
        let ready = dir.appendingPathComponent("ready.\(partial.pathExtension)")
        try FileManager.default.moveItem(at: partial, to: ready)
        return MediaResult(source: source, output: ready, sourceBytes: sourceBytes, outputBytes: try JobStorage.size(ready), fields: fields,
            warning: "Container/track metadata readback is limited to AVFoundation-visible fields. Unknown atoms, internal gaps and A/V marker equivalence need further fixture/device validation. Decode is not a visual-quality guarantee.", isVideo: true, stats: TechnicalStats(width: info.facts.width, height: info.facts.height, duration: info.facts.duration, requestedBitrate: plan.bitrate), evidence: [
                MetadataField(key: "essential.orientation", source: "Hướng hiển thị gốc", target: "Đã đối chiếu transform/kích thước", state: .preserved),
                MetadataField(key: "essential.color", source: "Nhãn màu và range gốc", target: "Đã đọc lại và so khớp", state: .preserved),
                MetadataField(key: "essential.audiovisual", source: "Hình/tiếng và timeline gốc", target: "Đã full decode, đối chiếu sample và PTS", state: .preserved)
            ], technicalNotes: info.auxiliary.map { "Track \($0.role.rawValue): " + ($0.preserve ? "giữ metadata thiết yếu và kiểm tra readback." : "annotation không thiết yếu đã nhận diện, không chép.") })
    }
    static func decode(asset: AVAsset, track: AVAssetTrack, stop: StopFlag) throws -> DecodedTimeline {
        try DecodeCursor.summarize(asset: asset, track: track, side: "standalone", stop: stop)
    }

}

/// Bounded ISO-BMFF atom walk: no external data references, fragments or compressed movie headers.
enum ContainerGate {
    static func verify(_ url: URL) throws {
        let length = UInt64(try JobStorage.size(url))
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            try file.seek(toOffset: offset)
            let data = try file.read(upToCount: count) ?? Data()
            guard data.count == count else { throw MediaFailure.invalid("Truncated movie atom") }
            return data
        }
        func number(_ data: Data) -> UInt64 { data.reduce(0) { ($0 << 8) | UInt64($1) } }
        var references = 0, visited = 0
        func walk(_ start: UInt64, _ end: UInt64, _ depth: Int) throws {
            guard depth < 10 else { throw MediaFailure.unsupported("Excessively nested container") }
            var offset = start
            while offset < end {
                visited += 1
                guard visited < 100000, end - offset >= 8 else { throw MediaFailure.invalid("Malformed movie container") }
                let h = try read(offset, 8)
                var size = number(h.prefix(4)), header: UInt64 = 8
                let type = String(data: h.suffix(4), encoding: .ascii) ?? ""
                if size == 1 { guard end - offset >= 16 else { throw MediaFailure.invalid("Invalid extended atom") }; size = number(try read(offset + 8, 8)); header = 16 }
                if size == 0 { size = end - offset }
                guard size >= header, size <= end - offset else { throw MediaFailure.invalid("Invalid movie atom bounds") }
                let payload = offset + header, finish = offset + size
                if ["moof", "mvex", "cmov", "rmra"].contains(type) { throw MediaFailure.unsupported("Fragmented, reference or compressed-header movie") }
                if ["moov", "trak", "mdia", "minf", "dinf"].contains(type) { try walk(payload, finish, depth + 1) }
                if type == "dref" {
                    guard finish - payload >= 8 else { throw MediaFailure.invalid("Truncated data reference") }
                    let n = number(try read(payload + 4, 4))
                    guard n == 1, finish - payload >= 20 else { throw MediaFailure.unsupported("Multiple or missing data references") }
                    let entry = try read(payload + 8, 12)
                    let kind = String(data: entry[4..<8], encoding: .ascii)
                    guard ["url ", "alis"].contains(kind ?? ""), number(entry[9..<12]) & 1 == 1 else { throw MediaFailure.unsupported("External media reference") }
                    references += 1
                }
                offset = finish
            }
        }
        try walk(0, length, 0)
        guard references > 0 else { throw MediaFailure.unsupported("Self-contained data reference could not be verified") }
    }
}
