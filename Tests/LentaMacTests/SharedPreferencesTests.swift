import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class SharedPreferencesTests: XCTestCase {
    @MainActor private func withModel(_ body: (AppModel) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let keys = ["history.keepDuplicates", L10n.preferenceKey, "sidebar.width", "sidebar.collapsed", "panelPercent",
                    "hotCorner", "cornerDelay", "cornerOption", "collections.byName", "excludedApps",
                    "excludedApps.explicit", "settings.shared",
                    "mouse.enabled", "mouse.reverse", "mouse.smooth", "mouse.response", "mouse.speed",
                    "mouse.minimumStep", "mouse.excluded", "mouse.tuningVersion", "updates.automatic",
                    "keyboard.shortcuts", "keyboard.controlCommandV.defaultMigrated"]
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in previous { defaults.set(value, forKey: key) }
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        for key in keys { defaults.removeObject(forKey: key) }
        try body(AppModel(testDirectory: root, pasteboard: board, deviceID: "local-mac", settingsDefaults: defaults))
    }

    @MainActor func testClipboardPresetMigratesOnceAndPreservesManualRules() throws {
        let preset = "com.agilebits.onepassword7\ncom.1password.1password\ncom.apple.Passwords\ncom.bitwarden.desktop"
        let sorted = preset.components(separatedBy: "\n").sorted().joined(separator: "\n")
        for manual in ["com.apple.Passwords", sorted + "\norg.custom", preset + ".other", "org.first\n" + preset] {
            XCTAssertEqual(ClipboardExclusions.migrate(manual, explicit: nil), manual)
        }
        XCTAssertEqual(ClipboardExclusions.migrate(preset, explicit: nil), "")
        XCTAssertEqual(ClipboardExclusions.migrate(sorted, explicit: nil), "")
        XCTAssertEqual(ClipboardExclusions.migrate(sorted, explicit: true), sorted)
        try withModel { model in
            XCTAssertTrue(model.excludedApps.isEmpty)
            XCTAssertTrue(model.mouse.excludedApps.isEmpty)
            let defaults = UserDefaults.standard
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            @MainActor func reopen() -> AppModel {
                AppModel(testDirectory: root, pasteboard: model.pasteboard, deviceID: "upgraded", settingsDefaults: defaults)
            }
            defaults.set(preset + "\norg.custom", forKey: "excludedApps")
            let upgraded = reopen()
            XCTAssertEqual(upgraded.excludedApps, "org.custom")
            XCTAssertEqual(defaults.string(forKey: "excludedApps"), "org.custom")
            upgraded.excludedApps = preset
            upgraded.saveExcludedApps()
            XCTAssertEqual(reopen().excludedApps, preset)

            var backup = SettingsSnapshot(model: upgraded)
            backup.mouseExcluded = preset
            let current = try SettingsSnapshot.decode(backup.data())
            XCTAssertTrue(current.explicitExclusions == true)
            backup.explicitExclusions = nil
            let old = try SettingsSnapshot.decode(backup.data())
            XCTAssertEqual(ClipboardExclusions.migrate(old.excludedApps, explicit: old.explicitExclusions), "")
            XCTAssertEqual(old.mouseExcluded, preset)
        }
    }

    @MainActor func testPortableFieldsRoundTripWithoutDeviceOrCaptureState() async throws {
        try withModel { model in
            let name = model.deviceName
            let paused = model.paused
            let retention = model.retentionDays
            let backups = model.automaticSettingsBackups
            var value = SharedPreferences(model: model)
            value.theme = .goldenGate
            value.interfaceLanguage = "pt-BR"
            value.panelPercent = 40
            value.sidebarWidth = 301
            value.sidebarCollapsed = true
            value.hotCorner = "topRight"
            value.cornerDelay = 800
            value.cornerOption = true
            value.mouseReverse = false
            value.mouseSmooth = false
            value.mouseResponse = 0.1
            value.mouseSpeed = 3
            value.mouseMinimumStep = 45
            value.mouseExcluded = "com.example.Editor"
            value.excludedApps = "com.example.Private\ncom.example.Other"
            value.shortcuts = ["open": ShortcutAction.open.initial]
            value.keepDuplicates = true
            value.collectionsByName = true
            value.automaticUpdates = false
            let bytes = try JSONEncoder().encode(value)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(json.keys), [
                "theme", "interfaceLanguage", "panelPercent", "sidebarWidth", "sidebarCollapsed",
                "hotCorner", "cornerDelay", "cornerOption", "mouseReverse", "mouseSmooth",
                "mouseResponse", "mouseSpeed", "mouseMinimumStep", "mouseExcluded", "excludedApps",
                "explicitExclusions", "shortcuts", "keepDuplicates", "collectionsByName", "automaticUpdates"
            ])
            let decoded = try JSONDecoder().decode(SharedPreferences.self, from: bytes)
            try decoded.apply(to: model)
            XCTAssertEqual(SharedPreferences(model: model), value)
            var legacy = json
            legacy.removeValue(forKey: "keepDuplicates")
            let old = try JSONDecoder().decode(SharedPreferences.self, from: JSONSerialization.data(withJSONObject: legacy))
            try old.apply(to: model)
            XCTAssertTrue(model.keepDuplicates, "A legacy profile has no opinion on duplicate capture")
            XCTAssertEqual(model.deviceID, "local-mac")
            XCTAssertEqual(model.deviceName, name)
            XCTAssertEqual(model.paused, paused)
            XCTAssertEqual(model.retentionDays, retention)
            XCTAssertEqual(model.automaticSettingsBackups, backups)
            XCTAssertFalse(model.mouse.enabled)
            XCTAssertEqual(UserDefaults.standard.string(forKey: "excludedApps"), value.excludedApps)
            XCTAssertEqual(UserDefaults.standard.double(forKey: "sidebar.width"), 301)
            model.shortcuts.validateGlobals = { _ in XCTFail("Unchanged shortcuts must not be re-registered") }
            try decoded.apply(to: model)
        }
    }

    @MainActor func testThreeWayMergeKeepsIndependentEditsAndLocalConflicts() async throws {
        try withModel { model in
            var base = SharedPreferences(model: model)
            base.panelPercent = 30
            base.mouseSpeed = 1
            base.interfaceLanguage = "en"
            var remote = base
            remote.interfaceLanguage = "de"
            remote.panelPercent = 44
            remote.excludedApps = "org.example.Private"
            var local = base
            local.panelPercent = 38
            local.mouseSpeed = 2
            local.sidebarCollapsed.toggle()
            var expected = local
            expected.interfaceLanguage = "de"
            expected.excludedApps = remote.excludedApps
            XCTAssertEqual(remote.mergingChanges(from: local, since: base), expected)
            XCTAssertEqual(remote.mergingChanges(from: base, since: base), remote)
            XCTAssertEqual(base.mergingChanges(from: local, since: base), local)
        }
    }

    @MainActor func testValidationAndRegistrationFailuresLeaveModelUntouched() async throws {
        try withModel { model in
            let initial = SharedPreferences(model: model)
            var candidate = initial
            candidate.theme = .eleven
            candidate.sidebarCollapsed.toggle()
            candidate.shortcuts = ["open": ShortcutAction.favorites.initial]
            XCTAssertThrowsError(try candidate.validate())
            XCTAssertThrowsError(try candidate.apply(to: model))
            candidate.shortcuts = ["open": KeyBinding(code: 8, modifiers: ShortcutAction.open.initial.modifiers, key: "C")]
            model.shortcuts.validateGlobals = { _ in throw CocoaError(.fileWriteUnknown) }
            XCTAssertNoThrow(try candidate.validate())
            XCTAssertThrowsError(try candidate.apply(to: model))
            XCTAssertEqual(SharedPreferences(model: model), initial)
            XCTAssertNil(UserDefaults.standard.data(forKey: "keyboard.shortcuts"))
            let invalid: [(inout SharedPreferences) -> Void] = [
                { $0.interfaceLanguage = "invalid" }, { $0.cornerDelay = 50 }, { $0.hotCorner = "center" },
                { $0.sidebarWidth = 361 }, { $0.panelPercent = .nan }, { $0.mouseSpeed = .infinity },
                { $0.mouseMinimumStep = -1 }, { $0.mouseResponse = 0 }, { $0.excludedApps = "/local/path" },
                { $0.mouseExcluded = String(repeating: "a", count: 256) }
            ]
            for mutate in invalid {
                var value = initial
                mutate(&value)
                XCTAssertThrowsError(try value.validate())
            }
        }
    }
}
