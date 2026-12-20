import XCTest
@testable import LentaCore

final class LocalizationTests: XCTestCase {
    func testLanguageResolutionAndUnsupportedFallback() {
        XCTAssertEqual(L10n.resolve(["en-GB"]), .en)
        XCTAssertEqual(L10n.resolve(["ru_RU"]), .ru)
        XCTAssertEqual(L10n.resolve(["pt-PT"]), .ptBR)
        XCTAssertEqual(L10n.resolve(["zh-CN"]), .zhHans)
        XCTAssertEqual(L10n.resolve(["zh-Hant", "ja"]), .zhHant)
        XCTAssertEqual(L10n.resolve(["zh-TW"]), .zhHant)
        XCTAssertEqual(L10n.resolve(["zh-HK"]), .zhHant)
        XCTAssertEqual(L10n.resolve(["zh-Hans-HK"]), .zhHans)
        for value in ["zh-HK-u-nu-hanidec", "zh_TW_u_ca_chinese", "zh-MO-x-private"] {
            XCTAssertEqual(L10n.resolve([value]), .zhHant)
        }
        for value in ["zh-CN-u-ca-chinese", "zh-SG-u-nu-latn", "zh-Hans-TW-u-nu-latn", "zh-MY"] {
            XCTAssertEqual(L10n.resolve([value]), .zhHans)
        }
        XCTAssertEqual(L10n.resolve(["pl-PL"]), .pl)
        XCTAssertEqual(L10n.resolve(["nl-BE"]), .nl)
        for code in ["no", "no-NO", "nb-NO"] { XCTAssertEqual(L10n.resolve([code]), .nb) }
        for (code, language) in [("tr-TR", L10n.Language.tr), ("id-ID", .indonesian), ("vi-VN", .vi), ("hi-IN", .hi), ("cs-CZ", .cs), ("sv-SE", .sv), ("da-DK", .da)] {
            XCTAssertEqual(L10n.resolve([code]), language)
        }
        XCTAssertEqual(L10n.resolve(["kk-KZ"]), .kk)
        XCTAssertEqual(L10n.resolve(["kk_Cyrl_KZ"]), .kk)
        XCTAssertEqual(L10n.resolve(["uk-UA"]), .en)
        XCTAssertEqual(L10n.resolve(["ar-SA"]), .en)
        XCTAssertEqual(L10n.resolve(["unknown"]), .en)
        XCTAssertEqual(L10n.resolve([]), .en)
    }
    func testCoreLabelsAcrossEverySupportedLanguage() {
        let expected: [L10n.Language:String] = [.en:"History",.ru:"История",.de:"Verlauf",.fr:"Historique",.es:"Historial",.it:"Cronologia",.ptBR:"Histórico",.ja:"履歴",.ko:"기록",.zhHans:"历史",.pl:"Historia",.nl:"Geschiedenis",.zhHant:"歷史記錄",.tr:"Geçmiş",.indonesian:"Riwayat",.vi:"Lịch sử",.hi:"इतिहास",.cs:"Historie",.sv:"Historik",.da:"Historik",.nb:"Historikk",.kk:"Тарих"]
        XCTAssertEqual(Set(expected.keys), Set(L10n.Language.allCases))
        for language in L10n.Language.allCases {
            XCTAssertEqual(L10n.translated("История",language:language), expected[language])
            XCTAssertGreaterThanOrEqual(L10n.coverage(language), 100)
        }
        for language in L10n.Language.allCases {
            XCTAssertEqual(L10n.coverage(language), L10n.translatedKeys.count)
        }
    }
    func testUnknownUserTextAndInjectedPlaceholderStayLiteral() {
        let text = "My collection / Моя коллекция {1} %@"
        XCTAssertEqual(L10n.translated(text, language:.ja), text)
        XCTAssertEqual(L10n.translated("Выбрано: {0}",language:.en,arguments:["{1} %@"]),"Selected: {1} %@")
        XCTAssertEqual(L10n.translated("Google Drive · получено {0}, отправлено {1} · {2}",language:.en,arguments:["1","2","{0}"]),"Google Drive · received 1, sent 2 · {0}")
    }
    func testNestedAndMalformedPlaceholdersPreserveLiteralText() {
        let template = "α{{1} {bad{0}} {9} {+1} {-0} {} {0 missing"
        XCTAssertEqual(L10n.translated(template, language: .en, arguments: ["{1}", "B"]),
                       "α{B {bad{1}} {9} B {1} {} {0 missing")
        XCTAssertEqual(L10n.translated(template, language: .en), template)
    }

    func testMissingTranslationFallsBackToEnglishThenSource() {
        let key = "Исходное сообщение {0}", values = ["en":"English message {0}","de":"Deutsche Nachricht {0}"]
        XCTAssertEqual(L10n.resolvedTemplate(key,language:.de,values:values),"Deutsche Nachricht {0}")
        XCTAssertEqual(L10n.resolvedTemplate(key,language:.fr,values:values),"English message {0}")
        XCTAssertEqual(L10n.resolvedTemplate(key,language:.ru,values:values),key)
        XCTAssertEqual(L10n.resolvedTemplate(key,language:.ja,values:nil),key)
    }
}
