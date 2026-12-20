import AppKit
import QuartzCore

// Dedicated synthetic receiver. It does not activate the user's applications,
// move the cursor, read clipboard/history, or log other windows.
let args = CommandLine.arguments
guard args.count == 2 else { exit(2) }
let output = URL(fileURLWithPath: args[1])
let marker: Int64 = 0x4C454E544153
final class ReceiverScroll: NSScrollView {
    var report: [String: Any] = [:]
    var seed: String?
    var received: [Double] = []
    var distances: [Double] = []
    var baseline = ProcessInfo.processInfo.systemUptime
    override func scrollWheel(with event: NSEvent) {
        guard let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == marker else { return }
        if seed == nil {
            guard let data = cg.data else { return }
            seed = (data as Data).base64EncodedString()
            baseline = ProcessInfo.processInfo.systemUptime
        } else {
            received.append((ProcessInfo.processInfo.systemUptime - baseline) * 1000)
            distances.append(event.scrollingDeltaY)
            super.scrollWheel(with: event)
        }
        writeReport()
    }
    func writeReport() {
        var value = report
        value["seed"] = seed as Any? ?? NSNull()
        value["received_ms"] = received; value["distances"] = distances
        value["offset"] = contentView.bounds.origin.y
        if let data = try? JSONSerialization.data(withJSONObject: value) { try? data.write(to: output, options: .atomic) }
    }
}
// A controlled receiver dispatches only our marked PID-addressed events to its
// own view. Fresh synthetic CGEvents do not carry AppKit's private window route.
// This tests interprocess delivery and real NSScrollView movement, not discovery
// of an arbitrary application's receiving view.
final class FixtureDocument: NSView { override var isFlipped: Bool { true } }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
guard let screen = NSScreen.main ?? NSScreen.screens.first else { exit(3) }
let rect = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.maxY - 340, width: 420, height: 260)
let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Lenta synthetic wheel receiver"
window.level = .floating
let scroll = ReceiverScroll(frame: NSRect(origin: .zero, size: rect.size))
let document = FixtureDocument(frame: NSRect(x: 0, y: 0, width: 400, height: 8000))
scroll.documentView = document
scroll.hasVerticalScroller = true
window.contentView = scroll
// NSScrollView can apply a precise delta on the next display update, after
// scrollWheel returns. Publish the actual movement even if no more events arrive.
scroll.contentView.postsBoundsChangedNotifications = true
let boundsObserver = NotificationCenter.default.addObserver(
    forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
) { _ in
    guard scroll.seed != nil, !scroll.received.isEmpty else { return }
    scroll.writeReport()
}
let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
    guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker else { return event }
    scroll.scrollWheel(with: event); return nil
}
window.orderFrontRegardless()
let center = window.convertToScreen(NSRect(x: 100, y: 100, width: 1, height: 1)).origin
scroll.report = ["pid": ProcessInfo.processInfo.processIdentifier, "window": window.windowNumber,
                 "x": center.x, "y": screen.frame.maxY - center.y]
scroll.writeReport()
app.run()
