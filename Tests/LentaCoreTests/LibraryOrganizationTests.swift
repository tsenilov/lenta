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

extension LibraryOrganizationMergeTests {
    func testAdvancedConditionsSurviveLegacyRoundTripAndMerge() throws {
        struct LegacyRule: Codable {
            let id: UUID
            let name: String
            let query: String
            let filter: ClipFilter
        }
        var rule = SmartCollection(name: "Sites", query: "", filter: ClipFilter())
        rule.filter.source = "org.browser"
        XCTAssertEqual(rule.conditions.sources, ["org.browser"])
        rule.conditions.sources.append("org.reader")
        rule.conditions.domains = "example.org"
        XCTAssertTrue(rule.valid)
        let legacy = try JSONDecoder().decode(LegacyRule.self, from: JSONEncoder().encode(rule))
        let restored = try JSONDecoder().decode(SmartCollection.self, from: JSONEncoder().encode(legacy))
        var local = CollectionCatalog(), remote = CollectionCatalog()
        try local.organize(.save(rule), device: "a")
        try remote.organize(.save(restored), device: "a")
        try local.merge(remote)
        XCTAssertEqual(local.organization?.smartCollections, [rule])
        XCTAssertEqual(restored.conditions.sources, ["org.browser", "org.reader"])
    }

    func testWeeklyDomainCutoffAndAnyModeRespectExclusions() throws {
        var replica = Replica(device: "local")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func card(age: TimeInterval, host: String) throws -> Clip {
            let id = UUID()
            replica.make(.insert(.init(kind: .link, text: "Title", source: "Browser", deviceName: "Mac",
                copiedAt: now.addingTimeInterval(-age), fingerprint: id.uuidString,
                representations: ["public.url": Data("https://\(host)/path".utf8)])), clipID: id)
            return try XCTUnwrap(replica.clips[id])
        }
        let limit: TimeInterval = 7 * 86400
        let boundary = try card(age: limit, host: "sub.example.org")
        let expired = try card(age: limit + 1, host: "example.org")
        let recent = try card(age: 1, host: "other.org")
        var rule = SmartCollection(name: "Weekly", query: "", filter: ClipFilter())
        rule.filter.period = .week
        rule.conditions.domains = "example.org"
        XCTAssertTrue(rule.smartFilter.matches(boundary, now: now))
        XCTAssertFalse(rule.smartFilter.matches(expired, now: now))
        XCTAssertFalse(rule.smartFilter.matches(recent, now: now))
        rule.conditions.any = true
        XCTAssertTrue(rule.smartFilter.matches(expired, now: now))
        XCTAssertTrue(rule.smartFilter.matches(recent, now: now))
        rule.conditions.excludedDomains = "other.org"
        XCTAssertFalse(rule.smartFilter.matches(recent, now: now))
    }

    func testDomainChecksActualURLAndExclusionOnlyRules() throws {
        var replica = Replica(device: "a")
        let id = UUID()
        replica.make(.insert(ClipContent(kind: .link, text: "Title", source: "Browser", deviceName: "Mac",
            fingerprint: "address", representations: ["public.url": Data("https://sub.example.org/path".utf8)],
            sourceBundleID: "org.browser")), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        var rule = SmartCollection(name: "Sites", query: "", filter: ClipFilter())
        rule.conditions.any = true
        XCTAssertFalse(rule.valid)
        rule.conditions.excludedDomains = "example.org"
        XCTAssertTrue(rule.valid)
        XCTAssertFalse(rule.smartFilter.matches(clip))
        let edited = UUID()
        replica.make(.insert(ClipContent(kind: .text, text: "https://sub.example.org/edited", source: "Editor",
            deviceName: "Mac", fingerprint: "edited")), clipID: edited)
        XCTAssertFalse(rule.smartFilter.matches(try XCTUnwrap(replica.clips[edited])))
        rule.conditions.excludedDomains = "other.org"
        XCTAssertTrue(rule.smartFilter.matches(clip))
        rule.conditions.excludedSources = ["org.browser"]
        XCTAssertFalse(rule.smartFilter.matches(clip))
        for value in ["https://example.org", "foo..org", "a@b", String(repeating: "abc.org,", count: 100)] {
            rule.conditions.domains = value
            XCTAssertFalse(rule.valid)
        }
    }
}
