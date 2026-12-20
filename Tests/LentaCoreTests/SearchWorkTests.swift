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
