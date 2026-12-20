import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class SmartCollectionConflictTests: XCTestCase {
    @MainActor func testMenuSnapshotCannotReplaceOrReviveARuleBeforeEditorOpens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "local", updateChannelEnabled: false)
        model.query = "train"
        model.beginSmartCollection(name: "Travel")
        let original = try XCTUnwrap(model.editingRule)
        XCTAssertNil(model.ruleConflict(for: original.id))
        try model.saveRule(original)
        model.editingRule = nil
        XCTAssertEqual(model.selectedRule, original)

        var current = original
        current.query = "bus"
        try model.updateOrganization(.save(current))
        model.editingRule = original
        XCTAssertEqual(model.ruleConflict(for: original.id), .changed)
        XCTAssertThrowsError(try model.saveRule(original))
        XCTAssertEqual(model.selectedRule, current)

        model.editingRule = nil
        try model.removeRule(current)
        model.editingRule = current
        XCTAssertEqual(model.ruleConflict(for: current.id), .deleted)
        XCTAssertThrowsError(try model.saveRule(current))
        XCTAssertNil(model.smartCollection(in: current.destination))
        var copy = current
        copy.name = "New trips"
        try model.saveRule(copy, asCopy: true)
        XCTAssertNotEqual(model.selectedRule?.id, current.id)
        XCTAssertEqual(model.selectedRule?.name, copy.name)
    }

    @MainActor func testReceivedChangesProtectOnlyTheOpenRule() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let left = AppModel(testDirectory: root.appendingPathComponent("left"), pasteboard: board, deviceID: "left")
        let right = AppModel(testDirectory: root.appendingPathComponent("right"), pasteboard: board, deviceID: "right")
        let cloud = AccountCloud()
        for model in [left, right] {
            model.auth.connected = true
            model.provider = cloud
        }
        let rule = SmartCollection(name: "Travel", query: "train", filter: ClipFilter())
        var neighbor = SmartCollection(name: "Other", query: "boat", filter: ClipFilter())
        try left.saveRule(rule)
        try left.saveRule(neighbor)
        left.editingRule = rule
        var draft = rule
        draft.query = " plane "
        await left.synchronize()
        await right.synchronize()
        XCTAssertEqual(right.smartCollection(in: rule.destination), rule)

        neighbor.query = "ferry"
        try right.saveRule(neighbor)
        await right.synchronize()
        await left.synchronize()
        XCTAssertEqual(left.smartCollection(in: neighbor.destination), neighbor)
        XCTAssertNil(left.ruleConflict(for: rule.id))

        var remote = rule
        remote.query = "bus"
        try right.saveRule(remote)
        await right.synchronize()
        await left.synchronize()
        XCTAssertEqual(left.ruleConflict(for: rule.id), .changed)
        XCTAssertThrowsError(try left.saveRule(draft))
        XCTAssertThrowsError(try left.saveRule(draft, asCopy: true))
        draft.name = " Other "
        XCTAssertThrowsError(try left.saveRule(draft, asCopy: true))
        draft.name = "  My trips  "
        try left.saveRule(draft, asCopy: true)
        let copy = try XCTUnwrap(left.selectedRule)
        XCTAssertNotEqual(copy.id, rule.id)
        XCTAssertEqual(copy.name, "My trips")
        XCTAssertEqual(copy.query, draft.query)
        XCTAssertEqual(left.smartCollection(in: rule.destination), remote)

        left.editingRule = remote
        XCTAssertNil(left.ruleConflict(for: rule.id))
        await left.synchronize()
        await right.synchronize()
        XCTAssertEqual(right.smartCollection(in: copy.destination), copy)
        try right.saveRule(remote) // Same content, new version.
        await right.synchronize()
        await left.synchronize()
        XCTAssertEqual(left.ruleConflict(for: rule.id), .changed)

        try right.removeRule(remote)
        await right.synchronize()
        await left.synchronize()
        XCTAssertEqual(left.ruleConflict(for: rule.id), .deleted)
        XCTAssertThrowsError(try left.saveRule(draft))
        draft.name = " Travel "
        XCTAssertThrowsError(try left.saveRule(draft, asCopy: true))
        draft.name = "Flights"
        try left.saveRule(draft, asCopy: true)
        XCTAssertNil(left.smartCollection(in: rule.destination))
        XCTAssertEqual(left.selectedRule?.name, "Flights")
        XCTAssertNotEqual(left.selectedRule?.id, rule.id)
    }

    @MainActor func testTrimBeforeValidationAndCollisionChecksWithoutRewritingLegacyNames() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "local")
        try model.createCollection("Folder")
        var legacy = SmartCollection(name: "Old", query: "train", filter: ClipFilter())
        legacy.name = " Old "
        try model.updateOrganization(.save(legacy))
        var draft = SmartCollection(name: "", query: "plane", filter: ClipFilter())
        for name in [" Folder ", "\tOld ", "   "] {
            draft.name = name
            XCTAssertThrowsError(try model.saveRule(draft))
        }
        draft.name = String(repeating: " ", count: 260) + "New  name\n"
        try model.saveRule(draft)
        XCTAssertEqual(model.selectedRule?.name, "New  name")
        XCTAssertEqual(model.smartCollection(in: legacy.destination), legacy)
    }
}
