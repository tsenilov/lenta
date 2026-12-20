import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewToolsTests: XCTestCase {
    private func clip(_ text: String) throws -> Clip {
        var replica = Replica(device: "preview")
        let id = UUID()
        var content = CardText.content(text, device: "test")
        content.representations["public.html"] = Data("<b>test</b>".utf8)
        replica.make(.insert(content), clipID: id)
        return try XCTUnwrap(replica.clips[id])
    }

    @MainActor func testSelectionUsesUTF16AndPlainTextWithoutChangingCard() throws {
        let original = try clip("Hello 👋🏾 café\nУтро")
        let draft = try XCTUnwrap(PreviewTextDraft(original))
        let part = "👋🏾 café\nУ"
        draft.editor.setSelectedRange((draft.editor.string as NSString).range(of: part))
        XCTAssertTrue(draft.hasSelection)
        var sent: [String] = []
        draft.send { value, plain in
            sent.append(value.content!.value.text)
            XCTAssertTrue(plain)
            XCTAssertEqual(value.id, original.id)
            XCTAssertNil(value.content?.value.representations["public.html"])
        }
        XCTAssertEqual(sent, [part])
        draft.editor.selectAll(nil)
        draft.send { value, plain in
            XCTAssertFalse(plain)
            XCTAssertEqual(value.content?.value, original.content?.value)
        }
        draft.editor.insertText("🦊  edited  sample", replacementRange: draft.editor.fullRange)
        draft.editor.setSelectedRange(NSRange(location: 2, length: 10))
        draft.send { value, _ in sent.append(value.content!.value.text) }
        XCTAssertEqual(sent.last, "  edited  ")
        XCTAssertEqual(original.content?.value.text, "Hello 👋🏾 café\nУтро")
    }

    func testCleanLinksPreserveRawFieldsAndSkipSignedOrNonWebText() {
        let url = "https://Example.org/a%2fb?u%74m_Campaign=X&q=a+b%20c&gclid=ax&q=B&ref=keep#?utm_s=left"
        XCTAssertEqual(CleanLink.removingTracking(from: url), "https://Example.org/a%2fb?q=a+b%20c&q=B&ref=keep#?utm_s=left")
        XCTAssertEqual(CleanLink.removingTracking(from: "http://example.org/?FBCLID=a&yclid=b#top"), "http://example.org/#top")
        for text in ["https://example.org/?q=a+b", "https://example.org/?utm_source=z&X-Amz-Signature=original",
                     "https://example.org/?sig=A&fbclid=z", "https://example.org/#?utm_source=z",
                     "https://example.org/?q=1\nhttps://example.org/?fbclid=2", "file:///a?utm_source=b",
                     "https://example.org/?next=https%3A%2F%2Fsite.test%2F%3Fgclid%3D1"] {
            XCTAssertNil(CleanLink.removingTracking(from: text), text)
        }
        var link = ClipContent(kind: .link, text: "Title", source: "", deviceName: "", fingerprint: "a",
                               representations: ["public.url": Data("https://example.org/?utm_source=abc".utf8)])
        XCTAssertEqual(CleanLink.from(link), "https://example.org/")
        link.additionalItems = [ClipItem(representations: [:], text: "second")]
        XCTAssertNil(CleanLink.from(link))
    }

    func testCodeDetectionAndTokens() {
        let examples: [(String, PreviewSyntax.Language)] = [
            ("func greet() {\n  print(\"Hello\")\n}", .swift), ("def greet():\n    return 'Hi'", .python),
            ("const x = 1; // comment", .javascript), ("interface User { age: number }", .typescript),
            ("SELECT * FROM cards WHERE id = 4", .sql), ("#!/bin/bash\necho 'hi'", .shell),
            (#"{"color":"red", "visible":true}"#, .json)
        ]
        for (text, expected) in examples {
            XCTAssertEqual(PreviewSyntax.detect(text), expected)
            let tokens = PreviewSyntax.tokens(in: text, language: expected)
            XCTAssertFalse(tokens.isEmpty, text)
            XCTAssertTrue(tokens.allSatisfy { NSMaxRange($0.range) <= text.utf16.count })
        }
        XCTAssertNil(PreviewSyntax.detect("I prefer to select a few cards."))
        XCTAssertNil(PreviewSyntax.detect("func f() {}\n" + String(repeating: "x", count: PreviewSyntax.maxLength)))
        let source = #"const value = "return 10"; // "more""#
        XCTAssertEqual(PreviewSyntax.tokens(in: source, language: .javascript).map(\.kind), [.keyword, .string, .comment])
    }

    @MainActor func testSearchAndSyntaxAreIndependentAndRefreshAfterEditing() async throws {
        let draft = try XCTUnwrap(PreviewTextDraft(try clip("const a = '🦊';\nconst b = 10;")))
        let find = draft.find
        let editor = draft.editor
        let selected = NSRange(location: 6, length: 1)
        editor.setSelectedRange(selected)
        find.show()
        find.query = "co"
        find.query = "CONST"
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(find.matches.count, 2)
        XCTAssertEqual(find.matches.last?.location, 16)
        let layout = try XCTUnwrap(editor.layoutManager)
        XCTAssertNotNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertNotNil(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertEqual(editor.selectedRange(), selected)
        find.step(backwards: true)
        XCTAssertEqual(find.index, 1)
        find.step(backwards: false)
        XCTAssertEqual(find.index, 0)
        XCTAssertFalse(editor.undoManager?.canUndo ?? true)
        find.close()
        XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertNotNil(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil))
        find.show()
        find.query = "a"
        editor.insertText("def add():\n    return 42", replacementRange: editor.fullRange)
        try await Task.sleep(for: .milliseconds(310))
        XCTAssertEqual(draft.language, .python)
        XCTAssertEqual(find.matches, [NSRange(location: 4, length: 1)])
        find.close()
        XCTAssertTrue(find.matches.isEmpty)
        XCTAssertEqual(PreviewFind.ranges(in: "[.] [.]", query: "[.]").count, 2)
        XCTAssertEqual(PreviewFind.ranges(in: "🍵ТЕСТ тест", query: "тест").map(\.location), [2, 7])
    }

    func testFrequencyLimitsAndDeduplication() throws {
        let ids = (0..<300).map { _ in UUID() }
        var usage = PasteUsage()
        for id in ids { usage.record([id, id]) }
        XCTAssertTrue(usage.frequent.isEmpty)
        usage.record([ids[0]])
        XCTAssertTrue(usage.frequent.isEmpty, "Oldest entry should have rolled off")
        for id in ids.suffix(30) { usage.record([id]) }
        let restored = try PasteUsage(data: XCTUnwrap(usage.encoded))
        XCTAssertEqual(restored.frequent, Array(ids.suffix(20).reversed()))
    }

    @MainActor func testFrequentPastesAreLocalRankedPrunedAndResettable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let a = UUID(), b = UUID()
        func load() -> AppModel { AppModel(testDirectory: root, pasteboard: board, deviceID: "preview") }
        do {
            let model = load()
            for id in [a, b] { XCTAssertTrue(model.change(.insert(CardText.content(id.uuidString, device: "Mac")), clip: id)) }
            let original = model.replica.operations.count
            model.recordPasted([a, a, b])
            XCTAssertTrue(model.frequentClips.isEmpty)
            model.recordPasted([a])
            model.openSection(AppModel.frequent)
            XCTAssertFalse(model.canReorderCards)
            XCTAssertEqual(model.clips.map(\.id), [a])
            model.recordPasted([b])
            XCTAssertEqual(model.clips.map(\.id), [b, a])
            model.recordPasted([a])
            XCTAssertEqual(model.clips.map(\.id), [a, b])
            XCTAssertEqual(model.replica.operations.count, original)
        }
        do {
            let model = load()
            model.openSection(AppModel.frequent)
            XCTAssertEqual(model.clips.map(\.id), [a, b])
            XCTAssertTrue(model.change(.delete, clip: a))
            model.recordPasted([a])
            XCTAssertEqual(model.clips.map(\.id), [b])
            model.resetPasteUsage()
            XCTAssertEqual(model.section, "История")
            XCTAssertEqual(model.clips.map(\.id), [b])
        }
        XCTAssertTrue(load().frequentClips.isEmpty)
    }
}
