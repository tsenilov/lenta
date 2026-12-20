import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class HistoryKeyboardLayoutTests: XCTestCase {
    @MainActor func testArrowsWithLongTitlesInHistoryAndFrequent() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "org.lenta.fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "keyboard",
                             settingsDefaults: defaults, updateChannelEnabled: false)
        let ids = (1...3).map { _ in UUID() }
        let prefix = String(repeating: "Проект📎📎📎", count: 11)
        for (index, id) in ids.enumerated() {
            let item = ClipContent(kind: .text, text: "Sample \(index)\nBody · Текст", source: "Editor " + prefix,
                                   deviceName: "Computer " + prefix, fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(item), clip: id))
            XCTAssertTrue(model.change(.title(prefix + "№\(index)"), clip: id))
        }
        model.recordPasted(ids)
        model.recordPasted(ids)
        XCTAssertLessThanOrEqual((prefix + "№0").count, 120)
        XCTAssertGreaterThan(prefix.utf8.count, 256)
        XCTAssertEqual(Set(model.clips.map { CardTextPreview($0).accessibleName(.text) }).count, ids.count)
        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _,_ in XCTFail() },
                                                         settings: {}, connectMac: {}, synchronize: {}))
        host.sizingOptions = []
        let panel = ClipboardPanel(contentRect: NSRect(x: 60, y: 70, width: 990, height: 313),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        defer { panel.orderOut(nil) }
        panel.makeKeyAndOrderFront(nil)
        XCTAssertFalse(panel.canBecomeMain)
        func press(_ code: UInt16, _ key: String) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            XCTAssertTrue(event.window === panel)
            panel.sendEvent(event)
        }
        for frequent in [false, true] {
            model.section = frequent ? AppModel.frequent : "История"
            panel.appearance = NSAppearance(named: frequent ? .darkAqua : .aqua)
            let clips = model.clips
            XCTAssertEqual(clips.count, 3)
            guard clips.count == 3 else { return }
            model.selectCard(clips[0].id)
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(model.clipForShortcut(at: 1)?.id, clips[1].id)
            XCTAssertTrue(panel.isKeyWindow)
            try press(124, "\u{f703}")
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(model.focusedClip?.id, clips[1].id)
            if let output = ProcessInfo.processInfo.environment["LENTA_PANEL_SNAPSHOT"] {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let url = URL(fileURLWithPath: output + "-\(L10n.language.rawValue)-\(frequent).png")
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
            }
            try press(123, "\u{f702}")
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(model.focusedClip?.id, clips[0].id)
        }
    }
}
