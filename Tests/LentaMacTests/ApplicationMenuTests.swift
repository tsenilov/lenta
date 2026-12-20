import AppKit
import XCTest
@testable import Lenta

final class ApplicationMenuTests: XCTestCase {
    @MainActor func testSettingsCommandHasOneOwnerAndEditingUsesResponderChain() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let menu = ApplicationMenu.make(delegate: delegate)
        let commands = menu.items.flatMap { $0.submenu?.items ?? [] }
        let settings = commands.filter { $0.action == #selector(AppDelegate.settings) }
        XCTAssertEqual(settings.count, 1)
        XCTAssertTrue(settings.first?.target as AnyObject? === delegate)
        XCTAssertEqual(settings.first?.keyEquivalent, ",")
        XCTAssertEqual(settings.first?.keyEquivalentModifierMask, .command)
        XCTAssertFalse(commands.contains { $0.action == Selector(("showSettingsWindow:")) })
        for action in ["cut:", "copy:", "paste:", "selectAll:", "undo:", "redo:"] {
            let command = try XCTUnwrap(commands.first { $0.action == Selector(action) })
            XCTAssertNil(command.target, "Editing must go to the focused text view")
        }
    }

    @MainActor func testStandardEditingAndCloseShortcutsArePreserved() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let menu = ApplicationMenu.make(delegate: delegate)
        let commands = menu.items.flatMap { $0.submenu?.items ?? [] }
        for (action, key, modifiers) in [
            ("performClose:", "w", NSEvent.ModifierFlags.command),
            ("cut:", "x", .command), ("copy:", "c", .command), ("paste:", "v", .command),
            ("selectAll:", "a", .command), ("undo:", "z", .command),
            ("redo:", "z", [.command, .shift])
        ] {
            let command = try XCTUnwrap(commands.first { $0.action == Selector(action) })
            XCTAssertEqual(command.keyEquivalent, key)
            XCTAssertEqual(command.keyEquivalentModifierMask, modifiers)
        }
    }
}
