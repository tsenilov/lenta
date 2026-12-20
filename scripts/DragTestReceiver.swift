// Disposable external Cocoa app for genuine cross-process drag verification.
import AppKit
import Darwin
import PDFKit

final class DropView: NSView {
    let directory: URL
    let expectsPDF: Bool
    init(directory: URL, expectsPDF: Bool) {
        self.expectsPDF = expectsPDF
        self.directory = directory; super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .png])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let report: [String: Any] = ["types": (sender.draggingPasteboard.types ?? []).map(\.rawValue),
                                    "fileURL": sender.draggingPasteboard.string(forType: .fileURL) ?? "missing"]
        try? JSONSerialization.data(withJSONObject: report).write(to: directory.appendingPathComponent("last-drop.json"), options: .atomic)
        guard let urls = sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty else { return false }
        var received:[Data] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { return false }
            if expectsPDF {
                guard PDFDocument(data: data)?.pageCount == 1 else { return false }
            } else if NSImage(data: data) == nil { return false }
            received.append(data)
        }
        for (index,data) in received.enumerated() { try? data.write(to:directory.appendingPathComponent("received-\(index)"),options:.atomic) }
        try? received[0].write(to:directory.appendingPathComponent("received"),options:.atomic)
        try? Data(String(received.count).utf8).write(to:directory.appendingPathComponent("received-count"),options:.atomic)
        try? Data("fileURL".utf8).write(to:directory.appendingPathComponent("received-type"),options:.atomic)
        return true
    }
}
final class Receiver: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    let directory: URL, mode: String
    var window: NSWindow!
    init(_ directory: URL, mode: String) { self.directory = directory; self.mode = mode }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 900)
        window = NSWindow(contentRect: NSRect(x: frame.minX + 380, y: mode.hasPrefix("reveal") ? frame.minY + 70 : frame.maxY - 220, width: 420, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        if !mode.contains("image") && !mode.hasSuffix("pdf") {
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 160)); text.delegate = self
            text.isRichText = true; text.importsGraphics = true
            text.isAutomaticTextCompletionEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            text.isAutomaticDataDetectionEnabled = false
            text.isAutomaticLinkDetectionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
            text.isContinuousSpellCheckingEnabled = false
            text.enabledTextCheckingTypes = 0
            window.contentView = text; window.makeFirstResponder(text)
        } else { window.contentView = DropView(directory: directory, expectsPDF: mode.hasSuffix("pdf")) }
        // Keep the receiver above ordinary desktop windows when focus returns
        // to the source. The floating shelf orders itself in front of this window.
        window.level = .floating
        window.title = "Lenta drag receiver"; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        if !mode.hasPrefix("reveal") {
            // Avoid overlays without interacting with them. The driver checks
            // ownership again after the source has taken focus, before input.
            for x in [frame.minX + 24, frame.maxX - window.frame.width - 24] {
                let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
                if NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == window.windowNumber { break }
                window.setFrameOrigin(NSPoint(x: x, y: window.frame.minY))
            }
        }
        let rect = window.convertToScreen(window.contentView!.bounds)
        let report: [String: Any] = ["x": rect.midX, "y": rect.midY, "pid": ProcessInfo.processInfo.processIdentifier,
                                     "window": window.windowNumber]
        try? JSONSerialization.data(withJSONObject: report).write(to: directory.appendingPathComponent("ready"), options: .atomic)
    }
    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, !text.string.isEmpty else { return }
        try? Data(text.string.utf8).write(to: directory.appendingPathComponent("received"), options: .atomic)
        if mode.hasSuffix("rich"), let storage = text.textStorage,
           let data = storage.rtfd(from: NSRange(location: 0, length: storage.length), documentAttributes: [:]) {
            try? data.write(to: directory.appendingPathComponent("received-rich"), options: .atomic)
        }
    }
}
// A stopped or timed-out test must not leave its helper window running.
let parent = getppid()
let parentMonitor = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
parentMonitor.setEventHandler { Darwin._exit(0) }
parentMonitor.resume()
if getppid() != parent || parent == 1 { Darwin._exit(0) }

let app = NSApplication.shared
let delegate = Receiver(URL(fileURLWithPath: CommandLine.arguments[1]), mode: CommandLine.arguments[2])
app.setActivationPolicy(.regular); app.delegate = delegate; app.run()
