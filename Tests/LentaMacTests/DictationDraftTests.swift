import AppKit
import XCTest
@testable import Lenta

final class DictationDraftTests: XCTestCase {
    func testThreeLiveWebLinesAppendWithoutSelectingOrChangingSurroundingText() throws {
        typealias Destination = DictationDestination
        let prefix = "До 🧪 [", suffix = "] После"
        let context = try XCTUnwrap(Destination.DraftContext(value: prefix + suffix,
            caret: .init(location: prefix.utf16.count, length: 0)))
        var draft = DictationDraft()
        var value = prefix + suffix
        let raw = ["Один", "Один!", "Один!\n", "Один!\nВторой",
                   "Один!\nВторой пример", "Один!\nВторой пример.",
                   "Один!\nВторой пример.\n", "Один!\nВторой пример.\nТретья",
                   "Один!\nВторой пример.\nТретья строка", "Один!\nВторой пример.\nТретья строка готова"]
        for words in raw {
            let text = Destination.multilineWebPreview(words, confirmed: draft.confirmed)
            let preview = Destination.richPreview(text)
            guard draft.observe(words, preview: preview, web: true, language: "ru") else { continue }
            let next = try XCTUnwrap(draft.pendingPreview)
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: draft.confirmed,
                                                           text: next, value: value, web: true))
            XCTAssertTrue(edit.removed.isEmpty)
            let caret = CFRange(location: prefix.utf16.count + draft.confirmed.utf16.count, length: 0)
            XCTAssertNil(edit.liveWebRefusal(snapshot: (value, caret)))
            value = try XCTUnwrap(Destination.replacing(caret, in: value, with: edit.inserted))
            XCTAssertEqual(value, prefix + next + suffix)
            draft.completeWrite(true)
        }
        XCTAssertEqual(draft.confirmed, "Один!\nВторой пример.\nТретья строка")
    }

    func testSpokenBreakCanFollowAWordAndLeadingSpaceInTwoAppends() {
        let start = ContinuousClock.now
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Проверь", web: true, now: start))
        draft.completeWrite(true)
        let next = "Проверь это.\n"
        XCTAssertEqual(DictationDestination.multilineWebPreview(next, confirmed: draft.confirmed), next)
        XCTAssertFalse(draft.observe(next, web: true, now: start))
        XCTAssertTrue(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(700))))
        XCTAssertEqual(draft.pendingPreview, "Проверь это")
        draft.completeWrite(true)
        XCTAssertTrue(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(800))))
        XCTAssertEqual(draft.pendingPreview, next)
        draft.completeWrite(true)
        XCTAssertFalse(draft.readyToSettle(at: start.advanced(by: .seconds(2))))
    }

    func testAmbiguousCommandsYieldToCorrectionsOrSettleAsLiteralWords() {
        let start = ContinuousClock.now
        for tail in ["Но", "Новая страна", "— восклицал", "Восклицает"] {
            for corrected in [true, false] {
                var draft = DictationDraft()
                let base = "Привет, мир"
                let phrase = base + "! " + tail
                for input in ["Привет", base, phrase, phrase] {
                    if draft.observe(input, web: true, language: "ru", now: start) { draft.completeWrite(true) }
                }
                XCTAssertFalse(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(700))))
                XCTAssertEqual(draft.confirmed, base)
                XCTAssertEqual(draft.lastNonempty, phrase)
                let line = base + "!\n"
                XCTAssertTrue(draft.observe(corrected ? line : nil, web: true, language: "ru",
                                            now: start.advanced(by: .milliseconds(1050))))
                XCTAssertEqual(draft.pendingPreview, corrected ? line : phrase)
                draft.completeWrite(true)
                XCTAssertFalse(draft.readyToSettle(at: start.advanced(by: .seconds(3))))
            }
        }
        let boundary = DictationFormatting.commandBoundary
        XCTAssertNil(boundary("Welcome! New York", "en"))
        XCTAssertNil(boundary("Start now! New 2027 plans", "en"))
        XCTAssertNil(boundary("Товар готов! Новый № 12", "ru"))
        XCTAssertNil(boundary("Здорово! Но я", "ru"))
        XCTAssertNil(boundary("Здорово!\nНо", "ru"))
        XCTAssertNil(boundary("Здорово! Но", "fr"))
        XCTAssertEqual(boundary("Well done! Exclaim", "en"), "Well done!")
        XCTAssertEqual(boundary("Well done! New li", "en"), "Well done!")
    }

    func testSharedPunctuationCanCarryAFollowingWebBreak() {
        var draft = DictationDraft()
        let start = ContinuousClock.now
        for line in ["Привет", "Привет, мир", "Привет, мир! З", "Привет, мир! Но"] {
            if draft.observe(line, preview: line, web: true, now: start) { draft.completeWrite(true) }
        }
        XCTAssertEqual(draft.confirmed, "Привет, мир")
        let lines = "Привет, мир!\n"
        XCTAssertTrue(draft.observe(lines, preview: lines, web: true, now: start))
        XCTAssertEqual(draft.pendingPreview, lines)
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(750))))
    }

    func testRevisedTailReleasesWholeWordsBeforeAPause() {
        let start = ContinuousClock.now
        for web in [false, true] {
            var draft = DictationDraft()
            func update(_ text: String, _ milliseconds: Int) -> Bool {
                let prefix = DictationFormatting.previewPrefix(text, language: "ru")
                let visible = web ? DictationDestination.multilineWebPreview(prefix, confirmed: draft.confirmed) : prefix
                return draft.observe(text, preview: visible, now: start.advanced(by: .milliseconds(milliseconds)))
            }
            XCTAssertTrue(update("Проверь редактора.", 0))
            draft.completeWrite(.confirmed)
            XCTAssertFalse(update("Проверь это, новая.", 600))
            XCTAssertTrue(update("Проверь это\n", 1_200))
            XCTAssertEqual(draft.pendingPreview, "Проверь это")
            XCTAssertEqual(draft.lastNonempty, "Проверь это\n")
        }
    }

    func testRevisingPunctuationAfterALongerFalseStartDoesNotLockItIn() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Привет, записывайся!"))
        draft.completeWrite(.confirmed)
        for words in ["Привет, мировосклицательный знак новая",
                      "Привет, мировосклицательный знак, новая строка сегодня.",
                      "Привет, мир и!\nСегодня хорошая по"] {
            if draft.observe(words) { draft.completeWrite(.confirmed) }
            XCTAssertFalse(draft.confirmed.contains("мировосклицательный"))
        }
    }

    func testLongOpeningWithBoundarySettlesEarlierWithoutReleasingTheTail() {
        let start = ContinuousClock.now
        var draft = DictationDraft()
        XCTAssertFalse(draft.observe("Проверяем работу", web: true, now: start))
        XCTAssertTrue(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(400))))
        XCTAssertEqual(draft.pendingPreview, "Проверяем")
        var lone = DictationDraft()
        XCTAssertFalse(lone.observe("Приветствую", web: true, now: start))
        XCTAssertFalse(lone.observe(nil, web: true, now: start.advanced(by: .milliseconds(400))))
    }

    func testSpeculativeWebOpeningCanShrinkBeforeFirstWrite() {
        var draft = DictationDraft()
        let start = ContinuousClock.now
        XCTAssertFalse(draft.observe("Приветствую", web: true, now: start))
        XCTAssertFalse(draft.observe(nil, web: true, now: start.advanced(by: .milliseconds(300))))
        XCTAssertTrue(draft.observe("Привет,", web: true, now: start.advanced(by: .milliseconds(400))))
        XCTAssertEqual(draft.pendingPreview, "Привет")
        draft.completeWrite(true)
        for text in ["Привет, мир!", "Привет, мир!\nСегодня", "Привет, мир!\nСегодня хорошая"] {
            if draft.observe(text, web: true) { draft.completeWrite(true) }
        }
        XCTAssertEqual(draft.confirmed, "Привет, мир!\nСегодня")
    }

    func testRetractedOpeningSuffixResumesBeforeFinalCommit() throws {
        for first in ["Приветствую", "Приветствую вас.", "ПРИВЕТСТВУЮ"] {
            var draft = DictationDraft()
            XCTAssertFalse(draft.observe(first, web: true))
            XCTAssertTrue(draft.observe(nil, web: true, now: .now.advanced(by: .seconds(1))))
            draft.completeWrite(true)
            let initial = draft.confirmed
            XCTAssertFalse(draft.observe("Привет, мир", web: true))
            XCTAssertFalse(draft.observe(nil, web: true, now: .now.advanced(by: .seconds(1))))
            XCTAssertTrue(draft.observe("Привет, мир! Следом", web: true))
            XCTAssertEqual(draft.pendingPreview, initial + ", мир")
            draft.completeWrite(true)
            let secondLine = "Привет, мир!\nСегодня"
            _ = draft.observe(secondLine, web: true)
            if draft.pendingPreview != nil { draft.completeWrite(true) }
            XCTAssertTrue(draft.observe(secondLine + " хорошая", web: true))
            XCTAssertEqual(draft.pendingPreview, initial + ", мир! Сегодня")
            draft.completeWrite(true)
            let final = secondLine + " хорошая погода."
            let context = try XCTUnwrap(DictationDestination.DraftContext(value: "[]", caret: .init(location: 1, length: 0)))
            let value = "[" + draft.confirmed + "]"
            let edit = try XCTUnwrap(DictationDestination.DraftEdit(context: context, previous: draft.confirmed,
                                                                   text: final, value: value, web: true))
            XCTAssertEqual(DictationDestination.replacing(edit.context.range(for: edit.removed), in: value,
                with: edit.inserted, expectedSelection: edit.removed), "[" + final + "]")
        }
    }

    func testRetractedOpeningRejectsUnrelatedAndAmbiguousRestarts() {
        for phrase in ["Кот играет", "Привет, привет", "Привет, 42", "Совсем другой текст"] {
            var draft = DictationDraft()
            XCTAssertTrue(draft.observe("Приветствую"))
            draft.completeWrite(true)
            XCTAssertFalse(draft.observe(phrase))
            XCTAssertFalse(draft.observe(phrase + " здесь"))
            XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        }
    }

    func testCorrectedOpeningKeepsAppendingUntilFinalEdit() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[]", caret: .init(location: 1, length: 0)))
        for (original, revision, stable, visible, continuation) in [
            ("Эта точка.", "Это точка доступа.", "Это точка доступа", "Эта точка доступа", " здесь"),
            ("Наши точки зрения.", "Наша точка зрения ребёнка.", "Наша точка зрения", "Наши точка зрения", " изменилась")
        ] {
            for web in [false, true] {
                var draft = DictationDraft()
                let first = String(original.prefix { !$0.isWhitespace })
                XCTAssertTrue(draft.observe(original))
                draft.completeWrite(.confirmed)
                XCTAssertEqual(draft.confirmed, first)
                XCTAssertFalse(draft.observe(revision))
                XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
                let corrected = stable + continuation
                XCTAssertTrue(draft.observe(corrected))
                XCTAssertEqual(draft.pendingPreview, visible)
                let append = try XCTUnwrap(Destination.DraftEdit(context: context, previous: first,
                    text: visible, value: "[" + first + "]", web: web))
                XCTAssertTrue(append.removed.isEmpty)
                draft.completeWrite(.confirmed)
                XCTAssertTrue(draft.observe(corrected + "."))
                XCTAssertEqual(draft.pendingPreview, visible + continuation)
                draft.completeWrite(.confirmed)
                let value = "[" + draft.confirmed + "]"
                let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: draft.confirmed,
                    text: corrected + ".", value: value, web: web))
                XCTAssertEqual(Destination.replacing(edit.context.range(for: edit.removed), in: value,
                    with: edit.inserted, expectedSelection: edit.removed), "[" + corrected + ".]")
                XCTAssertEqual(draft.lastNonempty, corrected + ".")
            }
        }
    }

    func testFirstWordSimilarityAloneCannotJoinUnrelatedOrAmbiguousPhrases() {
        for (original, correction) in [
            ("Эта точка.", "Это совсем другая фраза"),
            ("Эта точка.", "Это точка это точка"),
            ("Наши точки зрения.", "Наша точка доступа"),
            ("Кот и собака", "Код и текст"),
            ("Мой", "Вчера мой брат"),
            ("Кот", "Код написан")
        ] {
            var draft = DictationDraft()
            XCTAssertTrue(draft.observe(original))
            draft.completeWrite(.confirmed)
            let first = draft.confirmed
            XCTAssertFalse(draft.observe(correction))
            XCTAssertFalse(draft.observe(correction + " снова"))
            XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
            XCTAssertEqual(draft.confirmed, first)
            XCTAssertEqual(draft.lastNonempty, correction + " снова")
        }
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Эта точка."))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe(""))
        XCTAssertFalse(draft.observe("Это точка доступа."))
        XCTAssertFalse(draft.observe("Это точка доступа здесь"))
        XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
    }

    func testShiftedAnchorRetainsPunctuationBeforeLineBreakWithoutSelection() throws {
        typealias Destination = DictationDestination
        let first = "Привет мир"
        let context = try XCTUnwrap(Destination.DraftContext(value: "", caret: .init(location: 0, length: 0)))
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe(first))
        draft.completeWrite(.confirmed)
        XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("Привет, мир!\nСегодня"))
        XCTAssertTrue(draft.observe("Привет, мир!\nСегодня хорошо"))
        let visible = try XCTUnwrap(draft.pendingPreview)
        XCTAssertEqual(visible, first + "!\nСегодня")
        let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: first,
            text: visible, value: first, web: true))
        XCTAssertTrue(edit.removed.isEmpty)
        XCTAssertEqual(edit.inserted, "!\nСегодня")
    }

    func testSpeculativeFirstSentenceDoesNotFreezeEnglishOrRussianInput() {
        let cases = [
            (["Hello, Comp.", "Hello, Comp. comm", "Hello, World Exx.", "Hello, world exclamation.",
              "Hello, world! New pair.", "Hello, world!\n\nToday.", "Hello, World!\n\nToday is a beautiful.",
              "Hello, World!\n\nToday is a beautiful day."], "Hello", "Comp", "Today is a beautiful"),
            (["Привет, записывайся!", "Привет, я мировоскрес!", "Привет, я мировоскрес! мира",
              "Привет, мир, восклицательный!", "Привет, мировосклицательный знак новая",
              "Привет, мировосклицательный знак, новая строка сегодня",
              "Привет, мировосклицательный знак, новая строка сегодня хорош.",
              "Привет, мировосклицательный знак, новая строка сегодня — хорошая погода."],
             "Привет", "записывайся", "сегодня")
        ]
        for (changes, first, falseStart, ending) in cases {
            for web in [true, false] {
                var draft = DictationDraft()
                for (i, words) in changes.enumerated() {
                    if draft.observe(words, preview: web ? DictationDestination.webPreview(words) : nil) {
                        XCTAssertTrue(draft.pendingPreview?.hasPrefix(draft.confirmed) == true)
                        draft.completeWrite(.confirmed)
                    }
                    if i == 0 { XCTAssertEqual(draft.confirmed, first) }
                    XCTAssertFalse(draft.confirmed.contains(falseStart))
                }
                XCTAssertTrue(draft.confirmed.hasSuffix(ending), draft.confirmed)
                XCTAssertEqual(draft.lastNonempty, changes.last)
            }
        }
    }

    func testRevisionCannotExposeSharedLettersInsideAnUnstableWord() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Мой"))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("Мой кодекс"))
        XCTAssertFalse(draft.observe("Мой код готов"))
        XCTAssertTrue(draft.observe("Мой код готов сейчас"))
        XCTAssertEqual(draft.pendingPreview, "Мой код готов")
    }

    func testWebAndNativeCorrectionsOnlyAppendUntilOneFinalEdit() throws {
        typealias Destination = DictationDestination
        let context = try XCTUnwrap(Destination.DraftContext(value: "[]", caret: .init(location: 1, length: 0)))
        for web in [true, false] {
            var draft = DictationDraft()
            var value = "[]"
            let updates: [(String, String?)] = [
                ("Мой", "Мой"), ("Мой кот", nil), ("Мой код", nil), ("Мой", nil),
                ("Мой код", nil), ("Мой код\nГотов", " код"), ("Мой код\nГотово", nil),
                ("Мой код\nГотово сейчас", web ? " Готово" : "\nГотово"),
                ("Мой код\nГотово сейчас!", " сейчас")
            ]
            for (words, addition) in updates {
                let before = draft.confirmed
                XCTAssertEqual(draft.observe(words, preview: web ? Destination.webPreview(words) : nil), addition != nil)
                XCTAssertEqual(draft.lastNonempty, words)
                XCTAssertEqual(draft.confirmed, before)
                guard let addition else {
                    XCTAssertNil(draft.pendingPreview)
                    continue
                }
                let next = try XCTUnwrap(draft.pendingPreview)
                let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: before, text: next,
                                                              value: value, web: web))
                XCTAssertTrue(edit.removed.isEmpty)
                XCTAssertEqual(edit.inserted, addition)
                value = try XCTUnwrap(Destination.replacing(edit.context.range(for: ""), in: value, with: edit.inserted))
                draft.completeWrite(.confirmed)
                XCTAssertNil(draft.pendingPreview)
                XCTAssertEqual(value, "[" + draft.confirmed + "]")
            }
            let final = "Мой код.\nГотово сейчас!"
            let edit = try XCTUnwrap(Destination.DraftEdit(context: context, previous: draft.confirmed, text: final,
                                                          value: value, web: web))
            let actual = Destination.replacing(edit.context.range(for: edit.removed), in: value,
                                               with: edit.inserted, expectedSelection: edit.removed)
            XCTAssertEqual(actual, "[" + final + "]")
        }
    }

    func testPauseSettlesOnlyLatestWordsAndNeverSendsTwice() {
        var draft = DictationDraft()
        let start = ContinuousClock.now
        XCTAssertTrue(draft.observe("Мой", now: start))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("Мой кот", now: start))
        let correction = start.advanced(by: .milliseconds(300))
        XCTAssertFalse(draft.observe("Мой код", now: correction))
        XCTAssertFalse(draft.observe(nil, now: start.advanced(by: .milliseconds(400))))
        XCTAssertFalse(draft.observe(nil, now: correction.advanced(by: .milliseconds(600))))
        XCTAssertTrue(draft.observe(nil, now: correction.advanced(by: .milliseconds(700))))
        XCTAssertEqual(draft.pendingPreview, "Мой код")
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe(nil, now: start.advanced(by: .seconds(2))))
        XCTAssertEqual(draft.confirmed, "Мой код")
    }

    func testResumeAfterAnUnambiguousShiftWithoutReplayingWords() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("раз два"))
        draft.completeWrite(.confirmed)
        XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("ноль раз два."))
        XCTAssertFalse(draft.observe("ноль раз два. Три"))
        XCTAssertTrue(draft.observe("ноль раз два. Три четыре"))
        XCTAssertEqual(draft.pendingPreview, "раз два Три")
        draft.completeWrite(.confirmed)
        XCTAssertTrue(draft.observe("ноль раз два. Три четыре пять"))
        XCTAssertEqual(draft.pendingPreview, "раз два Три четыре")
        XCTAssertEqual(draft.lastNonempty, "ноль раз два. Три четыре пять")
    }

    func testUnrelatedOrAmbiguousReplacementNeverSplicesTailsOrGraphemes() {
        for (first, correction, growth) in [
            ("раз два", "всё изменилось", "всё изменилось и готово"),
            ("раз два", "ноль раз два раз два", "ноль раз два раз два три"),
            ("е", "е\u{308}", "ёлка растёт"),
            ("👩", "👩🏻‍💻", "👩🏻‍💻 пишет")
        ] {
            var draft = DictationDraft()
            XCTAssertTrue(draft.observe(first))
            draft.completeWrite(.confirmed)
            if draft.confirmed != first {
                XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
                draft.completeWrite(.confirmed)
            }
            XCTAssertFalse(draft.observe(correction))
            XCTAssertFalse(draft.observe(growth))
            XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
            XCTAssertNil(draft.pendingPreview)
            XCTAssertEqual(draft.confirmed, first)
            XCTAssertEqual(draft.lastNonempty, growth)
            XCTAssertFalse(draft.interrupted)
        }
    }

    func testWebBreakWithACompleteFollowingWordAdvancesBeforeTheNextTick() {
        for (next, expected) in [
            ("Один.\nОткрой отчёт", true),
            ("Один.\nОткрой", false),
            ("Один.\nЯ здесь", false),
            ("Один.\n\nОткрой отчёт", false),
            ("Один!\nОткрой отчёт", false),
            ("Один.\nОткр-ой отчёт", false)
        ] {
            var draft = DictationDraft()
            func update(_ words: String) -> Bool {
                let text = DictationDestination.multilineWebPreview(words, confirmed: draft.confirmed)
                return draft.observe(words, preview: DictationDestination.richPreview(text),
                                     web: true, language: "ru")
            }
            XCTAssertTrue(update("Один"))
            draft.completeWrite(.confirmed)
            XCTAssertFalse(update("Один.\n"))
            XCTAssertEqual(update(next), expected, next)
            XCTAssertEqual(draft.pendingPreview, expected ? "Один.\nОткрой" : nil, next)
            XCTAssertEqual(draft.lastNonempty, next)
        }
    }

    func testSpokenCommandHidesOnlySpeculativeWordsAndResumesOnNextLine() {
        for web in [true, false] {
            var draft = DictationDraft()
            func update(_ words: String) -> Bool {
                let prefix = DictationFormatting.previewPrefix(words, language: "ru")
                return draft.observe(words, preview: web ? DictationDestination.webPreview(prefix) : prefix)
            }
            let first = "Привет, мир!"
            XCTAssertTrue(update(first + " Новая"))
            XCTAssertEqual(draft.pendingPreview, "Привет")
            draft.completeWrite(.confirmed)
            XCTAssertFalse(update(first + " Новая ст"))
            XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
            draft.completeWrite(.confirmed)
            XCTAssertEqual(draft.confirmed, first)
            XCTAssertEqual(draft.lastNonempty, first + " Новая ст")
            if web {
                XCTAssertFalse(update(first + "\n"))
            } else {
                XCTAssertTrue(update(first + "\n"))
                XCTAssertEqual(draft.pendingPreview, first + "\n")
                draft.completeWrite(.confirmed)
            }
            XCTAssertFalse(update(first + "\nСегодня"))
            XCTAssertTrue(update(first + "\nСегодня хорошая погода."))
            draft.completeWrite(.confirmed)
            XCTAssertEqual(draft.confirmed, first + (web ? " " : "\n") + "Сегодня")
            XCTAssertEqual(draft.lastNonempty, first + "\nСегодня хорошая погода.")
        }
    }

    func testUnspacedScriptAdvancesAcrossWholeGraphemes() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("你"))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("你好"))
        XCTAssertTrue(draft.observe("你好世界"))
        XCTAssertEqual(draft.pendingPreview, "你好")
    }

    func testWebPreviewAdvancesOnlyAfterAcknowledgement() {
        for skip in [DictationDestination.PreviewResult.skippedForSelection, .skippedForModifiers] {
            var draft = DictationDraft()
            XCTAssertTrue(draft.observe("Код", preview: "Код"))
            draft.completeWrite(.confirmed)
            XCTAssertFalse(draft.observe("Код готов", preview: "Код готов"))
            XCTAssertTrue(draft.observe("Код готов сейчас", preview: "Код готов сейчас"))
            XCTAssertEqual(draft.pendingPreview, "Код готов")
            XCTAssertFalse(draft.observe("ещё", preview: "ещё"))
            XCTAssertEqual(draft.confirmed, "Код")
            draft.completeWrite(skip)
            XCTAssertNil(draft.pendingPreview)
            XCTAssertFalse(draft.interrupted)
            XCTAssertTrue(draft.observe("Код готов сейчас!", preview: "Код готов сейчас!"))
            XCTAssertEqual(draft.pendingPreview, "Код готов сейчас")
            draft.completeWrite(.interrupted)
            XCTAssertTrue(draft.interrupted)
            XCTAssertNil(draft.pendingPreview)
            XCTAssertEqual(draft.confirmed, "Код")
            XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
            XCTAssertFalse(draft.observe("Код готов сейчас!"))
        }
    }

    func testWebPreviewKeepsLineBreaksForHistoryWhenFinalDecodeFails() {
        var draft = DictationDraft()
        let flat = "Первая строка Вторая строка"
        let lines = "Первая строка\nВторая строка"
        XCTAssertTrue(draft.observe(flat))
        draft.completeWrite(true)
        XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe(lines, preview: DictationDestination.webPreview(lines)))
        XCTAssertEqual(draft.confirmed, flat)
        XCTAssertEqual(draft.lastNonempty, lines)
        XCTAssertFalse(draft.observe(lines + "!", preview: flat + "!"))
        XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        draft.completeWrite(true)
        XCTAssertEqual(draft.confirmed, flat + "!")
        XCTAssertEqual(draft.lastNonempty, lines + "!")
    }

    func testModifierReleaseResumesPendingWordWithoutMoreSpeech() {
        let start = ContinuousClock.now
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Мой", now: start))
        draft.completeWrite(.confirmed)
        XCTAssertFalse(draft.observe("Мой код", now: start))
        XCTAssertFalse(draft.observe(nil, modifiersHeld: true, now: start.advanced(by: .milliseconds(700))))
        XCTAssertTrue(draft.observe(nil, now: start.advanced(by: .milliseconds(800))))
        XCTAssertEqual(draft.pendingPreview, "Мой код")
        draft.completeWrite(.skippedForModifiers)
        XCTAssertTrue(draft.observe(nil, now: start.advanced(by: .seconds(2))))
        draft.completeWrite(.confirmed)
        XCTAssertEqual(draft.confirmed, "Мой код")
        XCTAssertFalse(draft.observe(nil, now: start.advanced(by: .seconds(3))))
    }

    func testShortcutSkipsPreviewWithoutAbandoningFinalInsertion() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("Привет"))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe("Привет, мир", modifiersHeld: true))
        XCTAssertFalse(draft.observe(nil, modifiersHeld: true, now: .now.advanced(by: .seconds(1))))
        XCTAssertEqual(draft.confirmed, "Привет")
        XCTAssertEqual(draft.lastNonempty, "Привет, мир")
        XCTAssertFalse(draft.interrupted)
        XCTAssertTrue(draft.observe("Привет, мир!"))
        draft.completeWrite(true)
        XCTAssertEqual(draft.confirmed, "Привет, мир")
        XCTAssertEqual(draft.lastNonempty, "Привет, мир!")
    }

    @MainActor func testShortcutAfterObservationPreservesFinalEligibilityOnlyBeforeWrite() async {
        for previous in ["", "Привет"] {
            var draft = DictationDraft()
            if !previous.isEmpty {
                XCTAssertTrue(draft.observe(previous))
                draft.completeWrite(.confirmed)
                XCTAssertFalse(draft.observe("Привет, мир", modifiersHeld: false))
                XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
            } else {
                XCTAssertTrue(draft.observe("Привет, мир", modifiersHeld: false))
            }
            var waits = 0
            let result = await DictationDestination.attemptPreview(
                modifiersHeld: { true }, sessionActive: { true }, ownsDraft: { true },
                sleep: { waits += 1 }, write: { XCTFail("Shortcut still held"); return .confirmed })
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
        XCTAssertFalse(draft.observe("утро за городом"))
        XCTAssertFalse(draft.observe(""))
        XCTAssertFalse(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
        XCTAssertEqual(draft.confirmed, "утро")
        XCTAssertEqual(draft.lastNonempty, "утро за городом")
        XCTAssertFalse(draft.observe("утро"))
        XCTAssertFalse(draft.observe("утро в городе"))
        XCTAssertTrue(draft.observe("утро в городе сегодня"))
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
                XCTAssertFalse(draft.observe("мир встречает"))
            }
            XCTAssertTrue(draft.observe("мир встречает утро"))
            draft.completeWrite(false)
            XCTAssertTrue(draft.interrupted)
            XCTAssertFalse(draft.observe("мир встречает утро!"))
            XCTAssertEqual(draft.confirmed, firstWrite ? "" : "мир")
            XCTAssertEqual(draft.lastNonempty, "мир встречает утро")
        }
    }

    func testCanonicalEquivalenceCannotHideChangedOffsets() {
        var draft = DictationDraft()
        XCTAssertTrue(draft.observe("ё"))
        draft.completeWrite(true)
        XCTAssertFalse(draft.observe("е\u{308}"))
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
        XCTAssertTrue(draft.observe(nil, now: .now.advanced(by: .seconds(1))))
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
