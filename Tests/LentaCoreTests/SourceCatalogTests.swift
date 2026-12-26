import XCTest
@testable import LentaCore

final class SourceCatalogTests: XCTestCase {
    func testRestoredArchiveRebindsOnlyThisWriterAndSurvivesReopening() throws {
        let old = "local", other = "remote", alias = "!archive-local", clip = UUID()
        var archive = CollectionCatalog()
        let rule = SmartCollection(name: "Restored", query: "private-rule", filter: ClipFilter())
        try archive.create("Private", device: old)
        try archive.create("Another", device: old)
        archive.move("Private", onto: "Another", device: old)
        try archive.rename("Private", to: "Archive only", device: old)
        try archive.remove("Another", device: old)
        try archive.setTheme(.eleven, device: old)
        try archive.organize(.save(rule), device: old)
        try archive.organize(.pin(clip, true), device: old)
        try archive.organize(.send(clip, other), device: old)
        try archive.create("Other", device: other)
        let foreign = try archive.sourceSnapshot(for: other)
        try archive.detachRestoredAuthorship(of: old, alias: alias)
        archive = try roundTrip(archive)
        XCTAssertEqual(try archive.sourceSnapshot(for: old), CollectionCatalog())
        XCTAssertEqual(try archive.sourceSnapshot(for: other), foreign)
        XCTAssertEqual(archive.ordering?.stamp.device, alias)
        XCTAssertEqual(archive.appearance?.stamp.device, alias)
        XCTAssertEqual(archive.resolvedNames()["Private"], "Archive only")
        XCTAssertTrue(archive.isRemoved("Another"))
        XCTAssertEqual(archive.organization?.smartCollectionStamp(id: rule.id)?.device, alias)
        XCTAssertTrue(archive.organization?.isPinned(clip) == true)
        XCTAssertEqual(archive.organization?.deliveries(to: other).map(\.clip), [clip])
        try archive.create("local-new", device: old)
        let own = try archive.sourceSnapshot(for: old)
        XCTAssertEqual(own.names(), ["local-new"])
        XCTAssertNil(own.organization)
    }

    func testStaleRestoredCatalogPreservesLiveOrderAndDeletionProgress() throws {
        let writer = "a", pin = UUID()
        let rule = SmartCollection(name: "Old rule", query: "query", filter: ClipFilter())
        var live = CollectionCatalog()
        try live.create("One", device: writer)
        try live.create("Two", device: writer)
        live.move("One", onto: "Two", device: writer)
        try live.organize(.pin(pin, true), device: writer)
        try live.organize(.save(rule), device: writer)
        try live.organize(.send(pin, "recipient"), device: writer)
        var old = live
        live.move("Two", onto: "One", device: writer)
        try live.organize(.remove(rule.id), device: writer)
        try live.organize(.pin(pin, false), device: writer)
        let before = try live.sourceSnapshot(for: writer)
        try old.detachRestoredAuthorship(of: writer, alias: "zzz", preserving: live)
        try live.mergeArchivedCollections(old)
        XCTAssertEqual(try live.sourceSnapshot(for: writer), before)
        XCTAssertEqual(live.organization?.smartCollections, [])
        XCTAssertEqual(live.organization?.pinnedIDs, [])
        XCTAssertEqual(live.organization?.deliveries(to: "recipient").count, 1)
    }

