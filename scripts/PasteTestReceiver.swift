// CI-only receiver. It creates a new disposable document, never opens user files.
import AppKit

final class PasteReceiver: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    let directory: URL
    var window: NSWindow!
    var keyMonitor: Any?
    init(directory: URL) { self.directory = directory }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu(), edit = NSMenu(title: "Edit"), item = NSMenuItem()
        let applicationItem = NSMenuItem()
        applicationItem.submenu = NSMenu(title: "Receiver")
        main.addItem(applicationItem)
        item.title = "Edit"
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(paste)
        item.submenu = edit; main.addItem(item); NSApp.mainMenu = main
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 180), styleMask: [.titled], backing: .buffered, defer: false)
        let text = NSTextView(frame: window.contentRect(forFrameRect: window.frame))
        paste.target = text
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            if let self, let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == 0x4C454E544150 {
                let state: [String: Any] = ["keyWindow": self.window.isKeyWindow, "textFocused": self.window.firstResponder === text,
                    "menuEnabled": paste.isEnabled, "keyCode": Int(event.keyCode), "command": event.modifierFlags.contains(.command),
                    "matchesPasteKey": event.charactersIgnoringModifiers?.lowercased() == "v", "active": NSApp.isActive,
                    "syntheticClipboardReady": NSPasteboard.general.string(forType: .string) == "Lenta external paste smoke"]
                if let data = try? JSONSerialization.data(withJSONObject: state) {
                    try? data.write(to: self.directory.appendingPathComponent(event.type == .keyDown ? "sender-down.json" : "sender-up.json"), options: .atomic)
                }
            }
            return event
        }
        text.delegate = self; window.contentView = text; window.title = "Lenta isolated paste receiver"
        window.makeKeyAndOrderFront(nil); window.makeFirstResponder(text); NSApp.activate(ignoringOtherApps: true)
        // Activation is asynchronous. Do not tell the sender to paste until a
        // real key window and text responder are ready to receive its shortcut.
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self, weak text] timer in
            MainActor.assumeIsolated {
            guard let self, let text else { timer.invalidate(); return }
            let state: [String: Any] = ["active": NSApp.isActive, "keyWindow": self.window.isKeyWindow,
                                       "textFocused": self.window.firstResponder === text]
            if let data = try? JSONSerialization.data(withJSONObject: state) {
                try? data.write(to: self.directory.appendingPathComponent("receiver-state.json"), options: .atomic)
            }
            guard NSApp.isActive, self.window.isKeyWindow, self.window.firstResponder === text else { return }
            try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: self.directory.appendingPathComponent("receiver-ready"), options: .atomic)
            timer.invalidate()
            }
        }
    }
    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, text.string == "Lenta external paste smoke" else { return }
        try? Data("received".utf8).write(to: directory.appendingPathComponent("receiver-ack"), options: .atomic)
        NSApp.terminate(nil)
    }
}
let app = NSApplication.shared
let receiver = PasteReceiver(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
app.setActivationPolicy(.regular); app.delegate = receiver; app.run()
