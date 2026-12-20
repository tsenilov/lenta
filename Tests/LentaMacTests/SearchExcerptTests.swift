import XCTest
import LentaCore
@testable import Lenta

final class SearchExcerptTests: XCTestCase {
    private func clip(_ text: String, kind: ClipKind = .text, title: String? = nil,
                      data: [String: Data] = [:], items: [ClipItem]? = nil) throws -> Clip {
        var replica = Replica(device: "test")
        let id = UUID()
        let content = ClipContent(kind: kind, text: text, source: "Finder", deviceName: "Mac",
                                  fingerprint: "current", representations: data, additionalItems: items)
        replica.make(.insert(content), clipID: id)
        if let title { replica.make(.title(title), clipID: id) }
        return try XCTUnwrap(replica.clips[id])
    }

    func testLateNumbersDistinguishIdenticalStartsWithoutChangingPayload() throws {
        for number in ["4567", "4568"] {
            let text = String(repeating: "я", count: 4000) + "\n№ " + number
            let original = try clip(text)
            let match = try XCTUnwrap(SearchMatch.find(original, query: " 456 "))
            XCTAssertEqual(match.field, .text)
            XCTAssertTrue(match.before.hasPrefix("…"))
            XCTAssertLessThan(match.before.count, 16)
            XCTAssertFalse(match.before.contains("\n"))
            XCTAssertEqual(match.hit + match.after, number)
            XCTAssertEqual(original.content?.value.text, text)
            XCTAssertNil(SearchMatch.find(original, query: " "))
        }
    }

    func testTitleAndSource() throws {
        let value = try clip("coffee", title: "Coffee break")
        let match = try XCTUnwrap(SearchMatch.find(value, query: "coffee"))
        XCTAssertEqual(match.field, .title)
        XCTAssertEqual(match.hit, "Coffee")
        XCTAssertEqual(SearchMatch.find(value, query: "Finder")?.field, .application)
    }

    func testLinkAndPrivateParameters() throws {
        let url = "https://example.org/page?secret=hidden&key=needle#private"
        for value in [try clip(url, kind: .link), try clip("site", kind: .link, data: ["public.url": Data(url.utf8)]),
                      try clip("See " + url)] {
            for term in ["page", "needle"] {
                let match = try XCTUnwrap(SearchMatch.find(value, query: term))
                XCTAssertEqual(match.field, .url)
                XCTAssertEqual(match.hit, term)
                XCTAssertFalse((match.before + match.after).contains("hidden"))
                XCTAssertFalse(match.after.contains("private"))
            }
        }
    }

    func testSecretsInAdjacentLinksStayOutOfBothSidesOfExcerpt() throws {
        for url in ["https://x.org/?token=SECRET", "https://x.org/#SECRET",
                    "https://SECRET@x.io", "https://SECRET" + String(repeating: "a", count: 1000) + "@x.io"] {
            for text in ["See " + url, url + " See", url + " See " + url] {
                let match = try XCTUnwrap(SearchMatch.find(try clip(text), query: "See"))
                XCTAssertEqual(match.hit, "See")
                XCTAssertFalse((match.before + match.after).contains("SECRET"))
            }
        }
    }

    func testUserInfoAndLongURLs() throws {
        let padding = String(repeating: "a", count: 8000)
        let url = "https://login:SECRET@x.io/" + padding + "needle" + padding + "?token=PRIVATE"
        let value = try clip("See " + url)
        for term in ["https", "login", "x.io", "needle", "token"] {
            let match = try XCTUnwrap(SearchMatch.find(value, query: term))
            XCTAssertEqual(match.field, .url)
            XCTAssertEqual(match.hit, term)
            XCTAssertFalse((match.before + match.after).contains("SECRET"))
            XCTAssertFalse((match.before + match.after).contains("PRIVATE"))
            XCTAssertLessThan(match.before.count + match.after.count, 80)
            if term == "needle" {
                XCTAssertTrue(match.before.hasSuffix("aaaa"))
                XCTAssertTrue(match.after.hasPrefix("aaaa"))
            }
        }
        let privateURL = try clip("https://x.io/?key=" + padding + "SECRETneedlePRIVATE" + padding)
        let match = try XCTUnwrap(SearchMatch.find(privateURL, query: "needle"))
        XCTAssertEqual(match.before + match.after, "……")
    }

    func testAdditionalRepresentationsAndOCR() throws {
        let value = try clip("photo", kind: .image,
                             items: [ClipItem(representations: ["public.utf8-plain-text": Data("alternative".utf8)])])
        XCTAssertEqual(SearchMatch.find(value, query: "alternative")?.field, .text)
        let stale = LocalTextIndex.Entry(fingerprint: "old", text: "recognized", formatVersion: 2)
        let valid = LocalTextIndex.Entry(fingerprint: "current", text: "recognized", formatVersion: 2)
        XCTAssertNil(SearchMatch.find(value, query: "recognized", recognized: stale))
        XCTAssertEqual(SearchMatch.find(value, query: "recognized", recognized: valid)?.field, .image)
    }
}
