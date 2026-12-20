import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewTextDraftTests: XCTestCase {
    private func clip(_ content: ClipContent) throws -> Clip {
        var replica = Replica(device: "preview")
        let id = UUID()
        replica.make(.insert(content), clipID: id)
        return try XCTUnwrap(replica.clips[id])
    }

    @MainActor func testSingleTextLinkAndCodeOnly() throws {
        for kind in ClipKind.allCases {
            let item = ClipContent(kind: kind, text: "example", source: "Fixture", deviceName: "", fingerprint: "one")
            let draft = PreviewTextDraft(try clip(item))
            if [.text, .link, .code].contains(kind) {
                let editor = try XCTUnwrap(draft?.editor)
                XCTAssertTrue(editor.isEditable)
                XCTAssertEqual(editor.string, "example")
                XCTAssertFalse(editor.isAutomaticDashSubstitutionEnabled)
                XCTAssertFalse(editor.isAutomaticQuoteSubstitutionEnabled)
                XCTAssertEqual(editor.isHorizontallyResizable, kind == .code)
            } else { XCTAssertNil(draft) }
        }
        var item = CardText.content("part", device: "test")
        item.additionalItems = [ClipItem(representations: [:], text: "second")]
        XCTAssertNil(PreviewTextDraft(try clip(item)))
        item.additionalItems = nil
        for type in ["public.png", "com.adobe.pdf"] {
            item.representations = [type: Data([1])]
            XCTAssertNil(PreviewTextDraft(try clip(item)))
        }
    }

    @MainActor func testChangedDraftCopiesOnlyTemporaryTextAndKeepsOriginal() async throws {
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        model.paused = false
        var item = CardText.content("Café", device: "test")
        item.representations["public.html"] = Data("<b>Café</b>".utf8)
        let id = UUID()
        model.change(.insert(item), clip: id)
        let original = try XCTUnwrap(model.replica.clips[id])
        let draft = try XCTUnwrap(PreviewTextDraft(original))
        let version = board.changeCount
        let changed = "  一 👋\n{{clipboard}}  "
        draft.editor.string = changed
        XCTAssertEqual(board.changeCount, version)
        draft.send { value, plain in
            XCTAssertTrue(plain)
            XCTAssertTrue(model.copy(value, plain: plain, background: true))
        }
        XCTAssertEqual(board.string(forType: .string), changed)
        XCTAssertNil(board.data(forType: .html))
        XCTAssertNil(CardText.readText(board))
        await model.waitForPendingEdits()
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.replica.clips.count, 1)
        XCTAssertEqual(model.replica.clips[id]?.content?.value, item)
        draft.editor.string = "Cafe\u{301}"
        draft.send { _, plain in XCTAssertTrue(plain, "Unicode normalization is an edit") }
        draft.editor.string = item.text
        draft.send { value, plain in
            XCTAssertFalse(plain)
            XCTAssertEqual(value.content?.value, item)
        }
    }

    @MainActor func testInvalidDraftAndFailedDeliveryStayEditable() throws {
        let draft = try XCTUnwrap(PreviewTextDraft(try clip(CardText.content("Start", device: "test"))))
        for text in ["", "  \t\n", String(repeating: "я", count: OperationCodec.maximumTextBytes / 2 + 1)] {
            draft.editor.string = text
            draft.send { _, _ in XCTFail("Invalid text must not replace the pasteboard") }
            XCTAssertNotNil(draft.error)
        }
        draft.editor.string = "retry"
        draft.send { _, _ in throw LentaError.message("retry error") }
        XCTAssertEqual(draft.error, "retry error")
        XCTAssertEqual(draft.editor.string, "retry")
        draft.send { value, plain in
            XCTAssertTrue(plain)
            XCTAssertEqual(value.content?.value.text, "retry")
        }
        XCTAssertNil(draft.error)
    }

    @MainActor func testPreviewFocusSpaceReturnCancelAndPasteShortcut() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires a screen") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let original = try clip(CardText.content("Hello", device: "test"))
        let controller = QuickPreviewController()
        var delivered: [String] = []
        var returns = 0
        func open() {
            controller.show(original, model: model, paste: { value, plain in
                XCTAssertTrue(plain)
                delivered.append(value.content?.value.text ?? "")
            }, onClose: { returns += 1 })
        }
        open()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { window.close() }
        func key(_ code: UInt16, _ characters: String, command: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: code))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let text = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(window.performKeyEquivalent(with: try key(3, "f", command: true)))
        try await Task.sleep(for: .milliseconds(200))
        let search = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertFalse(search === text, "Find must receive keyboard input")
        search.insertText("l", replacementRange: search.selectedRange())
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(text.string, "Hello")
        XCTAssertTrue(window.performKeyEquivalent(with: try key(5, "g", command: true)))
        XCTAssertNotNil(text.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 2, effectiveRange: nil))
        window.sendEvent(try key(53, "\u{1b}"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.firstResponder === text)
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(text.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 2, effectiveRange: nil))
        text.setSelectedRange(NSRange(location: 5, length: 0))
        window.sendEvent(try key(49, " "))
        window.sendEvent(try key(36, "\r"))
        XCTAssertEqual(text.string, "Hello \n")
        XCTAssertTrue(window.isVisible)
        window.sendEvent(try key(53, "\u{1b}"))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(returns, 1)
        XCTAssertTrue(delivered.isEmpty)
        open()
        try await Task.sleep(nanoseconds: 100_000_000)
        let fresh = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(fresh.string, "Hello")
        XCTAssertFalse(fresh.undoManager?.canUndo ?? true)
        fresh.insertText("!", replacementRange: NSRange(location: 5, length: 0))
        fresh.breakUndoCoalescing()
        fresh.undoManager?.undo()
        XCTAssertEqual(fresh.string, "Hello")
        fresh.undoManager?.redo()
        XCTAssertEqual(fresh.string, "Hello!")
        XCTAssertTrue(window.performKeyEquivalent(with: try key(36, "\r", command: true)))
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(delivered, ["Hello!"])
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(returns, 1, "Successful paste should not reopen the shelf")
        open()
        try await Task.sleep(for: .milliseconds(100))
        let reopened = try XCTUnwrap(window.firstResponder as? NSTextView)
        reopened.setSelectedRange(NSRange(location: 1, length: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: try key(36, "\r", command: true)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delivered, ["Hello!", "ell"])
    }
}
