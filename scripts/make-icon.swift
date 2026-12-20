import AppKit

guard CommandLine.arguments.count == 3, let ribbon = NSImage(contentsOfFile: CommandLine.arguments[2]) else { exit(2) }
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temporary.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: CGFloat(pixels), height: CGFloat(pixels)))
        image.lockFocus()
        let p = CGFloat(pixels)
        let frame = NSRect(x: p * 0.06, y: p * 0.06, width: p * 0.88, height: p * 0.88)
        let tile = NSBezierPath(roundedRect: frame, xRadius: p * 0.21, yRadius: p * 0.21)
        NSColor(calibratedRed: 1, green: 0.975, blue: 0.93, alpha: 1).setFill(); tile.fill()
        ribbon.draw(in: NSRect(x: p * 0.10, y: p * 0.10, width: p * 0.80, height: p * 0.80), from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { exit(3) }
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run(); task.waitUntilExit()
guard task.terminationStatus == 0 else { exit(task.terminationStatus) }
