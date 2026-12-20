import XCTest
@testable import LentaCore

final class ThemeTests: XCTestCase {
    func testOlderCatalogDefaultsToSystemWithoutPublishingAChange() throws {
        var old = try JSONDecoder().decode(CollectionCatalog.self, from: Data("{}".utf8))
        XCTAssertEqual(old.theme, .system)
        try old.setTheme(.system, device: "a")
        XCTAssertNil(old.appearance)
        XCTAssertEqual(old.clock, 0)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        XCTAssertNil(object["appearance"])
        for theme in LentaTheme.allCases {
            try old.setTheme(theme, device: "a")
            let copy = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(old))
            XCTAssertEqual(copy.theme, theme)
            try old.setTheme(theme, device: "a")
            XCTAssertEqual(old, copy)
        }
    }

    func testConcurrentThemesMergeInBothOrdersAndExplicitResetWins() throws {
        var a = CollectionCatalog(), b = CollectionCatalog()
        try a.setTheme(.goldenGate, device: "a")
        try b.setTheme(.eleven, device: "b")
        let first = a
        try a.merge(b)
        try b.merge(first)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.theme, .eleven)
        try a.create("Docs", device: "a")
        try b.setTheme(.system, device: "b")
        try a.merge(b)
        try b.merge(a)
        try b.merge(first)
        XCTAssertEqual(a, b)
        XCTAssertEqual(b.theme, .system)
        XCTAssertEqual(b.names(), ["Docs"])
    }

    func testCollisionRejectsWholeIncomingCatalog() throws {
        var a = CollectionCatalog(), b = CollectionCatalog()
        try a.setTheme(.goldenGate, device: "a")
        try b.setTheme(.cinnamonBun, device: "a")
        try b.create("Other", device: "a")
        let original = a
        XCTAssertThrowsError(try a.merge(b))
        XCTAssertEqual(original, a)
        XCTAssertThrowsError(try a.setTheme(.eleven, device: ""))
        a.clock = UInt64.max
        XCTAssertThrowsError(try a.setTheme(.system, device: "a"))
    }

    func testUnknownFutureThemeSurvivesOlderPeerAndInvalidMetadataIsRejected() throws {
        func decoded(_ name: String, counter: Int = 1) throws -> CollectionCatalog {
            let item: [String: Any] = ["value": name, "stamp": ["counter": counter, "device": "x"]]
            let data = try JSONSerialization.data(withJSONObject: ["appearance": item, "clock": 1])
            return try JSONDecoder().decode(CollectionCatalog.self, from: data)
        }
        var a = CollectionCatalog()
        try a.merge(decoded("next-2027"))
        XCTAssertEqual(a.theme, .system)
        try a.create("Notes", device: "a")
        XCTAssertEqual(try JSONDecoder().decode(CollectionCatalog.self,
                         from: JSONEncoder().encode(a)).appearance?.value, "next-2027")
        XCTAssertThrowsError(try decoded("system", counter: 2))
        XCTAssertThrowsError(try decoded("", counter: 0))
        XCTAssertThrowsError(try decoded(String(repeating: "a", count: 65)))
        XCTAssertThrowsError(try decoded("invalid id"))
    }
}
