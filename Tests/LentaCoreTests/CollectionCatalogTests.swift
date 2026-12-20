import XCTest
@testable import LentaCore

final class CollectionCatalogTests: XCTestCase {
    func testIndependentRenamesAllocateSuffixesInIdentityOrder() throws {
        var catalog = CollectionCatalog()
        let ids = (0..<1000).map { String(format: "z%04d", $0) }
        for id in ids.reversed() {
            var peer = CollectionCatalog()
            try peer.create(id, device: id)
            try peer.rename(id, to: "Notes", device: id)
            try catalog.merge(peer)
        }
        let names = catalog.resolvedNames()
        XCTAssertEqual(names.count, ids.count)
        for (i, id) in ids.enumerated() {
            XCTAssertEqual(names[id], i == 0 ? "Notes" : "Notes (\(i + 1))")
        }
    }

    func testLiteralLegacyLabelsReserveNestedSuffixes() throws {
        var catalog = CollectionCatalog()
        try catalog.create("A", device: "local")
        try catalog.remove("A", device: "local")
        for (id, name) in [("z0", "Notes (2)"), ("z1", "Notes"), ("z2", "Notes"), ("z3", "Notes")] {
            var peer = CollectionCatalog()
            try peer.create(id, device: id)
            try peer.rename(id, to: name, device: id)
            try catalog.merge(peer)
        }
        catalog.ordering = Register(value: ["z3", "z2", "z1", "z0"], stamp: Stamp(counter: catalog.clock, device: "local"))
        let legacy = ["Notes (2)", "Notes (2) (2)", "A", ""]
        let names = catalog.resolvedNames(including: legacy)
        XCTAssertEqual(names, [
            "Notes (2)": "Notes (2)", "Notes (2) (2)": "Notes (2) (2)",
            "z0": "Notes (2) (3)", "z1": "Notes", "z2": "Notes (3)", "z3": "Notes (4)"
        ])
        let reloaded = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(reloaded.resolvedNames(including: legacy), names)
    }

    func testSuffixKeepsCurrentSpellingOfEquivalentUnicodeNames() throws {
        var catalog = CollectionCatalog()
        for (id, base) in [("a", "Caf\u{e9}"), ("b", "Cafe\u{301}")] {
            var peer = CollectionCatalog()
            try peer.create(id, device: id)
            try peer.rename(id, to: base, device: id)
            try catalog.merge(peer)
        }
        let names = catalog.resolvedNames()
        let assigned = try XCTUnwrap(names["b"])
        XCTAssertEqual(Array(assigned.utf8), Array("Cafe\u{301} (2)".utf8))
    }

    func testRejectsConflictingValuesForOneStampBeforeMergingAnyRegister() throws {
        var original = CollectionCatalog()
        try original.create("Notes", device: "mac")
        var first = original, second = original
        try first.rename("Notes", to: "Research", device: "mac")
        try second.rename("Notes", to: "Personal", device: "mac")
        try second.create("Only in second", device: "mac")

        func assertCollision(_ base: CollectionCatalog, _ incoming: CollectionCatalog,
                             file: StaticString = #filePath, line: UInt = #line) {
            var result = base
            XCTAssertThrowsError(try result.merge(incoming), file: file, line: line) {
                XCTAssertEqual($0 as? HistoryError, .identityCollision, file: file, line: line)
            }
            XCTAssertEqual(result, base, file: file, line: line)
        }
        assertCollision(first, second)
        assertCollision(second, first)

        var alternate = original
        alternate.colors["Notes"]!.value += 1
        assertCollision(original, alternate)
        let stamp = try XCTUnwrap(original.colors["Notes"]?.stamp)
        var local = original, remote = original
        local.removed["Notes"] = Register(value: false, stamp: stamp)
        remote.removed["Notes"] = Register(value: true, stamp: stamp)
        assertCollision(local, remote)
        local = original
        remote = original
        local.ordering = Register(value: ["Notes"], stamp: stamp)
        remote.ordering = Register(value: [], stamp: stamp)
        assertCollision(local, remote)
    }

