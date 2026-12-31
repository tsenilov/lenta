import AppKit
import LentaCore
import SwiftUI
import XCTest
@testable import Lenta

@MainActor final class SyncLayoutTests: XCTestCase {
    func testDisconnectLabelsDistinguishPeersAndLocalMacEvenWithSharedPrefixes() {
        let rows = [("112233AA", "Home"), ("112233BB", "home"), ("ABCDEF99", "Work"), ("12345678", "Mini")]
        let labels = SyncDeviceLabels(rows, current: "work ") { $0 }
        XCTAssertEqual(labels["112233AA"], "Home · 112233AA")
        XCTAssertEqual(labels["112233BB"], "home · 112233BB")
        XCTAssertEqual(labels["ABCDEF99"], "Work · ABCDEF")
        XCTAssertEqual(labels["12345678"], "Mini")
        XCTAssertNil(labels["unknown"])
        let conflict = SyncDeviceLabels([("ABCDEF12", "Home"), ("12345678", "Home · ABCDEF")],
                                        current: "Home") { $0 }
        XCTAssertNotEqual(conflict["ABCDEF12"], conflict["12345678"])
        let reverse = SyncDeviceLabels(Array(rows.reversed()), current: "work ") { $0 }
        for (id, _) in rows { XCTAssertEqual(reverse[id], labels[id]) }
    }

