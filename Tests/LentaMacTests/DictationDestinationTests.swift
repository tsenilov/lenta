import AppKit
import XCTest
@testable import Lenta

final class DictationDestinationTests: XCTestCase {
    @MainActor func testModifierWaitNeverMasksLostOwnershipOrCancellation() async {
        for lostFocus in [true, false] {
            var active = true
            let result = await DictationDestination.attemptPreview(
                modifiersHeld: { true }, sessionActive: { active }, ownsDraft: {
                    if lostFocus { return false }
                    active = false // A session change during a blocking AX read.
                    return true
                }, sleep: {}, write: { XCTFail("No selection or write"); return .confirmed })
            XCTAssertEqual(result, .interrupted)
        }
        let cancelled = await DictationDestination.attemptPreview(
            modifiersHeld: { true }, sessionActive: { true }, ownsDraft: { true },
            sleep: { throw CancellationError() }, write: { XCTFail("Cancelled"); return .confirmed })
        XCTAssertEqual(cancelled, .interrupted)
    }

    @MainActor func testStopDuringModifierWaitSkipsOnlyUnsentPreview() async {
        for stopAt in [1, 20] {
            var waits = 0
            let result = await DictationDestination.attemptPreview(
                modifiersHeld: { true }, sessionActive: { true },
                ownsDraft: { XCTFail("No selection check after Stop"); return true },
                shouldStart: { waits < stopAt }, sleep: { waits += 1 },
                write: { XCTFail("Only the final transcript may be sent"); return .confirmed })
            XCTAssertEqual(result, .stoppedBeforeWrite)
            XCTAssertEqual(waits, stopAt)
        }
    }

    @MainActor func testModifierReleaseAllowsOneWriteAndNeverExcusesMissingConfirmation() async {
        for confirmed in [true, false] {
            var held = true
            var writes = 0
            let result = await DictationDestination.attemptPreview(
                modifiersHeld: { held }, sessionActive: { true }, ownsDraft: { true },
                sleep: { held = false }, write: {
                    writes += 1
                    held = true
                    return confirmed ? .confirmed : .interrupted
                })
            XCTAssertEqual(result, confirmed ? .confirmed : .interrupted)
            XCTAssertEqual(writes, 1)
        }
    }

