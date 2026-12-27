import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class SettingsHelpTests: XCTestCase {
    func testHoverPreviewsOneParagraph() {
        XCTAssertEqual(SettingsHelp.preview("First\n\nSecond"), "First")
        XCTAssertEqual(SettingsHelp.preview("First"), "First")
        let long = String(repeating: "Detail ", count: 40)
        XCTAssertEqual(SettingsHelp.preview("One sentence. " + long), "One sentence.")
        XCTAssertEqual(SettingsHelp.preview("検索。" + long), "検索。")
        XCTAssertLessThanOrEqual(SettingsHelp.preview(long).count, 140)
        XCTAssertTrue(SettingsHelp.preview(long).hasSuffix("…"))
    }

    @MainActor func testEveryPageOffersContextualHelp() async throws {
        guard let helper = ProcessInfo.processInfo.environment["LENTA_AX_READER"] else {
            throw XCTSkip("Requires the native accessibility reader")
        }
        _ = NSApplication.shared
        if !NSApp.isRunning {
            _ = NSApp.setActivationPolicy(.accessory)
            NSApp.finishLaunching()
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "settings-help")
        let pages: [(PreferencesView.Page, String)] = [
            (.general, L10n.tr("Запуск и запись")), (.sync, "Google Drive"),
            (.privacy, L10n.tr("Исключённые приложения")), (.mouse, L10n.tr("Прокрутка")),
            (.keyboard, L10n.tr("В любом приложении")), (.data, L10n.tr("Хранение на этом Mac")),
            (.updates, "Lenta " + model.updates.currentVersion)
        ]
        XCTAssertEqual(pages.map(\.0), PreferencesView.Page.allCases)
        for (page, title) in pages {
            let label = L10n.tr("Справка") + " · " + title
            let view = PreferencesView(model: model, auth: model.auth, page: page)
            let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "Lenta AX fixture settings \(UUID().uuidString)"
            window.contentView = host
            window.center()
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            if page == .general {
                let status = try await inspectFixture(window: window, helper: helper, controls: [("AXButton", label)])
                if status == 3 { throw XCTSkip("Requires an authorized native accessibility reader") }
                XCTAssertEqual(status, 0)
            }
            try await Task.sleep(for: .milliseconds(90))
            let button = try XCTUnwrap(button(in: host, named: label), "Help for \(page)")
            XCTAssertTrue(button.responds(to: #selector(NSAccessibilityButton.accessibilityPerformPress)))
            if page == .general {
                let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
                XCTAssertTrue((button as AnyObject).accessibilityPerformPress())
                try await Task.sleep(for: .milliseconds(450))
                let popover = try XCTUnwrap(NSApp.windows.first { candidate in
                    guard !previous.contains(ObjectIdentifier(candidate)), candidate.isVisible, let content = candidate.contentView else { return false }
                    return self.button(in: content, named: L10n.tr("Закрыть")) != nil
                })
                let content = try XCTUnwrap(popover.contentView)
                if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
                    try captureSettingsPreview(content, name: "help")
                }
                let close = try XCTUnwrap(self.button(in: content, named: L10n.tr("Закрыть")))
                XCTAssertTrue((close as AnyObject).accessibilityPerformPress())
                try await Task.sleep(for: .milliseconds(400))
                XCTAssertFalse(popover.isVisible)
            }
        }
        await model.waitForPendingEdits()
    }

    @MainActor private func button(in view: NSView, named title: String) -> NSObject? {
        var pending: [NSObject] = [view]
        var seen = Set<ObjectIdentifier>()
        func attribute(_ node: NSObject, _ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        while let node = pending.popLast(), seen.count < 1500 {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            if attribute(node, "accessibilityRole") as? String == "AXButton",
               ["accessibilityLabel", "accessibilityTitle"].contains(where: { attribute(node, $0) as? String == title }) {
                return node
            }
            pending += attribute(node, "accessibilityChildren") as? [NSObject] ?? []
        }
        return nil
    }
}
