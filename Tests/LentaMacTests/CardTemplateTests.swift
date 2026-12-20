import XCTest
@testable import Lenta

final class CardTemplateTests: XCTestCase {
    func testFieldsAreOrderedDistinctAndUnicode() {
        let text = "{{имя}} {{date}} {{сумма}} {{имя}} {{time}} {{clipboard}} {{名前}} {{Job ID}}"
        XCTAssertTrue(CardTemplate.hasToken(text))
        XCTAssertEqual(CardTemplate.fields(in: text), ["имя", "сумма", "名前", "Job ID"])
        XCTAssertFalse(CardTemplate.hasToken("{{}} {{a\nb}} {{x.y}}"))
        XCTAssertEqual(CardTemplate.fields(in: (1...50).map { "{{x\($0)}}" }.joined()).count, 9)
    }

    func testExpansionIsSinglePassAndClipboardRequiresPermission() {
        let values = ["имя": "{{clipboard}}", "сумма": "€25", "clipboard": "ignored"]
        XCTAssertEqual(CardText.render("📄 {{имя}} {{сумма}} {{имя}} {{date}}", date: "D", time: "", clipboard: nil,
                                       values: values), "📄 {{clipboard}} €25 {{clipboard}} D")
        XCTAssertNil(CardText.render("{{clipboard}}", date: "", time: "", clipboard: nil, values: values))
        XCTAssertNil(CardText.render("{{сумма}}{{сумма}}", date: "", time: "", clipboard: nil, values: values, limit: 9))
        XCTAssertEqual(CardText.render("{{сумма}}{{сумма}}", date: "", time: "", clipboard: nil, values: values, limit: 10), "€25€25")
    }
}