    func testDraftEditsPreservePrefixAndAppendWithoutSelecting() throws {
        typealias Destination = DictationDestination
        let left = "До 🪴[", right = "] После"
        let context = try XCTUnwrap(Destination.DraftContext(value: left + right,
                                    caret: CFRange(location: left.utf16.count, length: 0)))
        for web in [true, false] {
            var previous = ""
            for (next, removed, inserted) in [
                ("Привет", "", "Привет"),
                ("Привет, мир", "", ", мир"),
                ("Привет, март", "ир", "арт"),
                ("Привет, май", "рт", "й"),
                ("Привет", "т, май", "т"),
                ("Привет 👩🏽‍💻", "", " 👩🏽‍💻"),
                ("Привет 👩🏻‍💻", "👩🏽‍💻", "👩🏻‍💻"),
                ("Привет 👩🏻‍💻!", "", "!")
            ] {
                let value = left + previous + right
                let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                               text: next, value: value, web: web))
                XCTAssertEqual(edit.removed, removed)
                XCTAssertEqual(edit.inserted, inserted)
                let range = edit.context.range(for: removed)
                XCTAssertEqual(range.location + range.length, left.utf16.count + previous.utf16.count)
                let updated = try XCTUnwrap(Destination.replacing(range, in: value, with: edit.inserted,
                                                                  expectedSelection: edit.removed))
                XCTAssertEqual(updated, left + next + right)
                XCTAssertTrue(edit.context.matches(inserted, value: updated))
                XCTAssertTrue(context.matches(next, value: updated))
                previous = next
            }
        }
    }

    func testBytePrefixInsideExtendedGraphemeStillReplacesWholeCharacter() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[]", caret: .init(location: 1, length: 0)))
        for (old, next) in [("е", "е\u{308}"), ("👩", "👩‍💻"), ("🇦", "🇦🇲")] {
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: "До " + old,
                                                           text: "До " + next, value: "[До " + old + "]", web: false))
            XCTAssertTrue(edit.removed.utf16.elementsEqual(old.utf16))
            XCTAssertTrue(edit.inserted.utf16.elementsEqual(next.utf16))
        }
    }

    func testDraftEditRejectsOutsideChangesAndPreservesExactUnicode() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[]", caret: .init(location: 1, length: 0)))
        for changed in ["[кот!", "[кит]", "!кот]"] {
            XCTAssertNil(Destination.DraftEdit(context: context, previous: "кот", text: "коты",
                                               value: changed, web: true))
        }
        let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: "xé", text: "xe\u{301}!",
                                                       value: "[xé]", web: true))
        XCTAssertEqual(Array(edit.removed.utf16), Array("é".utf16))
        XCTAssertEqual(Array(edit.inserted.utf16), Array("e\u{301}!".utf16))
        let lines = try XCTUnwrap(Destination.DraftEdit(context: context, previous: "Да.", text: "Да.\nОн здесь.",
                                                        value: "[Да.]", web: true))
        XCTAssertEqual(lines.removed, ".")
        XCTAssertEqual(lines.inserted, ".\nОн здесь.")
        XCTAssertTrue(Destination.safeWebCommit(lines.inserted))
        XCTAssertTrue(lines.context.matches(lines.inserted, value: "[Да.\nОн здесь.]"))
        XCTAssertNil(Destination.DraftEdit(context: context, previous: "Да.", text: "\n",
                                           value: "[Да.]", web: true))
    }

    func testStandaloneBreakOnlyAtNativeMultilineCaret() {
        let allows = DictationDestination.permitsStandaloneBreak
        XCTAssertTrue(allows(false, kAXTextAreaRole, 0))
        XCTAssertFalse(allows(true, kAXTextAreaRole, 0))
        XCTAssertFalse(allows(false, kAXTextAreaRole, 1))
        XCTAssertFalse(allows(false, kAXTextFieldRole, 0))
        XCTAssertFalse(allows(false, nil, 0))
    }

    func testWebDraftOnlyProbesStorageAtFirstActualBreak() {
        let first = "Привет, мир"
        let lines = first + "!\nСегодня"
        var reads = 0
        func draft(_ text: String, _ previous: String, flat: Bool) -> String {
            DictationDestination.webDraft(text, confirmed: previous) { reads += 1; return flat }
        }
        XCTAssertEqual(draft(first, "Привет", flat: false), first)
        XCTAssertEqual(draft(first + "!", first, flat: true), first)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(draft(lines, first, flat: false), first + "! Сегодня")
        XCTAssertEqual(draft(lines, first, flat: true), lines)
        XCTAssertEqual(draft(lines + " ясно", lines, flat: true), lines + " ясно")
        XCTAssertEqual(reads, 2)
    }

    func testFinalCorrectionCanSpanOneUnambiguousBreak() {
        let map = DictationDestination.crossingRange
        let text = "До [Мир!\nУтро] После"
        let range = map(.init(location: 4, length: 9), text)
        XCTAssertEqual(range?.location, 4)
        XCTAssertEqual(range?.length, 8)
        XCTAssertNil(map(.init(location: 4, length: 5), text))
        XCTAssertNil(map(.init(location: 8, length: 5), text))
        XCTAssertNil(map(.init(location: 4, length: 9), text + "\n"))
        XCTAssertNil(map(.init(location: 4, length: .max), text))
    }

    func testChromiumParagraphMappingNeedsBothCoordinates() throws {
        let map = DictationDestination.paragraphRange
        let text = "До 🦊!\nЕщё 🌙"
        let first = "До 🦊!".utf16.count
        let offset = "Ещё 🌙".utf16.count
        let end = CFRange(location: first + offset, length: 0)
        let local = CFRange(location: offset, length: 0)
        XCTAssertEqual(map(text, end, local)?.location, text.utf16.count)
        XCTAssertNil(map(text, end, .init(location: offset - 1, length: 0)))
        XCTAssertNil(map(text, .init(location: end.location - 1, length: 0),
                         .init(location: offset - 1, length: 0)))
        XCTAssertNil(map(text + "\n", end, local))
        XCTAssertNil(map(text, end, .init(location: offset, length: 1)))
        XCTAssertEqual(DictationDestination.richPreview("До!\n"), "До")
        XCTAssertEqual(DictationDestination.richPreview("До!\nЯ"), "До")
        XCTAssertEqual(DictationDestination.richPreview("До!\nЗдесь"), "До!\nЗдесь")
        let initial = try XCTUnwrap(DictationDestination.DraftContext(value: text,
                                       caret: .init(location: 0, length: 0)))
        XCTAssertFalse(initial.beganOnSingleLine)
        let empty = try XCTUnwrap(DictationDestination.DraftContext(value: "",
                                     caret: .init(location: 0, length: 0)))
        let edit = try XCTUnwrap(DictationDestination.DraftEdit(context: empty, previous: text,
                                    text: text + " ещё", value: text, web: true))
        XCTAssertTrue(edit.context.beganOnSingleLine)
    }

    func testProjectionBudgetShrinksAcrossParagraphsAndStopsOnCancellation() async throws {
        let start = ContinuousClock.now
        let budget = DictationDestination.ProjectionBudget(start: start)
        XCTAssertEqual(try XCTUnwrap(budget.remaining(at: start)), 0.12, accuracy: 0.00001)
        for index in 1...119 {
            let now = start.advanced(by: .milliseconds(index))
            XCTAssertEqual(try XCTUnwrap(budget.remaining(at: now)), Float(120 - index) / 1000, accuracy: 0.00001)
        }
        XCTAssertNil(budget.remaining(at: start.advanced(by: .milliseconds(120))))
        XCTAssertNil(budget.remaining(at: start.advanced(by: .seconds(1))))
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return budget.remaining(at: start)
        }.value
        XCTAssertNil(cancelled)
    }

    func testBatchedParagraphMustExplicitlyReportNoSelection() throws {
        typealias Destination = DictationDestination
        for code: AXError in [.noValue, .cannotComplete, .attributeUnsupported, .success] {
            var status = code
            let value = try XCTUnwrap(AXValueCreate(.axError, &status))
            XCTAssertEqual(Destination.inactiveParagraph([kAXGroupRole, value]) {
                XCTFail("Do not override an explicit AX result")
                return .noValue
            }, code == .noValue)
            var reads = 0
            XCTAssertEqual(Destination.inactiveParagraph([kAXGroupRole, NSNull()]) {
                reads += 1
                return code
            }, code == .noValue)
            XCTAssertEqual(reads, 1)
        }
        let invalid: [[Any]] = [[], [kAXGroupRole], [kAXGroupRole, ""], [kAXGroupRole, "текст"],
                                [kAXTextAreaRole, NSNull()], [kAXGroupRole, NSNull(), NSNull()]]
        for pair in invalid {
            XCTAssertFalse(Destination.inactiveParagraph(pair) {
                XCTFail("Do not retry a mismatched group or actual selection")
                return .noValue
            })
        }
    }

    func testFieldMustStillMatchAfterReadingAllParagraphs() {
        let value = "Первый\nВторой\n🪴Å"
        let caret = CFRange(location: value.utf16.count - 2, length: 0)
        let same = DictationDestination.sameWebSnapshot
        XCTAssertTrue(same(value, caret, (value, caret)))
        XCTAssertFalse(same(value, caret, nil))
        XCTAssertFalse(same(value, caret, ("Первый\nТретий\n🪴Å", caret)))
        XCTAssertFalse(same(value, caret, ("Первый\nВторой\n🪴\u{212B}", caret)))
        XCTAssertFalse(same(value, caret, (value, CFRange(location: caret.location - 1, length: 0))))
        XCTAssertFalse(same(value, caret, (value, CFRange(location: caret.location, length: 1))))
    }

    @MainActor func testLateCaretOnLine69RequiresOneStableReadAtTarget() async throws {
        typealias Destination = DictationDestination
        let left = "До [" + (1...68).map { "Строка номер \($0) готова" }.joined(separator: ".\n")
        let right = "] После.", addition = ".\nСтрока номер 69 готова"
        let value = left + addition + right
        let context = try XCTUnwrap(Destination.DraftContext(value: left + right,
                                    caret: .init(location: left.utf16.count, length: 0), beganOnSingleLine: true))
        func caret(_ offset: Int) -> CFRange { .init(location: offset, length: 0) }
        let target = caret(1581)
        let adjustment = try XCTUnwrap(Destination.CaretAdjustment(context: context, addition: addition,
                                                                   value: value, target: target))
        XCTAssertEqual(adjustment.count, 69)
        for fieldFirst in [true, false] {
            var pending = adjustment
            var polls = 0, writes = 0
            let result = await Destination.deliverOnce(
                multilineWebCommit: true, settleParagraph: true, sleep: { _ in }, sessionActive: { true },
                send: { writes += 1; return true }, confirm: {
                    polls += 1
                    let old = (value, caret(1580)), new = (value, target)
                    switch polls {
                    case 1: return pending.observe(before: old, local: caret(21), after: old)
                    case 2: return pending.observe(before: old, local: caret(fieldFirst ? 21 : 22),
                                                   after: fieldFirst ? new : old)
                    case 3: return pending.observe(before: fieldFirst ? new : old, local: caret(fieldFirst ? 21 : 22),
                                                   after: new)
                    default: return pending.observe(before: new, local: caret(22), after: new)
                    }
                })
            XCTAssertTrue(result)
            XCTAssertEqual(polls, 4)
            XCTAssertEqual(writes, 1)
        }
    }

    func testCaretAdjustmentRejectsRollbackSelectionAndChangedText() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[Да]", caret: .init(location: 3, length: 0)))
        let addition = ".\nЕщё", value = "[Да.\nЕщё]"
        func caret(_ offset: Int, _ length: Int = 0) -> CFRange { .init(location: offset, length: length) }
        let state = try XCTUnwrap(Destination.CaretAdjustment(context: context, addition: addition,
                                                             value: value, target: caret(7)))
        XCTAssertNil(Destination.CaretAdjustment(context: context, addition: addition, value: value, target: caret(8)))
        let old = (value, caret(6)), new = (value, caret(7))
        for invalid in [("[Да]", caret(6)), ("[Да.\nЕще]", caret(7)), ("{Да.\nЕщё]", caret(7)),
                        (value, caret(6, 1)), (value, caret(5)), (value, caret(8))] {
            var pending = state
            XCTAssertNil(pending.observe(before: invalid, local: caret(2), after: invalid))
            XCTAssertNil(pending.observe(before: old, local: caret(3), after: invalid))
        }
        for local in [caret(1), caret(4), caret(2, 1)] {
            var pending = state
            XCTAssertNil(pending.observe(before: old, local: local, after: new))
        }
        var fieldFirst = state, paragraphFirst = state, reversed = state
        XCTAssertNil(reversed.observe(before: new, local: caret(3), after: old))
        XCTAssertEqual(fieldFirst.observe(before: new, local: caret(2), after: new), false)
        XCTAssertNil(fieldFirst.observe(before: old, local: caret(3), after: new))
        XCTAssertEqual(paragraphFirst.observe(before: old, local: caret(3), after: old), false)
        XCTAssertNil(paragraphFirst.observe(before: new, local: caret(2), after: new))
    }

    func testChromiumAppendsMoreLinesWithExactLocalAndGlobalCarets() throws {
        typealias Destination = DictationDestination
        let left = "👩🏽‍💻 [", right = "] Конец"
        let context = try XCTUnwrap(Destination.DraftContext(value: left + right,
                                    caret: .init(location: left.utf16.count, length: 0)))
        var previous = "Раз"
        var rawEnd = (left + previous).utf16.count
        for addition in ["!\nДва", " 🌙 уже", ".\nТри", " слова", "?\nЧетыре", ".\nПять"] {
            let next = previous + addition
            let before = left + previous + right, after = left + next + right
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                           text: next, value: before, web: true))
            XCTAssertTrue(edit.removed.isEmpty)
            XCTAssertEqual(edit.inserted, addition)
            XCTAssertEqual(Destination.richPreview(next), next)
            rawEnd += addition.filter { $0 != "\n" }.utf16.count
            let localEnd = try XCTUnwrap(next.split(separator: "\n").last).utf16.count
            let global = CFRange(location: rawEnd, length: 0)
            let local = CFRange(location: localEnd, length: 0)
            let caret = try XCTUnwrap(Destination.paragraphRange(after, raw: global, local: local))
            XCTAssertEqual(caret.location, (left + next).utf16.count)
            XCTAssertEqual(edit.context.confirmsWebAppend(addition, value: after, caret: caret), true)
            XCTAssertNil(Destination.paragraphRange(after, raw: global, local: .init(location: localEnd - 1, length: 0)))
            XCTAssertNil(Destination.paragraphRange(after, raw: .init(location: rawEnd + 1, length: 0), local: local))
            XCTAssertNil(Destination.paragraphRange(after, raw: global, local: .init(location: localEnd, length: 1)))
            XCTAssertNil(edit.context.confirmsWebAppend(addition, value: after + "!", caret: caret))
            previous = next
        }
        XCTAssertEqual(Destination.richPreview(previous + "!\nЯ"), previous)
        XCTAssertEqual(Destination.richPreview(previous + "!\n"), previous)
        XCTAssertNil(Destination.paragraphRange("А\nБ\n🌊", raw: .init(location: 3, length: 0),
                                                 local: .init(location: 1, length: 0)))
        XCTAssertNil(Destination.paragraphRange("А\n\nБ", raw: .init(location: 2, length: 0),
                                                 local: .init(location: 1, length: 0)))
    }

    func testFinalParagraphCorrectionAfterSeveralLiveBreaksNeedsBothLFs() throws {
        typealias Destination = DictationDestination
        let left = "До 🌊[", right = "] После"
        let context = try XCTUnwrap(Destination.DraftContext(value: left + right,
                                    caret: .init(location: left.utf16.count, length: 0)))
        let previous = "Один.\nДва!\nТри.\nЧетыре"
        let value = left + previous + right
        for prefix in ["Один", "Один.\nДва", "Один.\nДва!\nТри"] {
            let final = prefix + ".\n\nНовый абзац."
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                           text: final, value: value, web: true))
            XCTAssertEqual(edit.inserted, ".\n\nНовый абзац.")
            let logical = edit.context.range(for: edit.removed)
            let physical = try XCTUnwrap(Destination.crossingRange(logical, value: value))
            XCTAssertEqual(physical.location, (left + prefix).filter { $0 != "\n" }.utf16.count)
            XCTAssertEqual(physical.length, edit.removed.filter { $0 != "\n" }.utf16.count)
            XCTAssertEqual(Destination.replacing(logical, in: value, with: edit.inserted,
                                                 expectedSelection: edit.removed), left + final + right)
            XCTAssertTrue(edit.context.confirmsWebCommit(edit.inserted, value: left + final + right))
            let collapsed = final.replacingOccurrences(of: "\n\n", with: "\n")
            XCTAssertFalse(edit.context.confirmsWebCommit(edit.inserted, value: left + collapsed + right))
            XCTAssertFalse(edit.context.confirmsWebCommit(edit.inserted, value: left + final + final + right))
            XCTAssertFalse(edit.context.confirmsWebCommit(edit.inserted, value: left + final + "] Иначе"))
        }
    }

    func testFinalWebCorrectionRetractsVisibleBreaksInsideOnePhysicalSelection() throws {
        typealias Destination = DictationDestination
        let left = "До 🪴[", right = "] После"
        let context = try XCTUnwrap(Destination.DraftContext(value: left + right,
                                    caret: .init(location: left.utf16.count, length: 0)))
        for (prefix, removed, inserted) in [
            ("Один!\nВторой пример", ".\nТретья строка", ". Третья строка."),
            ("Один", "!\nВторой пример.\nТретья строка", "! Второй пример. Третья строка."),
            ("Один", "!\nВторой пример.\nТретья строка", "! Второй пример.\nТретья строка."),
            ("Первый.\nВторой", "👩🏽‍💻\nТретий", "👩🏽‍💻Третий"),
            ("Первый", ". \nВторой", ". Второй"),
            ("Первый.\nВторой", "!\nТретий", "!")
        ] {
            let previous = prefix + removed, final = prefix + inserted
            let value = left + previous + right
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                           text: final, value: value, web: true))
            XCTAssertEqual(edit.removed, removed)
            XCTAssertEqual(edit.inserted, inserted)
            let logical = edit.context.range(for: edit.removed)
            let physical = try XCTUnwrap(Destination.crossingRange(logical, value: value))
            XCTAssertEqual(physical.location, (left + prefix).filter { $0 != "\n" }.utf16.count)
            XCTAssertEqual(physical.length, removed.filter { $0 != "\n" }.utf16.count)
            XCTAssertEqual(Destination.replacing(logical, in: value, with: edit.inserted,
                                                 expectedSelection: edit.removed), left + final + right)
            XCTAssertTrue(edit.context.matches(edit.inserted, value: left + final + right))
            XCTAssertFalse(edit.context.matches(edit.inserted, value: left + final + final + right))
        }
    }

    func testRetractingBreakInNativeEditorKeepsMinimalSelection() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "", caret: .init(location: 0, length: 0)))
        let previous = "Первая.\nВторая"
        let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                       text: "Первая. Вторая", value: previous, web: false))
        XCTAssertEqual(edit.removed, "\nВторая")
        XCTAssertEqual(edit.inserted, " Вторая")
    }

    func testLiveWebBreakNeedsPrintableTextBeforeTheBreak() {
        let preview = DictationDestination.multilineWebPreview
        let first = "Привет, мир"
        XCTAssertEqual(preview(first + "!", "Привет"), first)
        XCTAssertEqual(preview(first + "!\n", first), first + "!\n")
        XCTAssertEqual(preview(first + "!\nСегодня.", first), first + "!\nСегодня")
        XCTAssertEqual(preview(first + "!\nСегодня.", "Привет мир"), first + "!\nСегодня")
        for breaks in ["\n", "\n\n"] {
            XCTAssertEqual(preview(breaks, ""), "")
            XCTAssertEqual(preview(first + breaks + "Сегодня", first), first + " Сегодня")
        }
        XCTAssertEqual(preview(first + "!\n\nСегодня", first), first + "! Сегодня")
        XCTAssertEqual(preview(first + "!\nСегодня", first + "!"), first + "! Сегодня")
        XCTAssertEqual(preview(first + "!\nСегодня", "Привет,"), first + "!\nСегодня")
        XCTAssertEqual(preview(first + "\n", first), first)
        XCTAssertEqual(preview(first + "\n\n", first), first)
        let two = first + "!\nСегодня"
        XCTAssertEqual(preview(two + " ясно.", two), two + " ясно")
        XCTAssertEqual(preview(two + ".\n\nЗавтра", two), two + ". Завтра")
        XCTAssertEqual(preview(two + ".\nЗавтра", two), two + ".\nЗавтра")
    }

    func testLiveWebBreakAndFollowingWordsAppendAtTheExactUTF16Caret() throws {
        typealias Destination = DictationDestination
        let left = "До 👩🏽‍💻 [", right = "] После 🌙"
        let context = try XCTUnwrap(Destination.DraftContext(
            value: left + right, caret: .init(location: left.utf16.count, length: 0)))
        var previous = "Привет, мир"
        for tail in ["!\nСегодня", " хорошая", " погода", ".\nДальше", " ещё"] {
            let before = left + previous + right
            let next = previous + tail
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: previous,
                                                           text: next, value: before, web: true))
            XCTAssertEqual(edit.removed, "")
            XCTAssertEqual(edit.inserted, tail)
            let caret = edit.context.range(for: "")
            XCTAssertEqual(caret.location, left.utf16.count + previous.utf16.count)
            XCTAssertEqual(edit.liveWebRefusal(snapshot: nil), .skippedForSelection)
            XCTAssertNil(edit.liveWebRefusal(snapshot: (before, caret)))
            XCTAssertEqual(edit.liveWebRefusal(snapshot: (before + "!", caret)), .interrupted)
            XCTAssertEqual(edit.liveWebRefusal(snapshot: (before, .init(location: 0, length: 0))), .interrupted)
            XCTAssertEqual(edit.context.confirmsWebAppend(tail, value: before, caret: caret), false)
            let after = try XCTUnwrap(Destination.replacing(caret, in: before, with: edit.inserted))
            XCTAssertEqual(after, left + next + right)
            let end = CFRange(location: caret.location + tail.utf16.count, length: 0)
            XCTAssertEqual(edit.context.confirmsWebAppend(tail, value: after, caret: end), true)
            XCTAssertTrue(context.owns(next, value: after, caret: end))
            previous = next
        }
    }

    @MainActor func testLiveWebBreakStopsOnFirstAmbiguousAXResultEvenIfExactTextReturns() async throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[Да]", caret: .init(location: 3, length: 0)))
        let tail = ".\nЕщё"
        let after = "[Да" + tail + "]"
        let end = CFRange(location: 3 + tail.utf16.count, length: 0)
        let changes: [(String?, CFRange?)] = [
            (nil, end), (after, nil), (after, .init(location: end.location - 1, length: 0)),
            (after, .init(location: end.location, length: 1)), ("[Да]", end),
            ("[Да.\rЕщё]", end), ("[Да.\u{2028}Ещё]", end), ("[Да. Ещё]", end),
            ("{Да.\nЕщё]", end), ("[Да.\nЕщё}", end), ("[Да.\nЕщёЕщё]", end)
        ]
        for (value, caret) in changes {
            var writes = 0, polls = 0
            let result = await Destination.deliverOnce(
                multilineWebCommit: true, sleep: { _ in }, sessionActive: { true },
                send: { writes += 1; return true }, confirm: {
                    polls += 1
                    if polls == 1 { return context.confirmsWebAppend(tail, value: "[Да]", caret: context.range(for: "")) }
                    if polls == 2 { return context.confirmsWebAppend(tail, value: value, caret: caret) }
                    return context.confirmsWebAppend(tail, value: after, caret: end)
                })
            XCTAssertFalse(result)
            XCTAssertEqual(writes, 1)
            XCTAssertEqual(polls, 2)
        }
        XCTAssertTrue(context.confirmsWebCommit(tail, value: "[Да.\rЕщё]"))
    }

    func testOnlyTheSingleWebParagraphMarkerCountsAsEmpty() {
        XCTAssertNil(DictationDestination.draftValue(nil, webEditor: true))
        XCTAssertEqual(DictationDestination.draftValue("\n", webEditor: true), "")
        XCTAssertEqual(DictationDestination.draftValue("\n", webEditor: false), "\n")
        for value in [" ", "\t", "\r\n", "\n\n", "\u{a0}", "слово\n", "\nтекст"] {
            XCTAssertEqual(DictationDestination.draftValue(value, webEditor: true), value)
        }
    }

    func testFinalWebConfirmationAcceptsOnlyBreaksInsideTheCommittedText() throws {
        let left = "До 🌊\r\n[", right = "] После\u{2028}"
        let context = try XCTUnwrap(DictationDestination.DraftContext(
            value: left + right, caret: CFRange(location: left.utf16.count, length: 0)))
        let expected = "Привет, мир!\n\nЕщё 🌙\n"
        for separator in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"] {
            let value = left + expected.replacingOccurrences(of: "\n", with: separator) + right
            XCTAssertTrue(context.confirmsWebCommit(expected, value: value))
            XCTAssertEqual(context.matches(expected, value: value), separator == "\n")
        }
        let mixed = "Привет, мир!\r\n\u{2029}Ещё 🌙\u{2028}"
        XCTAssertTrue(context.confirmsWebCommit(expected, value: left + mixed + right))
        for wrong in ["Привет, мир! Ещё 🌙 ", "Привет, мир!\nЕщё 🌙\n",
                      "Привет, мир!\n\nЕщё 🌙", "Привет, мир!\n\nЕще\u{308} 🌙\n",
                      "Привет, мир!\n\nЕщё 🌙\t", expected + expected] {
            XCTAssertFalse(context.confirmsWebCommit(expected, value: left + wrong + right))
        }
        XCTAssertFalse(context.confirmsWebCommit(expected, value: "До 🌊\n[" + mixed + right))
        XCTAssertFalse(context.confirmsWebCommit(expected, value: left + mixed + "] После\n"))
        XCTAssertFalse(context.confirmsWebCommit(expected, value: nil))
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

    func testInlineReplacementAndDiscardAtOriginalUTF16Offset() throws {
        for (prefix, suffix) in [("", "хвост"), ("👩‍💻е\u{308} ", " 🌙"), ("конец", "")] {
            let original = prefix + suffix
            let start = prefix.utf16.count
            let caret = CFRange(location: start, length: 0)
            let context = try XCTUnwrap(DictationDestination.DraftContext(value: original, caret: caret))
            var value = original
            var previous = ""
            for words in ["раз", "раз 🌙 два", "итог", ""] {
                XCTAssertTrue(context.canReplace(previous, with: words, in: value))
                let range = context.range(for: previous)
                XCTAssertEqual(range.location, start)
                XCTAssertEqual(range.length, previous.utf16.count)
                value = try XCTUnwrap(DictationDestination.replacing(range, in: value, with: words,
                                                                    expectedSelection: previous))
                XCTAssertEqual(value, prefix + words + suffix)
                let end = CFRange(location: start + words.utf16.count, length: 0)
                XCTAssertTrue(context.owns(words, value: value, caret: end))
                previous = words
            }
            XCTAssertEqual(value, original)
        }
    }

    func testIdenticalNeighbouringTextDoesNotProveInsertionOrAllowDuplicate() throws {
        let start = CFRange(location: 3, length: 0)
        let end = CFRange(location: 6, length: 0)
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "коткот", caret: start))
        XCTAssertFalse(context.owns("кот", value: "коткот", caret: end))
        XCTAssertTrue(context.owns("кот", value: "коткоткот", caret: end))
        XCTAssertFalse(context.canReplace("", with: "кот", in: "коткоткот"))
        XCTAssertFalse(context.owns("кот", value: "коткоткоткот", caret: end))
        XCTAssertFalse(context.owns("кот", value: "коткоткот", caret: start))
        XCTAssertFalse(context.owns("кот", value: "коткоткот", caret: CFRange(location: 6, length: 1)))
    }

    func testChangedSurroundingsInvalidateDraftEvenAtSameCaret() throws {
        let start = CFRange(location: 1, length: 0)
        let end = CFRange(location: 2, length: 0)
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "Å!", caret: start))
        XCTAssertTrue(context.owns("я", value: "Åя!", caret: end))
        // U+212B and U+00C5 compare equal as Swift Strings.
        for value in ["Åя!", "Ая!", "Åя?", "Åю!", "Åя!!"] {
            XCTAssertFalse(context.owns("я", value: value, caret: end))
            XCTAssertFalse(context.canReplace("я", with: "", in: value))
        }
        XCTAssertFalse(context.matches("", value: "Å?"))
        XCTAssertFalse(context.matches("я", value: nil))
    }

    func testInlineRejectsSelectionUnreadableDocumentAndSplitGraphemes() throws {
        typealias Context = DictationDestination.DraftContext
        let caret = CFRange(location: 1, length: 0)
        XCTAssertNil(Context(value: nil, caret: caret))
        XCTAssertNil(Context(value: "abc", caret: CFRange(location: 1, length: 1)))
        XCTAssertNil(Context(value: "🌊", caret: caret))
        XCTAssertNil(Context(value: "е\u{308}", caret: caret))
        XCTAssertNil(Context(value: String(repeating: "а", count: 65_537), caret: caret))
        let context = try XCTUnwrap(Context(value: "ab", caret: caret))
        XCTAssertFalse(context.canReplace("", with: "\u{308}", in: "ab"))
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

    @MainActor func testPromptCrossParagraphSelectionRequiresExactFragmentWithoutExtraFrame() async {
        let start = ContinuousClock.now
        let range = CFRange(location: 4, length: 3)
        for fragment in ["?\nЯ", "!\nЯ"] {
            var instant = start
            var checks = 0
            var writes = 0
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: range, draft: "?\nЯ", multilineWebCommit: true,
                now: { instant }, sleep: { instant = $0 }, sessionActive: { true },
                observe: {
                    checks += 1
                    XCTAssertEqual(instant, start)
                    return .init(range: range, fragment: fragment)
                }, insert: { writes += 1; return true })
            XCTAssertEqual(checks, 1)
            XCTAssertEqual(result, fragment == "?\nЯ")
            XCTAssertEqual(writes, result ? 1 : 0)
        }
    }

    @MainActor func testCrossParagraphSelectionOnlyWaitsForOriginalCaretBeforeAcknowledgement() async {
        let expected = CFRange(location: 5, length: 4)
        for reverted in [false, true] {
            var clock = ContinuousClock.now
            var checks = 0, writes = 0
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: expected, draft: "!\nДа", multilineWebCommit: true,
                now: { clock }, sleep: { clock = $0 }, sessionActive: { true },
                observe: {
                    checks += 1
                    if checks == 1 || (checks == 3 && reverted) {
                        return .init(range: .init(location: 9, length: 0), fragment: nil)
                    }
                    return .init(range: expected, fragment: checks == 2 ? nil : "!\nДа")
                }, insert: { writes += 1; return true })
            XCTAssertEqual(checks, 3)
            XCTAssertEqual(result, !reverted)
            XCTAssertEqual(writes, reverted ? 0 : 1)
        }
    }

    @MainActor func testPromptWebSelectionAndFrameDelayedAcknowledgement() async {
        let expected = CFRange(location: 1, length: 3)
        for multiline in [false, true] {
            for (ready, deadline) in [(2, 3), (16, 20), (40, 65)] {
                let start = ContinuousClock.now
                var instant = start
                var writes = 0
                let result = await DictationDestination.replaceWebDraftOnce(
                    expected: expected, draft: "кот", multilineWebCommit: multiline,
                    now: { instant }, sleep: { instant = $0 }, sessionActive: { true },
                    observe: {
                        if instant < start.advanced(by: .milliseconds(ready)) {
                            return .init(range: .init(location: 4, length: 0), fragment: nil)
                        }
                        return .init(range: expected, fragment: "кот")
                    }, insert: { writes += 1; return true })
                XCTAssertTrue(result)
                XCTAssertEqual(writes, 1)
                XCTAssertLessThanOrEqual(instant, start.advanced(by: .milliseconds(deadline)))
            }
        }
    }

    @MainActor func testLateWebSelectionInsertsOnlyOnceEvenIfDeliveryIsUnconfirmed() async {
        let expected = CFRange(location: 3, length: 3)
        let start = ContinuousClock.now
        for confirmed in [true, false] {
            var instant = start
            var writes = 0
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: expected, draft: "а🌙", now: { instant }, sleep: { instant = $0 },
                sessionActive: { true }, observe: {
                    if instant < start.advanced(by: .milliseconds(265)) { return .init(range: CFRange(location: 6, length: 0), fragment: nil) }
                    return .init(range: expected, fragment: instant < start.advanced(by: .milliseconds(465)) ? nil : "а🌙")
                }, insert: {
                    writes += 1
                    return confirmed
                })
            XCTAssertEqual(result, confirmed)
            XCTAssertEqual(instant, start.advanced(by: .milliseconds(465)))
            XCTAssertEqual(writes, 1)
        }
    }

    @MainActor func testFinalWebCommitWaitsForSelectionAndLineBreakWithoutReplayingText() async throws {
        typealias Destination = DictationDestination
        let text = "Привет, мир!\nСегодня хорошая погода."
        let flat = Destination.webPreview(text)
        let context = try XCTUnwrap(Destination.DraftContext(value: "До [] После", caret: .init(location: 4, length: 0)))
        let before = "До [" + flat + "] После"
        let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: flat, text: text,
                                                       value: before, web: true))
        let range = edit.context.range(for: edit.removed)
        let start = ContinuousClock.now
        for accepts in [true, false] {
            var instant = start
            var writes = 0
            let result = await Destination.replaceWebDraftOnce(
                expected: range, draft: edit.removed, multilineWebCommit: true,
                now: { instant }, sleep: { instant = $0 }, sessionActive: { true },
                observe: {
                    let ready = instant >= start.advanced(by: .milliseconds(600))
                    return .init(range: range, fragment: ready ? edit.removed : "")
                }, insert: {
                    let selected = instant
                    XCTAssertGreaterThan(selected, start.advanced(by: .milliseconds(500)))
                    return await Destination.deliverOnce(
                        multilineWebCommit: true, now: { instant }, sleep: { instant = $0 },
                        sessionActive: { true }, send: { writes += 1; return true }, confirm: {
                            let ready = accepts && instant >= selected.advanced(by: .milliseconds(800))
                            let value = ready ? "До [Привет, мир!\r\nСегодня хорошая погода.] После" : before
                            return edit.context.confirmsWebCommit(edit.inserted, value: value)
                        })
                })
            XCTAssertEqual(result, accepts)
            XCTAssertEqual(writes, 1)
        }
    }

    @MainActor func testWebSelectionRejectsInterveningChangesEvenIfExpectedTextReturns() async {
        typealias Sample = DictationDestination.DraftSelection
        let expected = CFRange(location: 2, length: 3)
        let pending = Sample(range: expected, fragment: nil)
        let caret = Sample(range: CFRange(location: 5, length: 0), fragment: nil)
        let changes: [[Sample?]] = [
            [caret, nil], // Lost focus or changed surrounding text.
            [caret, .init(range: CFRange(location: 4, length: 0), fragment: nil)],
            [caret, .init(range: CFRange(location: 7, length: 3), fragment: "кот")],
            [pending, caret],
            [pending, .init(range: expected, fragment: "дом")]
        ]
        for samples in changes {
            var reads = 0
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: expected, draft: "кот", sleep: { _ in }, sessionActive: { true },
                observe: {
                    defer { reads += 1 }
                    return reads < samples.count ? samples[reads] : Sample(range: expected, fragment: "кот")
                }, insert: { XCTFail("Selection changed"); return true })
            XCTAssertFalse(result)
            XCTAssertEqual(reads, samples.count)
        }
    }

    @MainActor func testWebSelectionStopsAtDeadlineOrSessionLossDuringRead() async {
        let expected = CFRange(location: 0, length: 3)
        for expired in [true, false] {
            var instant = ContinuousClock.now
            var active = true
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: expected, draft: "кот", now: { instant }, sleep: { instant = $0 },
                sessionActive: { active }, observe: {
                    if expired { instant = instant.advanced(by: .milliseconds(500)) }
                    else { active = false }
                    return .init(range: expected, fragment: "кот")
                }, insert: { XCTFail("Stale selection"); return true })
            XCTAssertFalse(result)
        }
    }

    @MainActor func testPendingWebSelectionStopsPollingOnCancellationOrTimeout() async {
        let expected = CFRange(location: 0, length: 3)
        for cancel in [true, false] {
            var instant = ContinuousClock.now
            var reads = 0
            let result = await DictationDestination.replaceWebDraftOnce(
                expected: expected, draft: "кот", now: { instant }, sleep: {
                    if cancel { throw CancellationError() }
                    instant = $0
                }, sessionActive: { true }, observe: {
                    reads += 1
                    return .init(range: expected, fragment: nil)
                }, insert: { XCTFail("Unconfirmed selection"); return true })
            XCTAssertFalse(result)
            XCTAssertEqual(reads, cancel ? 1 : 7)
        }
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

    @MainActor func testWebCommitStopsAtLossOfFocusOrDeadlineEvenDuringAnAXRead() async {
        for lostFocus in [true, false] {
            var instant = ContinuousClock.now
            var reads = 0, writes = 0
            let result = await DictationDestination.deliverOnce(
                multilineWebCommit: true, now: { instant }, sleep: { instant = $0 },
                sessionActive: { true }, send: { writes += 1; return true }, confirm: {
                    reads += 1
                    if lostFocus { return nil }
                    instant = instant.advanced(by: .milliseconds(1_000))
                    return true
                })
            XCTAssertFalse(result)
            XCTAssertEqual(reads, 1)
            XCTAssertEqual(writes, 1)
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
        XCTAssertTrue(DictationDestination.permitsInsertion(role: kAXTextAreaRole, subrole: nil,
            result: .attributeUnsupported, secureInput: false))
        XCTAssertFalse(DictationDestination.permitsInsertion(role: kAXTextAreaRole, subrole: nil,
            result: .attributeUnsupported, secureInput: true))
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
