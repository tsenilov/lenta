import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class DuplicateGroupTests: XCTestCase {
    typealias Group = HistoryStorage.DuplicateGroup

    func testExactLocalContentOnlyAndNewestSurvives() async throws {
        var local = Replica(device: "mac"), remote = Replica(device: "other")
        let older = UUID(), newer = UUID()
        var card = CardText.content("same", device: "Test")
        local.make(.insert(card), clipID: older)
        card.copiedAt.addTimeInterval(1)
        local.make(.insert(card), clipID: newer)
        remote.make(.insert(card), clipID: UUID())
        let groups = try await Group.scan(remote.visible + local.visible, device: "mac", protectedIDs: [])
        XCTAssertEqual(groups.map(\.id), [newer])
        XCTAssertEqual(groups.first?.copies.map(\.id), [older])
        card.representations["public.rtf"] = Data([1])
        local.make(.insert(card), clipID: UUID())
        let ambiguous = try await Group.scan(local.visible, device: "mac", protectedIDs: [])
        XCTAssertTrue(ambiguous.isEmpty)
    }

    @MainActor private func history(_ body: (AppModel, [UUID]) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
        let ids = (0..<5).map { _ in UUID() }
        for id in ids {
            XCTAssertTrue(model.change(.insert(CardText.content("same", device: "fixture")), clip: id))
        }
        try await body(model, ids)
        await model.waitForPendingEdits()
    }

    @MainActor func testMergeProtectsSavedCardsAndUsesRecoverableTrash() async throws {
        try await history { model, ids in
            try model.setPinned(ids[0], true)
            XCTAssertTrue(model.change(.favorite(true), clip: ids[1]))
            XCTAssertTrue(model.change(.title("Name"), clip: ids[2]))
            XCTAssertTrue(model.change(.collection("Folder"), clip: ids[3]))
            let groups = try await Group.scan(model.replica.visible, device: model.deviceID, protectedIDs: [ids[0]])
            let group = try XCTUnwrap(groups.first)
            XCTAssertEqual(group.copies.map(\.id), [ids[4]])
            model.mergeDuplicates(group)
            await model.waitForPendingEdits()
            XCTAssertEqual(Set(model.replica.visible.map(\.id)), Set(ids.prefix(4)))
            let items = try await model.trashItems()
            XCTAssertEqual(items.map(\.originalID), [ids[4]])
            model.restoreTrash(try XCTUnwrap(items.first))
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.visible.count, 5)
        }
    }

    @MainActor func testDeliveryAfterConfirmationProtectsInboxIdentity() async throws {
        try await history { model, _ in
            let groups = try await Group.scan(model.replica.visible, device: model.deviceID, protectedIDs: [])
            let group = try XCTUnwrap(groups.first)
            let sent = try XCTUnwrap(group.copies.first).id
            try model.updateOrganization(.send(sent, "remote"))
            model.mergeDuplicates(group)
            await model.waitForPendingEdits()
            XCTAssertEqual(Set(model.replica.visible.map(\.id)), [sent, group.id])
            XCTAssertTrue(model.collectionCatalog.organization?.duplicateProtections.contains(sent) == true)
        }
    }

    @MainActor func testStaleConfirmationCannotRemoveNewlySavedCopyOrLastCard() async throws {
        try await history { model, _ in
            let groups = try await Group.scan(model.replica.visible, device: model.deviceID, protectedIDs: [])
            let group = try XCTUnwrap(groups.first)
            let saved = try XCTUnwrap(group.copies.first).id
            try model.setPinned(saved, true)
            let renamed = group.copies[1].id
            XCTAssertTrue(model.change(.title("keep"), clip: renamed))
            model.mergeDuplicates(group)
            await model.waitForPendingEdits()
            XCTAssertEqual(Set(model.replica.visible.map(\.id)), [saved, renamed, group.id])
            try model.setPinned(saved, false)
            let next = try await Group.scan(model.replica.visible, device: model.deviceID, protectedIDs: [])
            let pending = try XCTUnwrap(next.first)
            model.requestChange(.delete, clip: pending.id)
            model.mergeDuplicates(pending)
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.visible.count, 2)
        }
    }
}
