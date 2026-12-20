import Foundation
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let asset = AVURLAsset(url: input)
let duration = try await asset.load(.duration).seconds
guard (64...76).contains(duration) else { fatalError("Unexpected duration: \(duration)") }
let track = try await asset.loadTracks(withMediaType: .video).first!
let size = try await track.load(.naturalSize)
guard Int(size.width) == 1280 && Int(size.height) == 720 else { fatalError("Wrong dimensions") }
let frameRate = try await track.load(.nominalFrameRate)
guard abs(frameRate - 30) < 0.5 else { fatalError("Wrong delivery frame rate") }
let audio = try await asset.loadTracks(withMediaType: .audio)
guard audio.isEmpty else { fatalError("Unexpected audio") }
let reader = try AVAssetReader(asset: asset)
let decoded = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
])
decoded.alwaysCopiesSampleData = false
reader.add(decoded)
guard reader.startReading() else { fatalError("Cannot decode video") }
var frames = 0
while let buffer = decoded.copyNextSampleBuffer() {
    guard CMSampleBufferIsValid(buffer) else { fatalError("Invalid video frame") }
    frames += 1
}
guard reader.status == .completed, frames >= Int(duration * 29) else { fatalError("Decode did not finish") }

let generator = AVAssetImageGenerator(asset: asset)
generator.appliesPreferredTrackTransform = true
generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
let samples: [Double] = [3, 10, 16, 22, 29, 36, 43, 50, 57, 63]
var images: [CGImage] = []
for time in samples {
    let frame = try generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil)
    images.append(frame)
}
let firstPoster = NSBitmapImageRep(cgImage: images[0]).representation(using: .png, properties: [:])!
try firstPoster.write(to: output.appendingPathComponent("screencast-poster.png"))

// Visual QA: every scene at readable size in a single contact sheet.
let sheet = NSImage(size: NSSize(width: 1280, height: 1800))
sheet.lockFocus()
NSColor.black.setFill()
NSRect(x: 0, y: 0, width: 1280, height: 1800).fill()
for (index, cg) in images.enumerated() {
    let x = CGFloat(index % 2) * 640
    let y = CGFloat(4 - index / 2) * 360
    NSImage(cgImage: cg, size: NSSize(width: 640, height: 360))
        .draw(in: NSRect(x: x, y: y, width: 640, height: 360))
}
sheet.unlockFocus()
let png = NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!
try png.write(to: output.appendingPathComponent("contact.png"))

// A lightweight, auto-playing teaser for GitHub's README. The full H.264 movie
// stays linked from the teaser; each frame comes directly from the recorded video.
generator.maximumSize = CGSize(width: 960, height: 540)
let gifURL = output.appendingPathComponent("screencast-preview.gif")
guard let gif = CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, samples.count, nil) else {
    fatalError("Cannot create GIF")
}
CGImageDestinationSetProperties(gif, [
    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
] as CFDictionary)
for (index, time) in samples.enumerated() {
    let frame = try generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil)
    let delay = index == 0 ? 2.0 : 1.4
    CGImageDestinationAddImage(gif, frame, [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]
    ] as CFDictionary)
}
guard CGImageDestinationFinalize(gif) else { fatalError("GIF output failed") }
let metadata: [String: Any] = ["duration": duration, "width": Int(size.width), "height": Int(size.height), "frameRate": frameRate,
                               "decodedFrames": frames, "audioTracks": audio.count, "previewFrames": samples.count]
try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("video-qa.json"))
print("Decoded \(frames) frames, \(String(format: "%.2f", duration))s, \(Int(size.width))×\(Int(size.height))")
