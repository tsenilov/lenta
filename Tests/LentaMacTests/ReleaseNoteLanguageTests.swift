import XCTest
import LentaCore
@testable import Lenta

final class ReleaseNoteLanguageTests: XCTestCase {
    @MainActor func testExplicitInterfaceLanguageWinsOverAppcastOrder() throws {
        let xml = Data("""
        <rss version="2.0"><channel><item>
        <description xml:lang="ru">Лента 0.5.7 · сборка 27
        Русские изменения</description>
        <description xml:lang="en">Lenta 0.5.7 · build 27
        English changes</description>
        </item></channel></rss>
        """.utf8)
        for language in L10n.Language.allCases {
            let notes = try AppUpdateService.localizedNotes(in: xml, language: language)
            XCTAssertTrue(notes.contains(language == .ru ? "Русские изменения" : "English changes"))
            XCTAssertFalse(notes.contains(language == .ru ? "English changes" : "Русские изменения"))
        }
    }
    @MainActor func testOldBilingualFeedAndMissingLanguageAvoidMixedNotes() throws {
        let xml = Data("""
        <rss version="2.0"><channel><item><description>Лента 0.5.6 · сборка 26
        Русские изменения

        Lenta 0.5.6 · build 26
        English changes</description></item></channel></rss>
        """.utf8)
        XCTAssertTrue(try AppUpdateService.localizedNotes(in: xml, language: .ru).contains("Русские изменения"))
        XCTAssertFalse(try AppUpdateService.localizedNotes(in: xml, language: .fr).contains("Русские изменения"))
        let english = Data("<rss><channel><item><description xml:lang=\"en\">English fallback</description></item></channel></rss>".utf8)
        XCTAssertEqual(try AppUpdateService.localizedNotes(in: english, language: .ru), "")
        XCTAssertEqual(try AppUpdateService.localizedNotes(in: english, language: .de), "English fallback")
    }
}
