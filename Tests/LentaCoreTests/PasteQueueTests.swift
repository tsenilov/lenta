import XCTest
@testable import LentaCore

final class PasteQueueTests: XCTestCase {
    func testRepeatedCopyOccurrencesKeepFIFOAndAdvanceOneAtATime() throws {
        var queue = PasteQueue(); let a = UUID(), b = UUID()
        XCTAssertTrue(queue.append([a,b,a], allowingRepeatedCopies: true))
        XCTAssertEqual(queue.entries.map(\.clipID), [a,b,a])
        XCTAssertEqual(Set(queue.entries.map(\.id)).count, 3)
        let first = try XCTUnwrap(queue.entries.first)
        queue.finish(entryID: first.id)
        XCTAssertEqual(queue.entries.map(\.clipID), [b,a])
        queue.finish(entryID: first.id)
        XCTAssertEqual(queue.entries.map(\.clipID), [b,a], "Duplicate callback is harmless")
    }
    func testLateCompletionAfterReverseConsumesOnlyOriginalOccurrence() throws {
        var queue = PasteQueue(); let a = UUID(), b = UUID()
        XCTAssertTrue(queue.append([a,b,a], allowingRepeatedCopies: true))
        let original = queue.entries
        XCTAssertEqual(original.map(\.clipID), [a,b,a])
        XCTAssertEqual(Set(original.map(\.id)).count, 3)
        let inFlight = try XCTUnwrap(original.first)

        queue.reverse()
        XCTAssertEqual(queue.entries, Array(original.reversed()))
        queue.finish(entryID: inFlight.id)
        let remaining = Array(original.dropFirst().reversed())
        XCTAssertEqual(queue.entries, remaining)
        XCTAssertEqual(queue.entries.map(\.clipID), [a,b])

        queue.finish(entryID: inFlight.id)
        XCTAssertEqual(queue.entries, remaining, "Duplicate callback must preserve both occurrence IDs and order")
    }
    func testLateCompletionAfterDiscardUnavailablePreservesRequeuedCopy() throws {
        var queue = PasteQueue(); let a = UUID(), b = UUID()
        XCTAssertTrue(queue.append([a,b]))
        let inFlight = try XCTUnwrap(queue.entries.first)
        let other = try XCTUnwrap(queue.entries.last)

        queue.discardUnavailable { $0 != a }
        XCTAssertEqual(queue.entries, [other])
        XCTAssertTrue(queue.append([a]))
        let requeued = try XCTUnwrap(queue.entries.last)
        XCTAssertEqual(requeued.clipID, a)
        XCTAssertNotEqual(requeued.id, inFlight.id)

        queue.finish(entryID: inFlight.id)
        XCTAssertEqual(queue.entries, [other,requeued])
    }
    func testLateCompletionDoesNotEatRequeuedCopyAfterClear() throws {
        var queue = PasteQueue(); let a = UUID()
        queue.append([a]); let old = try XCTUnwrap(queue.entries.first)
        queue.clear(); queue.append([a])
        queue.finish(entryID: old.id)
        XCTAssertEqual(queue.entries.map(\.clipID), [a])
    }
    func testSelectionDedupReverseAndUnavailableOccurrences() {
        var queue = PasteQueue(); let a = UUID(), b = UUID(), c = UUID()
        queue.append([a,b,a]); queue.append([b,c])
        XCTAssertEqual(queue.entries.map(\.clipID), [a,b,c])
        queue.reverse(); XCTAssertEqual(queue.entries.map(\.clipID), [c,b,a])
        queue.append([b], allowingRepeatedCopies: true)
        queue.discardUnavailable { $0 != b }
        XCTAssertEqual(queue.entries.map(\.clipID), [c,a])
    }
    func testFullQueueRefusesWholeAppendWithoutLosingExistingWork() {
        var queue = PasteQueue(); let a = UUID()
        XCTAssertTrue(queue.append(Array(repeating: a, count: PasteQueue.maximumCount - 1), allowingRepeatedCopies: true))
        let before = queue
        XCTAssertFalse(queue.append([a,a], allowingRepeatedCopies: true))
        XCTAssertEqual(queue, before)
        XCTAssertTrue(queue.append([a], allowingRepeatedCopies: true))
        XCTAssertEqual(queue.entries.count, PasteQueue.maximumCount)
    }
    func testFullQueueStillAcceptsAlreadyQueuedIDsAndEmptyAppend() {
        var queue = PasteQueue(); let a = UUID(), b = UUID()
        XCTAssertTrue(queue.append(Array(repeating: a, count: PasteQueue.maximumCount), allowingRepeatedCopies: true))
        let before = queue
        XCTAssertTrue(queue.append(Array(repeating: a, count: 3000)))
        XCTAssertTrue(queue.append([], allowingRepeatedCopies: true))
        XCTAssertFalse(queue.append([a,b,a]))
        XCTAssertEqual(queue, before)
    }
    func testDistinctOverflowIsAtomicEvenAfterEncounteringSomeNewIDs() {
        var queue = PasteQueue(); let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertTrue(queue.append(Array(repeating: a, count: PasteQueue.maximumCount - 2), allowingRepeatedCopies: true))
        let before = queue
        XCTAssertFalse(queue.append([a,b,b,c,d]))
        XCTAssertEqual(queue, before)
        XCTAssertTrue(queue.append([a,b,b,c]))
        XCTAssertEqual(Array(queue.entries.suffix(2).map(\.clipID)), [b,c])
        XCTAssertEqual(queue.entries.count, PasteQueue.maximumCount)
    }
    func testLargeRepeatedAppendDoesNotMutateQueueOnOverflow() {
        var queue = PasteQueue(); let a = UUID(), b = UUID()
        XCTAssertTrue(queue.append([a]))
        let before = queue
        XCTAssertFalse(queue.append(Array(repeating: b, count: 10000), allowingRepeatedCopies: true))
        XCTAssertEqual(queue, before)
        XCTAssertTrue(queue.append(Array(repeating: b, count: 10000)))
        XCTAssertEqual(queue.entries.map(\.clipID), [a,b])
    }
}
