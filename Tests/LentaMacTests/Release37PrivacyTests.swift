import XCTest
import LentaCore
@testable import Lenta

final class Release37PrivacyTests: XCTestCase {
    func testDomainExclusionUsesLongURLInsteadOfVisibleTitle() throws {
        let address = "https://blocked.example/" + String(repeating: "a", count: 65_536)
        let card = ClipContent(kind: .link, text: "https://allowed.example/", source: "Browser",
                               deviceName: "Mac", fingerprint: "fixture",
                               representations: ["public.url": Data(address.utf8)])
        var replica = Replica(device: "mac")
        let id = UUID()
        replica.make(.insert(card), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        var rule = SmartCollection(name: "Links", query: "", filter: ClipFilter())
        rule.conditions.excludedDomains = "blocked.example"
        XCTAssertTrue(rule.valid)
        XCTAssertFalse(rule.smartFilter.matches(clip))
        rule.conditions.excludedDomains = ""
        rule.conditions.domains = "blocked.example"
        XCTAssertTrue(rule.smartFilter.matches(clip))
    }

    func testUnreadableURLNeverUsesTheTitleForDomainRules() throws {
        for data in [Data([0xff]), Data(repeating: 65, count: OperationCodec.maximumTextBytes + 1)] {
            let card = ClipContent(kind: .link, text: "https://allowed.example/", source: "Browser",
                                   deviceName: "Mac", fingerprint: "fixture", representations: ["public.url": data])
            var replica = Replica(device: "mac")
            let id = UUID()
            replica.make(.insert(card), clipID: id)
            let clip = try XCTUnwrap(replica.clips[id])
            var rule = SmartCollection(name: "Links", query: "", filter: ClipFilter())
            rule.conditions.excludedDomains = "blocked.example"
            XCTAssertFalse(rule.smartFilter.matches(clip))
            rule.conditions.excludedDomains = ""
            rule.conditions.domains = "allowed.example"
            XCTAssertFalse(rule.smartFilter.matches(clip))
        }
    }

    func testAddressCannotSpanUnicodeLineOrParagraphSeparators() {
        for separator in ["\u{2028}", "\u{2029}"] {
            let card = CardText.content("ул. Садовая, 12,\(separator)заметка", device: "fixture")
            XCTAssertNil(CardDestination.detect(card))
        }
    }
}
