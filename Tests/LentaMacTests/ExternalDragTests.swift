import XCTest
import AppKit
import SwiftUI
import LentaCore
import Darwin
@testable import Lenta

final class ExternalDragTests: XCTestCase {
    @MainActor func testActualTextAndImageFileDragIntoAnotherApplication() async throws {
        guard let screen = InteractiveTestScreen.require() else { return }
        let watchdog = DragWatchdog()
        DispatchQueue.global().asyncAfter(deadline: .now() + 100) { watchdog.expire() }
        defer { watchdog.finish() }
        // Synthetic editing must not invoke personalized macOS text services.
        UserDefaults.standard.register(defaults: [
            "NSAutomaticTextCompletionEnabled": false,
            "NSAutomaticSpellingCorrectionEnabled": false,
            "NSAutomaticTextReplacementEnabled": false,
            "NSAutomaticDataDetectionEnabled": false,
            "NSAutomaticLinkDetectionEnabled": false
        ])
        _ = NSApplication.shared; _ = NSApp.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Receiver.app"), binary = app.appendingPathComponent("Contents/MacOS/Receiver")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.lenta.drag-test-receiver", "CFBundleExecutable": "Receiver", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compiler.arguments = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/DragTestReceiver.swift").path, "-o", binary.path]
        try compiler.run(); compiler.waitUntilExit(); XCTAssertEqual(compiler.terminationStatus, 0)
        let sign = Process(); sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); sign.arguments = ["--force", "--sign", "-", app.path]
        try sign.run(); sign.waitUntilExit(); XCTAssertEqual(sign.terminationStatus, 0)
        let image = NSImage(size: NSSize(width: 120, height: 80)); image.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 120, height: 80).fill(); image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let secondImage = NSImage(size: NSSize(width: 64, height: 96))
        secondImage.lockFocus(); NSColor.systemRed.setFill(); NSRect(x: 0, y: 0, width: 64, height: 96).fill(); secondImage.unlockFocus()
        let secondPNG = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(secondImage.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let pdfView = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        let pdf = pdfView.dataWithPDF(inside: pdfView.bounds)
        var trace: [String] = []; ClipDropView.dragTrace = { trace.append($0); if $0.hasPrefix("native") || $0.hasPrefix("card source") { print("LENTA_DRAG_TRACE: " + $0); fflush(stdout) } }; defer { ClipDropView.dragTrace = nil }
        for mode in ["text", "image", "rich", "reveal-text", "reveal-image", "reveal-cancel", "batch-text", "batch-image", "reveal-batch-image", "reveal-rich", "reveal-pdf", "reveal-batch-text"] {
            trace = []; print("LENTA_DRAG_MODE: " + mode); fflush(stdout)
            let directory = root.appendingPathComponent(mode); try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let receiver = Process(); receiver.executableURL = binary; receiver.arguments = [directory.path, mode]
            // SwiftPM waits for all writers to its test output pipes, including child processes.
            receiver.standardOutput = FileHandle.nullDevice
            receiver.standardError = FileHandle.nullDevice
            try receiver.run()
            print("LENTA_DRAG_STAGE receiver-started"); fflush(stdout)
            defer {
                if receiver.isRunning {
                    receiver.terminate()
                    for _ in 0..<20 where receiver.isRunning { usleep(10_000) }
                    if receiver.isRunning { _ = Darwin.kill(receiver.processIdentifier, SIGKILL) }
                    receiver.waitUntilExit()
                }
            }
            let ready = directory.appendingPathComponent("ready")
            for _ in 0..<80 { if FileManager.default.fileExists(atPath: ready.path) { break }; try await Task.sleep(nanoseconds: 50_000_000) }
            let state = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: ready)) as? [String: Any])
            guard receiver.isRunning, state["pid"] as? Int32 == receiver.processIdentifier else {
                return XCTFail("The synthetic drag receiver did not identify its own process")
            }
            let target = CGPoint(x: try XCTUnwrap(state["x"] as? Double), y: screen.frame.maxY - (try XCTUnwrap(state["y"] as? Double)))
            print("LENTA_DRAG_STAGE receiver-ready"); fflush(stdout)
            for _ in 0..<40 where NSWorkspace.shared.frontmostApplication?.processIdentifier != receiver.processIdentifier {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == receiver.processIdentifier else {
                XCTFail("The synthetic receiver could not become active; native drag requires an interactive desktop")
                return
            }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let model = AppModel(testDirectory: directory.appendingPathComponent("history"), pasteboard: board, deviceID: mode), id = UUID(), oldSidebar = model.sidebarCollapsed
            defer { model.sidebarCollapsed = oldSidebar }
            model.sidebarCollapsed = false
            let text = "Lenta external drag text"
            let isPDF = mode == "reveal-pdf"
            model.change(.insert(ClipContent(kind: isPDF ? .files : (mode.contains("image") ? .image : .text), text: mode.contains("image") ? "Photo" : text, source: "Test", deviceName: "Mac", fingerprint: id.uuidString,
                representations: isPDF ? ["com.adobe.pdf": pdf] : (mode.contains("image") ? ["public.png": png] : ["public.utf8-plain-text": Data(text.utf8)]),
                additionalItems: mode.hasSuffix("rich") ? [ClipItem(representations: ["public.png": png]), ClipItem(representations: ["public.png": secondPNG])] : nil)), clip: id)
            let batch = mode.contains("batch")
            if batch {
                let second = UUID()
                model.change(.insert(ClipContent(kind:mode.contains("image") ? .image : .text,text:mode.contains("image") ? "Second photo" : "Second text",source:"Test",deviceName:"Mac",fingerprint:second.uuidString,
                    representations:mode.contains("image") ? ["public.png":secondPNG] : ["public.utf8-plain-text":Data("Second text".utf8)])),clip:second)
                model.markAll()
            }
            let expectedText = batch ? model.markedClips.compactMap { $0.content?.value.plainText }.joined(separator:"\n\n") : text
            let expectedImages = batch && mode.contains("image")
                ? model.markedClips.compactMap { $0.content?.value.representations["public.png"] } : [png]
            print("LENTA_DRAG_STAGE model-ready"); fflush(stdout)
            let window = ClipboardPanel(contentRect: NSRect(x: 50, y: screen.visibleFrame.minY + 30, width: 1100, height: 313), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ClipboardView(model: model, panelState: window.panelState, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})); host.sizingOptions = []
            window.isFloatingPanel = true; window.level = .floating; window.contentView = host
            print("LENTA_DRAG_STAGE host-ready"); fflush(stdout)
            window.makeKeyAndOrderFront(nil); window.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true)
            defer { window.orderOut(nil) }
            try await Task.sleep(nanoseconds: 250_000_000); host.layoutSubtreeIfNeeded()
            func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
            print("LENTA_DRAG_STAGE layout-ready"); fflush(stdout)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
                XCTFail("The synthetic source could not become active; native drag requires an interactive desktop")
                return
            }
            let card = try XCTUnwrap(descendants(host).compactMap { $0 as? ClipDropView }.first { !$0.subviews.isEmpty })
            let rect = window.convertToScreen(card.convert(card.bounds, to: nil)), start = CGPoint(x: rect.midX, y: screen.frame.maxY - rect.midY)
            let dropPoint = NSPoint(x: target.x, y: screen.frame.maxY - target.y)
            let receiverNumber = try XCTUnwrap(state["window"] as? Int)
            guard NSWindow.windowNumber(at: NSPoint(x: rect.midX, y: rect.midY), belowWindowWithWindowNumber: 0) == window.windowNumber else {
                XCTFail("Drag source is covered in " + mode)
                return
            }
            let coveringWindow = mode.hasPrefix("reveal") ? window.windowNumber : 0
            guard NSWindow.windowNumber(at: dropPoint, belowWindowWithWindowNumber: coveringWindow) == receiverNumber else {
                XCTFail("Synthetic drop target is covered in " + mode)
                return
            }
            if mode.hasPrefix("reveal") {
                XCTAssertTrue(window.frame.contains(dropPoint), "The receiver's drop point must start behind the shelf")
                XCTAssertTrue(window.isVisible)
            }
            let sourceTop = screen.frame.maxY - window.frame.maxY - 45
            let sourcePID = ProcessInfo.processInfo.processIdentifier
            guard InteractiveTestScreen.require() != nil else { return }
            guard receiver.isRunning else { return XCTFail("The synthetic drag receiver exited before input") }
            let input = DispatchGroup()
            input.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { input.leave() }
                let source = CGEventSource(stateID: .combinedSessionState)
                func post(_ type: CGEventType, _ point: CGPoint) {
                    let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                    e?.flags = mode.hasPrefix("reveal") ? .maskControl : []; e?.setIntegerValueField(.mouseEventClickState, value: 1); e?.post(tap: .cgSessionEventTap)
                    // The source owns AppKit's nested drag loop. A synthetic
                    // release routed beneath the pointer can reach the receiver
                    // without ending that loop, so also address our source PID.
                    if type == .leftMouseUp { e?.postToPid(sourcePID) }
                }
                post(.mouseMoved, start); Thread.sleep(forTimeInterval: 0.1)
                post(.leftMouseDown, start); Thread.sleep(forTimeInterval: 0.1)
                let above = CGPoint(x: start.x, y: sourceTop)
                let waypoints = mode.hasPrefix("reveal") ? [above, target] : [target]
                var origin = start
                for destination in waypoints {
                    for step in 1...24 {
                        let t = Double(step)/24; post(.leftMouseDragged, CGPoint(x: origin.x + (destination.x-origin.x)*t, y: origin.y + (destination.y-origin.y)*t))
                        Thread.sleep(forTimeInterval: 0.03)
                    }
                    origin = destination
                    Thread.sleep(forTimeInterval: 0.15)
                }
                if mode == "reveal-cancel" {
                    let key = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true); key?.flags = []; key?.post(tap: .cgSessionEventTap)
                    Thread.sleep(forTimeInterval: 0.06)
                    CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false)?.post(tap: .cgSessionEventTap)
                    Thread.sleep(forTimeInterval: 0.2)
                }
                post(.leftMouseUp, target)
                // A Control-modified release can leave the combined session
                // reporting Control until the next real pointer movement.
                // Restore physical flags without moving the pointer.
                if mode.hasPrefix("reveal"), let location = CGEvent(source: nil)?.location {
                    let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                        mouseCursorPosition: location, mouseButton: .left)
                    event?.flags = CGEventSource.flagsState(.hidSystemState)
                    event?.post(tap: .cgSessionEventTap)
                }
                print("LENTA_DRAG_STAGE synthetic-mouse-released"); fflush(stdout)
            }
            print("LENTA_DRAG_STAGE input-started"); fflush(stdout)
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
            }
            XCTAssertEqual(input.wait(timeout: .now() + 3), .success, "Synthetic mouse input must finish on its independent queue")
            if mode.hasPrefix("reveal") {
                XCTAssertTrue(trace.contains("native control drag concealed"), "Control-drag must cross the shelf boundary")
                // AppKit can deliver the end callback on a later main-queue turn after
                // Escape animates the drag back. Keep the source and panel alive until then.
                let endDeadline = Date().addingTimeInterval(5)
                while !trace.contains(where: { $0.hasPrefix("native control drag ended") }) && Date() < endDeadline {
                    if let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                _ = try XCTUnwrap(trace.last(where: { $0.hasPrefix("native control drag ended") }), "Missing drag completion for \(mode)")
            }
            print("LENTA_DRAG_INPUT_COMPLETED: " + mode); fflush(stdout)
            if mode == "reveal-cancel" {
                XCTAssertTrue(window.isVisible, "Escape restores the concealed panel")
                XCTAssertEqual(model.replica.visible.count, 1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("received").path))
                continue
            }
            if mode.hasPrefix("reveal") { XCTAssertFalse(window.isVisible, "The drag source panel reveals the covered drop target: \(trace)") }
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("received").path) else {
                let trace = (try? String(contentsOf: directory.appendingPathComponent("last-drop.json"))) ?? "No drop delivered"
                XCTFail("External \(mode) drag was not received: \(trace)"); continue
            }
            let received = try Data(contentsOf: directory.appendingPathComponent("received"))
            if mode.hasSuffix("rich") {
                XCTAssertEqual(RichClipboard.cleaned(String(decoding: received, as: UTF8.self)), text)
                let data = try Data(contentsOf: directory.appendingPathComponent("received-rich"))
                let document = try XCTUnwrap(NSAttributedString(rtfd: data, documentAttributes: nil))
                let sizes = try RichClipboard.attachmentData(document).map { try XCTUnwrap(NSImage(data: $0)).size }
                XCTAssertEqual(sizes.count, 2)
                if sizes.count == 2 {
                    XCTAssertGreaterThan(sizes[0].width, sizes[0].height)
                    XCTAssertLessThan(sizes[1].width, sizes[1].height)
                }
            } else { XCTAssertEqual(received, isPDF ? pdf : (mode.contains("image") ? try XCTUnwrap(expectedImages.first) : Data(expectedText.utf8))) }
            if isPDF || mode.contains("image") { XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("received-type")), "fileURL") }
            if batch && mode.contains("image") {
                XCTAssertEqual(try String(contentsOf:directory.appendingPathComponent("received-count")),"2")
                XCTAssertEqual(expectedImages.count, 2)
                XCTAssertEqual(try Data(contentsOf:directory.appendingPathComponent("received-1")), try XCTUnwrap(expectedImages.last))
            }
            XCTAssertEqual(model.replica.visible.count,batch ? 2 : 1,"External drop copies content and keeps all history cards")
        }
    }
}

private final class DragWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    func finish() { lock.lock(); running = false; lock.unlock() }
    func expire() {
        lock.lock(); let active = running; lock.unlock()
        guard active else { return }
        fputs("LENTA_DRAG_TIMED_OUT\n", stderr); fflush(stderr)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lenta-drag-stack-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: path) }
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = [String(ProcessInfo.processInfo.processIdentifier), "1", "10", "-file", path.path]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        do {
            try sampler.run(); sampler.waitUntilExit()
            let lines = try String(contentsOf: path).components(separatedBy: .newlines)
            if let start = lines.firstIndex(where: { $0.contains("com.apple.main-thread") }) {
                for line in lines.dropFirst(start).prefix(65) { fputs(line + "\n", stderr) }
            }
        } catch { fputs("Drag stack sampling unavailable\n", stderr) }
        try? FileManager.default.removeItem(at: path)
        fflush(stderr); Darwin.exit(124)
    }
}
