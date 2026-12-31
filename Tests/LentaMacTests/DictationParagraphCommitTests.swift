import AppKit
import XCTest
@testable import Lenta

final class DictationParagraphCommitTests: XCTestCase {
    private typealias Commit = DictationDestination.SingleEmptyParagraph
    private typealias Node = Commit.Node

    private func caret(_ offset: Int, _ length: Int = 0) -> CFRange {
        CFRange(location: offset, length: length)
    }

    private func leaf(_ text: String, activeAt offset: Int? = nil) -> Node {
        Node(role: kAXStaticTextRole, value: text, caret: caret(offset ?? 0),
             selected: offset == nil ? nil : "", children: [])
    }

    private func group(_ children: [Node], activeAt offset: Int? = nil) -> Node {
        Node(role: kAXGroupRole, value: "", caret: caret(offset ?? 0),
             selected: offset == nil ? nil : "", children: children)
    }

    func testObservedEnglishAndRussianFinalCorrectionsRequireSeparateStructuralProof() throws {
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "До [] После.", caret: caret(4)))
        for (old, first, last, global, local) in [
            ("Hello, world Today is a beautiful day", "Hello, world!", "Today is a beautiful day.", 41, 23),
            ("Я здесь", "Я здесь.", "Дальше...", 20, 7),
            ("Я здесь.", "Я здесь.", "Дальше...", 20, 7),
            ("Я здесь. Новая функция", "Я здесь.", "Дальше...", 20, 7)
        ] {
            let text = first + "\n\n" + last
            let edit = try XCTUnwrap(DictationDestination.DraftEdit(context: context, previous: old, text: text,
                                      value: "До [" + old + "] После.", web: true))
            let left = "До [" + first, right = last + "] После."
            let value = left + "\n" + right
            XCTAssertFalse(edit.context.confirmsWebCommit(edit.inserted, value: value))
            XCTAssertFalse(edit.context.matches(edit.inserted, value: value))
            XCTAssertNil(edit.context.confirmsWebAppend(edit.inserted, value: value, caret: caret(global)))
            let proof = try XCTUnwrap(Commit(edit.inserted, context: edit.context, value: value))
            let rows = [group([leaf(left)]), group([]), group([leaf(right, activeAt: local)], activeAt: local)]
            XCTAssertTrue(proof.matches(rows, raw: caret(global)))
            XCTAssertFalse(proof.matches(rows, raw: caret(global + 1)))
            XCTAssertFalse(proof.matches(rows, raw: caret(global, 1)))
        }
    }

    func testMissingOrMismatchedParagraphEvidenceCannotConfirm() throws {
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "[]", caret: caret(1)))
        let proof = try XCTUnwrap(Commit("Å\n\nТекст", context: context, value: "[Å\nТекст]"))
        let a = group([leaf("[Å")]), b = group([])
        let last = leaf("Текст]", activeAt: 3)
        let c = group([last], activeAt: 3)
        XCTAssertTrue(proof.matches([a, b, c], raw: caret(6)))
        for wrong in [
            [a, c], [a, b, b, c], [a, group([leaf("")]), c], [a, group([leaf(" ")]), c],
            [a, group([], activeAt: 0), c], [a, a, c], [a, b, group([last, last], activeAt: 3)],
            [group([leaf("[\u{212B}")]), b, c], [group([leaf("[Å", activeAt: 0)]), b, c],
            [a, b, group([leaf("Текст!", activeAt: 3)], activeAt: 3)],
            [a, b, group([leaf("Текст]", activeAt: 4)], activeAt: 3)],
            [a, b, group([last], activeAt: 4)], [a, b, group([last])],
            [a, Node(role: kAXStaticTextRole, value: "", caret: caret(0), selected: nil, children: []), c],
            [a, Node(role: kAXGroupRole, value: " ", caret: caret(0), selected: nil, children: []), c],
            [a, b, Node(role: kAXGroupRole, value: "", caret: caret(3, 1), selected: "", children: [last])],
            [a, b, Node(role: kAXGroupRole, value: "", caret: caret(3), selected: "т", children: [last])]
        ] {
            XCTAssertFalse(proof.matches(wrong, raw: caret(6)))
        }
    }

    func testOnlyOneMissingInternalLFInTheSentTextCanQualify() throws {
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "🌊[]", caret: caret(3)))
        let text = "А\n\nТекст"
        for value: String? in [nil, "🌊[А Текст]", "🌊[А\n\nТекст]", "🌊[А\n\n\nТекст]", "🌊[А\rТекст]",
                               "🌊[А\nТекст!", "🌙[А\nТекст]", "🌊[А\nтекст]", "🌊[А\nТекстТекст]"] {
            XCTAssertNil(Commit(text, context: context, value: value))
        }
        let value = "🌊[А\nТекст]"
        for wrong in ["А\nТекст", "А\n\n\nТекст", "А\n\nТе\nкст", "\n\nТекст", "А\n\n"] {
            XCTAssertNil(Commit(wrong, context: context, value: value))
        }
        XCTAssertNil(Commit("А\n\nТ🌙т", context: context, value: "🌊[А\nТ🌙т]"))
        let proof = try XCTUnwrap(Commit(text, context: context, value: value))
        let rows = [group([leaf("🌊[А")]), group([]), group([leaf("Текст]", activeAt: 3)], activeAt: 3)]
        XCTAssertTrue(proof.matches(rows, raw: caret(8)))
    }
}
