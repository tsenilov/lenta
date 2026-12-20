import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class RetentionSelectionTests: XCTestCase {
    @MainActor func testRetentionDraftCanBeCancelledAndRechecksNewlyEligibleRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "retentionDays")
        defer {
            defaults.set(previous, forKey: "retentionDays")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.removeObject(forKey: "retentionDays")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let old = Date().addingTimeInterval(-12 * 86400)
        let ids = (0..<3).map { _ in UUID() }
        for id in ids {
            let item = ClipContent(kind: .text, text: "fixture", source: "Notes", deviceName: "Mac",
                                   copiedAt: old, fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(item), clip: id))
        }
        model.change(.favorite(true), clip: ids[1])
        model.change(.collection("Work"), clip: ids[2])

        var selection = RetentionSelection()
        selection.select(1, for: model)
        let cancelled = try XCTUnwrap(selection.pending)
        XCTAssertEqual(cancelled.count, 1)
        selection.cancel()
        XCTAssertNil(selection.pending)
        XCTAssertEqual(model.retentionDays, 0)
        XCTAssertNil(defaults.object(forKey: "retentionDays"))
        XCTAssertEqual(model.historyCount(on: "preview"), 3)
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        XCTAssertEqual(reopened.retentionDays, 0)
        XCTAssertEqual(reopened.historyCount(on: "preview"), 3)

        selection.select(1, for: model)
        selection.confirm(cancelled, for: model)
        XCTAssertEqual(model.retentionDays, 0)
        let first = try XCTUnwrap(selection.pending)
        model.change(.favorite(false), clip: ids[1])
        selection.confirm(first, for: model)
        XCTAssertEqual(model.retentionDays, 0)
        let updated = try XCTUnwrap(selection.pending)
        XCTAssertEqual(updated.count, 2)
        model.change(.favorite(true), clip: ids[0])
        selection.confirm(updated, for: model)
        await model.waitForPendingEdits()
        XCTAssertNil(selection.pending)
        XCTAssertEqual(model.retentionDays, 1)
        XCTAssertEqual(model.historyCount(on: "preview"), 2)
        XCTAssertNil(model.replica.clips[ids[1]]?.content)

        for days in [30, 0, 7] {
            selection.select(days, for: model)
            XCTAssertNil(selection.pending)
            XCTAssertEqual(model.retentionDays, days)
            await model.waitForPendingEdits()
        }
    }
}
