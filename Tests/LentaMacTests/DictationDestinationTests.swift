import AppKit
import XCTest
@testable import Lenta

final class DictationDestinationTests: XCTestCase {
    func testOnlyTheSingleWebParagraphMarkerCountsAsEmpty() {
        XCTAssertNil(DictationDestination.draftValue(nil, webEditor: true))
        XCTAssertEqual(DictationDestination.draftValue("\n", webEditor: true), "")
        XCTAssertEqual(DictationDestination.draftValue("\n", webEditor: false), "\n")
        for value in [" ", "\t", "\r\n", "\n\n", "\u{a0}", "слово\n", "\nтекст"] {
            XCTAssertEqual(DictationDestination.draftValue(value, webEditor: true), value)
        }
    }

    func testInlineDraftRequiresExactTextAndCollapsedCaretAtItsUTF16End() {
        let draft = "Слово 🌙"
        let end = CFRange(location: draft.utf16.count, length: 0)
        XCTAssertTrue(DictationDestination.ownsDraft(draft, value: draft, caret: end))
        XCTAssertTrue(DictationDestination.ownsDraft("", value: "", caret: CFRange(location: 0, length: 0)))
        XCTAssertFalse(DictationDestination.ownsDraft("", value: "готово", caret: CFRange(location: 0, length: 0)))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: nil, caret: end))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: draft, caret: nil))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: "Слово 🐈", caret: end))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: draft + "!", caret: end))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: draft,
                                                      caret: CFRange(location: draft.count, length: 0)))
        XCTAssertFalse(DictationDestination.ownsDraft(draft, value: draft,
                                                      caret: CFRange(location: 0, length: end.location)))
        XCTAssertFalse(DictationDestination.ownsDraft("ё", value: "е\u{308}",
                                                      caret: CFRange(location: 1, length: 0)))
    }

    func testDeepEditorUsesWebInputOnlyInsideAWebArea() {
        var roles = (Array(repeating: kAXGroupRole, count: 32) + ["AXWebArea"]).makeIterator()
        XCTAssertEqual(DictationDestination.hasWebAncestor { roles.next() }, true)
        for boundary in [kAXWindowRole, kAXApplicationRole] {
            var native = [kAXGroupRole, boundary, "AXWebArea"].makeIterator()
            XCTAssertEqual(DictationDestination.hasWebAncestor { native.next() }, false)
        }
        var reads = 0
        XCTAssertNil(DictationDestination.hasWebAncestor {
            reads += 1
            return reads <= 100 ? kAXGroupRole : "AXWebArea"
        })
        XCTAssertLessThan(reads, 100)
    }

    func testMissingEditorInformationDoesNotSelectTheNativeRoute() {
        var roles = [kAXGroupRole, kAXGroupRole].makeIterator()
        XCTAssertNil(DictationDestination.hasWebAncestor { roles.next() })
        XCTAssertNil(DictationDestination.hasWebAncestor { nil })
    }

    func testLateCaretAndSelectionCanBecomeReadyOnTheSameField() {
        var state = DictationDestination.CaptureState()
        XCTAssertEqual(state.observe(range: nil, text: nil), .wait)
        let caret = CFRange(location: 2, length: 0)
        XCTAssertEqual(state.observe(range: caret, text: nil), .ready)
        state = .init()
        let selected = CFRange(location: 1, length: 2)
        XCTAssertEqual(state.observe(range: selected, text: nil), .wait)
        XCTAssertEqual(state.observe(range: selected, text: "🌊"), .ready)
        XCTAssertEqual(state.observe(range: selected, text: "aa"), .reject)
        state = .init()
        XCTAssertEqual(state.observe(range: selected, text: nil), .wait)
        XCTAssertEqual(state.observe(range: caret, text: nil), .reject)
    }

    @MainActor func testDelayedConfirmationAndTimeoutNeverRepeatTheWrite() async {
        for accepts in [true, false] {
            var writes = 0, polls = 0
            let inserted = await DictationDestination.deliverOnce(sessionActive: { true }, send: {
                writes += 1
                return true
            }, confirm: {
                polls += 1
                return accepts && polls > 1
            })
            XCTAssertEqual(inserted, accepts)
            XCTAssertEqual(writes, 1)
            XCTAssertGreaterThan(polls, 1)
        }
    }

    @MainActor func testSwitchWhileCheckingTheFieldInvalidatesConfirmation() async {
        var active = true
        let inserted = await DictationDestination.deliverOnce(sessionActive: { active }, send: { true }, confirm: {
            active = false
            return true
        })
        XCTAssertFalse(inserted)
        let retried = await DictationDestination.deliverOnce(sessionActive: { active }, send: {
            XCTFail("No delivery in another application")
            return true
        }, confirm: { true })
        XCTAssertFalse(retried)
    }

    @MainActor func testCancellationBeforeWriteAndDuringVerification() async {
        for cancelBeforeWrite in [true, false] {
            let result = await Task {
                var writes = 0
                if cancelBeforeWrite { withUnsafeCurrentTask { $0?.cancel() } }
                let accepted = await DictationDestination.deliverOnce(sessionActive: { true }, send: {
                    writes += 1
                    return true
                }, confirm: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                })
                return (accepted, writes)
            }.value
            XCTAssertFalse(result.0)
            XCTAssertEqual(result.1, cancelBeforeWrite ? 0 : 1)
        }
    }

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

    func testWholeFieldFallbackRequiresSelectionAndValueToAgree() {
        let span = CFRange(location: 2, length: 3)
        let value = "😀кот дома"
        XCTAssertEqual(DictationDestination.replacing(span, in: value, with: "пёс", expectedSelection: "кот"), "😀пёс дома")
        XCTAssertNil(DictationDestination.replacing(span, in: value, with: "пёс", expectedSelection: "сон"))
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
