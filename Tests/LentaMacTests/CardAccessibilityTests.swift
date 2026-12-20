import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class CardAccessibilityTests: XCTestCase {
    @MainActor func testExplicitMarkStartsWithFocusedCardAndTogglesIndividually() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); board.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "selection")
        let first = UUID(), second = UUID()
        for id in [first, second] {
            let content = ClipContent(kind: .text, text: id.uuidString, source: "fixture",
                                      deviceName: "test", fingerprint: id.uuidString)
            model.change(.insert(content), clip: id)
        }
        model.selectCard(first)
        model.toggleCardMark(second)
        XCTAssertEqual(model.marked, [second])
        XCTAssertEqual(model.focusedClip?.id, second)
        model.selectCard(first)
        model.toggleCardMark(first)
        XCTAssertEqual(model.marked, [first])
        model.toggleCardMark(second)
        XCTAssertEqual(model.marked, [first, second])
        model.toggleCardMark(first)
        XCTAssertEqual(model.marked, [second])
        XCTAssertEqual(model.focusedClip?.id, second)
        model.toggleCardMark(second)
        XCTAssertTrue(model.marked.isEmpty)
    }

    @MainActor func testPreviewRestoresSameSearchOnlyForUnchangedTarget() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Requires a screen") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); board.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let panel = QuickSearchPanel()
        defer { panel.dismiss() }
        let target = UUID()
        panel.show(on: screen, model: model) { _ in XCTFail("Preview must not paste") }
        let host = try XCTUnwrap(panel.contentView)
        panel.suspendForPreview(target: target)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(panel.contentView === host)
        panel.resumeAfterPreview(target: target, targetValid: true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.contentView === host)
        panel.suspendForPreview(target: target)
        panel.resumeAfterPreview(target: UUID(), targetValid: true)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
        panel.show(on: screen, model: model) { _ in XCTFail("Preview must not paste") }
        panel.suspendForPreview(target: target)
        panel.resumeAfterPreview(target: target, targetValid: false)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
    }

    @MainActor func testCopyPreservesFullErrorAndMarksItInternal() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let message = String(repeating: "Ошибка 🧩\n", count: 1000) + "end"
        XCTAssertTrue(ErrorBanner.copy(message, to: board))
        XCTAssertEqual(board.string(forType: .string), message)
        XCTAssertEqual(board.string(forType: .init("org.lenta.internal")), "1")
    }
}
