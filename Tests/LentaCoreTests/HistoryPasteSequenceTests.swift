import XCTest
@testable import LentaCore

final class HistoryPasteSequenceTests: XCTestCase {
    func testEmptySnapshotCanBeRetriedBeforeFirstDelivery() throws {
        var sequence = HistoryPasteSequence()
        let id = UUID()
        sequence.prepareForDelivery(historyNewestFirst: [], available: { _ in true })
        sequence.prepareForDelivery(historyNewestFirst: [id], available: { _ in false })
        XCTAssertFalse(sequence.started)
        sequence.prepareForDelivery(historyNewestFirst: [id], available: { _ in true })
        XCTAssertEqual(sequence.next?.clipID, id)
        sequence.finish(entryID: try XCTUnwrap(sequence.next).id)
        sequence.prepareForDelivery(historyNewestFirst: [id], available: { _ in true })
        XCTAssertNil(sequence.next)
    }

    func testEntireSequenceUsesAtMostTwoAvailabilityChecksPerItem() throws {
        let ids = (0..<PasteQueue.maximumCount).map { _ in UUID() }
        var sequence = HistoryPasteSequence()
        var calls = 0
        for id in ids {
            sequence.prepareForDelivery(historyNewestFirst: ids) { _ in calls += 1; return true }
            let entry = try XCTUnwrap(sequence.next)
            XCTAssertEqual(entry.clipID, id)
            sequence.finish(entryID: entry.id)
            sequence.finish(entryID: entry.id)
        }
        XCTAssertLessThanOrEqual(calls, ids.count * 2)
        XCTAssertEqual(sequence.remaining, 0)
    }

    func testPruneAfterAdvancingRemovesUnavailableTailAndDeliveryRechecksHead() throws {
        var sequence = HistoryPasteSequence()
        let ids = (0..<5).map { _ in UUID() }
        sequence.prepareForDelivery(historyNewestFirst: ids) { _ in true }
        let first = try XCTUnwrap(sequence.next)
        sequence.finish(entryID: first.id)
        sequence.prepare(historyNewestFirst: []) { $0 != ids[3] }
        XCTAssertEqual(sequence.remaining, 3)
        sequence.prepareForDelivery(historyNewestFirst: []) { $0 != ids[1] }
        sequence.finish(entryID: first.id)
        XCTAssertEqual(sequence.next?.clipID, ids[2])
        sequence.finish(entryID: try XCTUnwrap(sequence.next).id)
        XCTAssertEqual(sequence.next?.clipID, ids[4])
        XCTAssertEqual(sequence.total, 5)
    }

    func testHistoryIsLIFOWithoutEnablingCollectionAndDoesNotCycle() throws {
        var sequence = HistoryPasteSequence(); let a = UUID(), b = UUID(), c = UUID()
        sequence.prepare(historyNewestFirst:[c,b,a],available:{ _ in true })
        for id in [c,b,a] {
            let next = try XCTUnwrap(sequence.next); XCTAssertEqual(next.clipID,id)
            sequence.finish(entryID:next.id)
            sequence.prepare(historyNewestFirst:[a,b,c],available:{ _ in true })
        }
        XCTAssertNil(sequence.next); XCTAssertTrue(sequence.started)
        XCTAssertEqual(sequence.total,3); XCTAssertEqual(sequence.remaining,0)
    }
    func testRecopiesRemainSeparateAndNewCopyInvalidatesLateCompletion() throws {
        var sequence = HistoryPasteSequence(); let a = UUID(), b = UUID(), c = UUID()
        for id in [a,b,a] { sequence.observedCopy(id) }
        sequence.prepare(historyNewestFirst:[a,b],available:{ _ in true })
        let old = try XCTUnwrap(sequence.next)
        sequence.observedCopy(c)
        sequence.prepare(historyNewestFirst:[c,a,b],available:{ _ in true })
        sequence.finish(entryID:old.id)
        var actual:[UUID] = []
        while let next = sequence.next { actual.append(next.clipID); sequence.finish(entryID:next.id) }
        XCTAssertEqual(actual,[c,a,b,a])
    }
    func testNoDeliveryKeepsNextAndDeletedEntriesAreSkipped() throws {
        var sequence = HistoryPasteSequence(); let a = UUID(), b = UUID(), c = UUID()
        sequence.prepare(historyNewestFirst:[c,b,a],available:{ _ in true })
        let original = try XCTUnwrap(sequence.next)
        sequence.prepare(historyNewestFirst:[a,b,c],available:{ _ in true })
        XCTAssertEqual(sequence.next,original,"A failed delivery never calls finish")
        sequence.prepare(historyNewestFirst:[],available:{ $0 != c })
        XCTAssertEqual(sequence.next?.clipID,b)
        sequence.finish(entryID:original.id)
        XCTAssertEqual(sequence.next?.clipID,b)
    }
    func testRecentCopiesMatchArrayReferenceAcrossMultipleWraps() throws {
        let capacity = PasteQueue.maximumCount
        let repeated = UUID(), missing = UUID(), fallback = UUID()
        let copies = (0..<(4 * capacity + 17)).map { index in
            index.isMultiple(of: 7) ? repeated : (index.isMultiple(of: 5) ? missing : UUID())
        }
        let checkpoints: Set<Int> = [capacity - 1, capacity, capacity + 1, 2 * capacity, copies.count]
        let history = [repeated, missing, fallback, fallback]
        let available: (UUID) -> Bool = { $0 != missing }
        var sequence = HistoryPasteSequence()

        for (index, id) in copies.enumerated() {
            sequence.observedCopy(id)
            let count = index + 1
            guard checkpoints.contains(count) else { continue }

            var expected = copies.prefix(count).suffix(capacity).reversed().filter(available)
            for id in history where expected.count < capacity && available(id) && !expected.contains(id) {
                expected.append(id)
            }
            for _ in 0..<2 {
                sequence.prepare(historyNewestFirst: history, available: available)
                XCTAssertEqual(sequence.total, expected.count, "After \(count) copies")
                var actual: [UUID] = []
                while let entry = sequence.next {
                    actual.append(entry.clipID)
                    sequence.finish(entryID: entry.id)
                }
                XCTAssertEqual(actual, expected, "After \(count) copies")
                sequence.restart()
            }
        }
    }