    func testOnlyMatchingLocalExchangeIsOmitted() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let badge = SidebarSyncBadge.completed(date)
        XCTAssertNil(deviceExchangeDetail(current: true, date: date, driveBadge: badge))
        XCTAssertEqual(deviceExchangeDetail(current: false, date: date, driveBadge: badge), badge.accessibilityValue)
        let otherStatuses: [SidebarSyncBadge?] = [
            nil, .offline, .failed, .syncing, .pending(1), .awaitingPeer(0), .completed(date.addingTimeInterval(1))
        ]
        for status in otherStatuses {
            XCTAssertEqual(deviceExchangeDetail(current: true, date: date, driveBadge: status), badge.accessibilityValue)
        }
        XCTAssertEqual(deviceExchangeDetail(current: true, date: nil, driveBadge: nil), L10n.tr("Время обмена неизвестно"))
    }

    func testSyncPageAcrossAccountAndDeviceStates() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let homeBoard = NSPasteboard.withUniqueName()
        let workBoard = NSPasteboard.withUniqueName()
        let panelPercent = UserDefaults.standard.object(forKey: "panelPercent")
        let fixture = SimpleAccountSyncTests.DriveFixture()
        let previousReply = SimpleAccountHTTP.reply
        SimpleAccountHTTP.reply = fixture.handle
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SimpleAccountHTTP.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            SimpleAccountHTTP.reply = previousReply
            homeBoard.releaseGlobally()
            workBoard.releaseGlobally()
            for id in ["home", "work"] {
                UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent + "." + id)
            }
            UserDefaults.standard.set(panelPercent, forKey: "panelPercent")
            try? FileManager.default.removeItem(at: root)
        }

        func makeMac(_ id: String, _ name: String, _ board: NSPasteboard) throws -> AppModel {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent + "." + id))
            defaults.set(false, forKey: "settings.shared")
            let model = AppModel(testDirectory: root.appendingPathComponent(id), pasteboard: board,
                                 deviceID: "fixture-" + id, settingsDefaults: defaults,
                                 updateChannelEnabled: false, testClipboardAccess: { false })
            model.deviceName = name
            model.provider = GoogleDriveProvider(auth: model.auth, session: session, tokenOverride: { "fixture" })
            return model
        }

        let home = try makeMac("home", "Mac mini", homeBoard)
        let work = try makeMac("work", "MacBook Pro — Design and Development Studio", workBoard)

        // Display the configured and waiting branches without starting OAuth.
        let client = root.appendingPathComponent("client.json")
        try Data(#"{"installed":{"client_id":"layout.apps.googleusercontent.com"}}"#.utf8).write(to: client)
        let login = GoogleOAuth(loadSavedCredentials: false, bundledClientURL: client, session: session,
                                openBrowser: { _ in XCTFail("Layout must never open a browser"); return false })
        XCTAssertTrue(login.configured)
        XCTAssertTrue(home.needsBackupConnection)
        try await checkPage(home, auth: login, state: "sign-in")
        login.signingIn = true
        try await checkPage(home, auth: login, state: "signing-in")

        // Use the existing in-memory Drive transport, with empty histories on both Macs.
        for mac in [home, work] {
            try mac.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                expiresAt: Date().addingTimeInterval(3600)), accountID: "sync-layout-fixture")
            await mac.synchronize()
            XCTAssertEqual(mac.syncEnrollment, .simple, mac.error ?? "")
        }
        await home.synchronize()
        let member = try XCTUnwrap(home.simpleConnectedDevices.first { !$0.isCurrent })
        XCTAssertEqual(member.device.name, work.deviceName)
        XCTAssertEqual(home.simpleConnectedDevices.count, 2)
        let lastExchange = try XCTUnwrap(home.lastSyncedAt)
        XCTAssertEqual(PreferencesView(model: home, auth: home.auth).driveBadge, .completed(lastExchange))
        try await checkPage(home, auth: home.auth, state: "devices")

        SimpleAccountHTTP.reply = { _ in throw URLError(.notConnectedToInternet) }
        await home.synchronize()
        XCTAssertTrue(home.syncWaitingForNetwork)
        XCTAssertEqual(SidebarSyncBadge(model: home), .offline)
        XCTAssertEqual(PreferencesView(model: home, auth: home.auth).driveBadge, .offline)
        XCTAssertFalse(home.needsBackupConnection)
        XCTAssertEqual(home.backupConnectionHint, L10n.tr("Ждём сеть"))
        try await checkPage(home, auth: home.auth, state: "offline")

        SimpleAccountHTTP.reply = fixture.handle
        try await home.disconnectSyncDevice(member)
        await work.synchronize()
        XCTAssertTrue(work.simpleDeviceDisconnected)
        XCTAssertNil(PreferencesView(model: work, auth: work.auth).driveBadge)
        XCTAssertFalse(work.needsBackupConnection)
        XCTAssertEqual(work.backupConnectionHint, L10n.tr("Этот Mac отключён от синхронизации."))
        try await checkPage(work, auth: work.auth, state: "disconnected")
    }

    private func checkPage(_ model: AppModel, auth: GoogleOAuth, state: String) async throws {
        var rendered = Set<SettingsDestination.Row>()
        let preferences = PreferencesView(model: model, auth: auth, page: .sync)
        let code = try XCTUnwrap(SettingsDestination.results("код группы").first)
        let target = try XCTUnwrap(preferences.resolveSearchResult(code))
        let signOut = try XCTUnwrap(SettingsDestination.results("выход").first)
        XCTAssertEqual(preferences.resolveSearchResult(signOut) != nil, auth.connected && !auth.signingIn)
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…")).filter { $0.page == .data }
        XCTAssertEqual(backups.count, 2)
        for backup in backups {
            let resolved = try XCTUnwrap(preferences.resolveSearchResult(backup))
            if state == "sign-in" || state == "signing-in" {
                XCTAssertEqual(resolved.page, .sync)
                XCTAssertEqual(resolved.row, state == "sign-in" ? L10n.tr("Войти через Google") : nil)
            } else {
                XCTAssertEqual(resolved, backup)
            }
        }
        let local = try XCTUnwrap(SettingsDestination.results(L10n.tr("Выгрузить в файл…")).first)
        XCTAssertEqual(preferences.resolveSearchResult(local), local)
        XCTAssertNotNil(target.reason)
        switch state {
        case "sign-in": XCTAssertEqual(target.row, L10n.tr("Войти через Google"))
        case "signing-in": XCTAssertNil(target.row)
        case "devices", "offline": XCTAssertEqual(target.row, L10n.tr("Включить защиту…"))
        case "disconnected": XCTAssertEqual(target.row, L10n.tr("Подключиться снова"))
        default: XCTFail(state)
        }
        let view = preferences.onPreferenceChange(SettingsRowsKey.self) { rendered = $0 }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func contentAnchor(_ view: NSView) -> ScrollbarStyleAnchor? {
            if let anchor = view as? ScrollbarStyleAnchor, anchor.scrollIdentifier == "lenta.settings.content" {
                return anchor
            }
            for child in view.subviews {
                if let anchor = contentAnchor(child) { return anchor }
            }
            return nil
        }

        for width in [760, 560] {
            let name = "sync-\(state)-\(width)"
            window.setContentSize(NSSize(width: width, height: 620))
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let anchor = try XCTUnwrap(contentAnchor(host), name)
            let scroll = try XCTUnwrap(anchor.enclosingScrollView, name)
            let document = try XCTUnwrap(scroll.documentView, name)
            let actions = Set(rendered.filter { $0.heading == "Google Drive" }.map(\.label))
            XCTAssertEqual(actions.contains(L10n.tr("Войти через Google")), state == "sign-in", name)
            XCTAssertEqual(actions.contains(L10n.tr("Выйти из Google")), auth.connected && !auth.signingIn, name)
            XCTAssertEqual(actions.contains(L10n.tr("Подключиться снова")), state == "disconnected", name)
            XCTAssertEqual(rendered.contains { $0.label == L10n.tr("Сохранить имя Mac") }, state != "disconnected", name)
            XCTAssertEqual(actions.contains(L10n.tr("Синхронизировать сейчас")), state == "devices" || state == "offline", name)
            for key in ["Войти через Google", "Выйти из Google", "Переподключить Google Drive…",
                        "Синхронизировать сейчас", "Доверять этой папке", "Подключиться снова", "Сохранить имя Mac"] {
                let row = L10n.tr(key)
                let indexed = try XCTUnwrap(SettingsDestination.results(key).first { $0.page == .sync && $0.row == row })
                let resolved = preferences.resolveSearchResult(indexed)
                XCTAssertEqual(resolved != nil, rendered.contains { $0.label == row }, "\(name) · \(key)")
                if let resolved {
                    XCTAssertTrue(rendered.contains(try XCTUnwrap(resolved.rowID)), "\(name) · \(key)")
                }
            }
            let retry = try XCTUnwrap(SettingsDestination.results(L10n.tr("Повторить")).first {
                $0.page == .sync && $0.row == L10n.tr("Синхронизировать сейчас")
            })
            for key in ["Синхронизировать конкретную папку…", "Подключить с выбором папки…"] {
                let indexed = try XCTUnwrap(SettingsDestination.results(key).first { $0.page == .sync && $0.row == L10n.tr(key) })
                let resolved = preferences.resolveSearchResult(indexed)
                if state == "sign-in" || state == "signing-in" {
                    XCTAssertEqual(resolved != nil, key == "Подключить с выбором папки…", name)
                } else {
                    XCTAssertEqual(resolved?.row, L10n.tr("Папка Google Drive"), name)
                }
                if let resolved { XCTAssertTrue(rendered.contains(try XCTUnwrap(resolved.rowID)), name) }
            }
            if state == "offline" || state == "devices" {
                let match = try XCTUnwrap(preferences.resolveSearchResult(retry))
                XCTAssertEqual(match.row, retry.row)
                XCTAssertEqual(match.label, state == "offline" ? L10n.tr("Повторить") : L10n.tr("Синхронизировать сейчас"))
            } else {
                XCTAssertNil(preferences.resolveSearchResult(retry))
            }
            XCTAssertEqual(host.bounds.width, CGFloat(width), accuracy: 1, name)
            XCTAssertGreaterThan(anchor.bounds.height, 0, name)
            XCTAssertGreaterThan(scroll.contentView.bounds.width, 300, name)
            XCTAssertLessThanOrEqual(anchor.bounds.width, scroll.contentView.bounds.width + 1, name)
            XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentView.bounds.width + 1, name)
            XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(scroll.convert(scroll.bounds, to: host)), name)

            if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
                window.setContentSize(NSSize(width: CGFloat(width), height: max(620, ceil(document.bounds.height))))
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                try captureSettingsPreview(host, name: name)
                window.appearance = NSAppearance(named: .darkAqua)
                try await Task.sleep(for: .milliseconds(150))
                try captureSettingsPreview(host, name: "dark-" + name)
                window.appearance = NSAppearance(named: .aqua)
            }
        }
    }
}
