import AppKit
import Darwin
import LentaCore

private struct SmokeFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private enum Fixture {
    static let boardPrefix = "org.lenta.qa.named-paste."
    static let receiverID = "org.lenta.qa.named-paste-receiver"

    struct Receipt: Codable {
        let pid: Int32
        let text: String
        let glyphCount: Int
    }
}

@main @MainActor private enum NamedPasteSmoke {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            if arguments.count == 3 && arguments[0] == "--receive" {
                try receive(directory: URL(fileURLWithPath: arguments[1]), boardName: arguments[2])
            } else if arguments.count == 2 {
                try await send(receiver: URL(fileURLWithPath: arguments[0]), directory: URL(fileURLWithPath: arguments[1]))
            } else {
                throw SmokeFailure(message: "Run verify-named-paste.sh to start the isolated test.")
            }
        } catch {
            FileHandle.standardError.write(Data("LENTA_NAMED_PASTE_FAILED \(error.localizedDescription)\n".utf8))
            Darwin.exit(1)
        }
    }

    private static func send(receiver: URL, directory: URL) async throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        let permission = PastePermission()
        let nonce = UUID().uuidString
        let expected = "Lenta QA \(nonce)\nПроверка вставки 🧪"
        let board = NSPasteboard(name: NSPasteboard.Name(Fixture.boardPrefix + nonce))
        defer { board.releaseGlobally() }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([expected as NSString]) else {
            throw SmokeFailure(message: "Could not write the named fixture.")
        }
        let changeCount = board.changeCount

        // Start the exact helper built for this test. Launch Services can
        // return a running placeholder before a transient bundle starts.
        let child = Process()
        child.executableURL = receiver.appendingPathComponent("Contents/MacOS/Receiver")
        child.arguments = ["--receive", directory.path, board.name.rawValue]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier

        let ready = directory.appendingPathComponent("ready")
        let result = directory.appendingPathComponent("receipt.json")
        let failure = directory.appendingPathComponent("failure")
        try await waitForFile(ready, failure: failure, child: child)
        guard try String(contentsOf: ready, encoding: .utf8) == String(pid),
              child.isRunning, let target = NSRunningApplication(processIdentifier: pid),
              target.bundleIdentifier == Fixture.receiverID,
              target.bundleURL?.resolvingSymlinksInPath().path == receiver.resolvingSymlinksInPath().path,
              !target.isTerminated else {
            throw SmokeFailure(message: "The ready Cocoa receiver did not match the launched application and PID.")
        }

        permission.setTarget(target)
        guard permission.allowed else {
            throw SmokeFailure(message: "permissionRequired (Accessibility: \(permission.snapshot.accessibility), event posting: \(permission.snapshot.eventPosting))")
        }
        guard let window = PasteWindow.focused(in: pid) else {
            throw SmokeFailure(message: "Could not identify the original receiver window.")
        }
        try Data().write(to: directory.appendingPathComponent("switch"))
        try await waitForFile(directory.appendingPathComponent("other"), failure: failure, child: child)
        let rejected = await PasteEventPoster.delivery(to: target, permission: permission, window: window,
            clipboardUnchanged: { board.changeCount == changeCount && !target.isTerminated }).deliver(to: pid)
        guard rejected == .eventFailed else {
            throw SmokeFailure(message: "Delivery did not reject another window in the same process.")
        }
        try Data().write(to: directory.appendingPathComponent("return"))
        try await waitForFile(directory.appendingPathComponent("original"), failure: failure, child: child)
        let resultOfDelivery = await PasteEventPoster.delivery(to: target, permission: permission, window: window,
            clipboardUnchanged: { board.changeCount == changeCount && !target.isTerminated }).deliver(to: pid)
        guard resultOfDelivery == .sent else {
            throw SmokeFailure(message: "Production delivery returned \(resultOfDelivery).")
        }
        try await waitForFile(result, failure: failure, child: child)
        let receipt = try JSONDecoder().decode(Fixture.Receipt.self, from: Data(contentsOf: result))
        guard receipt.pid == pid, receipt.text == expected, receipt.glyphCount > 0 else {
            throw SmokeFailure(message: "The recipient reported the wrong PID, text or text layout.")
        }
        print("LENTA_NAMED_PASTE_OK pid=\(pid) glyphs=\(receipt.glyphCount) otherWindow=rejected")
    }

    private static func waitForFile(_ file: URL, failure: URL, child: Process) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if let message = try? String(contentsOf: failure, encoding: .utf8) {
                throw SmokeFailure(message: message)
            }
            if FileManager.default.fileExists(atPath: file.path) { return }
            if !child.isRunning { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw SmokeFailure(message: "The receiver did not produce \(file.lastPathComponent).")
    }

    private static func receive(directory: URL, boardName: String) throws {
        guard boardName.hasPrefix(Fixture.boardPrefix),
              UUID(uuidString: String(boardName.dropFirst(Fixture.boardPrefix.count))) != nil else {
            throw SmokeFailure(message: "The receiver requires a generated fixture name.")
        }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.regular)
        let receiver = Receiver(directory: directory, boardName: NSPasteboard.Name(boardName))
        app.delegate = receiver
        withExtendedLifetime(receiver) { app.run() }
    }
}

