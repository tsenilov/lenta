import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewMatchTests: XCTestCase {
    func testRangeUsesTheFullBodyAndUTF16RatherThanTheClippedExcerpt() throws {
        let term = "👩🏽‍💻 " + String(repeating: "я", count: 60)
        let text = "🍵\n" + term + " tail"
        let range = try XCTUnwrap(SearchMatch.previewRange(in: text, query: "  " + term + "\n"))
        XCTAssertEqual(range, NSRange(location: 3, length: term.utf16.count))
        XCTAssertNil(SearchMatch.previewRange(in: text, query: "  "))
        XCTAssertNil(SearchMatch.previewRange(in: text, query: "Finder"))
    }

    @MainActor func testLateMatchIsVisibleAndCommandReturnDeliversWholeCard() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires a screen") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let itinerary = """
        План поездки   /   Берлин
        12 мая   ·   Суббота

        08:45    Прибытие на центральный вокзал
        09:30    Завтрак у реки
        11:00    Прогулка по Музейному острову
        13:15    Встреча у старой галереи

        Билеты на вечерний поезд
        ICE 714    ·    вагон 8    ·    место 21
        Отправление с платформы 4

        """
        let prefix = String(repeating: "Заметки к маршруту\n", count: 300) + "\n" + itinerary + "\n👋🏾 "
        let text = prefix + "Привет, мир!\n\n" + itinerary
        XCTAssertGreaterThan(prefix.utf16.count, 5_600)
        let hit = NSRange(location: prefix.utf16.count, length: "Привет".utf16.count)
        let id = UUID()
        let content = CardText.content(text, device: "test")
        XCTAssertTrue(model.change(.insert(content), clip: id))
        let original = try XCTUnwrap(model.replica.clips[id])
        let query = try XCTUnwrap(SearchLayout.alternative(for: "ghbdtn"))
        let controller = QuickPreviewController()
        let revision = board.changeCount
        var delivered: Clip?
        controller.show(original, model: model, searchQuery: query, paste: { item, plain in
            XCTAssertFalse(plain)
            delivered = item
        })
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { window.close() }
        let editor = try XCTUnwrap(window.firstResponder as? PreviewEditorTextView)
        let layout = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        var painted = NSRange()
        for _ in 0..<100 {
            if layout.temporaryAttribute(.backgroundColor, atCharacterIndex: hit.location, effectiveRange: &painted) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(painted, hit)
        let glyphs = layout.glyphRange(forCharacterRange: hit, actualCharacterRange: nil)
        let origin = editor.textContainerOrigin
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        XCTAssertFalse(rect.isEmpty)
        XCTAssertTrue(editor.visibleRect.contains(NSPoint(x: rect.midX, y: rect.midY)))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertFalse(editor.undoManager?.canUndo ?? true)
        XCTAssertEqual(board.changeCount, revision)
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(try XCTUnwrap(window.contentView), name: "preview-match")
        }
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: key))
        for _ in 0..<100 where delivered == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(delivered?.content?.value, original.content?.value)
        XCTAssertEqual(board.changeCount, revision)
        await model.waitForPendingEdits()
    }

    @MainActor func testStaleMatchIsIgnoredAndFindOrEditClearsHighlight() async throws {
        let text = "First second"
        var replica = Replica(device: "preview")
        let id = UUID()
        replica.make(.insert(CardText.content(text, device: "test")), clipID: id)
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(replica.clips[id])))
        defer { draft.invalidate() }
        let layout = try XCTUnwrap(draft.editor.layoutManager)
        func highlighted() -> Bool {
            layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 6, effectiveRange: nil) != nil
        }
        func reveal(current: Bool) async {
            let checked = expectation(description: "Checked the current content version")
            draft.find.revealInitialMatch(in: text, query: "second") {
                checked.fulfill()
                return current
            }
            await fulfillment(of: [checked], timeout: 2)
            XCTAssertEqual(highlighted(), current)
        }

        await reveal(current: false)
        await reveal(current: true)
        draft.find.show()
        XCTAssertFalse(highlighted())
        XCTAssertTrue(draft.find.query.isEmpty)
        XCTAssertTrue(draft.find.matches.isEmpty)
        draft.find.close()

        await reveal(current: true)
        draft.editor.insertText("!", replacementRange: NSRange(location: text.utf16.count, length: 0))
        XCTAssertFalse(highlighted())
    }
}
