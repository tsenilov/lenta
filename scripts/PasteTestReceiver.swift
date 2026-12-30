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
    // Keep input source identifiers and typed characters out of CI artifacts.
    private var layout: String {
        guard let source = NSTextInputContext.current?.selectedKeyboardInputSource else { return "unknown" }
        if source == "com.apple.keylayout.ABC" { return "ABC" }
        if source.hasPrefix("com.apple.keylayout.Russian") { return "RU" }
        return "other"
    }
    private var state: [String: Any] {
        ["active": NSApp.isActive, "keyWindow": window.isKeyWindow,
         "textFocused": editor != nil && window.firstResponder === editor, "layout": layout]
    }
    private func record(_ state: [String: Any], in name: String) {
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }
    @objc private func pasteFromFixture(_ sender: Any?) {
        var action = state
        guard NSApp.isActive, window.isKeyWindow, let editor, window.firstResponder === editor,
              editor.readSelection(from: clipboard), editor.string == "Lenta external paste smoke" else {
            action["fixtureAccepted"] = false
            record(action, in: "receiver-action.json")
            return
        }
        action["fixtureAccepted"] = true
        record(action, in: "receiver-action.json")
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
                var state = self.state
                state["menuEnabled"] = paste.isEnabled
                state["keyCode"] = Int(event.keyCode)
                state["command"] = event.modifierFlags.contains(.command)
                state["extraModifiers"] = !event.modifierFlags.intersection([.shift, .control, .option]).isEmpty
                // Command may translate the physical key differently from the bare layout.
                let bare = event.charactersIgnoringModifiers?.lowercased()
                state["matchesPasteKey"] = bare == "v"
                state["matchesRussianKey"] = bare == "м"
                state["matchesCommandV"] = event.characters?.lowercased() == "v"
                state["syntheticClipboardReady"] = self.clipboard.string(forType: .string) == "Lenta external paste smoke"
                self.record(state, in: event.type == .keyDown ? "sender-down.json" : "sender-up.json")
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
                self.record(self.state, in: "receiver-state.json")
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
