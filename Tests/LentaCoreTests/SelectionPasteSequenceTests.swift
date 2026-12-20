import XCTest
import LentaCore

final class SelectionPasteSequenceTests: XCTestCase {
    func testSelectionKeepsDisplayOrderSkipsMissingAndStopsBeforeHistory() throws {
        var sequence = HistoryPasteSequence()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), other = UUID()
        sequence.observedCopy(other)
        XCTAssertTrue(sequence.startSelection([c, b, d, a]))
        let first = try XCTUnwrap(sequence.next)
        XCTAssertEqual(first.clipID, c)
        sequence.prepare(historyNewestFirst: [a, b, c, d]) { $0 != d }
        XCTAssertEqual(sequence.remaining, 3)
        XCTAssertEqual(sequence.next, first, "A cancelled delivery can be retried")
        sequence.finish(entryID: first.id)
        sequence.prepareForDelivery(historyNewestFirst: [other, a, c]) { $0 != b }
        let last = try XCTUnwrap(sequence.next)
        XCTAssertEqual(last.clipID, a)
        sequence.finish(entryID: last.id)
        sequence.prepareForDelivery(historyNewestFirst: [other, a, c]) { _ in true }
        XCTAssertNil(sequence.next)
        XCTAssertEqual(sequence.total, 4)
        XCTAssertNotNil(sequence.selectionID)
    }

    func testInvalidSelectionLeavesPreviousQueueIntact() {
        var sequence = HistoryPasteSequence()
        let ids = (0..<PasteQueue.maximumCount).map { _ in UUID() }
        XCTAssertTrue(sequence.startSelection(ids))
        XCTAssertEqual(sequence.remaining, PasteQueue.maximumCount)
        let previous = sequence
        XCTAssertFalse(sequence.startSelection(ids + [UUID()]))
        XCTAssertFalse(sequence.startSelection([UUID()]))
        XCTAssertFalse(sequence.startSelection([]))
        XCTAssertEqual(sequence, previous)
    }

    func testSameSelectionAndExternalCopyBothInvalidateLateCompletion() throws {
        var sequence = HistoryPasteSequence()
        let a = UUID(), b = UUID()
        XCTAssertTrue(sequence.startSelection([a, b]))
        let original = try XCTUnwrap(sequence.next)
        let token = try XCTUnwrap(sequence.selectionID)
        XCTAssertTrue(sequence.startSelection([a, b]))
        XCTAssertNotEqual(sequence.selectionID, token)
        sequence.finish(entryID: original.id)
        XCTAssertEqual(sequence.remaining, 2)
        let replacement = try XCTUnwrap(sequence.next)
        sequence.observedCopy(a)
        XCTAssertNil(sequence.selectionID)
        XCTAssertFalse(sequence.started)
        sequence.prepareForDelivery(historyNewestFirst: [b, a]) { _ in true }
        sequence.finish(entryID: replacement.id)
        XCTAssertEqual(sequence.next?.clipID, a)
    }

    func testCancelPreservesRecentCopyOccurrences() {
        var sequence = HistoryPasteSequence()
        let a = UUID(), b = UUID()
        for id in [a, b, a] { sequence.observedCopy(id) }
        XCTAssertTrue(sequence.startSelection([b, a]))
        sequence.restart()
        XCTAssertNil(sequence.selectionID)
        sequence.prepare(historyNewestFirst: [b, a]) { _ in true }
        var result: [UUID] = []
        while let entry = sequence.next {
            result.append(entry.clipID)
            sequence.finish(entryID: entry.id)
        }
        XCTAssertEqual(result, [a, b, a])
    }
}