    func testMatchingStampsAreIdempotentAndDistinctDevicesKeepTheirOrder() throws {
        var catalog = CollectionCatalog()
        try catalog.create("Notes", device: "mac")
        var first = catalog, second = catalog
        try first.rename("Notes", to: "Research", device: "a")
        try second.rename("Notes", to: "Personal", device: "b")
        let snapshot = first
        try first.merge(snapshot)
        XCTAssertEqual(first, snapshot)
        try first.merge(second)
        try second.merge(snapshot)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.resolvedNames()["Notes"], "Personal")
    }

    func testResolvedColorsPreservePreferredIndicesAndSortedCollisionOrder() {
        let stamp = Stamp(counter: 1, device: "fixture")
        var catalog = CollectionCatalog()
        catalog.colors = ["B": 2, "C": 1, "E": 2, "F": Int.max].mapValues {
            Register(value: $0, stamp: stamp)
        }
        catalog.removed["B"] = Register(value: true, stamp: stamp)
        XCTAssertEqual(catalog.resolvedColors(including: ["D", "B", "A", "D"]),
                       ["A": 0, "B": 2, "C": 1, "D": 3, "E": 4, "F": Int.max])
    }

    func testResolvedColorsProduceStableAssignmentsForLongLegacyCollisions() {
        let legacy = (0..<1000).map { String(format: "Collection %04d", $0) }
        let expected = Dictionary(uniqueKeysWithValues: legacy.enumerated().map { ($1, $0) })
        XCTAssertEqual(CollectionCatalog().resolvedColors(including: Array(legacy.reversed())), expected)
    }

    func testCreateFillsLowestFreeColorAndReservesDeletedColorAtCapacity() throws {
        var catalog = CollectionCatalog()
        let device = "fixture"
        for index in 0..<1000 where index != 998 {
            catalog.clock += 1
            catalog.colors["Collection \(index)"] = Register(value: index, stamp: Stamp(counter: catalog.clock, device: device))
        }
        let removedID = "Collection 997"
        let originalColor = try XCTUnwrap(catalog.colors[removedID])
        try catalog.remove(removedID, device: device)

        let clockAfterRemoval = catalog.clock
        try catalog.create("New collection", device: device)
        XCTAssertEqual(catalog.colors["New collection"]?.value, 998)
        XCTAssertEqual(catalog.colors.count, 1000)
        XCTAssertEqual(catalog.clock, clockAfterRemoval + 1)
        XCTAssertTrue(catalog.isRemoved(removedID))
        XCTAssertEqual(catalog.colors[removedID], originalColor)

        let clockAfterCreation = catalog.clock
        try catalog.create(removedID, device: device)
        XCTAssertFalse(catalog.isRemoved(removedID))
        XCTAssertEqual(catalog.colors[removedID], originalColor)
        XCTAssertEqual(catalog.colors.count, 1000)
        XCTAssertEqual(catalog.clock, clockAfterCreation + 1)

        let fullCatalog = catalog
        XCTAssertThrowsError(try catalog.create("Overflow", device: device)) {
            XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
        }
        XCTAssertEqual(catalog, fullCatalog)
    }

    func testEmptyCollectionsOrderAndColorsSurviveMergingAndReordering() throws {
        var a = CollectionCatalog(), b = CollectionCatalog()
        try a.create("Работа", device: "a"); try b.create("Личное", device: "b")
        try a.merge(b); try b.merge(a)
        XCTAssertEqual(a.names(), b.names())
        let colors = a.resolvedColors()
        XCTAssertNotEqual(colors["Работа"], colors["Личное"])
        a.move("Работа", onto: "Личное", device: "a")
        try b.merge(a)
        XCTAssertEqual(b.names(), ["Работа", "Личное"])
        XCTAssertEqual(b.resolvedColors(), colors)
        a.move("Работа", onto: "Личное", device: "a")
        XCTAssertEqual(a.names(), ["Личное", "Работа"], "Dragging the first of two collections down swaps them")
        try b.merge(a)
        XCTAssertEqual(b.names(), a.names())
        let loaded = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(b))
        XCTAssertEqual(loaded.names(), b.names())
        XCTAssertThrowsError(try b.create("", device: "b"))
    }

    func testRepeatedPlacementPreservesConcurrentReorderOnMerge() throws {
        var shared = CollectionCatalog()
        for name in ["A", "B", "C"] {
            try shared.create(name, device: "z-local")
        }
        shared.place("A", adjacentTo: "B", after: false, device: "z-local")
        XCTAssertEqual(shared.ordering?.value, ["A", "B", "C"])
        XCTAssertEqual(shared.ordering?.stamp.counter, 4)
        XCTAssertEqual(shared.clock, 4)

        var local = shared
        XCTAssertTrue(local.place("A", adjacentTo: "B", after: false, device: "z-local"))
        XCTAssertEqual(local, shared)
        let localSnapshot = local

        var peer = shared
        peer.place("C", adjacentTo: "A", after: false, device: "a-peer")
        try local.merge(peer)
        try peer.merge(localSnapshot)
        XCTAssertEqual(local, peer)
        XCTAssertEqual(local.names(), ["C", "A", "B"])
        XCTAssertEqual(local.ordering?.value, ["C", "A", "B"])
        XCTAssertEqual(local.ordering?.stamp, Stamp(counter: 5, device: "a-peer"))
        XCTAssertEqual(local.clock, 5)
    }

    func testPlacementComparesResultFromDisplayedOrderWithSavedOrder() throws {
        var saved = CollectionCatalog()
        for name in ["A", "B", "C"] {
            try saved.create(name, device: "local")
        }
        saved.place("A", adjacentTo: "B", after: false, device: "local")

        var changed = saved
        changed.place("A", adjacentTo: "C", after: false, device: "local", displayed: ["A", "C", "B"])
        XCTAssertEqual(changed.ordering?.value, ["A", "C", "B"])
        XCTAssertEqual(changed.ordering?.stamp.counter, saved.clock + 1)
        XCTAssertEqual(changed.clock, saved.clock + 1)

        var repeated = saved
        XCTAssertTrue(repeated.place("A", adjacentTo: "B", after: false, device: "local", displayed: ["B", "A", "C"]))
        XCTAssertEqual(repeated, saved)
    }

    func testDeletionSurvivesLegacySnapshotAndCanBeExplicitlyRecreated() throws {
        var a = CollectionCatalog(); try a.create("Project", device: "a")
        let old = a; try a.remove("Project", device: "a")
        try a.merge(old); XCTAssertFalse(a.names(including: ["Project"]).contains("Project"))
        var b = old; try b.merge(a); XCTAssertTrue(b.isRemoved("Project"))
        let loaded = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(b))
        XCTAssertTrue(loaded.isRemoved("Project"))
        try b.create("Project", device: "b"); try a.merge(b); XCTAssertTrue(a.names().contains("Project"))
        let legacy = Data("{\"colors\":{},\"clock\":0}".utf8)
        let decodedLegacy = try JSONDecoder().decode(CollectionCatalog.self, from: legacy)
        XCTAssertTrue(decodedLegacy.removed.isEmpty)
        XCTAssertEqual(decodedLegacy.names(), [])
        XCTAssertNil(decodedLegacy.ordering)
    }
    func testDecodedLocalOrderKeepsFirstVisibleOccurrence() throws {
        var catalog = CollectionCatalog()
        for identity in ["A", "B", "C", "D"] {
            try catalog.create(identity, device: "local")
        }
        try catalog.remove("D", device: "local")
        let stamp = Stamp(counter: catalog.clock, device: "local")
        catalog.ordering = Register(value: ["B", "D", "A", "B", "D", "Unknown", "A"], stamp: stamp)

        let legacy = try JSONEncoder().encode(catalog)
        let decoded = try CollectionCatalog.decodeLegacyOrdering(from: legacy)
        XCTAssertEqual(decoded.names(), ["B", "A", "C"])
        XCTAssertEqual(decoded.ordering, Register(value: ["B", "D", "A", "Unknown"], stamp: stamp))
        XCTAssertEqual(decoded.clock, catalog.clock)
        XCTAssertEqual(decoded.colors, catalog.colors)
        XCTAssertEqual(decoded.removed, catalog.removed)
        XCTAssertTrue(decoded.isRemoved("D"))

        let exported = try JSONDecoder().decode(CollectionCatalog.self, from: JSONEncoder().encode(decoded))
        var restored = CollectionCatalog()
        try restored.merge(exported)
        XCTAssertEqual(restored, decoded)

        let unchangedRemote = try JSONDecoder().decode(CollectionCatalog.self, from: legacy)
        XCTAssertThrowsError(try restored.merge(unchangedRemote)) { XCTAssertEqual($0 as? HistoryError, .invalidOperation) }
        XCTAssertEqual(restored, decoded)
    }
    func testRejectsInvalidRemoteClockAndOrderingWithoutPartialMerge() throws {
        var local = CollectionCatalog(); try local.create("Local", device: "a")
        var remote = CollectionCatalog(); try remote.create("Remote", device: "b")
        remote.clock = .max
        XCTAssertThrowsError(try local.merge(remote)); XCTAssertEqual(local.names(), ["Local"])
        remote.clock = 1
        remote.ordering = Register(value: ["Remote", "Remote"], stamp: Stamp(counter: 1, device: "b"))
        XCTAssertThrowsError(try local.merge(remote)); XCTAssertEqual(local.names(), ["Local"])
        remote.ordering = Register(value: ["Remote"], stamp: Stamp(counter: 2, device: "b"))
        XCTAssertThrowsError(try local.merge(remote))
        remote.clock = 2; try local.merge(remote); XCTAssertEqual(Set(local.names()), ["Local", "Remote"])
        try local.create("After merge", device: "a"); XCTAssertEqual(local.clock, 3)
        remote.clock = UInt64.max - 3; try local.merge(remote)
        XCTAssertThrowsError(try local.create("Exhausted", device: "a"))
        XCTAssertEqual(local.clock, UInt64.max - 3)
    }

}

