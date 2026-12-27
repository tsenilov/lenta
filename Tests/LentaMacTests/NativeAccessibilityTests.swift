import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class NativeAccessibilityTests: XCTestCase {
    @MainActor func testFolderSelectionSeparatesUserCancellationFromFailure() {
        let reason = "A fixture folder is no longer available"
        XCTAssertEqual(AppModel.FolderSelection.failed(reason).failureMessage, reason)
        XCTAssertNotNil(AppModel.FolderSelection.unavailable.failureMessage)
        XCTAssertNil(AppModel.FolderSelection.cancelled.failureMessage)
        XCTAssertNil(AppModel.FolderSelection.selected.failureMessage)
    }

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
        let syncLabel = model.auth.connected ? L10n.tr("Синхронизировать")
            : L10n.tr("Настройки Google Drive…")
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
            ("AXButton", L10n.tr("Справка") + " · " + L10n.tr("Поиск по фотографиям"))
        ])
        let sync = PreferencesView(model: model, auth: model.auth, page: .sync)
        try await inspect(sync, name: "sync", helper: helper, expecting: [
            ("AXCheckBox|AXSwitch", L10n.tr("Общие настройки на всех Mac")),
            ("AXLink|AXButton", L10n.tr("Для входа через Google установите официальную версию Ленты."))
        ])
        let auth = try bundledGoogleAuth(in: root) { _ in
            XCTFail("Opening settings alone must not start Google sign-in")
            return false
        }
        let ready = PreferencesView(model: model, auth: auth, page: .sync)
        try await inspect(ready, name: "sync-ready", helper: helper, expecting: [
            ("AXStaticText", L10n.tr("Лента отправит историю этого Mac на Google Drive. На других Mac для доступа к ней будет достаточно войти в тот же аккаунт Google.")),
            ("AXButton", L10n.tr("Войти через Google")),
            ("AXCheckBox|AXSwitch", L10n.tr("Общие настройки на всех Mac")),
            ("AXButton", L10n.tr("Справка") + " · " + L10n.tr("Настройки")),
            ("AXButton:help", L10n.tr("При подключении Lenta применит настройки из Google Drive. Выключите, чтобы настроить этот Mac отдельно."))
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

    @MainActor func testPanelShowsSettingsWithoutStartingGoogleSignIn() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let previousName = UserDefaults.standard.object(forKey: "deviceName")
        defer {
            UserDefaults.standard.set(previousName, forKey: "deviceName")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "panel-sign-in")
        model.deviceName = "Test Mac"
        var settingsOpened = false
        let panel = ClipboardView(model: model, paste: { _, _ in }, settings: {},
                                  connectMac: { settingsOpened = true }, synchronize: { XCTFail("No account yet") })
        panel.performDriveAction()
        XCTAssertTrue(settingsOpened)
        let opened = expectation(description: "Opening sync settings must not start sign-in")
        opened.isInverted = true
        let auth = try bundledGoogleAuth(in: root) { url in
            XCTAssertEqual(url.host, "accounts.google.com")
            opened.fulfill()
            return false
        }
        let view = PreferencesView(model: model, auth: auth, page: .sync)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 710),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await fulfillment(of: [opened], timeout: 0.4)
        XCTAssertFalse(auth.connected)
        XCTAssertFalse(auth.signingIn)
    }

    @MainActor private func bundledGoogleAuth(in root: URL,
                                             openBrowser: @escaping @MainActor (URL) -> Bool) throws -> GoogleOAuth {
        let clientURL = root.appendingPathComponent("GoogleOAuth.json")
        try Data(#"{"installed":{"client_id":"test.apps.googleusercontent.com"}}"#.utf8).write(to: clientURL)
        return GoogleOAuth(loadSavedCredentials: false, bundledClientURL: clientURL, openBrowser: openBrowser)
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
                var attributes = ["accessibilityTitle", "accessibilityLabel"]
                if role == "AXStaticText" { attributes.append("accessibilityValue") }
                if role == "AXButton", let help = attribute(node, "accessibilityHelp") as? String {
                    for (roles, expected) in controls where roles == "AXButton:help" && expected == help {
                        found.insert(expected)
                    }
                }
                for key in attributes {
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
