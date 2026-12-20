import XCTest
@testable import LentaCore

private struct FixtureCipher: EnvelopeCipher {
    func seal(_ data: Data) throws -> Data { data }
    func open(_ data: Data) throws -> Data { data }
}
@MainActor private final class DelayedJournal: AsyncOperationJournal {
    var values: [HistoryOperation] = []
    var fail = false
    var started = false
    func load() throws -> [HistoryOperation] { values }
    func append(_ operation: HistoryOperation) throws { values.append(operation) }
    func appendAsync(_ operation: HistoryOperation) async throws {
        started = true
        try await Task.sleep(nanoseconds: 30_000_000)
        if fail { throw HistoryError.corruptRecord }
        values.append(operation)
    }
    func discardAsync(_ ids: Set<UUID>) async throws { values.removeAll { ids.contains($0.id) } }
}

final class IncrementalHistoryTests: XCTestCase {
    func testIncrementalMetadataMatchesFullSnapshotAfterEveryMutation() {
        var replica = Replica(device: "a"), snapshot = LibrarySnapshot(replica: Replica(device: "a"))
        let ids = (0..<80).map { _ in UUID() }
        func check(_ snapshot: LibrarySnapshot, _ replica: Replica) {
            let full = LibrarySnapshot(replica: replica)
            XCTAssertEqual(snapshot.visible.map(\.id), full.visible.map(\.id))
            XCTAssertEqual(snapshot.devices.mapValues { $0.map(\.id) }, full.devices.mapValues { $0.map(\.id) })
            XCTAssertEqual(snapshot.collections.mapValues { $0.map(\.id) }, full.collections.mapValues { $0.map(\.id) })
            XCTAssertEqual(snapshot.favorites.map(\.id), full.favorites.map(\.id))
            XCTAssertEqual(snapshot.bytesByDevice, full.bytesByDevice)
            XCTAssertEqual(snapshot.sources, full.sources)
        }
        for step in 0..<480 {
            let id = ids[step % ids.count], previous = replica.clips[id]
            let change: Change
            switch step / ids.count {
            case 0: change = .insert(ClipContent(kind: .text, text: "Card \(step)", source: "Test", deviceName: "Mac", copiedAt: Date(timeIntervalSince1970: Double(step % 9)), fingerprint: "\(step)", sourceBundleID: "org.test"))
            case 1: change = .favorite(step % 3 == 0)
            case 2: change = .collection(step % 2 == 0 ? "work" : "home")
            case 3: change = .touch(Date(timeIntervalSince1970: Double(1000 + step % 7)))
            case 4: change = .collection("")
            default: change = .delete
            }
            replica.make(change, clipID: id)
            snapshot.apply(previous: previous, current: replica.clips[id]!)
            check(snapshot, replica)
        }
    }
    @MainActor func testAsynchronousWritesPublishOnlyAfterDurabilityAndPreserveClockOrder() async throws {
        let journal = DelayedJournal(), session = try HistorySession(device: "a", journal: journal, cipher: FixtureCipher())
        let a = UUID(), b = UUID()
        let content = ClipContent(kind: .text, text: "A", source: "Test", deviceName: "Mac", fingerprint: "same")
        let first = Task { try await session.changeAsync(.insert(content), clipID: a) }
        while !journal.started { await Task.yield() }
        XCTAssertTrue(session.replica.clips.isEmpty, "The main actor runs while disk is pending, without exposing uncommitted data")
        let second = Task { try await session.changeAsync(.insert(content), clipID: b) }
        _ = try await first.value; _ = try await second.value
        XCTAssertEqual(journal.values.map { $0.stamp.counter }, [1, 2])
        XCTAssertEqual(session.replica.visible.count, 2)
        XCTAssertNotNil(session.duplicate(fingerprint: "same"))
        try await session.changeAsync(.delete, clipID: a)
        XCTAssertEqual(session.duplicate(fingerprint: "same")?.id, b)
        journal.fail = true
        do { try await session.changeAsync(.delete, clipID: b); XCTFail("Expected a disk error") }
        catch { XCTAssertEqual(error as? HistoryError, .corruptRecord) }
        XCTAssertFalse(session.replica.clips[b]!.deleted)
        XCTAssertEqual(session.duplicate(fingerprint: "same")?.id, b)
        journal.fail = false
        try await session.changeAsync(.delete, clipID: b)
        XCTAssertNil(session.duplicate(fingerprint: "same"))
    }
    @MainActor func testEncryptedBackgroundJournalRestartsWithCommittedOperations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = try EncryptedFileJournal(directory: root, cipher: FixtureCipher())
        let session = try HistorySession(device: "a", journal: journal, cipher: FixtureCipher()), id = UUID()
        try await session.changeAsync(.insert(ClipContent(kind: .text, text: "Persist", source: "Test", deviceName: "Mac", fingerprint: "persist")), clipID: id)
        try await session.changeAsync(.favorite(true), clipID: id)
        let restarted = try HistorySession(device: "a", journal: journal, cipher: FixtureCipher())
        XCTAssertEqual(restarted.duplicate(fingerprint: "persist")?.id, id)
        XCTAssertTrue(restarted.replica.clips[id]!.isFavorite)
    }
    @MainActor func testRetentionRechecksFavoritesAfterWaitingForAnEarlierWrite() async throws {
        let journal = DelayedJournal(), session = try HistorySession(device: "a", journal: journal, cipher: FixtureCipher()), id = UUID()
        try session.change(.insert(ClipContent(kind: .text, text: "Keep", source: "Test", deviceName: "Mac", fingerprint: "keep")), clipID: id)
        let favorite = Task { try await session.changeAsync(.favorite(true), clipID: id) }
        while !journal.started { await Task.yield() }
        let cleanup = Task { try await session.purgeAsync(id, preservingSaved: true) }
        _ = try await favorite.value; try await cleanup.value
        XCTAssertTrue(session.replica.clips[id]!.isFavorite)
        XCTAssertFalse(session.replica.clips[id]!.deleted)
        XCTAssertNotNil(session.replica.clips[id]!.content)
    }

}
