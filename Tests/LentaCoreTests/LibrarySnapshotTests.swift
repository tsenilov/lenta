import XCTest
@testable import LentaCore

private struct SnapshotFixtureCipher: EnvelopeCipher {
    func seal(_ data: Data) throws -> Data { data }
    func open(_ data: Data) throws -> Data { data }
}

final class LibrarySnapshotTests: XCTestCase {
    func testNewestSourceLabelFollowsTiesTouchesReplacementAndRemoval() throws {
        let first = try XCTUnwrap(UUID(uuidString: "09FFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"))
        let second = try XCTUnwrap(UUID(uuidString: "0A000000-0000-0000-0000-000000000000"))
        var replica = Replica(device: "test")
        var snapshot = LibrarySnapshot(replica: replica)
        let date = Date(timeIntervalSince1970: 123)
        func insert(_ name: String) -> Change {
            .insert(ClipContent(kind: .text, text: name, source: name, deviceName: "Mac",
                                copiedAt: date, fingerprint: name, sourceBundleID: "bundle"))
        }
        func apply(_ change: Change, to id: UUID, expecting name: String?) throws {
            let previous = replica.clips[id]
            replica.make(change, clipID: id)
            snapshot.apply(previous: previous, current: try XCTUnwrap(replica.clips[id]))
            XCTAssertEqual(snapshot.sources["bundle"], name)
            XCTAssertEqual(snapshot.sources, LibrarySnapshot(replica: replica).sources)
        }
        try apply(insert("Second"), to: second, expecting: "Second")
        try apply(insert("First"), to: first, expecting: "First")
        try apply(.touch(date.addingTimeInterval(1)), to: second, expecting: "Second")
        try apply(insert("Renamed"), to: second, expecting: "Renamed")
        try apply(.delete, to: second, expecting: "First")
        try apply(.delete, to: first, expecting: nil)
    }

    private func fixture(bytes: Int, attachments: Int = 1) -> ClipContent {
        let representation = ["public.png": Data(repeating: 1, count: bytes)]
        return ClipContent(kind: .image, text: "", source: "Fixture", deviceName: "Fixture",
                           fingerprint: "fixture", representations: representation,
                           additionalItems: Array(repeating: ClipItem(representations: representation),
                                                  count: attachments - 1))
    }

    @MainActor func testCommittedMetadataKeepsBytesAndUpdatesIndexes() throws {
        let session = try HistorySession(device: "A", journal: MemoryJournal(), cipher: SnapshotFixtureCipher())
        let id = UUID()
        var snapshot = LibrarySnapshot(replica: session.replica)
        session.snapshotCommitted = { snapshot.apply($0) }
        try session.change(.insert(fixture(bytes: 4096, attachments: 32)), clipID: id)
        for step in 0..<64 {
            let change: Change
            switch step % 4 {
            case 0: change = .favorite(true)
            case 1: change = .collection("Work")
            case 2: change = .title("Renamed")
            default: change = .touch(Date(timeIntervalSince1970: Double(100 + step)))
            }
            try session.change(change, clipID: id)
            XCTAssertEqual(snapshot.bytesByDevice, ["A": 131_072])
        }
        let rebuilt = LibrarySnapshot(replica: session.replica)
        XCTAssertEqual(snapshot.bytesByDevice, rebuilt.bytesByDevice)
        XCTAssertEqual(snapshot.visible.map(\.id), rebuilt.visible.map(\.id))
        XCTAssertEqual(snapshot.devices["A"]?.first?.displayTitle, "Renamed")
        XCTAssertEqual(snapshot.favorites.map(\.id), [id])
        XCTAssertEqual(snapshot.collections["Work"]?.map(\.id), [id])
        XCTAssertEqual(snapshot.visible.first?.lastUsed, Date(timeIntervalSince1970: 163))
    }

