import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class NativeAccessibilityTests: XCTestCase {
    @MainActor func testLocalizedControlsInNativeWindows() async throws {
        guard let helper = ProcessInfo.processInfo.environment["LENTA_AX_READER"] else {
            throw XCTSkip("Requires the native accessibility reader")
        }
        _ = NSApplication.shared
        _ = NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName(), deviceID: "ax-fixture")
        let content = ClipContent(kind: .text, text: "  \t\n\n  Проверка VoiceOver / AX fixture  \nSecond line", source: "Fixture", deviceName: "Test Mac", fingerprint: "ax-fixture")
        model.change(.insert(content), clip: UUID())
        let en = L10n.language == .en
        let recordingLabel = model.paused ? L10n.tr("Начать запись") : L10n.tr("Приостановить запись")
        let syncLabel = model.auth.connected ? L10n.tr("Синхронизировать") : L10n.tr("Подключить Google Drive")
        let shelf = ClipboardView(model: model, paste: { _,_ in }, settings: {}, connectMac: {}, synchronize: {})
        try await inspect(shelf, name: "panel", helper: helper, expecting: [
            ("AXGroup", "Проверка VoiceOver / AX fixture"),
            ("AXMenuButton|AXPopUpButton|AXButton", en ? "Type, app and copy time" : "Тип, приложение и время копирования"),
            ("AXButton", en ? "Quick preview" : "Быстрый просмотр"),
            ("AXButton", en ? "Add to favorites" : "В избранное"),
            ("AXButton", recordingLabel),
            ("AXButton", syncLabel),
            ("AXButton", L10n.tr("Создать коллекцию"))
        ])
        let preview = ClipPreviewView(content: content, copy: {}, close: {}, fullscreen: {})
        try await inspect(preview, name: "preview", helper: helper, expecting: [
            ("AXButton", en ? "Copy" : "Скопировать"),
            ("AXButton", en ? "Full screen" : "На весь экран"),
            ("AXButton", en ? "Close" : "Закрыть")
        ])
        let general = PreferencesView(model: model, auth: model.auth)
        try await inspect(general, name: "general", helper: helper, expecting: [
            ("AXCheckBox|AXSwitch", L10n.tr("Запускать Lenta при входе в систему")),
            ("AXCheckBox|AXSwitch", L10n.tr("Записывать историю")),
            ("AXCheckBox|AXSwitch", L10n.tr("Показывать левое меню"))
        ])
        let privacy = PreferencesView(model: model, auth: model.auth, page: .privacy)
        try await inspect(privacy, name: "privacy", helper: helper, expecting: [
            ("AXCheckBox|AXSwitch", L10n.tr("Находить текст внутри изображений")),
            ("AXButton", L10n.tr("Поиск по фотографиям"))
        ])
        let sync = PreferencesView(model: model, auth: model.auth, page: .sync)
        try await inspect(sync, name: "sync", helper: helper, expecting: [
            ("AXCheckBox|AXSwitch", L10n.tr("Общие настройки на всех Mac"))
        ])
        let updates = UpdatePreferencesView(updater: model.updates)
        try await inspect(updates, name: "updates", helper: helper, expecting: [
            ("AXButton", en ? "Check for updates" : "Проверить обновления"),
            ("AXCheckBox|AXSwitch", en ? "Check automatically" : "Проверять автоматически")
        ])
        model.updates.offeredVersion = "99.0.0"
        model.updates.presentOffer(at: .notDownloaded) { _ in }
        try await inspect(updates, name: "available", helper: helper, expecting: [
            ("AXButton", en ? "Update" : "Обновить")
        ])
        model.updates.stage = "ready"
        try await inspect(updates, name: "ready", helper: helper, expecting: [
            ("AXButton", en ? "Update" : "Обновить")
        ])
    }

    @MainActor private func inspect<V: View>(_ view: V, name: String, helper: String,
                                             expecting controls: [(String, String)]) async throws {
        let host = NSHostingView(rootView: view.environment(\.locale, L10n.locale))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Lenta AX fixture \(name) \(UUID().uuidString)"
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        let result = try await inspectFixture(window: window, helper: helper, controls: controls)
        if result == 3 {
            // The fixture can inspect its own AppKit accessibility hierarchy without TCC.
            var pending: [NSObject] = [window, host]
            var seen = Set<ObjectIdentifier>()
            var found = Set<String>()
            func attribute(_ node: NSObject, _ name: String) -> AnyObject? {
                let selector = NSSelectorFromString(name)
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            while let node = pending.popLast(), seen.count < 1500 {
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                let role = attribute(node, "accessibilityRole") as? String ?? ""
                for key in ["accessibilityTitle", "accessibilityLabel"] {
                    if let label = attribute(node, key) as? String {
                        for (roles, expected) in controls where roles.components(separatedBy: "|").contains(role) && expected == label {
                            found.insert(expected)
                        }
                    }
                }
                pending += attribute(node, "accessibilityChildren") as? [NSObject] ?? []
            }
            for (_, label) in controls {
                XCTAssertTrue(found.contains(label), "AppKit AX missing \(label) in \(name) (\(seen.count) elements)")
            }
            print("In-process AppKit AX, \(name): " + found.sorted().joined(separator: ", "))
            return
        }
        XCTAssertEqual(result, 0, "\(L10n.language.rawValue) / \(name)")
    }
}

/// Enable the accessibility tree in this test process and query only its fixture window.
@MainActor func inspectFixture(window: NSWindow, helper: String, controls: [(String, String)]) async throws -> Int32 {
    let reader = Process()
    reader.executableURL = URL(fileURLWithPath: helper)
    reader.arguments = [String(ProcessInfo.processInfo.processIdentifier), window.title] + controls.flatMap { [$0.0, $0.1] }
    try reader.run()
    while reader.isRunning {
        while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        try await Task.sleep(nanoseconds: 25_000_000)
    }
    return reader.terminationStatus
}
