@preconcurrency import AVFoundation
import Foundation
import CoreVideo
import AudioToolbox

/// P1 never changes geometry or cadence. Keep this contract next to the actual writer settings.
struct VideoTransformation: Codable, Sendable {
    var video = "HEVC without output frame reordering; preserve every presentation frame and VFR PTS"
    var audio = "AAC compressed passthrough; validate playback and sync"
    var origin = "source timestamps; common zero session; explicit source essence end"
    var changesFPS = false
}
struct DecodedTimeline: Codable, Sendable {
    var first: Double?, end: Double?, firstDTS: Double?, lastDTS: Double?, lastPTS: Double?
    var count = 0, pcmFrames: Int64 = 0
    var countUnit = ""
    var trimmedStartFrames: Int64 = 0, trimmedEndFrames: Int64 = 0
    var lastSampleDuration: Double?, lastOutputDuration: Double?
    var sampleRate: Double?, channels: UInt32?
    var timescale: Int32 = 0, trackStart = 0.0, trackEnd = 0.0, trackDuration = 0.0
    var maximumGap = 0.0, maximumFrameDuration = 0.0
    var readerStatus = 0
}
struct ValidationDiagnostic: Codable, Sendable {
    var side: String, check: String, expected: String, actual: String
    var source: DecodedTimeline?, output: DecodedTimeline?
    var plan: VideoTransformation
    var writerStatus: Int?
}
enum VideoClock {
    /// A common movie clock represents video, audio trims and edit endpoints without
    /// the default 600-tick movie clock truncating a VFR tail or an AAC sample boundary.
    static func common(_ scales: [Int32]) throws -> Int32 {
        var result: Int64 = 1
        for scale in scales where scale > 0 {
            var a = result, b = Int64(scale)
            while b != 0 { let r = a % b; a = b; b = r }
            let (next, overflow) = (result / a).multipliedReportingOverflow(by: Int64(scale))
            guard !overflow, next <= Int64(Int32.max) else { throw VideoValidation.issue(side: "encode", check: "movie_clock", expected: "representable common native clock", actual: "incompatible timescale combination") }
            result = next
        }
        return Int32(result)
    }
}
enum VideoValidation {
    static func issue(side: String, check: String, expected: String, actual: String,
                      source: DecodedTimeline? = nil, output: DecodedTimeline? = nil,
                      error: Error? = nil, plan: VideoTransformation = VideoTransformation(), writerStatus: Int? = nil) -> CompatibilityIssue {
        var facts = StructureDiagnostic()
        facts.validation = ValidationDiagnostic(side: side, check: check, expected: expected, actual: actual, source: source, output: output, plan: plan, writerStatus: writerStatus)
        return ImportDiagnostics.issue("V_VALIDATION_" + check.uppercased(), stage: "validation." + side,
            reason: "Kiểm tra \(check): kỳ vọng \(expected); thực tế \(actual).", error: error, facts: facts)
    }
    /// Two nearest-time quantizations, not a frame-sized arbitrary grace period.
    static func quantum(_ a: CMTime, _ b: CMTime) -> Double {
        0.5 / Double(max(a.timescale, 1)) + 0.5 / Double(max(b.timescale, 1)) + 1e-9
    }
    static func compare(source: VideoInfo, output: VideoInfo, plan: Plan, stop: StopFlag, expectedFrames: Int? = nil) throws {
        // The source was fully decoded by the encoder. Decode the entire output once.
        let video = try DecodeCursor.summarize(asset: output.asset, track: output.video, side: "output.video", stop: stop)
        if let expectedFrames, video.count != expectedFrames {
            throw issue(side: "output.video", check: "frame_count", expected: "\(expectedFrames) submitted frames", actual: "\(video.count) decoded frames", output: video, plan: plan.transformation)
        }
        try boundary(source.video.timeRange, output.video.timeRange, side: "output.video", output: video, plan: plan)
        if let a = source.audio, let b = output.audio {
            let audio = try DecodeCursor.summarize(asset: output.asset, track: b, side: "output.audio", stop: stop)
            let original = a.formatDescriptions.first as! CMAudioFormatDescription
            guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(original)?.pointee,
                  asbd.mSampleRate == audio.sampleRate, asbd.mChannelsPerFrame == audio.channels else {
                throw issue(side: "output.audio", check: "audio_format", expected: "original sample rate and channels", actual: "unexpected audio conversion", output: audio)
            }
            try boundary(a.timeRange, b.timeRange, side: "output.audio", output: audio, plan: plan)
        }
        let originalMetadata = source.auxiliary.filter(\.preserve), writtenMetadata = output.auxiliary.filter(\.preserve)
        guard originalMetadata.count == writtenMetadata.count else { throw issue(side: "output.metadata", check: "essential_tracks", expected: "\(originalMetadata.count)", actual: "\(writtenMetadata.count)", plan: plan.transformation) }
        for (x, y) in zip(originalMetadata, writtenMetadata) {
            try metadata(source: source.asset, a: source.asset.tracks[x.index], output: output.asset, b: output.asset.tracks[y.index], stop: stop)
        }
        var facts = output.diagnostic
        facts.stage = "validation.completed"
        facts.validation = ValidationDiagnostic(side: "comparison.video", check: "full_decode_complete", expected: "readable complete output per plan", actual: "matched", output: video, plan: plan.transformation)
        StructureLog.shared.record("V_VALIDATED", facts)
    }
    private static func boundary(_ a: CMTimeRange, _ b: CMTimeRange, side: String, output: DecodedTimeline, plan: Plan) throws {
        let ae = CMTimeRangeGetEnd(a), be = CMTimeRangeGetEnd(b)
        guard abs(a.start.seconds - b.start.seconds) <= quantum(a.start, b.start),
              abs(ae.seconds - be.seconds) <= quantum(ae, be) else {
            throw issue(side: side, check: "track_boundary", expected: "\(a.start.seconds)...\(ae.seconds)", actual: "\(b.start.seconds)...\(be.seconds)", output: output, plan: plan.transformation)
        }
    }
    private static func metadata(source: AVAsset, a: AVAssetTrack, output: AVAsset, b: AVAssetTrack, stop: StopFlag) throws {
        let ar: AVAssetReader, br: AVAssetReader
        do { ar = try AVAssetReader(asset: source); br = try AVAssetReader(asset: output) }
        catch { throw issue(side: "comparison.metadata", check: "metadata_create", expected: "readback readers", actual: "native initialization failed", error: error) }
        let ao = AVAssetReaderTrackOutput(track: a, outputSettings: nil), bo = AVAssetReaderTrackOutput(track: b, outputSettings: nil)
        ar.add(ao); br.add(bo)
        let aa = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: ao), ba = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: bo)
        guard ar.startReading(), br.startReading() else { throw issue(side: "comparison.metadata", check: "metadata_start", expected: "readable essential metadata", actual: "reader start failed", error: ar.error ?? br.error) }
        defer { ar.cancelReading(); br.cancelReading() }
        var count = 0
        while true {
            try stop.check()
            let equal: Bool? = autoreleasepool {
                let x = aa.nextTimedMetadataGroup(), y = ba.nextTimedMetadataGroup()
                if x == nil && y == nil { return nil }
                guard let x, let y else { return false }
                return VideoEngine.metadata(x.items) == VideoEngine.metadata(y.items)
                    && abs(x.timeRange.start.seconds - y.timeRange.start.seconds) <= quantum(x.timeRange.start, y.timeRange.start)
                    && abs(x.timeRange.duration.seconds - y.timeRange.duration.seconds) <= quantum(x.timeRange.duration, y.timeRange.duration)
            }
            guard let equal else { break }
            count += 1
            guard equal else { throw issue(side: "comparison.metadata", check: "metadata_readback", expected: "essential group and timing unchanged", actual: "group \(count) mismatch (values redacted)") }
        }
        guard count > 0, ar.status == .completed, br.status == .completed else { throw issue(side: "comparison.metadata", check: "metadata_complete", expected: "completed nonempty read", actual: "source status \(ar.status.rawValue), output status \(br.status.rawValue)", error: ar.error ?? br.error) }
    }
}

