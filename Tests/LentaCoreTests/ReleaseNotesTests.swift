import XCTest
@testable import LentaCore

final class ReleaseNotesTests: XCTestCase {
    func testEveryNonRussianInterfaceGetsOnlyEnglish() {
        for text in ["Лента 0.5.6 · сборка 26\nРусский текст\n\nLenta 0.5.6 · build 26\nEnglish notes",
                     "Lenta 0.5.7 · build 27\nEnglish notes\n\nЛента 0.5.7 · сборка 27\nРусский текст"] {
            for language in L10n.Language.allCases {
                let result = ReleaseNotes.localized(text, language: language)
                XCTAssertTrue(result.contains(language == .ru ? "Русский текст" : "English notes"))
                XCTAssertFalse(result.contains(language == .ru ? "English notes" : "Русский текст"))
            }
        }
    }
    func testUnmarkedEnglishAndUserTextAreNotReinterpreted() {
        let notes = "Changes\n• Fixed {0} and %@.\n• A quoted Лента label."
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .ja), notes)
        XCTAssertEqual(ReleaseNotes.localized("", language: .ru), "")
        XCTAssertEqual(ReleaseNotes.localized("# Lenta 0.5.7 · build 27\nEnglish notes", language: .ru), "")
        XCTAssertEqual(ReleaseNotes.localized("Лента 0.5.7 · сборка 27\nТолько русский", language: .en), "")
    }

    func testNonbreakingSpacesInLanguageHeadings() {
        for separator in ["\u{00A0}", "\u{202F}"] {
            let russianHeading = ["#", "Лента", "0.5.17", "·", "сборка", "41"].joined(separator: separator)
            let englishHeading = ["#", "Lenta", "0.5.17", "·", "build", "41", "##"].joined(separator: separator)
            let russian = russianHeading + "\nПервый абзац.\n\nВторой абзац."
            let english = englishHeading + "\nFirst paragraph.\n\nSecond paragraph."
            for sections in [[russian, english], [english, russian]] {
                let notes = sections.joined(separator: "\n\n")
                for language in L10n.Language.allCases {
                    XCTAssertEqual(ReleaseNotes.localized(notes, language: language), language == .ru ? russian : english)
                }
            }

            let unmarked = "Введение\r\n   " + separator + russianHeading + "\r\nПодробности."
            XCTAssertEqual(ReleaseNotes.localized(unmarked, language: .ru), unmarked)
        }
    }

    func testVersionMentionInProseDoesNotEndEitherLanguageSection() {
        let headings = [
            ("Lenta 1.2.3", "Лента 1.2.3"),
            ("Lenta 1.2.3 · build 26", "Лента 1.2.3 · сборка 26"),
            ("## Lenta 1.2.3 · build 26 ##", "## Лента 1.2.3 · сборка 26 ##")
        ]
        for (english, russian) in headings {
            let en = [english, "First paragraph.", "", "Lenta 1.2.3 now supports offline search", "", "Second paragraph."]
            let ru = [russian, "Первый абзац.", "", "Лента 1.2.3 теперь ищет без интернета", "", "Второй абзац."]
            for segments in [[en, ru], [ru, en]] {
                let input = segments.map { $0.joined(separator: "\r\n") }.joined(separator: "\r\n\r\n")
                for language in L10n.Language.allCases {
                    XCTAssertEqual(ReleaseNotes.localized(input, language: language),
                                   (language == .ru ? ru : en).joined(separator: "\n"))
                }
            }
        }
    }

    func testUnmarkedVersionSentencesStayIntact() {
        for line in ["Lenta 1.2.3 now supports search", "Лента 1.2.3 · build 26",
                     "Lenta 1.2.3 · build 26 beta", "Lenta 1.2.3 · build a",
                     "####### Lenta 1.2.3", "#Lenta 1.2.3", "Lenta 1.2.3 ###"] {
            let notes = "Introduction\r\n" + line + "\r\nMore details."
            XCTAssertEqual(ReleaseNotes.localized("  " + notes + "\n", language: .ru), notes)
        }
    }

    func testLocalizedSectionsPreserveParagraphsWithCRLF() {
        let ru = "# Лента 0.5.7\nПервый абзац\n\nВторой абзац"
        let en = "# Lenta 0.5.7\nFirst paragraph\n\nSecond paragraph"
        let notes = ru + "\n\n" + en
        for separator in ["\n", "\r\n"] {
            let input = notes.replacingOccurrences(of: "\n", with: separator)
            for language in L10n.Language.allCases {
                XCTAssertEqual(ReleaseNotes.localized(input, language: language), language == .ru ? ru : en)
            }
        }
        let unmarked = "  Changes\r\n\r\nDetails  "
        XCTAssertEqual(ReleaseNotes.localized(unmarked, language: .ru), "Changes\r\n\r\nDetails")
        XCTAssertEqual(ReleaseNotes.localized(unmarked, language: .en), "Changes\r\n\r\nDetails")
    }

    func testLocalizedSectionsWithAndWithoutLeadingBOM() {
        let en = "Lenta 1.2.3 · build 26\nFirst paragraph.\n\nSecond \u{FEFF}paragraph."
        let ru = "## Лента 1.2.3 · сборка 26 ##\nПервый абзац.\n\nВторой \u{FEFF}абзац."
        for sections in [[en, ru], [ru, en]] {
            let notes = sections.joined(separator: "\n\n")
            for separator in ["\n", "\r\n"] {
                let input = notes.replacingOccurrences(of: "\n", with: separator)
                for prefix in ["", "\u{FEFF}"] {
                    for language in L10n.Language.allCases {
                        XCTAssertEqual(ReleaseNotes.localized(prefix + input, language: language),
                                       language == .ru ? ru : en)
                    }
                }
            }
        }
    }

    func testUnmarkedNotesKeepLeadingBOMAndCRLF() {
        let notes = "\u{FEFF}Changes\r\n\r\nDetails"
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), notes)
    }

    func testDoubleBOMDoesNotCreateLanguageSection() {
        let en = "Lenta 1.2.3\nEnglish notes."
        let ru = "Лента 1.2.3\nРусские заметки."
        let notes = "\u{FEFF}\u{FEFF}" + en + "\n\n" + ru
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .en), "")
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), ru)
    }

    func testBOMBeforeLaterHeadingStaysInSectionBody() {
        let notes = "Lenta 1.2.3\nEnglish notes.\n\n\u{FEFF}## Лента 1.2.3 ##\nQuoted notes."
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .en), notes)
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), "")
    }

    func testIndentedCodeDoesNotCreateLanguageSections() {
        let russian = "# Лента 1.2.3\nРусские заметки."
        let english = "# Lenta 1.2.3\nEnglish notes."
        let russianWithCode = russian + "\n\n    Lenta 1.2.3\n\nСледующий абзац."
        let russianFirst = "   " + russianWithCode + "\n\n   " + english
        XCTAssertEqual(ReleaseNotes.localized(russianFirst, language: .ru), russianWithCode)
        XCTAssertEqual(ReleaseNotes.localized(russianFirst, language: .en), english)

        for spaces in 0...3 {
            let indent = String(repeating: " ", count: spaces) + "\t"
            let englishWithCode = english + "\n\n" + indent + "# Лента 1.2.3\n\nNext paragraph."
            let englishFirst = "   " + englishWithCode + "\n\n   " + russian
            XCTAssertEqual(ReleaseNotes.localized(englishFirst, language: .en), englishWithCode)
            XCTAssertEqual(ReleaseNotes.localized(englishFirst, language: .ru), russian)
        }
    }

    func testATXHeadingsAllowUpToThreeLeadingSpaces() {
        let russian = "# Лента 1.2.3\nРусские заметки."
        let english = "## Lenta\t1.2.3 ##\nEnglish notes."
        for spaces in 0...3 {
            let indent = String(repeating: " ", count: spaces)
            let notes = indent + russian + "\n\n" + indent + english
            XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), russian)
            XCTAssertEqual(ReleaseNotes.localized(notes, language: .en), english)
        }
    }

    func testUnmarkedIndentedCodeKeepsOriginalLineEndings() {
        for example in ["    Lenta 1.2.3", "  \t# Лента 1.2.3"] {
            let notes = "Changes\r\n\r\n" + example + "\r\n\r\nDetails"
            for language in L10n.Language.allCases {
                XCTAssertEqual(ReleaseNotes.localized("  " + notes + "  \r\n", language: language), notes)
            }
        }
    }

    func testFencedExamplesDoNotCreateLanguageSections() {
        let example = "### Lenta 0.5.16 · build 40"
        let fences = [
            ["```text", example, "```"],
            ["  ````text", "~~~", "```", "```` still example", example, "   ```` \t"],
            ["~~~text", "```", example, "~~~~"]
        ]
        let en = ["# Lenta 0.5.16 · build 40", "Real English notes."]
        for fence in fences {
            let ru = ["# Лента 0.5.16 · сборка 40"] + fence + ["Русский хвост"]
            for separator in ["\n", "\r\n"] {
                let notes = (ru + en).joined(separator: separator)
                XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), ru.joined(separator: "\n"))
                XCTAssertEqual(ReleaseNotes.localized(notes, language: .en), en.joined(separator: "\n"))
            }
        }
    }

    func testCommentedTranslationDoesNotSplitThePublishedSections() {
        let heading = "# Lenta 0.5.17 · build 41"
        let english = [heading, "Published"]
        for spaces in 0...3 {
            let opening = String(repeating: " ", count: spaces) + "<!--"
            let russian = ["# Лента 0.5.17 · сборка 41", "Новое", opening,
                           heading, "Draft", "-->", "Продолжение"]
            for separator in ["\n", "\r\n"] {
                let input = "\u{FEFF}" + (russian + english).joined(separator: separator)
                XCTAssertEqual(ReleaseNotes.localized(input, language: .ru), russian.joined(separator: "\n"))
                XCTAssertEqual(ReleaseNotes.localized(input, language: .en), english.joined(separator: "\n"))
            }
        }
    }

    func testLiteralAndClosedCommentsLeaveFollowingHeadingsVisible() {
        let english = "# Lenta 0.5.17\nPublished"
        for example in ["<!-- Draft -->", "    <!--", "\t<!--", "Текст <!--",
                        "```html\n<!--\n```", "- ~~~html\n  <!--\n  ~~~", "<!--\n```\n-->"] {
            let russian = "# Лента 0.5.17\n" + example
            let input = russian + "\n" + english
            XCTAssertEqual(ReleaseNotes.localized(input, language: .ru), russian)
            XCTAssertEqual(ReleaseNotes.localized(input, language: .en), english)
        }
    }

    func testListFencesPreserveBothLanguageSections() {
        let ruHeading = "# Лента 0.5.17 · сборка 41"
        let enHeading = "# Lenta 0.5.17 · build 41"
        for (prefix, indent, fence) in [("1. ", "   ", "```"), ("- ", "  ", "~~~"),
                                         ("10) ", "    ", "~~~~"), ("  -   ", "      ", "````")] {
            for (heading, otherHeading, body, otherBody, lang, otherLang) in [
                (ruHeading, enHeading, "Русский хвост.", "Actual English notes.", L10n.Language.ru, L10n.Language.en),
                (enHeading, ruHeading, "English continuation.", "Русские заметки.", L10n.Language.en, L10n.Language.ru)
            ] {
                let notes = [heading, prefix + fence + "text", indent + otherHeading,
                             indent + "Literal example", "", indent + fence + " \t", body]
                let other = [otherHeading, otherBody]
                for separator in ["\n", "\r\n"] {
                    let input = "\u{FEFF}" + (notes + [""] + other).joined(separator: separator)
                    XCTAssertEqual(ReleaseNotes.localized(input, language: lang), notes.joined(separator: "\n"))
                    XCTAssertEqual(ReleaseNotes.localized(input, language: otherLang), other.joined(separator: "\n"))
                }
            }
        }
    }

    func testOrdinaryListTextDoesNotOpenFence() {
        let russian = "# Лента 0.5.17 · сборка 41\n- Пример с ``` в тексте.\n1. ~~~ и обычный текст."
        let english = "# Lenta 0.5.17 · build 41\nActual English notes."
        for separator in ["\n", "\r\n"] {
            let input = (russian + "\n\n" + english).replacingOccurrences(of: "\n", with: separator)
            XCTAssertEqual(ReleaseNotes.localized(input, language: .ru), russian)
            XCTAssertEqual(ReleaseNotes.localized(input, language: .en), english)
        }
    }

    func testOutdentedHeadingEndsUnclosedListFence() {
        let russian = "# Лента 0.5.17 · сборка 41\n- ```text\n  # Lenta 0.5.17 · build 41\n  Literal example."
        let english = "# Lenta 0.5.17 · build 41\nActual English notes."
        let input = russian + "\n\n" + english
        XCTAssertEqual(ReleaseNotes.localized(input, language: .ru), russian)
        XCTAssertEqual(ReleaseNotes.localized(input, language: .en), english)
    }

    func testFencedExampleWithoutLanguageSectionsKeepsOriginalLineEndings() {
        let notes = "  ```\r\n### Lenta 0.5.16\r\n```  "
        XCTAssertEqual(ReleaseNotes.localized(notes, language: .ru), "```\r\n### Lenta 0.5.16\r\n```")
    }

    func testLeadingBOMBeforeFenceAllowsRealLanguageSections() {
        let russian = ["# Лента 0.5.17 · сборка 41", "Первый абзац.", "", "Второй абзац."]
        let english = ["# Lenta 0.5.17 · build 41", "First paragraph.", "", "Second paragraph."]
        for fence in ["```", "~~~"] {
            let example = ["\u{FEFF}" + fence + "text", "# Lenta 0.5.17 · build 41", fence]
            for separator in ["\n", "\r\n"] {
                for sections in [[russian, english], [english, russian]] {
                    let lines = example + [""] + sections[0] + [""] + sections[1]
                    let notes = lines.joined(separator: separator)
                    for language in L10n.Language.allCases {
                        XCTAssertEqual(ReleaseNotes.localized(notes, language: language),
                                       (language == .ru ? russian : english).joined(separator: "\n"))
                    }
                }
            }
        }
    }

    func testFencedExampleWithLeadingBOMKeepsOriginalText() {
        for fence in ["```", "~~~"] {
            let example = ["\u{FEFF}" + fence + "text", "# Lenta 0.5.17 · build 41", fence]
            for separator in ["\n", "\r\n"] {
                let notes = example.joined(separator: separator)
                for language in [L10n.Language.ru, .en] {
                    XCTAssertEqual(ReleaseNotes.localized(notes, language: language), notes)
                }
            }
        }
    }
}
