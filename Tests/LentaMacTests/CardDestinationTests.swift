import XCTest
@testable import Lenta
import LentaCore

final class CardDestinationTests: XCTestCase {
    private func detect(_ value: String) -> CardDestination? {
        CardDestination.detect(CardText.content(value, device: "fixture"))
    }

    func testOneCompleteDestination() {
        XCTAssertEqual(detect("hello+test@example.org")?.url?.absoluteString, "mailto:hello+test@example.org")
        XCTAssertEqual(detect(" +7 (999) 555-12-34 ")?.url?.absoluteString, "tel:+79995551234")
        let address = "Москва, ул. Садовая, 12"
        XCTAssertEqual(detect(address), .address(address))
        XCTAssertEqual(detect(address)?.url?.host, "maps.apple.com")
        XCTAssertEqual(detect(address)?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value }, address)
    }

    func testNoArbitrarySchemeHeadersDialCodesOrMixedPayload() {
        for text in ["https://example.org", "mailto:a@b.com", "a@b.com?bcc=x@y.com", "a@b.com\nb@b.com",
                     "a@b.com%0D%0A", "123456", "2026-12-20", "tel:+71234567890", "*1234567890#", "123)456(((7890",
                     "+12345678901,23", "say hi to joe@example.org", String(repeating: "a", count: 512) + "@example.org"] {
            XCTAssertNil(detect(text), text)
        }
        var card = CardText.content("hello@example.org", device: "fixture")
        card.additionalItems = [ClipItem(representations: [:], text: "ignored")]
        XCTAssertNil(CardDestination.detect(card))
    }
}