    @MainActor func testCommittedVisibilityAndContentReplacementRebuildByteBuckets() throws {
        let session = try HistorySession(device: "A", journal: MemoryJournal(), cipher: SnapshotFixtureCipher())
        let id = UUID()
        var snapshot = LibrarySnapshot(replica: session.replica)
        session.snapshotCommitted = { snapshot.apply($0) }

        try session.change(.favorite(true), clipID: id)
        XCTAssertTrue(snapshot.visible.isEmpty)
        XCTAssertTrue(snapshot.bytesByDevice.isEmpty)
        var local = fixture(bytes: 32)
        local.source = "Local source"
        local.sourceBundleID = "org.example.local"
        local.fingerprint = "local-fingerprint"
        try session.change(.insert(local), clipID: id)
        XCTAssertEqual(snapshot.bytesByDevice, ["A": 32])
        local.representations["public.png"] = Data(repeating: 1, count: 48)
        try session.change(.insert(local), clipID: id)
        try session.change(.collection("Work"), clipID: id)
        XCTAssertEqual(snapshot.bytesByDevice, ["A": 48])
        XCTAssertEqual(session.duplicate(fingerprint: "local-fingerprint")?.id, id)
        XCTAssertEqual(snapshot.sources, ["org.example.local": "Local source"])
        var remote = fixture(bytes: 64)
        remote.source = "Remote source"
        remote.sourceBundleID = "org.example.remote"
        remote.fingerprint = "remote-fingerprint"
        let newer = HistoryOperation(clipID: id, stamp: Stamp(counter: session.replica.clock + 1, device: "B"),
                                     change: .insert(remote))
        try session.importOperations([newer, newer])
        XCTAssertEqual(snapshot.bytesByDevice, ["B": 64])
        XCTAssertNil(snapshot.devices["A"])
        XCTAssertEqual(snapshot.devices["B"]?.map(\.id), [id])
        XCTAssertEqual(snapshot.visible.map(\.id), [id])
        XCTAssertEqual(snapshot.sources, ["org.example.remote": "Remote source"])
        XCTAssertEqual(snapshot.collections["Work"]?.map(\.id), [id])
        XCTAssertEqual(snapshot.favorites.map(\.id), [id])
        XCTAssertNil(session.duplicate(fingerprint: "local-fingerprint"))
        XCTAssertNil(session.duplicate(fingerprint: "remote-fingerprint"), "A remote record isn't a local duplicate candidate")
        XCTAssertEqual(snapshot.bytesByDevice, LibrarySnapshot(replica: session.replica).bytesByDevice)
        try session.change(.delete, clipID: id)
        try session.change(.touch(Date(timeIntervalSince1970: 900)), clipID: id)
        XCTAssertTrue(snapshot.visible.isEmpty)
        XCTAssertTrue(snapshot.devices.isEmpty)
        XCTAssertTrue(snapshot.bytesByDevice.isEmpty)
    }

    func testPublicApplyCountsDifferentPayloadAtSameStamp() throws {
        var replica = Replica(device: "A")
        let id = UUID()
        replica.make(.insert(fixture(bytes: 32)), clipID: id)
        let previous = try XCTUnwrap(replica.clips[id])
        var snapshot = LibrarySnapshot(replica: replica)
        var current = previous
        current.content?.value = fixture(bytes: 48)
        XCTAssertEqual(current.content?.stamp, previous.content?.stamp)
        snapshot.apply(previous: previous, current: current)
        XCTAssertEqual(snapshot.bytesByDevice, ["A": 48])
    }

