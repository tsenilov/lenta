import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class MarkedPasteSequenceTests: XCTestCase {
    @MainActor private func withSelection(_ body: @MainActor (AppModel, NSPasteboard, [UUID]) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let suite = "org.lenta.selection." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "selection", settingsDefaults: defaults)
        model.paused = false
        for text in ["Name", "Order", "Address", "Other"] {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
            model.capture(sourceApplication: nil)
        }
        let cards = model.clips.filter { $0.content?.value.text != "Other" }.map(\.id)
        guard cards.count == 3 else { return XCTFail("Expected three selectable cards, got \(cards.count)") }
        model.marked = Set(cards.reversed())
        try await body(model, board, cards)
    }

    @MainActor func testStartingDoesNotWriteClipboardAndChangesToHistoryDoNotReorderSelection() async throws {
        try await withSelection { model, board, cards in
            let count = board.changeCount
            model.startMarkedSequence()
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(model.marked, Set(cards))
            XCTAssertEqual(model.sequenceTotal, 3)
            XCTAssertEqual(model.nextMarkedCardID, cards.first)
            model.marked = []
            XCTAssertTrue(model.change(.touch(Date().addingTimeInterval(60)), clip: cards[2]))
            let first = try XCTUnwrap(model.prepareNextSequenceEntry())
            XCTAssertEqual(first.clipID, cards[0])
            XCTAssertTrue(model.copy(try XCTUnwrap(model.nextSequenceClip)))
            model.capture(sourceApplication: nil)
            XCTAssertEqual(model.prepareNextSequenceEntry(), first)
            XCTAssertTrue(model.change(.delete, clip: cards[1]))
            model.finishSequenceEntry(first.id)
            XCTAssertEqual(model.nextMarkedCardID, cards[2])
            let last = try XCTUnwrap(model.prepareNextSequenceEntry())
            XCTAssertEqual(last.clipID, cards[2])
            model.finishSequenceEntry(last.id)
            XCTAssertNil(model.prepareNextSequenceEntry())
            XCTAssertNil(model.nextMarkedCardID)
        }
    }

    @MainActor func testExternalCopyCapturedByHotkeyRequiresFreshCommand() async throws {
        try await withSelection { model, board, _ in
            model.startMarkedSequence()
            let selection = try XCTUnwrap(model.sequenceSelectionID)
            let before = board.changeCount
            XCTAssertTrue(model.sequenceRequestIsCurrent(selectionID: selection, changeCount: before))
            board.clearContents()
            XCTAssertTrue(board.setString("New copy", forType: .string))
            XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: selection, changeCount: before))
            let atHotkey = board.changeCount
            await model.captureAsync(sourceApplication: nil)
            XCTAssertNil(model.sequenceSelectionID)
            XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: selection, changeCount: atHotkey))
            XCTAssertTrue(model.sequenceRequestIsCurrent(selectionID: nil, changeCount: atHotkey))
            XCTAssertNotNil(model.prepareNextSequenceEntry())
            XCTAssertEqual(model.nextSequenceClip?.content?.value.text, "New copy")
            XCTAssertNil(model.nextMarkedCardID)
        }
    }

    @MainActor func testStaleWritePreservesExternalCopyAndDoesNotAdvanceQueue() async throws {
        try await withSelection { model, board, _ in
            model.startMarkedSequence()
            let entry = try XCTUnwrap(model.prepareNextSequenceEntry())
            let card = try XCTUnwrap(model.nextSequenceClip)
            let before = board.changeCount
            board.clearContents()
            XCTAssertTrue(board.setString("New copy", forType: .string))
            let external = board.changeCount
            XCTAssertNil(model.writeRecords([card], plain: false, background: false, separator: "\n",
                                            expectedChangeCount: before))
            XCTAssertEqual(board.changeCount, external)
            XCTAssertEqual(board.string(forType: .string), "New copy")
            XCTAssertEqual(model.prepareNextSequenceEntry(), entry)
            let sent = try XCTUnwrap(model.writeRecords([card], plain: false, background: false, separator: "\n",
                                                        expectedChangeCount: external))
            XCTAssertEqual(sent, board.changeCount)
            board.clearContents()
            XCTAssertNotEqual(sent, board.changeCount)
            XCTAssertNil(model.sequenceSelectionID)
        }
    }

    @MainActor func testInternalCopyDoesNotHideExternalChangeBetweenCapturePolls() async throws {
        try await withSelection { model, board, _ in
            model.startMarkedSequence()
            let card = try XCTUnwrap(model.nextSequenceClip)
            XCTAssertTrue(model.copy(card))
            XCTAssertNotNil(model.sequenceSelectionID)
            let previous = Set(model.replica.clips.keys)
            board.clearContents()
            XCTAssertTrue(board.setString("Ignored", forType: .string))
            XCTAssertTrue(board.setString("1", forType: .init("org.nspasteboard.ConcealedType")))
            XCTAssertTrue(model.copy(card))
            XCTAssertNil(model.sequenceSelectionID)
            XCTAssertEqual(model.sequenceRemaining, 0)
            model.capture(sourceApplication: nil)
            XCTAssertEqual(Set(model.replica.clips.keys), previous)
        }
    }

    @MainActor func testPrivateOrPausedCopyInvalidatesManualQueueWithoutRecording() async throws {
        try await withSelection { model, board, _ in
            let previous = Set(model.replica.clips.keys)
            for mode in ["paused", "concealed", "excluded"] {
                model.paused = mode == "paused"
                model.excludedApps = mode == "excluded" ? "example.excluded" : ""
                model.startMarkedSequence()
                let id = try XCTUnwrap(model.sequenceSelectionID)
                board.clearContents()
                XCTAssertTrue(board.setString("Ignored", forType: .string))
                if mode == "concealed" {
                    XCTAssertTrue(board.setString("1", forType: .init("org.nspasteboard.ConcealedType")))
                }
                let revision = board.changeCount
                XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: id, changeCount: revision))
                await model.captureAsync(sourceApplication: nil)
                XCTAssertNil(model.sequenceSelectionID)
                XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: id, changeCount: revision))
                XCTAssertEqual(model.sequenceRemaining, 0)
                XCTAssertEqual(Set(model.replica.clips.keys), previous)
                XCTAssertEqual(board.changeCount, revision)
            }
        }
    }

    @MainActor func testCancelAndReplaceRejectCommandsAlreadyInProgress() async throws {
        try await withSelection { model, board, _ in
            let count = board.changeCount
            model.startMarkedSequence()
            XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: nil, changeCount: count))
            let original = try XCTUnwrap(model.sequenceSelectionID)
            model.startMarkedSequence()
            XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: original, changeCount: count))
            let replacement = try XCTUnwrap(model.sequenceSelectionID)
            model.restartPasteSequence()
            XCTAssertFalse(model.sequenceRequestIsCurrent(selectionID: replacement, changeCount: count))
            XCTAssertEqual(model.sequenceRemaining, 0)
        }
    }
}
