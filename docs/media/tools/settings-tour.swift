import AppKit
import AVFoundation

// Compose only synthetic fixture captures, never a desktop recording.
let language = CommandLine.arguments[1]
precondition(["ru", "en"].contains(language))
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let ru = language == "ru"
let shelf = "dist/qa/media-\(language)-panel-"
let media = "dist/qa/media-\(language)-"
let settings = "dist/qa/sidebar/\(language)-"
let slides: [(String, String, String)] = [
    (shelf + "light", "Всё скопированное под рукой", "Your clipboard at a glance"),
    ("dist/qa/search-\(language)-match", "Найдите ссылку по слову", "Find a link by keyword"),
    (media + "smart-editor", "Проверьте совпадения до сохранения", "Preview matches before saving"),
    (media + "smart-search", "Уточните поиск в умной коллекции", "Search within a smart collection"),
    (media + "themes", "Сравните темы до выбора", "Preview the themes"),
    (settings + "all-2-760", "Выберите исключения", "Choose which apps to exclude"),
    (settings + "all-3-760", "Настройте прокрутку", "Adjust wheel scrolling"),
    (settings + "all-4-760", "Назначьте сочетания клавиш", "Choose keyboard shortcuts"),
    (settings + "dark-5-760", "Управляйте хранением и копиями", "Manage storage and backups"),
    (shelf + "dark", "Откройте ленту по ⌃⌘V", "Press ⌃⌘V to open Lenta")
]
let width = 1280, height = 720
let writer = try AVAssetWriter(outputURL: output.appendingPathComponent("lenta-screencast.mp4"), fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2400000, AVVideoMaxKeyFrameIntervalKey: 60]
])
let bufferWriter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
])
writer.add(input)
precondition(writer.startWriting())
writer.startSession(atSourceTime: .zero)
let starts = [0, 7, 13, 19, 26, 33, 40, 47, 54, 60, 67]
for (index, slide) in slides.enumerated() {
    var pixel: CVPixelBuffer?
    precondition(CVPixelBufferPoolCreatePixelBuffer(nil, bufferWriter.pixelBufferPool!, &pixel) == kCVReturnSuccess)
    let buffer = pixel!
    CVPixelBufferLockBaseAddress(buffer, [])
    let cg = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                       bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    NSColor(calibratedRed: 0.105, green: 0.123, blue: 0.158, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    func label(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
        (value as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color])
    }
    label("Lenta", 40, 665, 25, .systemOrange)
    label(ru ? slide.1 : slide.2, 132, 662, 31, .white)
    label(String(format: "%02d / 10", index+1), 1158, 667, 18, .lightGray)
    let image = NSImage(contentsOfFile: slide.0 + ".png")!
    let scale = min(1200 / image.size.width, 584 / image.size.height, [2, 4].contains(index) ? 1.55 : 1)
    let w = image.size.width * scale, h = image.size.height * scale
    let frame = NSRect(x: 640-w/2, y: 338-h/2, width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    let path = NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14)
    if index == 4 || index == 2 { NSColor.white.setFill(); path.fill() }
    path.addClip()
    image.draw(in: frame)
    NSGraphicsContext.restoreGraphicsState()
    for i in slides.indices {
        (i == index ? NSColor.systemOrange : NSColor.darkGray).setFill()
        NSBezierPath(roundedRect: NSRect(x: 40 + i * 121, y: 20, width: 111, height: 4), xRadius: 2, yRadius: 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    if index == 0 {
        let data = NSBitmapImageRep(cgImage: cg.makeImage()!).representation(using: .png, properties: [:])!
        try data.write(to: output.appendingPathComponent("screencast-poster.png"))
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    for frameNumber in (30 * starts[index])..<(30 * starts[index + 1]) {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { fatalError("Video encoding failed") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        precondition(bufferWriter.append(buffer, withPresentationTime: CMTime(value: Int64(frameNumber), timescale: 30)))
    }
}
input.markAsFinished()
await writer.finishWriting()
precondition(writer.status == .completed)
