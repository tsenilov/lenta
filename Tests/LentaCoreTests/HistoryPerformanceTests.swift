import XCTest
@testable import LentaCore

private struct PerformanceCipher: EnvelopeCipher {
    func seal(_ data: Data) throws -> Data { data }
    func open(_ data: Data) throws -> Data { data }
}
final class HistoryPerformanceTests: XCTestCase {
    @MainActor func testDuplicateLookupUsesFreshestLocalMatchAndStableUUIDTieBreak() throws {
        let session = try HistorySession(device: "local", journal: MemoryJournal(), cipher: PerformanceCipher())
        let ids = try (1...2048).map { index in
            try XCTUnwrap(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index)))
        }
        func content(at seconds: TimeInterval) -> ClipContent {
            ClipContent(kind: .text, text: "Copy", source: "Test", deviceName: "Mac",
                        copiedAt: Date(timeIntervalSince1970: seconds), fingerprint: "same")
        }
        for (index, id) in ids.enumerated() {
            try session.change(.insert(content(at: index >= ids.count - 2 ? 2 : 1)), clipID: id)
        }
        let remote = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 3000, device: "remote"),
                                      change: .insert(content(at: 10)))
        try session.importOperations([remote])
        let deleted = UUID()
        try session.change(.insert(content(at: 20)), clipID: deleted)
        try session.change(.delete, clipID: deleted)

        XCTAssertEqual(session.duplicate(fingerprint: "same")?.id, ids[2046])
        try session.change(.delete, clipID: ids[2046])
        XCTAssertEqual(session.duplicate(fingerprint: "same")?.id, ids[2047])
        XCTAssertNil(session.duplicate(fingerprint: "missing"))
        for id in ids where id != ids[2046] {
            try session.change(.delete, clipID: id)
        }
        XCTAssertNil(session.duplicate(fingerprint: "same"))
    }

    func testIncrementalSnapshotMatchesFullRebuildAfterDeletingMiddleFavorite() throws {
        var replica = Replica(device: "test")
        let ids = try (1...3).map { index in
            try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)"))
        }
        let older = ids[0], target = ids[1], newer = ids[2]
        for (id, seconds) in [(target, 2.0), (older, 1.0), (newer, 3.0)] {
            replica.make(.insert(ClipContent(kind: .text, text: "Card \(seconds)", source: "Test",
                                            deviceName: "Mac", copiedAt: Date(timeIntervalSince1970: seconds),
                                            fingerprint: id.uuidString)), clipID: id)
            replica.make(.favorite(true), clipID: id)
        }

        var snapshot = LibrarySnapshot(replica: replica)
        XCTAssertEqual(snapshot.visible.map(\.id), [newer, target, older])
        XCTAssertEqual(snapshot.favorites.map(\.id), [newer, target, older])

        let previous = try XCTUnwrap(replica.clips[target])
        replica.make(.delete, clipID: target)
        let current = try XCTUnwrap(replica.clips[target])
        snapshot.apply(previous: previous, current: current)

        let rebuilt = LibrarySnapshot(replica: replica)
        let visible = snapshot.visible.map(\.id)
        let favorites = snapshot.favorites.map(\.id)
        XCTAssertEqual(visible, rebuilt.visible.map(\.id))
        XCTAssertEqual(favorites, rebuilt.favorites.map(\.id))
        XCTAssertEqual(visible, [newer, older])
        XCTAssertEqual(favorites, [newer, older])
    }

    @MainActor func testFingerprintLookupAndIncrementalSnapshotAgainstFullRebuild() throws {
        let session = try HistorySession(device: "bench", journal: MemoryJournal(), cipher: PerformanceCipher())
        for index in 0..<10000 {
            try session.change(.insert(ClipContent(kind: .text, text: "Card \(index)", source: "Test", deviceName: "Mac", fingerprint: "\(index)")), clipID: UUID())
        }
        var snapshot = LibrarySnapshot(replica: session.replica)
        let target = try XCTUnwrap(session.duplicate(fingerprint: "5000"))
        var start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20 { XCTAssertNotNil(session.replica.history(on: "bench").first { $0.content?.value.fingerprint == "5000" }) }
        let baselineLookup = ProcessInfo.processInfo.systemUptime - start
        start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20 { XCTAssertEqual(session.duplicate(fingerprint: "5000")?.id, target.id) }
        let indexedLookup = ProcessInfo.processInfo.systemUptime - start
        var fullMS = 0.0, incrementalMS = 0.0
        for index in 0..<10 {
            let previous = session.replica.clips[target.id]
            try session.change(.favorite(index % 2 == 0), clipID: target.id)
            start = ProcessInfo.processInfo.systemUptime
            let full = LibrarySnapshot(replica: session.replica)
            fullMS += (ProcessInfo.processInfo.systemUptime - start) * 1000
            start = ProcessInfo.processInfo.systemUptime
            snapshot.apply(previous: previous, current: session.replica.clips[target.id]!)
            incrementalMS += (ProcessInfo.processInfo.systemUptime - start) * 1000
            XCTAssertEqual(snapshot.visible.map(\.id), full.visible.map(\.id))
            XCTAssertEqual(snapshot.favorites.map(\.id), full.favorites.map(\.id))
        }
        print("LENTA_PERFORMANCE records=10000 probes=20 sorted_lookup_ms=\(baselineLookup * 1000) indexed_lookup_ms=\(indexedLookup * 1000) updates=10 full_metadata_ms=\(fullMS) incremental_metadata_ms=\(incrementalMS)")
    }
}