extension CollectionCatalogTests {
    func testReorderingAtLimitCanBeMergedTwiceAndPreservesStateAboveLimit() throws {
        var original = CollectionCatalog()
        try original.create("A", device: "origin")
        try original.create("B", device: "origin")
        let legacy = (0..<998).map { String(format: "z%04d", $0) }
        let expectedOrder = ["B", "A"] + legacy
        let expectedClock = original.clock + 1
        let oversizedLegacy = legacy + ["z0998"]

        var moved = original
        moved.move("A", onto: "B", device: "move", including: legacy)
        XCTAssertEqual(moved.ordering?.value, expectedOrder)
        XCTAssertEqual(moved.ordering?.stamp, Stamp(counter: expectedClock, device: "move"))
        XCTAssertEqual(moved.clock, expectedClock)

        var placed = original
        placed.place("A", adjacentTo: "B", after: true, device: "place", including: legacy)
        XCTAssertEqual(placed.ordering?.value, expectedOrder)
        XCTAssertEqual(placed.ordering?.stamp, Stamp(counter: expectedClock, device: "place"))
        XCTAssertEqual(placed.clock, expectedClock)

        for snapshot in [moved, placed] {
            var replica = original
            try replica.merge(snapshot)
            XCTAssertEqual(replica, snapshot)
            try replica.merge(snapshot)
            XCTAssertEqual(replica, snapshot)
        }

        var rejectedMove = moved
        rejectedMove.move("B", onto: "A", device: "move", including: oversizedLegacy)
        XCTAssertEqual(rejectedMove, moved)

        var rejectedPlace = placed
        rejectedPlace.place("B", adjacentTo: "A", after: true, device: "place", including: oversizedLegacy)
        XCTAssertEqual(rejectedPlace, placed)

        let displayed = expectedOrder + ["z0998"]
        rejectedPlace.place("B", adjacentTo: "A", after: true, device: "place", including: oversizedLegacy, displayed: displayed)
        XCTAssertEqual(rejectedPlace, placed)
    }

