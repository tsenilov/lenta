import AppKit
import XCTest
@testable import Lenta

final class ShortcutPreferenceRecoveryTests: XCTestCase {
    private let key = "keyboard.shortcuts"

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "lenta.tests.shortcuts." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "keyboard.controlCommandV.defaultMigrated")
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor func testStartupConflictPreservesPreferencesAndReactivatesAfterEditingWinner() throws {
        let defaults = try isolatedDefaults()
        let same = KeyBinding(code: 8, modifiers: NSEvent.ModifierFlags.command.union(.control).rawValue, key: "C")
        let independent = KeyBinding(code: 40, modifiers: NSEvent.ModifierFlags.option.rawValue, key: "K")
        let seeded = ["open": same, "pause": same, "search": independent]
        let raw = try JSONEncoder().encode(seeded)
        defaults.set(raw, forKey: key)

        for _ in 1...2 {
            let shortcuts = KeyboardShortcuts(defaults: defaults)
            XCTAssertEqual(shortcuts.binding(.open), same)
            XCTAssertEqual(shortcuts.binding(.pause), ShortcutAction.pause.initial)
            XCTAssertEqual(shortcuts.binding(.search), independent)
            XCTAssertThrowsError(try shortcuts.replace(seeded))
            XCTAssertEqual(defaults.data(forKey: key), raw)
        }

        let shortcuts = KeyboardShortcuts(defaults: defaults)
        let edit = KeyBinding(code: 37, modifiers: NSEvent.ModifierFlags.option.rawValue, key: "L")
        try shortcuts.set(edit, for: .search)
        let persisted = try JSONDecoder().decode([String: KeyBinding].self, from: XCTUnwrap(defaults.data(forKey: key)))
        XCTAssertEqual(persisted["pause"], same)
        var registered: [ShortcutAction: KeyBinding] = [:]
        shortcuts.validateGlobals = { registered = $0 }
        try shortcuts.reset(.open)
        XCTAssertEqual(registered[.pause], same)
        XCTAssertEqual(shortcuts.binding(.pause), same)
        let reopened = KeyboardShortcuts(defaults: defaults)
        XCTAssertEqual(reopened.binding(.open), ShortcutAction.open.initial)
        XCTAssertEqual(reopened.binding(.pause), same)
        XCTAssertEqual(reopened.binding(.search), edit)
    }

    @MainActor func testDefaultDigitGroupAndValidSwap() throws {
        let defaults = try isolatedDefaults()
        let overlap = KeyBinding(code: 19, modifiers: NSEvent.ModifierFlags.command.rawValue, key: "2")
        let overrides = ["search": overlap, "open": ShortcutAction.pause.initial, "pause": ShortcutAction.open.initial]
        defaults.set(try JSONEncoder().encode(overrides), forKey: key)
        let shortcuts = KeyboardShortcuts(defaults: defaults)
        XCTAssertEqual(shortcuts.binding(.search), ShortcutAction.search.initial)
        XCTAssertEqual(shortcuts.binding(.slots), ShortcutAction.slots.initial)
        XCTAssertEqual(shortcuts.binding(.open), ShortcutAction.pause.initial)
        XCTAssertEqual(shortcuts.binding(.pause), ShortcutAction.open.initial)
    }
}