/// Bounded streaming full pixel/PCM decode. No frame array, no buffer-boundary digest.
final class DecodeCursor {
    struct Point { let pts: CMTime }
    let reader: AVAssetReader, output: AVAssetReaderTrackOutput, track: AVAssetTrack
    let side: String, stop: StopFlag
    var summary = DecodedTimeline()
    private var previous: CMTime?
    init(asset: AVAsset, track: AVAssetTrack, side: String, stop: StopFlag) throws {
        self.track = track; self.side = side; self.stop = stop
        do { reader = try AVAssetReader(asset: asset) }
        catch { throw VideoValidation.issue(side: side, check: "reader_create", expected: "full-decode reader", actual: "native initialization failed", error: error) }
        let settings: [String: Any] = track.mediaType == .video ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] : [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        summary.countUnit = track.mediaType == .video ? "decoded_video_frames" : "decoded_PCM_buffers; pcmFrames counts per-channel audio frames"
        summary.trackDuration = track.timeRange.duration.seconds; summary.timescale = track.naturalTimeScale; summary.trackStart = track.timeRange.start.seconds; summary.trackEnd = CMTimeRangeGetEnd(track.timeRange).seconds
        guard reader.canAdd(output) else { throw VideoValidation.issue(side: side, check: "reader_config", expected: "full decode supported", actual: "cannot add output") }
        reader.add(output)
        guard reader.startReading() else { throw VideoValidation.issue(side: side, check: "reader_start", expected: "reading", actual: "\(reader.status.rawValue)", error: reader.error) }
    }
    deinit { if reader.status == .reading { reader.cancelReading() } }
    func next() throws -> Point? {
        try stop.check()
        return try autoreleasepool {
            guard let sample = output.copyNextSampleBuffer() else {
                summary.readerStatus = reader.status.rawValue
                guard reader.status == .completed, summary.count > 0, track.mediaType == .video || summary.pcmFrames > 0 else { throw VideoValidation.issue(side: side, check: "reader_complete", expected: "completed, positive decoded count", actual: "status \(reader.status.rawValue), count \(summary.count)", source: side.hasPrefix("source") ? summary : nil, output: side.hasPrefix("output") ? summary : nil, error: reader.error) }
                if track.mediaType == .video {
                    guard let previous, summary.trackEnd > previous.seconds else { throw VideoValidation.issue(side: side, check: "video_tail", expected: "positive final presentation duration", actual: "track ends at/before last PTS") }
                    summary.maximumFrameDuration = max(summary.maximumFrameDuration, summary.trackEnd - previous.seconds)
                    summary.end = summary.trackEnd
                }
                return nil
            }
            let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample), dts = CMSampleBufferGetDecodeTimeStamp(sample)
            guard CMSampleBufferDataIsReady(sample), pts.isNumeric, pts.seconds.isFinite,
                  track.mediaType != .video || CMSampleBufferGetImageBuffer(sample) != nil else { throw VideoValidation.issue(side: side, check: "decoded_sample", expected: "ready pixel/PCM with finite PTS", actual: "invalid decoded buffer") }
            let rawDuration = CMSampleBufferGetDuration(sample).seconds, outputDuration = CMSampleBufferGetOutputDuration(sample).seconds
            summary.lastSampleDuration = rawDuration.isFinite ? rawDuration : nil
            summary.lastOutputDuration = outputDuration.isFinite ? outputDuration : nil
            if let previous, track.mediaType == .video {
                guard pts > previous else { throw VideoValidation.issue(side: side, check: "presentation_order", expected: "increasing decoded presentation timestamps", actual: "frame \(summary.count)") }
                summary.maximumFrameDuration = max(summary.maximumFrameDuration, pts.seconds - previous.seconds)
            }
            if track.mediaType == .audio {
                guard let format = CMSampleBufferGetFormatDescription(sample), let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                      asbd.mSampleRate > 0 else { throw VideoValidation.issue(side: side, check: "pcm_format", expected: "known sample rate", actual: "missing PCM format") }
                let rawFrames = CMSampleBufferGetNumSamples(sample)
                func trimmed(_ key: CFString) -> Int {
                    guard let dictionary = CMGetAttachment(sample, key: key, attachmentModeOut: nil) as? [String: Any] else { return 0 }
                    let seconds = CMTimeMakeFromDictionary(dictionary as CFDictionary).seconds
                    guard seconds.isFinite, seconds > 0 else { return 0 }
                    guard seconds <= (Double(rawFrames) + 1) / asbd.mSampleRate else { return rawFrames + 1 }
                    return Int((seconds * asbd.mSampleRate).rounded())
                }
                let startTrim = trimmed(kCMSampleBufferAttachmentKey_TrimDurationAtStart), endTrim = trimmed(kCMSampleBufferAttachmentKey_TrimDurationAtEnd)
                let frames = rawFrames - startTrim - endTrim
                guard rawFrames > 0, frames >= 0 else { throw VideoValidation.issue(side: side, check: "pcm_trim", expected: "valid priming/padding window", actual: "raw \(rawFrames), trims \(startTrim)/\(endTrim)") }
                summary.trimmedStartFrames += Int64(startTrim); summary.trimmedEndFrames += Int64(endTrim)
                summary.sampleRate = asbd.mSampleRate; summary.channels = asbd.mChannelsPerFrame
                let end = pts.seconds + Double(frames) / asbd.mSampleRate
                if let priorEnd = summary.end, frames > 0 {
                    let gap = pts.seconds - priorEnd
                    summary.maximumGap = max(summary.maximumGap, abs(gap))
                    guard abs(gap) <= 1 / asbd.mSampleRate + VideoValidation.quantum(pts, previous ?? pts) else {
                        throw VideoValidation.issue(side: side, check: "pcm_continuity", expected: "contiguous PCM (one frame + time quantization)", actual: "gap/overlap \(gap)s", source: side.hasPrefix("source") ? summary : nil, output: side.hasPrefix("output") ? summary : nil)
                    }
                }
                summary.pcmFrames += Int64(frames)
                if frames > 0 { summary.end = end; summary.first = summary.first ?? pts.seconds }
            }
            previous = pts
            if track.mediaType == .video { summary.first = summary.first ?? pts.seconds }
            summary.lastPTS = pts.seconds
            if dts.isNumeric { summary.firstDTS = summary.firstDTS ?? dts.seconds; summary.lastDTS = dts.seconds }
            summary.count += 1; summary.readerStatus = reader.status.rawValue
            return Point(pts: pts)
        }
    }
    static func summarize(asset: AVAsset, track: AVAssetTrack, side: String, stop: StopFlag) throws -> DecodedTimeline {
        let cursor = try DecodeCursor(asset: asset, track: track, side: side, stop: stop)
        while try cursor.next() != nil {}
        return cursor.summary
    }
}
