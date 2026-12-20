import XCTest
@testable import LentaCore

final class LibraryOrganizationMergeTests: XCTestCase {
    func testLatePinsDiscardOnlyKnownDeletionsAndStayRemoved() throws {
        var catalog = CollectionCatalog(), replica = Replica(device: "left")
        let first = UUID(), second = UUID(), pending = UUID()
        for id in [first, second, pending] { try catalog.organize(.pin(id, true), device: "right") }
        let stale = catalog
        for id in [first, second] { replica.make(.delete, clipID: id) }
        try catalog.removeDeletedPins(in: replica, device: "left")
        try catalog.merge(stale)
        XCTAssertEqual(catalog.organization?.pinnedIDs, [pending])
    }

    func testIndependentEditsAndOfflineRemovalsSurviveMergesAndRoundTrip() throws {
        var a = CollectionCatalog()
        let pin = UUID()
        let first = SmartCollection(name: "Travel", query: "train", filter: ClipFilter())
        let second = SmartCollection(name: "Reference", query: "API", filter: ClipFilter())
        try a.organize(.pin(pin, true), device: "a")
        try a.organize(.save(first), device: "a")
        var b = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(a))
        let stale = b
        try a.organize(.remove(first.id), device: "a")
        try b.organize(.save(second), device: "b")
        try b.organize(.pin(pin, false), device: "b")
        let unmerged = a
        try a.merge(b)
        try b.merge(unmerged)
        XCTAssertEqual(a, b)
        try b.merge(stale)
        XCTAssertEqual(a, b)
        XCTAssertEqual(b.organization?.smartCollections, [second])
        XCTAssertEqual(b.organization?.pinnedIDs, [])
        try a.organize(.pin(pin, true), device: "a")
        try b.merge(a)
        XCTAssertEqual(b.organization?.pinnedIDs, [pin])
    }

    func testRepeatedRemovalDoesNotAccumulateQueriesOrExhaustCatalog() throws {
        var catalog = CollectionCatalog()
        for _ in 0..<520 {
            let rule = SmartCollection(name: "Private", query: "confidential query", filter: ClipFilter())
            try catalog.organize(.save(rule), device: "a")
            try catalog.organize(.remove(rule.id), device: "a")
        }
        let bytes = try JSONEncoder().encode(catalog)
        XCTAssertLessThan(bytes.count, 1000)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("confidential query"))
    }

    func testRejectsEmptyRulesAndAmbiguousWritesAtomically() throws {
        let rule = SmartCollection(name: "First", query: "x", filter: ClipFilter())
        var other = rule
        other.name = "Second"
        var a = CollectionCatalog(), b = CollectionCatalog()
        try a.organize(.save(rule), device: "issuer")
        try b.organize(.save(other), device: "issuer")
        let original = a
        XCTAssertThrowsError(try a.merge(b))
        XCTAssertThrowsError(try a.organize(.save(SmartCollection(name: "No rule", query: " ", filter: ClipFilter())), device: "issuer"))
        XCTAssertThrowsError(try a.organize(.send(UUID(), "issuer"), device: "issuer"))
        XCTAssertEqual(a, original)
    }
}
