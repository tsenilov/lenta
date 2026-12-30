import AppKit
import XCTest
@testable import Lenta

final class DictationDraftTests: XCTestCase {
    func testWebPreviewKeepsLineBreaksForHistoryWhenFinalDecodeFails() {
        var draft = DictationDraft()
        let flat = "Первая строка Вторая строка"
        let lines = "Первая строка\nВторая строка"
        XCTAssertTrue(draft.observe(flat))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe(lines, preview: DictationDestination.webPreview(lines)))
        XCTAssertEqual(draft.confirmed, flat)
        XCTAssertEqual(draft.lastNonempty, lines)
        XCTAssertTrue(draft.observe(lines + "!", preview: flat + "!"))
        draft.completeWrite(true)
        XCTAssertEqual(draft.confirmed, flat + "!")
        XCTAssertEqual(draft.lastNonempty, lines + "!")
    }

    func testShortcutSkipsPreviewWithoutAbandoningFinalInsertion() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Привет"))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe("Привет, мир", modifiersHeld: true))
        XCTAssertEqual(draft.confirmed, "Привет")
        XCTAssertEqual(draft.lastNonempty, "Привет, мир")
        XCTAssertFalse(draft.interrupted)
        XCTAssertTrue(draft.observe("Привет, мир!"))
        draft.completeWrite(true)
        XCTAssertEqual(draft.confirmed, "Привет, мир!")
    }

    @MainActor func testShortcutAfterObservationPreservesFinalEligibilityOnlyBeforeWrite() async {
        for previous in ["", "Привет"] {
            var draft = DictationDraft()
            if !previous.isEmpty {
                XCTAssertTrue(draft.observe(previous))
                draft.completeWrite(.confirmed)
            }
            XCTAssertTrue(draft.observe("Привет, мир", modifiersHeld: false))
            var waits = 0
            let result = await DictationDestination.attemptPreview(
                modifiersHeld: { true }, sessionActive: { true }, ownsDraft: { true },
                sleep: { waits += 1 }, write: { XCTFail("Shortcut still held"); return true })
            XCTAssertEqual(waits, 20)
            XCTAssertEqual(result, .skippedForModifiers)
            draft.completeWrite(result)
            XCTAssertFalse(draft.interrupted)
            XCTAssertEqual(draft.confirmed, previous)
            XCTAssertEqual(draft.lastNonempty, "Привет, мир")
            XCTAssertTrue(draft.observe("Привет, мир!"))
            draft.completeWrite(.interrupted)
            XCTAssertTrue(draft.interrupted)
            XCTAssertEqual(draft.confirmed, previous)
        }
    }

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

    func testWebPreviewStaysReplaceableUntilTheFinalCommit() {
        XCTAssertEqual(DictationDestination.webPreview("Привет, мир!\n"), "Привет, мир!")
        XCTAssertEqual(DictationDestination.webPreview("До\n\nПосле"), "До После")
        XCTAssertTrue(DictationDestination.safeWebCommit("Привет, мир!\nСегодня хорошая погода."))
        for bad in ["\n", "\nа", " \n", "а\r\nб", "а\n\tб", "а\n\u{1b}", "а\n\u{2028}", "а\n\u{f700}",
                    String(repeating: "🙂", count: 8192) + "\n"] {
            XCTAssertFalse(DictationDestination.safeWebCommit(bad))
        }
    }

    func testCompleteFlatPreviewStillNeedsItsParagraphBreakAtCommit() throws {
        typealias Destination = DictationDestination
        let final = "Привет, мир!\nСегодня хорошая погода."
        let flat = Destination.webPreview(final)
        let prefix = "До [", suffix = "] После"
        let value = prefix + flat + suffix
        let start = prefix.utf16.count
        let context = try XCTUnwrap(Destination.DraftContext(value: prefix + suffix,
                                     caret: CFRange(location: start, length: 0)))
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe(final, preview: flat))
        draft.completeWrite(true)
        XCTAssertEqual(draft.lastNonempty, final)
        XCTAssertEqual(draft.confirmed, "Привет, мир! Сегодня хорошая погода.")
        let caret = CFRange(location: start + flat.utf16.count, length: 0)
        XCTAssertTrue(context.owns(draft.confirmed, value: value, caret: caret))
        XCTAssertFalse(context.owns(draft.confirmed, value: value,
                                    caret: CFRange(location: 0, length: value.utf16.count)))
        let text = try XCTUnwrap(Destination.finalWebText(final, role: kAXTextAreaRole))
        let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: draft.confirmed,
                                                      text: text, value: value, web: true))
        XCTAssertEqual(edit.removed, "! Сегодня хорошая погода.")
        XCTAssertEqual(edit.inserted, "!\nСегодня хорошая погода.")
        let updated = Destination.replacing(edit.context.range(for: edit.removed), in: value,
                                            with: edit.inserted, expectedSelection: edit.removed)
        XCTAssertEqual(updated, prefix + final + suffix)
        XCTAssertTrue(edit.context.matches(edit.inserted, value: updated))
    }

    func testSingleLineWebCommitKeepsWordsWithoutSendingLineBreaks() throws {
        let phrase = "Привет, мир!\n\nСегодня хорошая погода."
        let visible = try XCTUnwrap(DictationDestination.finalWebText(phrase, role: kAXTextFieldRole))
        XCTAssertEqual(visible, "Привет, мир! Сегодня хорошая погода.")
        XCTAssertTrue(DictationDestination.safeWebInput(visible))
        XCTAssertEqual(DictationDestination.finalWebText(phrase, role: kAXTextAreaRole), phrase)
        XCTAssertNil(DictationDestination.finalWebText(phrase, role: nil))
        XCTAssertNil(DictationDestination.finalWebText(phrase, role: kAXButtonRole))
        for bad in ["\n", "\nввод", "а\r\nб", "а\n\tб", "а\n\u{1b}б"] {
            XCTAssertNil(DictationDestination.finalWebText(bad, role: kAXTextFieldRole))
        }
        let context = try XCTUnwrap(DictationDestination.DraftContext(
            value: "До [] После", caret: CFRange(location: 4, length: 0)))
        XCTAssertTrue(context.canReplace("Привет", with: visible, in: "До [Привет] После"))
        XCTAssertFalse(context.canReplace("Привет", with: visible, in: "До [Привет!] После"))
    }

    func testSpokenParagraphKeepsOriginalSurroundings() throws {
        let context = try XCTUnwrap(DictationDestination.DraftContext(
            value: "Л🌙", caret: CFRange(location: 1, length: 0)))
        let phrase = "раз\n\nдва"
        XCTAssertTrue(DictationDestination.safeWebCommit(phrase))
        XCTAssertFalse(DictationDestination.safeWebInput(phrase))
        XCTAssertFalse(DictationDestination.safeWebCommit("раз два"))
        XCTAssertTrue(context.canReplace("раз", with: phrase, in: "Лраз🌙"))
        XCTAssertFalse(context.canReplace("раз", with: phrase, in: "Лраз!🌙"))
        XCTAssertFalse(context.canReplace("раз", with: phrase, in: "Лраз🌏"))
    }
}
