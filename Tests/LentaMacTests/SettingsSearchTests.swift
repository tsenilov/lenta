import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class SettingsSearchTests: XCTestCase {
    @MainActor func testBuiltInDestinationsAndAliases() {
        for page in PreferencesView.Page.allCases {
            let hits = SettingsDestination.results(L10n.tr(page.rawValue))
            XCTAssertTrue(hits.contains { $0.page == page })
            XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
        }
        let queries: [(String, PreferencesView.Page, String)] = [
            ("автозапуск", .general, "Запуск и запись"),
            ("OCR", .privacy, "Поиск по фотографиям"),
            ("скорость колеса", .mouse, "Параметры колеса"),
            ("папка google", .sync, "Папка Google Drive"),
            ("rjktcf", .mouse, "Параметры колеса"),
            ("корзина", .data, "Хранение на этом Mac"),
            ("language", .general, "Внешний вид"),
            ("проверять автоматически", .updates, "Обновления")
        ]
        for (term, page, heading) in queries {
            let hits = SettingsDestination.results(term)
            XCTAssertTrue(hits.contains { $0.page == page && $0.heading == L10n.tr(heading) }, term)
        }
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Обычные записи")).first?.page, .data)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Диагностика доступа")).first?.label, L10n.tr("Проверить доступ"))
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…"))
        XCTAssertEqual(Set(backups.map(\.heading)), [L10n.tr("Архив истории"), L10n.tr("Только настройки")])
        XCTAssertFalse(SettingsDestination.results("сортировку", manualOrder: false).contains { $0.page == .general })
        XCTAssertTrue(SettingsDestination.results("  ").isEmpty)
        XCTAssertTrue(SettingsDestination.results(UUID().uuidString).isEmpty)
    }

    @MainActor func testFindSettingAndJumpToDifferentPage() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "settings", updateChannelEnabled: false)
        let view = PreferencesView(model: model, auth: model.auth, page: .mouse)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(120))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(L10n.language == .ru ? "язык" : "language", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(160))
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-search")
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for: .milliseconds(380))
        func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(children) }
        let scroll = try XCTUnwrap(children(host).compactMap { $0 as? NSScrollView }
            .first { $0.identifier?.rawValue == "lenta.settings.content" })
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 100)
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-jump")
        }
    }
}
