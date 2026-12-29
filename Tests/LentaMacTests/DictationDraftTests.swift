import AppKit
import XCTest
@testable import Lenta

final class DictationDraftTests: XCTestCase {
    func testRetractedTailKeepsConfirmedWordsWithoutReplayingThem() {
        var draft = DictationDraft()
        XCTAssertFalse(draft.observe(""))
        XCTAssertTrue(draft.observe("утро"))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe(""))
        XCTAssertEqual(draft.confirmed, "утро")
        XCTAssertEqual(draft.lastNonempty, "утро")
        XCTAssertFalse(draft.observe("утро"))
        XCTAssertTrue(draft.observe("утро в городе"))
        XCTAssertEqual(draft.confirmed, "утро")
        draft.completeWrite(true)
        XCTAssertEqual(draft.confirmed, "утро в городе")
    }

    func testManualChangeOrUnconfirmedWriteStopsAllFurtherReplacements() {
        for firstWrite in [true, false] {
            var draft = DictationDraft()
            if !firstWrite {
                XCTAssertTrue(draft.observe("мир"))
                draft.completeWrite(true)
            }
            XCTAssertTrue(draft.observe("мир встречает"))
            draft.completeWrite(false)
            XCTAssertTrue(draft.interrupted)
            XCTAssertFalse(draft.observe("мир встречает утро"))
            XCTAssertEqual(draft.confirmed, firstWrite ? "" : "мир")
            XCTAssertEqual(draft.lastNonempty, "мир встречает")
        }
    }

    func testCanonicalEquivalenceCannotHideChangedOffsets() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("ё"))
        draft.completeWrite(true)
        XCTAssertTrue(draft.observe("е\u{308}"))
        XCTAssertEqual(draft.confirmed.utf16.count, 1)
        XCTAssertEqual(draft.lastNonempty.utf16.count, 2)
    }

    func testSpokenParagraphRequiresAXAndKeepsOriginalSurroundings() throws {
        let context = try XCTUnwrap(DictationDestination.DraftContext(
            value: "Л🌙", caret: CFRange(location: 1, length: 0)))
        let phrase = "раз\n\nдва"
        XCTAssertTrue(DictationDestination.requiresAXText(phrase))
        XCTAssertFalse(DictationDestination.safeWebInput(phrase))
        XCTAssertFalse(DictationDestination.requiresAXText("раз два"))
        XCTAssertTrue(context.canReplace("раз", with: phrase, in: "Лраз🌙"))
        XCTAssertFalse(context.canReplace("раз", with: phrase, in: "Лраз!🌙"))
        XCTAssertFalse(context.canReplace("раз", with: phrase, in: "Лраз🌏"))
    }
}