@MainActor private final class Receiver: NSObject, NSApplicationDelegate {
    private let directory: URL
    private let boardName: NSPasteboard.Name
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 190),
                                  styleMask: [.titled], backing: .buffered, defer: false)
    private let text = FixtureTextView(frame: NSRect(x: 0, y: 0, width: 580, height: 190))
    private var receivedKeyDown = false
    private var monitor: Any?

    init(directory: URL, boardName: NSPasteboard.Name) {
        self.directory = directory
        self.boardName = boardName
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        let appMenu = NSMenuItem()
        appMenu.submenu = NSMenu(title: "Receiver")
        main.addItem(appMenu)
        let edit = NSMenuItem()
        let submenu = NSMenu(title: "Edit")
        let paste = NSMenuItem(title: "Paste", action: #selector(pasteFromMenu), keyEquivalent: "v")
        paste.target = self
        submenu.addItem(paste)
        edit.submenu = submenu
        main.addItem(edit)
        NSApp.mainMenu = main
        window.title = "Lenta named paste test"
        text.font = .systemFont(ofSize: 17)
        text.textContainerInset = NSSize(width: 14, height: 14)
        text.unregisterDraggedTypes()
        window.contentView = text
        window.center()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handle(event)
            return nil
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        NSApp.activate()
        Task { @MainActor in
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(4)
            while !focused && clock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            guard focused else { fail("The Cocoa receiver did not get a key window and text responder."); return }
            do { try Data(String(pid).utf8).write(to: directory.appendingPathComponent("ready"), options: .atomic) }
            catch { fail("Could not record receiver readiness."); return }
            let other = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
            for (command, signal) in [("switch", "other"), ("return", "original")] {
                let until = clock.now + .seconds(5)
                while !FileManager.default.fileExists(atPath: directory.appendingPathComponent(command).path) {
                    if clock.now > until { fail("Missing window switch request."); return }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if command == "switch" {
                    other.title = "Lenta QA second window"
                    other.makeKeyAndOrderFront(nil)
                } else {
                    other.orderOut(nil)
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(text)
                }
                try? await Task.sleep(for: .milliseconds(80))
                guard command == "switch" ? other.isKeyWindow : focused else { fail("Window switch failed."); return }
                do { try Data().write(to: directory.appendingPathComponent(signal), options: .atomic) }
                catch { fail("Could not record window switch."); return }
            }
            try? await Task.sleep(for: .seconds(12))
            fail("The Cocoa receiver did not receive a paste command.")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private var focused: Bool {
        NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && window.isVisible && window.isKeyWindow && window.firstResponder === text
    }

    @objc private func pasteFromMenu() {
        guard focused, text.string.isEmpty, !receivedKeyDown, text.readSelection(from: NSPasteboard(name: boardName)) else {
            fail("The scoped Paste command did not reach the original text view.")
            return
        }
        finish()
    }

    private func handle(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) == PasteEventPoster.marker else { return }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard focused, event.keyCode == 9, modifiers == .command else {
            fail("The marked event did not reach the focused text view as ⌘V.")
            return
        }
        switch event.type {
        case .keyDown:
            guard !receivedKeyDown, !event.isARepeat, text.string.isEmpty,
                  text.readSelection(from: NSPasteboard(name: boardName)) else {
                fail("NSTextView did not accept the named pasteboard on the marked key press.")
                return
            }
            receivedKeyDown = true
        case .keyUp:
            guard receivedKeyDown else {
                fail("The marked key release arrived without a key press.")
                return
            }
            finish()
        default:
            break
        }
    }

    private func finish() {
        guard let layout = text.layoutManager, let container = text.textContainer else {
            fail("The receiver did not produce an inserted text layout.")
            return
        }
        layout.ensureLayout(for: container)
        text.displayIfNeeded()
        let origin = text.textContainerOrigin
        let bounds = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: bounds, in: container).length
        let receipt = Fixture.Receipt(pid: pid, text: text.string, glyphCount: glyphs)
        do {
            try JSONEncoder().encode(receipt).write(to: directory.appendingPathComponent("receipt.json"), options: .atomic)
            // Let the menu action return before the AX client receives the reply.
            RunLoop.main.perform { NSApp.terminate(nil) }
        } catch { fail("Could not record the paste receipt.") }
    }

    private func fail(_ message: String) {
        try? Data(message.utf8).write(to: directory.appendingPathComponent("failure"), options: .atomic)
        NSApp.terminate(nil)
    }
}

@MainActor private final class FixtureTextView: NSTextView {
    override func paste(_ sender: Any?) {}
    override func pasteAsPlainText(_ sender: Any?) {}
    override func pasteAsRichText(_ sender: Any?) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}
