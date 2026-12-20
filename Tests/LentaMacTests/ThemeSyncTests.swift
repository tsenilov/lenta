import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class ThemeSyncTests: XCTestCase {
    func testThemeLabelsForExistingSettings() {
        XCTAssertEqual(LentaTheme(rawValue: "system")?.catalogLabel, L10n.tr("Как в системе"))
        XCTAssertEqual(LentaTheme(rawValue: "golden-gate")?.catalogLabel, "Golden Gate")
        XCTAssertEqual(LentaTheme(rawValue: "eleven")?.catalogLabel, "Eleven")
        XCTAssertEqual(LentaTheme(rawValue: "cinnamon-bun")?.catalogLabel, "Cinnamon Bun")
    }

    @MainActor func testThemeLayoutAndContrast() async throws {
        for theme in LentaTheme.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let style = ThemeAppearance(theme: theme, scheme: scheme, contrast: .increased)
                XCTAssertFalse(style.usesMaterial)
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        for text in ["Заметки к встрече", "Купить билеты на поезд", "Обсудить эскизы"] {
            model.change(.insert(ClipContent(kind: .text, text: text, source: "Notes", deviceName: "Mac",
                                             fingerprint: text)), clip: UUID())
        }
        _ = NSApplication.shared
        let preferences = NSHostingView(rootView: PreferencesView(model: model, auth: model.auth))
        let panel = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in },
                                   settings: {}, connectMac: {}, synchronize: {}))
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let output = ProcessInfo.processInfo.environment["LENTA_THEME_SNAPSHOTS"]
        for theme in LentaTheme.allCases {
            model.theme = theme
            let picker = NSHostingView(rootView: ThemePreferences(theme: .constant(theme)).frame(width: 260))
            XCTAssertLessThanOrEqual(picker.fittingSize.width, 260)
            let gallery = NSHostingView(rootView: ThemeGallery(selection: theme) { _ in }.background(Color(nsColor: .windowBackgroundColor)))
            XCTAssertLessThanOrEqual(gallery.fittingSize.width, 330)
            XCTAssertLessThanOrEqual(gallery.fittingSize.height, 212)
            guard let output else { continue }
            for (name, view, size) in [("gallery", gallery as NSView, NSSize(width: 326, height: 198)),
                                       ("settings", preferences as NSView, NSSize(width: 560, height: 500)),
                                       ("panel", panel as NSView, NSSize(width: 1200, height: 304))] {
                for dark in [false, true] {
                    window.setContentSize(size)
                    window.contentView = view
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.orderFront(nil)
                    try await Task.sleep(nanoseconds: 180_000_000)
                    view.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let url = URL(fileURLWithPath: output)
                        .appendingPathComponent("\(name)-\(theme.id)-\(dark ? "dark" : "light").png")
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
                }
            }
        }
    }

    @MainActor func testAppearanceFollowsAccountAcrossTwoDevicesAndPersistsAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let cloud = AccountCloud()
        let left = AppModel(testDirectory: root.appendingPathComponent("left"), pasteboard: board, deviceID: "left")
        let right = AppModel(testDirectory: root.appendingPathComponent("right"), pasteboard: board, deviceID: "right")
        for model in [left, right] {
            model.provider = cloud
            model.auth.connected = true
            XCTAssertEqual(model.theme, .system)
        }
        left.theme = .cinnamonBun
        for _ in 0..<3 { await left.synchronize(); await right.synchronize() }
        XCTAssertFalse(left.syncFailed)
        XCTAssertFalse(right.syncFailed)
        XCTAssertEqual(right.theme, .cinnamonBun)
        let reopened = AppModel(testDirectory: root.appendingPathComponent("right"), pasteboard: board, deviceID: "right")
        XCTAssertEqual(reopened.theme, .cinnamonBun)
        right.theme = .system
        await right.synchronize()
        await left.synchronize()
        XCTAssertEqual(left.theme, .system)
        XCTAssertFalse(left.syncFailed)
    }

    @MainActor func testRestoringOldSettingsKeepsThemeAndNewSettingsIncludeIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "a")
        model.theme = .eleven
        let saved = try SettingsSnapshot(model: model).data()
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(legacy.removeValue(forKey: "theme") as? String, "eleven")
        model.theme = .goldenGate
        try model.restoreSettings(SettingsSnapshot.decode(JSONSerialization.data(withJSONObject: legacy)))
        XCTAssertEqual(model.theme, .goldenGate)
        legacy["theme"] = "next-2027"
        try model.restoreSettings(SettingsSnapshot.decode(JSONSerialization.data(withJSONObject: legacy)))
        XCTAssertEqual(model.theme, .goldenGate)
        try model.restoreSettings(SettingsSnapshot.decode(saved))
        XCTAssertEqual(model.theme, .eleven)
        XCTAssertEqual(AppModel(testDirectory: root, pasteboard: board, deviceID: "a").theme, .eleven)
    }
}
