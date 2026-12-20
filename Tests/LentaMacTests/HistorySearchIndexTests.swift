import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class HistorySearchIndexTests: XCTestCase {
    @MainActor func testIndexedQueriesMatchFoundationIncludingRepeatsAndSmartRules() throws {
        var replica = Replica(device: "test")
        func insert(_ text: String, kind: ClipKind = .text, source: String = "Other",
                    data: [String: Data] = [:], items: [ClipItem]? = nil) -> UUID {
            let id = UUID()
            replica.make(.insert(ClipContent(kind: kind, text: text, source: source,
                deviceName: "Mac", fingerprint: id.uuidString,
                representations: data, additionalItems: items)), clipID: id)
            return id
        }
        let titled = insert("Report")
        replica.make(.title("Invoice"), clipID: titled)
        _ = insert("Report", source: "Invoice")
        _ = insert("Report", kind: .link, data: ["public.url": Data("https://invoice.example".utf8)])
        _ = insert("Report", data: ["public.utf8-plain-text": Data("INVOICE".utf8)])
        _ = insert("Report", items: [ClipItem(representations: [:], text: "invoice")])
        _ = insert("Report", items: [ClipItem(representations: ["public.utf8-plain-text": Data("invoice".utf8)])])
        _ = insert("report Invoice", data: ["public.utf8-plain-text": Data("report Invoice".utf8)])
        _ = insert("Report", data: ["public.utf8-plain-text": Data([0xff])])
        for text in ["Invoice", "CAFE\u{301}", "café", "Ёжик", "ёжик", "ЕЖИК", "Район", "раион", "маи\u{306}ка", "Straße", "ＩＮＶＯＩＣＥ",
                     "report — 921", "012123", "in\u{00ad}voice", "ﬁle", "Kelvin", "👩‍💻"] {
            _ = insert(text)
        }
        let scan = insert("Report", kind: .image)
        let stale = insert("Report", kind: .image)
        var index = HistorySearchIndex()
        let visible = replica.visible
        for (term, rule) in [("invoice", ""), ("invoice", "report"), ("", "invoice"),
                            ("INVOICE", ""), ("cafe", ""), ("ежик", ""), ("strasse", ""),
                            ("ЁЖИК", ""), ("маЙка", ""), ("район", ""), ("РАИОН", ""),
                            ("file", ""), ("921", ""), ("123", ""), ("kelvin", ""), ("👩‍💻", "")] {
            let search = AppModel.TextSearch(query: term, recognized: [
                scan: .init(fingerprint: scan.uuidString, text: "invoice", formatVersion: 2),
                stale: .init(fingerprint: "wrong", text: "invoice", formatVersion: 2)
            ], ruleQuery: rule)
            let expected = visible.filter(search.matches).map(\.id)
            let result = try index.search(.cold(replica), query: term, rule: rule,
                                          recognized: search.recognizedText, matches: search.matches)
            XCTAssertEqual(result.map(\.id), expected, term)
            let repeated = try index.search(.ordered(visible), query: term, rule: rule,
                                            recognized: search.recognizedText, matches: { _ in
                XCTFail("Repeated search evaluated the predicate")
                return false
            })
            XCTAssertEqual(repeated.map(\.id), expected, term)
        }
    }

    @MainActor func testURLBudgetAndInvalidationOfCachedHitsAndMisses() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "search-index")
        let id = UUID(), second = UUID()
        let address = "https://example.com/" + String(repeating: "a", count: 530_000) + "/needle"
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .link, text: "Link", source: "Test", deviceName: "Mac",
            fingerprint: id.uuidString, representations: ["public.url": Data(address.utf8)])), clip: id))
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "second", source: "Test", deviceName: "Mac",
            fingerprint: second.uuidString)), clip: second))

        @MainActor func verify(_ term: String, _ expected: [UUID]) async throws {
            model.query = term
            XCTAssertTrue(model.searching)
            for _ in 0..<300 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.searching)
            XCTAssertEqual(model.clips.map(\.id), expected)
        }
        try await verify("needle", [id])
        try await verify("renamed", [])
        try await verify("needle", [id])
        XCTAssertTrue(model.change(.title("renamed"), clip: second))
        try await verify("renamed", [second])
        try await verify("needle", [id])
        XCTAssertTrue(model.change(.delete, clip: second))
        try await verify("renamed", [])
    }
}
