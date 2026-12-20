import Foundation
import AVFoundation
import CoreVideo
import Darwin

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let asset = AVURLAsset(url: source)
let duration = try await asset.load(.duration).seconds
let track = try await asset.loadTracks(withMediaType: .video).first!
let size = try await track.load(.naturalSize)
let attributes = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
let reader = try AVAssetReader(asset: asset)
let decoded = AVAssetReaderTrackOutput(track: track, outputSettings: attributes)
reader.add(decoded)
guard reader.startReading(), let first = decoded.copyNextSampleBuffer() else {
    fatalError("Could not decode source")
}
let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
writer.shouldOptimizeForNetworkUse = true
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 2_000_000,
        AVVideoExpectedSourceFrameRateKey: 30,
        AVVideoMaxKeyFrameIntervalKey: 60
    ]
])
input.expectsMediaDataInRealTime = false
writer.add(input)
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
guard writer.startWriting() else { fatalError("Could not start encoder") }
writer.startSession(atSourceTime: .zero)

// ScreenCaptureKit records changes to a window, not 30 duplicate frames every
// second. Preserve the complete original timeline, including a still final
// scene, by holding the last recorded image until the next presentation time.
var current = first
var next = decoded.copyNextSampleBuffer()
let start = CMSampleBufferGetPresentationTimeStamp(first)
let count = Int((duration * 30).rounded())
for i in 0..<count {
    let time = CMTime(value: Int64(i), timescale: 30)
    while let sample = next,
          CMTimeCompare(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), start), time) <= 0 {
        current = sample
        next = decoded.copyNextSampleBuffer()
    }
    guard let pixel = CMSampleBufferGetImageBuffer(current) else { fatalError("Missing decoded frame") }
    while !input.isReadyForMoreMediaData {
        guard writer.status == .writing else { fatalError("Encoder failed: \(String(describing: writer.error))") }
        usleep(1000)
    }
    guard adaptor.append(pixel, withPresentationTime: time) else {
        fatalError("Could not write frame \(i): \(String(describing: writer.error))")
    }
}
input.markAsFinished()
writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: 30))
await withCheckedContinuation { continuation in
    writer.finishWriting { continuation.resume() }
}
guard writer.status == .completed else { fatalError("Export did not complete") }
let resultingAsset = AVURLAsset(url: destination)
let newTrack = try await resultingAsset.loadTracks(withMediaType: .video).first!
let frameRate = try await newTrack.load(.nominalFrameRate)
let newDuration = try await resultingAsset.load(.duration).seconds
guard abs(frameRate - 30) < 0.5, abs(newDuration - duration) < 0.1 else {
    fatalError("Unexpected export rate/duration: \(frameRate), \(newDuration)")
}
print("Exported \(newDuration)s at \(frameRate)fps, network-optimized H.264")