    func testRejectsOversizedRemoteOrderingBeforeChangingCatalog() throws {
        var local = CollectionCatalog()
        try local.create("A", device: "local")
        let original = local
        var remote = original
        remote.clock += 1
        let stamp = Stamp(counter: remote.clock, device: "remote")
        remote.colors["A"] = Register(value: 7, stamp: stamp)
        let ids = ["A"] + (0..<1000).map { String(format: "z%04d", $0) }
        remote.ordering = Register(value: ids, stamp: stamp)

        XCTAssertThrowsError(try local.merge(remote)) {
            XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
        }
        XCTAssertEqual(local, original)
    }
}

extension CollectionCatalogTests {
    func testRepeatedDeletionPreservesRestorationWhenMergingInEitherDirection() throws {
        var z = CollectionCatalog()
        try z.create("Notes", device: "z")
        XCTAssertEqual(z.clock, 1)
        try z.remove("Notes", device: "z")
        XCTAssertEqual(z.clock, 2)
        XCTAssertEqual(z.removed["Notes"]?.stamp, Stamp(counter: 2, device: "z"))
        XCTAssertEqual(z.removed["Notes"]?.value, true)
        XCTAssertEqual(z.names(), [])
        let deleted = z

        var a = deleted
        try a.create("Notes", device: "a")
        XCTAssertEqual(a.clock, 3)
        XCTAssertEqual(a.removed["Notes"]?.stamp, Stamp(counter: 3, device: "a"))
        XCTAssertEqual(a.removed["Notes"]?.value, false)
        XCTAssertEqual(a.names(), ["Notes"])
        let restored = a

        try z.remove("Notes", device: "z")
        XCTAssertEqual(z, deleted)
        XCTAssertEqual(z.clock, 2)
        let retried = z

        var mergedOnZ = retried
        try mergedOnZ.merge(restored)
        XCTAssertEqual(mergedOnZ, restored)
        XCTAssertEqual(mergedOnZ.clock, 3)
        XCTAssertEqual(mergedOnZ.names(), ["Notes"])

        var mergedOnA = restored
        try mergedOnA.merge(retried)
        XCTAssertEqual(mergedOnA, restored)
        XCTAssertEqual(mergedOnA.clock, 3)
        XCTAssertEqual(mergedOnA.names(), ["Notes"])

        try a.remove("Notes", device: "a")
        XCTAssertEqual(a.clock, 4)
        XCTAssertEqual(a.removed["Notes"]?.stamp, Stamp(counter: 4, device: "a"))
        XCTAssertEqual(a.removed["Notes"]?.value, true)
        XCTAssertEqual(a.names(), [])
    }

    func testDeletionRejectsMissingIdentifierEvenWithRemovalRegister() {
        var catalog = CollectionCatalog()
        let empty = catalog
        XCTAssertThrowsError(try catalog.remove("Missing", device: "z")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
        XCTAssertEqual(catalog, empty)

        catalog.clock = 1
        catalog.removed["Missing"] = Register(value: true, stamp: Stamp(counter: 1, device: "z"))
        let snapshot = catalog
        XCTAssertThrowsError(try catalog.remove("Missing", device: "z")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
        XCTAssertEqual(catalog, snapshot)
    }

    func testRepeatedDeletionSucceedsAtClockLimit() throws {
        var catalog = CollectionCatalog()
        try catalog.create("Notes", device: "z")
        try catalog.remove("Notes", device: "z")
        try catalog.create("Visible", device: "z")
        catalog.clock = UInt64.max - 3
        let snapshot = catalog

        try catalog.remove("Notes", device: "z")
        XCTAssertEqual(catalog, snapshot)
        XCTAssertEqual(catalog.clock, UInt64.max - 3)
        XCTAssertThrowsError(try catalog.remove("Visible", device: "z")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
        XCTAssertEqual(catalog, snapshot)
    }

}
