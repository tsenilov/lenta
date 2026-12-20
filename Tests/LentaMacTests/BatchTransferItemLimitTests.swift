import XCTest
import AppKit
import LentaCore
@testable import Lenta

final class BatchTransferItemLimitTests: XCTestCase {
    @MainActor private func withBatch(
        sourceItemCount: Int,
        check: (AppModel, NSPasteboard, [Clip], [Clip], String) throws -> Void
    ) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let previousDragIDs = ClipReference.localDragIDs
        defer {
            ClipReference.localDragIDs = previousDragIDs
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board)
        let start = Date().addingTimeInterval(-60)
        var expectedByID: [UUID: String] = [:]
        // Keep the card count fixed: only the last card gains one source item.
        for index in 0..<16 {
            let count = index == 15 ? sourceItemCount - 15 * 16 : 16
            let values = (0..<count).map { "card-\(index)-item-\($0)" }
            let additionalItems = values.dropFirst().map { value in
                ClipItem(representations: ["public.utf8-plain-text": Data(value.utf8)], text: value)
            }
            let id = UUID()
            let content = ClipContent(
                kind: .text, text: values[0], source: "Test", deviceName: "Mac",
                copiedAt: start.addingTimeInterval(TimeInterval(index)), fingerprint: id.uuidString,
                representations: ["public.utf8-plain-text": Data(values[0].utf8)],
                additionalItems: additionalItems
            )
            expectedByID[id] = values.joined(separator: "\n")
            model.change(.insert(content), clip: id)
        }

        let visible = model.clips
        XCTAssertEqual(visible.count, 16)
        XCTAssertTrue(visible.allSatisfy { $0.content?.value.isComposite == true })
        XCTAssertEqual(visible.reduce(0) { $0 + ($1.content?.value.items.count ?? 0) }, sourceItemCount)
        let expected = try visible.map { try XCTUnwrap(expectedByID[$0.id]) }.joined(separator: "\n\n")
        model.markAll()
        let selected = model.clipsForSelectedPaste
        let dragged = model.clipsForDrag(try XCTUnwrap(visible.last))
        XCTAssertEqual(selected.map(\.id), visible.map(\.id))
        XCTAssertEqual(dragged.map(\.id), visible.map(\.id))
        try check(model, board, selected, dragged, expected)
    }

    @MainActor func test256SourceItemsPreserveCardAndItemOrderForCopyPlainTextAndDrag() throws {
        try withBatch(sourceItemCount: 256) { model, board, selected, dragged, expected in
            for plain in [false, true] {
                let items = try ClipboardTransfer.pasteboardItems(selected, plain: plain)
                XCTAssertEqual(items.count, 1)
                XCTAssertEqual(items.first?.string(forType: .string), expected)

                board.clearContents()
                XCTAssertTrue(board.setString("Before copy", forType: .string))
                XCTAssertTrue(model.copyRecords(selected, plain: plain))
                XCTAssertEqual(board.pasteboardItems?.count, 1)
                XCTAssertEqual(board.string(forType: .string), expected)
            }

            let items = try ClipboardTransfer.dragItems(dragged)
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items.first?.string(forType: .string), expected)
            XCTAssertEqual(ClipReference.read(items: items), selected.map(\.id))
            XCTAssertEqual(ClipReference.localDragIDs, selected.map(\.id))
        }
    }

    @MainActor func test257SourceItemsRejectCopyPlainTextAndDragBeforeChangingPasteboard() throws {
        try withBatch(sourceItemCount: 257) { model, board, selected, dragged, _ in
            board.clearContents()
            XCTAssertTrue(board.setString("Keep existing clipboard", forType: .string))
            let changeCount = board.changeCount
            for plain in [false, true] {
                XCTAssertThrowsError(try ClipboardTransfer.pasteboardItems(selected, plain: plain))
                XCTAssertFalse(model.copyRecords(selected, plain: plain))
                XCTAssertEqual(board.changeCount, changeCount)
                XCTAssertEqual(board.string(forType: .string), "Keep existing clipboard")
            }

            ClipReference.localDragIDs = []
            XCTAssertThrowsError(try ClipboardTransfer.dragItems(dragged))
            XCTAssertTrue(ClipReference.localDragIDs.isEmpty)
            XCTAssertEqual(board.changeCount, changeCount)
            XCTAssertEqual(board.string(forType: .string), "Keep existing clipboard")
        }
    }
}
