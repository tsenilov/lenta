import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class PreviewFindLimitsTests: XCTestCase {
    func testDenseDocumentStopsAtMatchLimit() {
        let text = String(repeating: "a", count: OperationCodec.maximumTextBytes)
        let ranges = PreviewFind.ranges(in: text, query: "A")
        XCTAssertEqual(ranges.count, PreviewFind.matchLimit)
        XCTAssertEqual(ranges.last, NSRange(location: PreviewFind.matchLimit - 1, length: 1))
    }

    @MainActor private func waitForResults(_ find: PreviewFind) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while find.matches.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(find.matches.count, PreviewFind.matchLimit)
    }

    @MainActor func testOverflowIndicatorAndNavigation() async throws {
        let editor = NSTextView()
        editor.string = String(repeating: "ab", count: PreviewFind.matchLimit) + "a"
        let find = PreviewFind(editor: editor)
        find.show()
        find.query = "a"
        try await waitForResults(find)
        XCTAssertTrue(find.hasMore)
        find.step(backwards: true)
        XCTAssertEqual(find.index, PreviewFind.matchLimit - 1)
        find.step(backwards: false)
        XCTAssertEqual(find.index, 0)
        find.query = "b"
        try await waitForResults(find)
        XCTAssertFalse(find.hasMore)
        XCTAssertEqual(find.matches.last?.location, PreviewFind.matchLimit * 2 - 1)
    }

    @MainActor func testInvalidatingPreviewCancelsPendingQueryAndLateRefresh() async throws {
        let editor = NSTextView()
        editor.string = "hello"
        let find = PreviewFind(editor: editor)
        find.show()
        find.query = "hello"
        find.invalidate()
        find.refresh()
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(find.matches.isEmpty)
        XCTAssertNil(editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
    }

    func testSingleQuotedStringsProtectEmbeddedKeywordsAndNumbers() {
        for language in [PreviewSyntax.Language.python, .shell, .sql, .javascript] {
            let source = "'if 42' 'a\\'b'"
            let tokens = PreviewSyntax.tokens(in: source, language: language)
            XCTAssertEqual(tokens.map(\.kind), [.string, .string], language.rawValue)
            XCTAssertEqual(tokens.map { (source as NSString).substring(with: $0.range) }, ["'if 42'", "'a\\'b'"])
        }
    }
}