    func testRestoredAliasCollisionIsStableAndInvalidArchiveIsAtomic() throws {
        var archive = CollectionCatalog()
        try archive.create("First", device: "a")
        try archive.organize(.send(UUID(), "!restore"), device: "a")
        try archive.organize(.pin(UUID(), true), device: "!restore-1")
        var second = try roundTrip(archive)
        try archive.detachRestoredAuthorship(of: "a", alias: "!restore")
        try second.detachRestoredAuthorship(of: "a", alias: "!restore")
        XCTAssertEqual(archive, second)
        XCTAssertEqual(archive.colors["First"]?.stamp.device, "!restore-2")
        XCTAssertEqual(archive.organization?.deliveries(to: "!restore").count, 1)
        XCTAssertEqual(try archive.sourceSnapshot(for: "a"), CollectionCatalog())
        XCTAssertThrowsError(try archive.detachRestoredAuthorship(of: "a", alias: "a"))
        XCTAssertEqual(archive, second)
        var live = CollectionCatalog()
        try live.create("First", device: "a")
        var conflict = live
        conflict.colors["First"]?.value = 7
        let original = conflict
        XCTAssertThrowsError(try conflict.detachRestoredAuthorship(of: "a", alias: "!restore", preserving: live))
        XCTAssertEqual(conflict, original)
    }
    func testCanonicalBytesSurviveReopenAndUnrelatedRemoteEdits() throws {
        var a = CollectionCatalog(), b = CollectionCatalog()
        for _ in 0..<12 {
            try a.organize(.pin(UUID(), true), device: "a")
            try a.organize(.save(SmartCollection(name: "label", query: "x", filter: ClipFilter())), device: "a")
        }
        let expected = try a.canonicalSourceData(for: "a")
        XCTAssertEqual(try JSONDecoder().decode(CollectionCatalog.self, from: expected), a)
        for _ in 0..<4 {
            try b.organize(.pin(UUID(), true), device: "b")
            b.clock += 100
            try b.create(UUID().uuidString, device: "b")
            try a.mergeSource(b, from: "b")
            a = try roundTrip(a)
            XCTAssertEqual(try a.sourceSnapshot(for: "a").canonicalSourceData(for: "a"), expected)
        }
    }
    private func roundTrip(_ catalog: CollectionCatalog) throws -> CollectionCatalog {
        try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(catalog))
    }

    func testIndependentRecipientsSeeOnlyTheirDirectSources() throws {
        let a = "origin-A", b = "writer-B"
        var first = CollectionCatalog(), second = CollectionCatalog()
        let privateRule = SmartCollection(name: "ForeignRule", query: "ForeignQuery", filter: ClipFilter())
        let localRule = SmartCollection(name: "LocalRule", query: "LocalQuery", filter: ClipFilter())
        let firstPin = UUID(), secondPin = UUID(), firstDelivery = UUID()
        try first.create("ForeignName", device: a)
        try first.rename("ForeignName", to: "ForeignLabel", device: a)
        try first.organize(.save(privateRule), device: a)
        try first.organize(.pin(firstPin, true), device: a)
        try first.organize(.send(firstDelivery, "target"), device: a)
        try first.setTheme(.eleven, device: a)
        let fromA = try roundTrip(first.sourceSnapshot(for: a))
        try second.mergeSource(fromA, from: a)
        try second.rename("ForeignName", to: "LocalAlias", device: b)
        try second.create("LocalName", device: b)
        second.move("LocalName", onto: "ForeignName", device: b)
        try second.remove("ForeignName", device: b)
        try second.organize(.save(localRule), device: b)
        try second.organize(.pin(secondPin, true), device: b)
        try second.organize(.send(secondPin, "target"), device: b)
        let fromB = try roundTrip(second.sourceSnapshot(for: b))
        let text = String(decoding: try JSONEncoder().encode(fromB), as: UTF8.self)
        for token in [a, "Foreign", "LocalAlias", firstPin.uuidString, firstDelivery.uuidString, "receivedSourceClocks"] {
            XCTAssertFalse(text.contains(token), token)
        }
        XCTAssertNil(fromB.ordering)
        XCTAssertNil(fromB.appearance)
        var both = CollectionCatalog(), onlyB = CollectionCatalog()
        try both.mergeSource(fromA, from: a)
        try both.mergeSource(fromB, from: b)
        try onlyB.mergeSource(fromB, from: b)
        XCTAssertEqual(both.resolvedNames(), ["ForeignName": "ForeignLabel", "LocalName": "LocalName"])
        XCTAssertEqual(both.organization?.smartCollections.count, 2)
        XCTAssertEqual(both.organization?.pinnedIDs.count, 2)
        XCTAssertEqual(both.organization?.deliveries(to: "target").count, 2)
        XCTAssertEqual(onlyB.names(), ["LocalName"])
        XCTAssertEqual(onlyB.organization?.smartCollections, [localRule])
        XCTAssertEqual(onlyB.organization?.pinnedIDs, [secondPin])
        XCTAssertEqual(onlyB.organization?.deliveredIDs, [secondPin])
        XCTAssertEqual(try onlyB.sourceSnapshot(for: b), fromB)
        first.clock = 100
        try first.rename("ForeignName", to: "AnotherLabel", device: a)
        try second.mergeSource(first, from: a)
        XCTAssertEqual(second.displayNames["ForeignName"]?.value, "LocalAlias")
        XCTAssertEqual(try second.sourceSnapshot(for: b), fromB)
    }

    func testOnlyOwnCountersAndTombstonesSurviveRoundTrip() throws {
        let a = "A", b = "B", aPin = UUID(), bPin = UUID()
        var first = CollectionCatalog(), second = CollectionCatalog(), recipient = CollectionCatalog()
        let rule = SmartCollection(name: "Old", query: "needle", filter: ClipFilter())
        try first.organize(.pin(aPin, true), device: a)
        try first.organize(.save(rule), device: a)
        let old = try first.sourceSnapshot(for: a)
        try recipient.mergeSource(old, from: a)
        try first.organize(.remove(rule.id), device: a)
        try first.organize(.pin(aPin, false), device: a)
        second.clock = 900
        try second.organize(.pin(bPin, true), device: b)
        try first.mergeSource(second, from: b)
        try recipient.mergeSource(second, from: b)
        let deletion = try roundTrip(first.sourceSnapshot(for: a))
        XCTAssertEqual(deletion.clock, 4)
        try recipient.mergeSource(deletion, from: a)
        XCTAssertEqual(recipient.organization?.pinnedIDs, [bPin])
        XCTAssertEqual(recipient.organization?.smartCollections, [])
        recipient = try roundTrip(recipient)
        let saved = recipient
        try recipient.mergeSource(old, from: a)
        try recipient.mergeSource(deletion, from: a)
        XCTAssertEqual(recipient, saved)
    }

    func testOldClockAfterRestartCannotImportMissingFields() throws {
        var earlier = CollectionCatalog(), later = CollectionCatalog(), destination = CollectionCatalog()
        try earlier.create("outdated", device: "a")
        try later.create("active", device: "a")
        try later.setTheme(.eleven, device: "a")
        try destination.mergeSource(later, from: "a", includeAppearance: false)
        destination = try roundTrip(destination)
        try destination.mergeSource(earlier, from: "a")
        XCTAssertEqual(destination.names(), ["active"])
        XCTAssertNil(destination.appearance)
        XCTAssertEqual(try later.sourceSnapshot(for: "a", includeAppearance: false).clock, 1)
        try destination.mergeSource(later, from: "a")
        XCTAssertEqual(destination.theme, .eleven)
    }

    func testRejectsForeignFieldsCountersAndSourceMismatchAtomically() throws {
        var destination = CollectionCatalog(), incoming = CollectionCatalog()
        try incoming.create("local", device: "a")
        try destination.mergeSource(incoming, from: "a")
        let saved = destination
        XCTAssertThrowsError(try incoming.validateSource("b"))
        XCTAssertThrowsError(try incoming.validateSource(""))
        XCTAssertThrowsError(try destination.validateSource("a"))
        incoming.clock = 100
        XCTAssertThrowsError(try destination.mergeSource(incoming, from: "a"))
        try incoming.organize(.pin(UUID(), true), device: "b")
        try incoming.organize(.pin(UUID(), true), device: "a")
        XCTAssertThrowsError(try destination.mergeSource(incoming, from: "a"))
        XCTAssertEqual(saved, destination)
    }

    func testDifferentWriterCannotOverwriteSameCollectionNameOrItsOrder() throws {
        var a = CollectionCatalog(), b = CollectionCatalog(), destination = CollectionCatalog()
        for name in ["shared", "first"] { try a.create(name, device: "a") }
        a.move("shared", onto: "first", device: "a")
        try destination.mergeSource(a, from: "a")
        b.clock = 20
        for name in ["shared", "second"] { try b.create(name, device: "b") }
        try b.rename("shared", to: "replacement", device: "b")
        b.move("shared", onto: "second", device: "b")
        try b.remove("shared", device: "b")
        try destination.mergeSource(b, from: "b")
        XCTAssertEqual(destination.colors["shared"], a.colors["shared"])
        XCTAssertEqual(destination.resolvedNames()["shared"], "shared")
        XCTAssertEqual(destination.ordering, a.ordering)
        XCTAssertNotNil(destination.colors["second"])
    }

    func testOtherWritersDoNotReplaceAnExistingRuleOrTakeOwnershipOfItsPin() throws {
        var a = CollectionCatalog(), b = CollectionCatalog(), destination = CollectionCatalog()
        let pin = UUID(), rule = SmartCollection(name: "original", query: "first", filter: ClipFilter())
        try a.organize(.pin(pin, true), device: "a")
        try a.organize(.save(rule), device: "a")
        try destination.mergeSource(a, from: "a")
        b.clock = 10
        try b.organize(.pin(pin, true), device: "b")
        try b.organize(.save(SmartCollection(id: rule.id, name: "different", query: "other", filter: ClipFilter())), device: "b")
        try destination.mergeSource(b, from: "b")
        XCTAssertEqual(destination.organization?.smartCollections, [rule])
        XCTAssertEqual(try destination.sourceSnapshot(for: "a"), a)
        try b.organize(.pin(pin, false), device: "b")
        try b.organize(.remove(rule.id), device: "b")
        try destination.mergeSource(b, from: "b")
        XCTAssertEqual(try destination.sourceSnapshot(for: "a"), a)
    }
}
