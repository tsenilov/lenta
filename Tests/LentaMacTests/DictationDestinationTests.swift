import AppKit
import XCTest
@testable import Lenta

final class DictationDestinationTests: XCTestCase {
    func testWebAndNativeControls() {
        for (role, subrole) in [(kAXTextFieldRole, "AXTextEntry"), (kAXTextAreaRole, "AXContentEditable")] {
            XCTAssertTrue(DictationDestination.permitsInsertion(role: role, subrole: subrole, result: .success, secureInput: false))
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: subrole, result: .success, secureInput: true))
        }
        XCTAssertTrue(DictationDestination.permitsInsertion(role: kAXTextFieldRole, subrole: nil,
            result: .attributeUnsupported, secureInput: false, exposesSelection: true))
        for subrole in [kAXSecureTextFieldSubrole, "AXPassword", "AXUnknown"] {
            XCTAssertFalse(DictationDestination.permitsInsertion(role: kAXTextFieldRole, subrole: subrole,
                result: .success, secureInput: false, exposesSelection: true))
        }
    }

    func testSelectionUsesUTF16AndRejectsBrokenRanges() {
        let value = "😀ёж"
        func replace(_ start: Int, _ length: Int) -> String? {
            DictationDestination.replacing(CFRange(location: start, length: length), in: value, with: "Я")
        }
        XCTAssertEqual(replace(2, 1), "😀Яж")
        XCTAssertEqual(replace(4, 0), "😀ёжЯ")
        XCTAssertEqual(replace(0, 4), "Я")
        XCTAssertNil(replace(1, 0))
        XCTAssertNil(replace(-1, 1))
        XCTAssertNil(replace(2, Int.max))
        XCTAssertNil(replace(Int.max, 0))
    }

    func testWebEventsOnlyCarryPlainText() {
        for value in ["", "a\rb", "a\nb", "\t", "\u{1b}", "\u{7f}", "\u{85}", "\u{2028}", "\u{2029}", "\u{f700}", "\u{f8ff}"] {
            XCTAssertFalse(DictationDestination.safeWebInput(value))
        }
        XCTAssertTrue(DictationDestination.safeWebInput("Текст с акцентом e\u{301}, 中文 🙂"))
        XCTAssertTrue(DictationDestination.safeWebInput(String(repeating: "🙂", count: 8192)))
        XCTAssertFalse(DictationDestination.safeWebInput(String(repeating: "🙂", count: 8193)))
    }

    func testRejectsAmbiguousIdentityAndNonEditors() {
        for role in [kAXButtonRole, kAXWindowRole, kAXGroupRole, "AXWebArea", kAXStaticTextRole] {
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: nil,
                result: .noValue, secureInput: false, exposesSelection: true))
        }
        for result in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] {
            XCTAssertFalse(DictationDestination.permitsInsertion(role: kAXTextFieldRole,
                subrole: nil, result: result, secureInput: false, exposesSelection: true))
        }
    }

    func testUnknownOriginalRequiresCaretEvidence() {
        let start = CFRange(location: 2, length: 0)
        let end = CFRange(location: 7, length: 0)
        for before in [true, nil] as [Bool?] {
            for caret in [nil, start, CFRange(location: 7, length: 2)] {
                XCTAssertFalse(DictationDestination.confirmed(before: before, after: true, caret: caret, expectedEnd: 7))
            }
            XCTAssertTrue(DictationDestination.confirmed(before: before, after: true, caret: end, expectedEnd: 7))
        }
        XCTAssertFalse(DictationDestination.confirmed(before: false, after: nil, caret: end, expectedEnd: 7))
        XCTAssertFalse(DictationDestination.confirmed(before: false, after: false, caret: end, expectedEnd: 7))
        XCTAssertTrue(DictationDestination.confirmed(before: false, after: true, caret: nil, expectedEnd: 7))
    }

    func testReplacingTheSelectionWithTextOfTheSameLengthInvalidatesDelivery() {
        let span = CFRange(location: 2, length: 3)
        let caret = CFRange(location: 2, length: 0)
        XCTAssertTrue(DictationDestination.sameSelection(span, span, before: "кот", after: "кот"))
        XCTAssertFalse(DictationDestination.sameSelection(span, span, before: "кот", after: "дом"))
        XCTAssertFalse(DictationDestination.sameSelection(span, span, before: nil, after: nil))
        XCTAssertFalse(DictationDestination.sameSelection(span, span, before: "кот", after: nil))
        XCTAssertFalse(DictationDestination.sameSelection(span, caret, before: "кот", after: nil))
        XCTAssertTrue(DictationDestination.sameSelection(caret, caret, before: nil, after: nil))
        XCTAssertFalse(DictationDestination.sameSelection(caret, CFRange(location: 3, length: 0), before: nil, after: nil))
    }
}
