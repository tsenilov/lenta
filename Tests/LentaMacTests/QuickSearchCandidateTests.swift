import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class QuickSearchCandidateTests: XCTestCase {
    func testOrderedResultsMatchFullPredicateAcrossFieldsAndUnicode() async {
        var replica = Replica(device: "local")
        @discardableResult
        func insert(_ text: String, kind: ClipKind = .text, data: [String: Data] = [:],
                    items: [ClipItem]? = nil) -> UUID {
            let id = UUID()
            replica.make(.insert(.init(kind: kind, text: text, source: "Editor", deviceName: "Mac",
                                       fingerprint: id.uuidString, representations: data, additionalItems: items)), clipID: id)
            return id
        }

        for text in ["Invoice", "in\u{ad}voice", "ＩＮＶＯＩＣＥ", "café", "CAFE\u{301}", "ёжик", "раи\u{306}он", "👩‍💻"] {
            insert(text)
        }
        let titled = insert("Report")
        replica.make(.title("Invoice"), clipID: titled)
        insert("Link", kind: .link, data: ["public.url": Data("https://invoice.example".utf8)])
        insert("Summary", data: ["public.utf8-plain-text": Data("invoice".utf8)])
        insert("Summary", items: [ClipItem(representations: [:], text: "invoice")])
        let scan = insert("Report", kind: .image)
        let stale = insert("Report", kind: .image)
        let records = replica.visible
        for query in ["invoice", "cafe", "ежик", "район", "👩‍💻", "in", "invoice report", "absent"] {
            let search = AppModel.TextSearch(query: query, recognized: [
                scan: .init(fingerprint: scan.uuidString, text: "INVOICE", formatVersion: 2),
                stale: .init(fingerprint: "old", text: "INVOICE", formatVersion: 2)
            ], ruleQuery: "editor", words: AppModel.TextSearch.wordTerms(query))
            let expected = records.filter(search.matches).map(\.id)
            let rows = await QuickSearch.results(records, matching: search)
            XCTAssertEqual(rows.map(\.id), expected, query)
        }
    }
}