    func testLateCompletionCannotConsumeSameClipAfterOverwrite() throws {
        var sequence = HistoryPasteSequence()
        let id = UUID()
        for _ in 0..<PasteQueue.maximumCount { sequence.observedCopy(id) }
        sequence.prepareForDelivery(historyNewestFirst: [], available: { _ in true })
        let old = try XCTUnwrap(sequence.next)

        sequence.observedCopy(id)
        sequence.prepareForDelivery(historyNewestFirst: [], available: { _ in true })
        let current = try XCTUnwrap(sequence.next)
        XCTAssertEqual(current.clipID, old.clipID)
        XCTAssertNotEqual(current.id, old.id)
        sequence.finish(entryID: old.id)
        XCTAssertEqual(sequence.next, current)
        XCTAssertEqual(sequence.remaining, PasteQueue.maximumCount)
    }

    func testEqualityUsesLogicalCopyOrderAndPendingState() throws {
        let ids = (0..<PasteQueue.maximumCount).map { _ in UUID() }
        var wrapped = HistoryPasteSequence()
        wrapped.observedCopy(UUID())
        var linear = HistoryPasteSequence()
        for id in ids {
            wrapped.observedCopy(id)
            linear.observedCopy(id)
        }
        XCTAssertEqual(wrapped, linear)

        var rotated = HistoryPasteSequence()
        for id in ids.dropFirst() { rotated.observedCopy(id) }
        rotated.observedCopy(try XCTUnwrap(ids.first))
        XCTAssertNotEqual(wrapped, rotated)

        wrapped.prepare(historyNewestFirst: [], available: { _ in true })
        var snapshot = wrapped
        XCTAssertEqual(wrapped, snapshot)
        snapshot.finish(entryID: try XCTUnwrap(snapshot.next).id)
        XCTAssertNotEqual(wrapped, snapshot)
        wrapped.restart()
        XCTAssertEqual(wrapped, linear)
    }

    func testRestartRebuildsAndLimitKeepsNewestOccurrences() throws {
        var sequence = HistoryPasteSequence(); let ids = (0..<1200).map { _ in UUID() }
        ids.forEach { sequence.observedCopy($0) }
        sequence.prepare(historyNewestFirst:ids.reversed(),available:{ _ in true })
        XCTAssertEqual(sequence.total,PasteQueue.maximumCount)
        XCTAssertEqual(sequence.next?.clipID,ids.last)
        sequence.finish(entryID:try XCTUnwrap(sequence.next).id)
        sequence.restart(); sequence.prepare(historyNewestFirst:[],available:{ _ in true })
        XCTAssertEqual(sequence.next?.clipID,ids.last)
    }
}
