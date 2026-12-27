// CI-only receiver. It creates a new disposable document, never opens user files.
import AppKit

private final class FixtureEditor: NSTextView {
    override func paste(_ sender: Any?) {}
    override func pasteAsPlainText(_ sender: Any?) {}
    override func pasteAsRichText(_ sender: Any?) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

final class PasteReceiver: NSObject, NSApplicationDelegate {
    let directory: URL
    let clipboard: NSPasteboard
    var window: NSWindow!
    weak var editor: NSTextView?
    var keyMonitor: Any?
    init(directory: URL, board: NSPasteboard.Name) {
        self.directory = directory
        clipboard = NSPasteboard(name: board)
    }
    @objc private func pasteFromFixture(_ sender: Any?) {
        guard NSApp.isActive, window.isKeyWindow, let editor, window.firstResponder === editor,
              editor.readSelection(from: clipboard), editor.string == "Lenta external paste smoke" else { return }
        try? Data("received".utf8).write(to: directory.appendingPathComponent("receiver-ack"), options: .atomic)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { NSApp.terminate(nil) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu(), edit = NSMenu(title: "Edit"), item = NSMenuItem()
        let applicationItem = NSMenuItem()
        applicationItem.submenu = NSMenu(title: "Receiver")
        main.addItem(applicationItem)
        item.title = "Edit"
        let paste = NSMenuItem(title: "Paste", action: #selector(pasteFromFixture(_:)), keyEquivalent: "v")
        edit.addItem(paste)
        item.submenu = edit; main.addItem(item); NSApp.mainMenu = main
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 180), styleMask: [.titled], backing: .buffered, defer: false)
        let text = FixtureEditor(frame: window.contentRect(forFrameRect: window.frame))
        editor = text
        paste.target = self
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            if let self, let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == 0x4C454E544150 {
                let state: [String: Any] = ["keyWindow": self.window.isKeyWindow, "textFocused": self.window.firstResponder === text,
                    "menuEnabled": paste.isEnabled, "keyCode": Int(event.keyCode), "command": event.modifierFlags.contains(.command),
                    "matchesPasteKey": event.charactersIgnoringModifiers?.lowercased() == "v", "active": NSApp.isActive,
                    "syntheticClipboardReady": self.clipboard.string(forType: .string) == "Lenta external paste smoke"]
                if let data = try? JSONSerialization.data(withJSONObject: state) {
                    try? data.write(to: self.directory.appendingPathComponent(event.type == .keyDown ? "sender-down.json" : "sender-up.json"), options: .atomic)
                }
            }
            return event
        }
        window.contentView = text; window.title = "Lenta isolated paste receiver"
        window.makeKeyAndOrderFront(nil); window.makeFirstResponder(text); NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(25)) { NSApp.terminate(nil) }
        // Activation is asynchronous. Do not tell the sender to paste until a
        // real key window and text responder are ready to receive its shortcut.
        let started = ProcessInfo.processInfo.systemUptime
        var retries = [0.5, 1.5, 3.5, 6.5][...]
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self, weak text] timer in
            MainActor.assumeIsolated {
                guard let self, let text else { timer.invalidate(); return }
                let state = ["active": NSApp.isActive, "keyWindow": self.window.isKeyWindow,
                             "textFocused": self.window.firstResponder === text]
                if let data = try? JSONSerialization.data(withJSONObject: state) {
                    try? data.write(to: self.directory.appendingPathComponent("receiver-state.json"), options: .atomic)
                }
                guard NSApp.isActive, self.window.isKeyWindow, self.window.firstResponder === text else {
                    // A launch under load can leave the editor focused in an inactive
                    // window. Retry only activation, never the sender or the paste.
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    guard let next = retries.first, elapsed >= next, elapsed < 8,
                          FileManager.default.fileExists(atPath: self.directory.path) else { return }
                    retries = retries.drop(while: { $0 <= elapsed })
                    if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
                    if !self.window.isKeyWindow { self.window.makeKeyAndOrderFront(nil) }
                    if self.window.firstResponder !== text { self.window.makeFirstResponder(text) }
                    return
                }
                let ready = self.directory.appendingPathComponent("receiver-ready")
                do {
                    try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: ready, options: .atomic)
                    timer.invalidate()
                } catch {
                    timer.invalidate()
                    NSApp.terminate(nil)
                }
            }
        }
    }
}
let app = NSApplication.shared
let arguments = Array(CommandLine.arguments.dropFirst())
let prefix = "org.lenta.qa.paste."
guard arguments.count == 2, arguments[1].hasPrefix(prefix),
      UUID(uuidString: String(arguments[1].dropFirst(prefix.count))) != nil else { exit(2) }
let receiver = PasteReceiver(directory: URL(fileURLWithPath: arguments[0]), board: .init(arguments[1]))
app.setActivationPolicy(.regular); app.delegate = receiver; app.run()
