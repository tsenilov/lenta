import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewClipboardTests: XCTestCase {
    @MainActor func testNativeCutCopyAndReopeningDoNotRecordOrDiscardAnEdit() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        model.paused = false
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let original = try XCTUnwrap(model.replica.clips[id])
        let controller = QuickPreviewController()
        var returns = 0
        controller.show(original, model: model, paste: { _, _ in XCTFail() }, onClose: { returns += 1 })
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(120))
        let text = try XCTUnwrap(window.firstResponder as? PreviewEditorTextView)
        text.insertText("Draft text", replacementRange: text.fullRange)
        controller.show(original, model: model, paste: { _, _ in XCTFail() })
        XCTAssertTrue(window.firstResponder === text)
        XCTAssertEqual(text.string, "Draft text")
        text.setSelectedRange(NSRange(location: 0, length: 5))
        text.copy(nil)
        XCTAssertEqual(board.string(forType: .string), "Draft")
        XCTAssertNil(CardText.readText(board))
        XCTAssertEqual(board.string(forType: .init("org.lenta.internal")), "1")
        text.cut(nil)
        XCTAssertEqual(text.string, " text")
        XCTAssertEqual(board.string(forType: .string), "Draft")
        XCTAssertNil(CardText.readText(board))
        await model.waitForPendingEdits()
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.replica.clips.count, 1)
        XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "Original")
        XCTAssertTrue(model.change(.delete, clip: id))
        let previous = board.changeCount
        text.selectAll(nil)
        text.cut(nil)
        XCTAssertEqual(text.string, " text")
        XCTAssertEqual(board.changeCount, previous)
        window.close()
        XCTAssertEqual(returns, 1)
    }
}