    func testManualOrderMatchesComparatorForNewCardsDuplicatesAndStaleIDs() throws {
        var replica = Replica(device: "a")
        let ids = (0..<40).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            replica.make(.insert(ClipContent(kind: .text, text: "Card \(index)", source: "Test",
                deviceName: "Mac", copiedAt: Date(timeIntervalSince1970: Double(index % 3)),
                fingerprint: id.uuidString)), clipID: id)
            if index % 2 == 0 { replica.make(.favorite(true), clipID: id) }
            if index % 4 == 0 { replica.make(.collection("Work"), clipID: id) }
        }
        let snapshot = LibrarySnapshot(replica: replica)
        let removed = UUID()
        let savedOrders: [[UUID]] = [[], [removed], ids, Array(ids.reversed()),
            [removed, ids[3], ids[0], ids[3], ids[8], removed, ids[4]]]
        let sections = [snapshot.visible, try XCTUnwrap(snapshot.devices["a"]), snapshot.favorites,
                        try XCTUnwrap(snapshot.collections["Work"]), []]
        for section in sections {
            for saved in savedOrders {
                let ranks = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
                let expected = section.sorted { a, b in
                    if let ar = ranks[a.id], let br = ranks[b.id] { return ar < br }
                    if ranks[a.id] == nil && ranks[b.id] != nil { return true }
                    if ranks[a.id] != nil && ranks[b.id] == nil { return false }
                    return a.lastUsed == b.lastUsed ? a.id.uuidString < b.id.uuidString : a.lastUsed > b.lastUsed
                }
                XCTAssertEqual(LibrarySnapshot.manualOrder(section, saved: saved).map(\.id), expected.map(\.id))
            }
        }
    }

    func testManualOrderRestoresReturningFavoriteWithItsUpdatedContent() throws {
        var replica = Replica(device: "test")
        var snapshot = LibrarySnapshot(replica: replica)
        let returning = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000003"))
        let neighbor = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let newcomer = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let missing = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000004"))
        let saved = [missing, returning, neighbor, returning]
        let date = Date(timeIntervalSince1970: 100)

        func text(_ value: String, copiedAt: Date) -> Change {
            .insert(ClipContent(kind: .text, text: value, source: "Test",
                                deviceName: "Test", copiedAt: copiedAt, fingerprint: value))
        }

        func apply(_ change: Change, to id: UUID) throws {
            let previous = replica.clips[id]
            replica.make(change, clipID: id)
            let current = try XCTUnwrap(replica.clips[id])
            snapshot.apply(previous: previous, current: current)
        }

        func orderedFavorites() -> [Clip] {
            LibrarySnapshot.manualOrder(snapshot.favorites, saved: saved)
        }

        try apply(text("Original", copiedAt: date.addingTimeInterval(-10)), to: returning)
        try apply(.favorite(true), to: returning)
        try apply(text("Neighbor", copiedAt: date), to: neighbor)
        try apply(.favorite(true), to: neighbor)
        XCTAssertEqual(orderedFavorites().map(\.id), [returning, neighbor])

        try apply(.favorite(false), to: returning)
        try apply(text("Updated", copiedAt: date), to: returning)
        try apply(text("New", copiedAt: date), to: newcomer)
        try apply(.favorite(true), to: newcomer)
        XCTAssertEqual(orderedFavorites().map(\.id), [newcomer, neighbor])

        try apply(.favorite(true), to: returning)
        let result = orderedFavorites()
        XCTAssertEqual(result.map(\.id), [newcomer, returning, neighbor])
        XCTAssertEqual(result.first { $0.id == returning }?.content?.value.text, "Updated")
    }

    func testFiltersCoverMixedImagesSourcesAndCopiedTime() {
        var replica = Replica(device: "a")
        let now = Date(), old = UUID(), mixed = UUID()
        replica.make(.insert(ClipContent(kind: .text, text: "Old", source: "A", deviceName: "A", copiedAt: now.addingTimeInterval(-8*86400), fingerprint: "old")), clipID: old)
        replica.make(.touch(now), clipID: old)
        replica.make(.insert(ClipContent(kind: .text, text: "Caption", source: "B", deviceName: "A", fingerprint: "mixed", representations: ["public.png": Data([1]), "public.utf8-plain-text": Data("Caption".utf8)], sourceBundleID: "org.b")), clipID: mixed)
        var filter = ClipFilter(); filter.type = .images
        XCTAssertEqual(replica.visible.filter { filter.matches($0, now: now) }.map(\.id), [mixed])
        filter.type = .text; filter.period = .week
        XCTAssertEqual(replica.visible.filter { filter.matches($0, now: now) }.map(\.id), [mixed], "Touching an old card does not change when it was copied")
        filter.period = .all; filter.source = "org.b"
        XCTAssertEqual(replica.visible.filter { filter.matches($0) }.map(\.id), [mixed])
        let snapshot = LibrarySnapshot(replica: replica)
        XCTAssertEqual(snapshot.devices["a"]?.count, 2); XCTAssertEqual(snapshot.sources["org.b"], "B")
    }
    func testSharedSnapshotLargeArchiveMatchesRepeatedBaseline() {
        var replica = Replica(device: "a")
        for index in 0..<10_000 {
            let id = UUID()
            replica.make(.insert(ClipContent(kind: .text, text: "Record \(index)", source: "Test", deviceName: "Mac", fingerprint: "\(index)")), clipID: id)
            if index % 10 == 0 { replica.make(.favorite(true), clipID: id) }
            if index % 4 == 0 { replica.make(.collection("Work"), clipID: id) }
        }
        let start = Date(); var baseline = 0
        for _ in 0..<12 { baseline += replica.history(on: "a").count + replica.visible.filter(\.isFavorite).count + replica.visible.filter { $0.collection?.value == "Work" }.count }
        let baselineMS = Date().timeIntervalSince(start)*1000
        let next = Date(), snapshot = LibrarySnapshot(replica: replica); var optimized = 0
        for _ in 0..<12 { optimized += (snapshot.devices["a"]?.count ?? 0) + snapshot.favorites.count + (snapshot.collections["Work"]?.count ?? 0) }
        let optimizedMS = Date().timeIntervalSince(next)*1000
        XCTAssertEqual(optimized, baseline)
        print("LENTA_METADATA_BENCHMARK records=10000 reads=36 baseline_ms=\(baselineMS) snapshot_ms=\(optimizedMS)")
    }
}
