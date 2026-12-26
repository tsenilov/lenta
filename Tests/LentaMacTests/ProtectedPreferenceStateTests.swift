import XCTest
import LentaCore
@testable import Lenta

final class ProtectedPreferenceStateTests: XCTestCase {
    private typealias State = ProtectedPreferenceState
    private let a = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private let b = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!

    private func baseline() throws -> SharedPreferences {
        let json = """
        {"theme":"system","interfaceLanguage":"system","panelPercent":35,"sidebarWidth":200,
        "sidebarCollapsed":false,"hotCorner":"off","cornerDelay":200,"cornerOption":false,
        "mouseReverse":false,"mouseSmooth":true,"mouseResponse":0.1,"mouseSpeed":1,
        "mouseMinimumStep":0,"mouseExcluded":"legacy.mouse","excludedApps":"legacy.app",
        "shortcuts":{},"keepDuplicates":false,"collectionsByName":false,"automaticUpdates":true}
        """
        return try JSONDecoder().decode(SharedPreferences.self, from: Data(json.utf8))
    }

    private func reopen<T: Codable>(_ state: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(state))
    }

    private func edit(_ author: UUID, _ body: (inout SharedPreferences) -> Void) throws -> State.Payload {
        var value = try baseline()
        var state = try State(author: author, initial: value)
        body(&value)
        try state.capture(from: value)
        return try reopen(XCTUnwrap(state.payload))
    }

    func testCrashBeforeOrAfterApplyNeverEchoesForeignSettings() throws {
        let value = try baseline()
        var receiver = try State(author: b, initial: value)
        try receiver.capture(from: value)
        XCTAssertNil(receiver.payload)
        let incoming = try edit(a) {
            $0.panelPercent = 43
            $0.theme = .eleven
            $0.excludedApps += "\nprivate.app"
            $0.mouseExcluded += "\nprivate.mouse"
        }
        try receiver.merge(incoming, from: a)
        receiver = try reopen(receiver)
        let target = try XCTUnwrap(receiver.pendingApply)
        XCTAssertEqual(target.panelPercent, 43)
        XCTAssertThrowsError(try receiver.capture(from: value))
        XCTAssertThrowsError(try receiver.didApply(value))
        receiver = try reopen(receiver)
        XCTAssertEqual(receiver.pendingApply, target)
        XCTAssertThrowsError(try receiver.capture(from: target))
        try receiver.didApply(target)
        try receiver.capture(from: target)
        try receiver.merge(incoming, from: a)
        XCTAssertNil(receiver.pendingApply)
        XCTAssertNil(receiver.payload)
        var local = target
        local.sidebarWidth = 222
        local.excludedApps += "\nlocal.app"
        local.mouseExcluded += "\nlocal.mouse"
        try receiver.capture(from: local)
        let outgoing = try XCTUnwrap(receiver.payload)
        XCTAssertEqual(outgoing.revision, 2)
        let bytes = String(decoding: try JSONEncoder().encode(outgoing), as: UTF8.self)
        for token in ["private", "legacy", "eleven", "panel", a.uuidString] { XCTAssertFalse(bytes.contains(token)) }
        var third = try State(author: UUID(), initial: value)
        try third.merge(outgoing, from: b)
        let seen = try XCTUnwrap(third.pendingApply)
        XCTAssertEqual(seen.theme, .system)
        XCTAssertEqual(seen.panelPercent, 35)
        XCTAssertEqual(seen.sidebarWidth, 222)
        XCTAssertEqual(seen.excludedApps, "legacy.app\nlocal.app")
        XCTAssertEqual(seen.mouseExcluded, "legacy.mouse\nlocal.mouse")
    }

    func testIndependentFieldsTieBreakAndReplayedRemoval() throws {
        let left = try edit(a) { $0.panelPercent = 36; $0.sidebarCollapsed = true; $0.excludedApps = "" }
        let right = try edit(b) { $0.panelPercent = 37; $0.mouseSpeed = 2; $0.excludedApps += "\npeer" }
        let baseline = try baseline()
        var first = try State(author: UUID(), initial: baseline)
        var second = first
        try first.merge(left, from: a)
        try first.merge(right, from: b)
        try second.merge(right, from: b)
        try second.merge(left, from: a)
        XCTAssertEqual(first, second)
        let value = try XCTUnwrap(first.pendingApply)
        XCTAssertEqual(value.panelPercent, 37)
        XCTAssertEqual(value.mouseSpeed, 2)
        XCTAssertTrue(value.sidebarCollapsed)
        XCTAssertEqual(value.excludedApps, "peer")
        try first.didApply(value)
        var local = value
        local.excludedApps = "legacy.app\npeer"
        try first.capture(from: local)
        let saved = first
        try first.merge(left, from: a)
        XCTAssertEqual(first, saved)
    }

    func testRejectsWrongAuthorConflictsAndInvalidValuesAtomically() throws {
        var state = try State(author: b, initial: baseline())
        let first = try edit(a) { $0.panelPercent = 38 }
        XCTAssertThrowsError(try state.merge(first, from: UUID()))
        try state.merge(first, from: a)
        let saved = state
        let different = try edit(a) { $0.panelPercent = 39 }
        XCTAssertThrowsError(try state.merge(different, from: a))
        let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
        let other = json.replacingOccurrences(of: "38", with: "88")
        XCTAssertNotEqual(json, other)
        let invalid = try JSONDecoder().decode(State.Payload.self, from: Data(other.utf8))
        var fresh = try State(author: b, initial: baseline())
        XCTAssertThrowsError(try fresh.merge(invalid, from: a))
        XCTAssertNil(fresh.pendingApply)
        XCTAssertEqual(state, saved)
    }

    func testShortcutAndListEditsDoNotResendUntouchedEntries() throws {
        let incoming = try edit(a) {
            $0.shortcuts["preview"] = KeyBinding(code: 15, modifiers: 0, key: "R")
            $0.mouseExcluded += "\nprivate.other"
        }
        var state = try State(author: b, initial: baseline())
        try state.merge(incoming, from: a)
        var current = try XCTUnwrap(state.pendingApply)
        try state.didApply(current)
        current.mouseExcluded = "private.other\nlegacy.mouse"
        try state.capture(from: current)
        XCTAssertNil(state.payload)
        current.shortcuts["paste"] = KeyBinding(code: 17, modifiers: 0, key: "T")
        current.mouseExcluded = "private.other"
        try state.capture(from: current)
        let bytes = String(decoding: try JSONEncoder().encode(XCTUnwrap(state.payload)), as: UTF8.self)
        XCTAssertFalse(bytes.contains("preview"))
        XCTAssertFalse(bytes.contains("private.other"))
        XCTAssertTrue(bytes.contains("legacy.mouse"))
        XCTAssertTrue(bytes.contains("key.paste"))
    }

    func testRebaseAfterArchiveAndReplayNeverPublishesImportedValues() throws {
        var state = try State(author: b, initial: baseline())
        let received = try edit(a) { $0.panelPercent = 40; $0.excludedApps += "\nremote.id" }
        try state.merge(received, from: a)
        var value = try XCTUnwrap(state.pendingApply)
        XCTAssertThrowsError(try state.rebase(from: value))
        try state.didApply(value)
        value.panelPercent = 49
        value.excludedApps = "archive.only"
        value.mouseExcluded = "archive.mouse"
        value.theme = .goldenGate
        try state.rebase(from: value)
        state = try reopen(state)
        try state.merge(received, from: a)
        XCTAssertNil(state.pendingApply)
        try state.capture(from: value)
        XCTAssertNil(state.payload)
        value.mouseSpeed = 2.5
        try state.capture(from: value)
        let encoded = String(decoding: try JSONEncoder().encode(XCTUnwrap(state.payload)), as: UTF8.self)
        XCTAssertFalse(encoded.contains("archive"))
        XCTAssertFalse(encoded.contains("panel"))
        XCTAssertFalse(encoded.contains("theme"))
        XCTAssertEqual(try state.backupProjection().mouseSpeed, 2.5)
        XCTAssertEqual(try state.backupProjection().excludedApps, "")
    }

    func testBackupProjectionIgnoresRemoteAndSupersededLocalValues() throws {
        let initial = try baseline()
        var state = try State(author: a, initial: initial)
        var local = initial
        local.panelPercent = 39
        local.mouseSpeed = 2
        local.excludedApps += "\nlocal.app"
        local.mouseExcluded += "\nlocal.mouse"
        try state.capture(from: local)
        let received = try edit(b) {
            $0.panelPercent = 44
            $0.theme = .eleven
            $0.excludedApps += "\nprivate.app"
            $0.mouseExcluded += "\nprivate.mouse"
        }
        try state.merge(received, from: b)
        XCTAssertThrowsError(try state.backupProjection())
        try state.didApply(XCTUnwrap(state.pendingApply))
        let snapshot = try state.backupProjection()
        let fixed = try State(author: b, initial: initial).backupProjection()
        XCTAssertEqual(snapshot.deviceName, "Mac")
        XCTAssertEqual(snapshot.panelPercent, fixed.panelPercent)
        XCTAssertEqual(snapshot.theme, fixed.theme)
        XCTAssertEqual(snapshot.mouseSpeed, 2)
        XCTAssertEqual(snapshot.excludedApps, "local.app")
        XCTAssertEqual(snapshot.mouseExcluded, "local.mouse")
        XCTAssertTrue(snapshot.shortcuts.isEmpty && snapshot.cardOrders.isEmpty && snapshot.chronologicalSections.isEmpty)
        XCTAssertNil(snapshot.mouseApplicationProfiles)
        XCTAssertFalse(snapshot.mouseEnabled)
        XCTAssertEqual(try snapshot.data(), try reopen(state).backupProjection().data())
        let text = String(decoding: try snapshot.data(), as: UTF8.self)
        for token in ["private", "legacy", "eleven", "origin", b.uuidString] { XCTAssertFalse(text.contains(token)) }
    }
}
