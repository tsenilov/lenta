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
