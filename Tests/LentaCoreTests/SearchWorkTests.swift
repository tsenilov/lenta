import Foundation
import XCTest
@testable import LentaCore

final class SearchWorkTests: XCTestCase {
    func testIncrementalSearchSkipsDuplicateRepresentations() {
        let key = "public.utf8-plain-text"
        let count = 2_000
        var replica = Replica(device: "synthetic")
        var expected: [UUID] = []
        let padding = String(repeating: "abc ", count: 64)
        for index in 0..<count {
            let id = UUID()
            let primary = padding + "primary \(index)"
            let secondary = padding + "secondary \(index)"
            let hidden = index.isMultiple(of: 100)
            let direct = index % 100 == 1
            let summary = direct ? "needle \(index)" : primary
            let item = ClipItem(representations: [key: Data((hidden ? "needle" : secondary).utf8)], text: secondary)
            let content = ClipContent(kind: .text, text: summary, source: "fixture", deviceName: "synthetic",
                                      copiedAt: Date(timeIntervalSince1970: Double(index)), fingerprint: String(index),
                                      representations: [key: Data(summary.utf8)], additionalItems: [item])
            replica.make(.insert(content), clipID: id)
            if hidden || direct { expected.append(id) }
        }
        let history = LibrarySnapshot(replica: replica).visible
        expected.reverse()
        for query in ["nee", "need", "needl", "needle", "needles"] {
            var decodes = 0
            let matches = history.filter { clip in
                clip.content?.value.containsText(query, decode: { data in
                    decodes += 1
                    return String(data: data, encoding: .utf8)
                }) == true
            }
            XCTAssertEqual(matches.map(\.id), query == "needles" ? [] : expected, query)
            XCTAssertEqual(decodes, count / 100, query)
        }
    }

    func testRepresentationFallbacks() {
        let key = "public.utf8-plain-text"
        var content = ClipContent(kind: .image, text: "photo", source: "fixture", deviceName: "synthetic",
                                  fingerprint: "image", representations: [key: Data("café".utf8)],
                                  additionalItems: [ClipItem(representations: [key: Data("second".utf8)])])
        XCTAssertTrue(content.containsText("café"))
        XCTAssertTrue(content.containsText("second"))
        content.representations[key] = Data([0xff, 0xfe])
        XCTAssertFalse(content.containsText("café"))
        XCTAssertTrue(content.containsText("second"))
        content.text = ""
        content.representations[key] = Data()
        XCTAssertFalse(content.containsText("missing"))
    }
}

extension SearchWorkTests {
    func testBoundedSearchEvictsOldTermsAndSkipsOversizedKeys() throws {
        var index = HistorySearchIndex()
        var replica = Replica(device: "test")
        replica.make(.insert(ClipContent(kind: .text, text: "0123", source: "fixture",
                                         deviceName: "mac", fingerprint: "one")), clipID: UUID())
        let visible = replica.visible
        var checks = 0
        func search(_ term: String) throws {
            _ = try index.search(.ordered(visible), query: term, rule: "", recognized: { _ in nil }) {
                checks += 1
                return $0.content?.value.containsText(term) == true
            }
        }
        for number in 0..<24 { try search(String(number)) }
        try search("0")
        XCTAssertEqual(checks, 24)
        try search("24")
        try search("1")
        XCTAssertEqual(checks, 26)
        try search("0")
        XCTAssertEqual(checks, 26)
        for _ in 0..<2 { try search(String(repeating: "界", count: 600)) }
        XCTAssertEqual(checks, 28)
    }

    func testCancelledSearchCannotReturnCachedResults() async throws {
        let task = Task {
            var index = HistorySearchIndex()
            _ = try index.search(.ordered([]), query: "term", rule: "",
                                 recognized: { _ in nil }, matches: { _ in true })
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try index.search(.ordered([]), query: "term", rule: "",
                                 recognized: { _ in nil }, matches: { _ in true })
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}

extension SearchWorkTests {
    func testScopedSearchPreservesAllCachedHitsAndTieOrder() throws {
        var replica = Replica(device: "test")
        for i in 0..<12 {
            let id = UUID()
            let content = ClipContent(kind: .text, text: "common", source: "fixture", deviceName: "mac",
                                      copiedAt: Date(timeIntervalSince1970: Double(i / 3)), fingerprint: String(i))
            replica.make(.insert(content), clipID: id)
            if i.isMultiple(of: 3) { replica.make(.favorite(true), clipID: id) }
        }
        let visible = replica.visible
        let inputs: [HistorySearchIndex.Input] = [.cold(replica), .ordered(visible)]
        for initial in inputs {
            var index = HistorySearchIndex()
            let scoped = try index.search(initial, query: "common", rule: "", scope: { $0.isFavorite },
                                          recognized: { _ in nil }, matches: { _ in true })
            XCTAssertEqual(scoped.map(\.id), visible.filter(\.isFavorite).map(\.id))
            for input in inputs {
                let miss = { (_: Clip) -> Bool in
                    XCTFail("Expected all text hits to be cached")
                    return false
                }
                let other = try index.search(input, query: "common", rule: "", scope: { !$0.isFavorite },
                                             recognized: { _ in nil }, matches: miss)
                XCTAssertEqual(other.map(\.id), visible.filter { !$0.isFavorite }.map(\.id))
                let all = try index.search(input, query: "common", rule: "", recognized: { _ in nil }, matches: miss)
                XCTAssertEqual(all.map(\.id), visible.map(\.id))
            }
        }
    }

    func testCancellationDuringCachedScopeFiltering() async throws {
        let task = Task {
            var replica = Replica(device: "test")
            for i in 0..<3 {
                replica.make(.insert(ClipContent(kind: .text, text: "x", source: "fixture",
                                                 deviceName: "mac", fingerprint: String(i))), clipID: UUID())
            }
            let input = HistorySearchIndex.Input.ordered(replica.visible)
            var index = HistorySearchIndex()
            _ = try index.search(input, query: "x", rule: "", recognized: { _ in nil }, matches: { _ in true })
            _ = try index.search(input, query: "x", rule: "", scope: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return false
            }, recognized: { _ in nil }, matches: { _ in false })
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}
