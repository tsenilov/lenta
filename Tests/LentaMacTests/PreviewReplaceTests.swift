import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewReplaceTests: XCTestCase {
    @MainActor private func draft(_ text: String, query: String) async throws -> PreviewTextDraft {
        var replica = Replica(device: "preview")
        let id = UUID()
        replica.make(.insert(CardText.content(text, device: "test")), clipID: id)
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(replica.clips[id])))
        draft.find.show(replacing: true)
        draft.find.query = query
        try await waitForMatches(draft.find)
        return draft
    }

    @MainActor private func waitForMatches(_ find: PreviewFind) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while find.matches.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(find.matches.isEmpty)
    }

    @MainActor func testSingleAdvancesPastReplacementAndSendsWholeDraft() async throws {
        let draft = try await draft("🍵 А а А", query: "а")
        defer { draft.invalidate() }
        draft.editor.setSelectedRange(NSRange(location: 0, length: 2))
        draft.find.step(backwards: false)
        draft.find.replacement = "а🍎"
        draft.find.replace(all: false)
        try await waitForMatches(draft.find)
        XCTAssertEqual(draft.find.index, 2)
        XCTAssertFalse(draft.hasSelection)
        XCTAssertTrue(draft.hasChanges)
        var delivered: String?
        draft.send { value, plain in
            XCTAssertTrue(plain)
            delivered = value.content?.value.text
        }
        XCTAssertEqual(delivered, "🍵 А а🍎 А")
    }

    @MainActor func testAllDeletesLiterallyAndUndoesAsOneEdit() async throws {
        let draft = try await draft("a[.]b[.]c", query: "[.]")
        defer { draft.invalidate() }
        draft.find.replace(all: true)
        XCTAssertEqual(draft.editor.string, "abc")
        draft.editor.undoManager?.undo()
        XCTAssertFalse(draft.hasChanges)
        XCTAssertEqual(draft.editor.string, "a[.]b[.]c")
        draft.editor.undoManager?.redo()
        XCTAssertEqual(draft.editor.string, "abc")
    }

    @MainActor func testNoPartialOrOversizedOrStaleReplacement() async throws {
        let dense = String(repeating: "x", count: PreviewFind.matchLimit + 1)
        let draft = try await draft(dense, query: "x")
        defer { draft.invalidate() }
        draft.find.replacement = "y"
        draft.find.replace(all: true)
        XCTAssertEqual(draft.editor.string, dense)
        draft.find.replacement = String(repeating: "я", count: OperationCodec.maximumTextBytes / 2)
        draft.find.replace(all: false)
        XCTAssertNotNil(draft.find.replacementError)
        XCTAssertEqual(draft.editor.string, dense)
        draft.editor.string = "new"
        draft.find.replacement = "z"
        draft.find.replace(all: false)
        XCTAssertEqual(draft.editor.string, "new")
    }
}
