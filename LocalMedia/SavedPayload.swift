import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
@preconcurrency import AVFoundation

/// Only used when Photos changes container metadata. The optional marker is never a verification gate.
enum SavedPayload {
    static func matches(_ ready: URL, _ saved: URL, video: Bool) async throws -> Bool {
        if !video {
            let a = try ImageEngine.inspect(ready), b = try ImageEngine.inspect(saved)
            guard a.width == b.width, a.height == b.height,
                  (a.properties["Orientation"] as? Int ?? 1) == (b.properties["Orientation"] as? Int ?? 1) else { return false }
            return try pixels(ready) == pixels(saved)
        }
        let a = try await VideoEngine.inspect(ready), b = try await VideoEngine.inspect(saved)
        guard a.video.preferredTransform == b.video.preferredTransform, a.facts.width == b.facts.width, a.facts.height == b.facts.height,
              NSDictionary(dictionary:a.colors).isEqual(NSDictionary(dictionary:b.colors)), a.pixelFormat == b.pixelFormat,
              (a.audio != nil) == (b.audio != nil) else { return false }
        try VideoValidation.compare(source:a,output:b,plan:Planner.video(a.facts,preset:.balanced,hint:.auto),stop:StopFlag())
        for (x,y) in zip([a.video,a.audio].compactMap{$0},[b.video,b.audio].compactMap{$0}) {
            guard try packets(a.asset,x) == packets(b.asset,y) else { return false }
        }
        return true
    }
    private static func pixels(_ url: URL) throws -> Data {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL,nil), let image = CGImageSourceCreateImageAtIndex(source,0,nil),
                  let space = image.colorSpace,
                  let context = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pointer = context.data else { throw MediaFailure.invalid("Saved image decode unavailable") }
            context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            var hash = SHA256()
            hash.update(data: Data((space.name.map { $0 as String } ?? "unknown").utf8))
            for row in 0..<image.height { hash.update(data:Data(bytes:pointer.advanced(by:row * context.bytesPerRow),count:image.width * 4)) }
            return Data(hash.finalize())
        }
    }
    private static func packets(_ asset: AVAsset, _ track: AVAssetTrack) throws -> Data {
        let reader = try AVAssetReader(asset:asset), output = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
        reader.add(output); guard reader.startReading() else { throw MediaFailure.invalid("Saved media reader failed") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var hash = SHA256(), count = 0
        while true {
            let found = try autoreleasepool { () throws -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                if CMSampleBufferGetNumSamples(sample) == 0 { return true }
                guard let block = CMSampleBufferGetDataBuffer(sample) else { throw MediaFailure.invalid("Saved packet unavailable") }
                let length = CMBlockBufferGetDataLength(block)
                for offset in stride(from:0,to:length,by:65536) {
                    let size = min(65536,length-offset)
                    var bytes = Data(count:size)
                    let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block,atOffset:offset,dataLength:size,destination:$0.baseAddress!) }
                    guard status == noErr else { throw MediaFailure.invalid("Saved packet read failed") }; hash.update(data:bytes)
                }
                count += 1; return true
            }
            if !found { break }
        }
        guard reader.status == .completed, count > 0 else { throw MediaFailure.invalid("Saved media incomplete") }
        return Data(hash.finalize())
    }
}
