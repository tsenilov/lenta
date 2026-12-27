import AppKit
import XCTest
import LentaCore
@testable import Lenta

private final class InterruptedRetentionProvider: SyncProvider, Sendable {
    let displayName = "Interrupted retention test"
    let cancelled: Bool

    init(cancelled: Bool) { self.cancelled = cancelled }

    func list() async throws -> [RemoteObject] {
        if cancelled { throw CancellationError() }
        throw URLError(.notConnectedToInternet)
    }

    func download(_ object: RemoteObject) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }

    func upload(name: String, ciphertext: Data) async throws {
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor
final class HistoryRetentionSyncTests: XCTestCase {
    func testIdlePruneCheckExpiresAtDeadlineAndInvalidatesOnChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "retentionDays")
        defer {
            defaults.set(previous, forKey: "retentionDays")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(1, forKey: "retentionDays")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
        let copied = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let id = UUID()
        let content = ClipContent(kind: .text, text: "expire", source: "Test", deviceName: "Mac",
                                  copiedAt: copied, fingerprint: "expire")
        XCTAssertTrue(model.change(.insert(content), clip: id))
        await model.pruneHistoryAsync(now: copied)
        XCTAssertFalse(model.needsHistoryPruneScan(before: copied))
        XCTAssertTrue(model.needsHistoryPruneScan(before: copied.addingTimeInterval(1)))
        await model.pruneHistoryAsync(now: copied.addingTimeInterval(86400))
        XCTAssertEqual(model.replica.visible.map(\.id), [id])

        model.setHistoryLimit(5)
        XCTAssertTrue(model.needsHistoryPruneScan(before: copied))
        await model.waitForPendingEdits()
        XCTAssertFalse(model.needsHistoryPruneScan(before: copied))
        XCTAssertTrue(model.change(.touch(copied.addingTimeInterval(60)), clip: id))
        XCTAssertTrue(model.needsHistoryPruneScan(before: copied))
        let later = copied.addingTimeInterval(86401)
        await model.pruneHistoryAsync(now: later)
        XCTAssertEqual(model.replica.visible.map(\.id), [id])
        try model.setPinned(id, true)
        await model.pruneHistoryAsync(now: later.addingTimeInterval(60))
        XCTAssertFalse(model.needsHistoryPruneScan(before: later))
        try model.setPinned(id, false)
        XCTAssertTrue(model.needsHistoryPruneScan(before: later))
        await model.pruneHistoryAsync(now: later.addingTimeInterval(60))
        XCTAssertTrue(model.replica.visible.isEmpty)
    }

    func testSyncTimerTracksConnectionAndDoesNotRestartAfterTermination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "mouse.enabled")
        defer {
            defaults.set(previous, forKey: "mouse.enabled")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(false, forKey: "mouse.enabled")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
        model.provider = AccountCloud()
        model.start()
        defer { model.beginTermination() }
        func waitForTimer(_ expected: Bool, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while model.hasScheduledSync != expected, ContinuousClock.now < deadline {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            XCTAssertEqual(model.hasScheduledSync, expected, line: line)
        }
        XCTAssertFalse(model.hasScheduledSync)
        model.auth.connected = true
        try await waitForTimer(true)
        model.auth.signingIn = true
        try await waitForTimer(false)
        model.auth.signingIn = false
        try await waitForTimer(true)
        try model.disconnectGoogleDrive()
        XCTAssertFalse(model.hasScheduledSync)
        model.auth.connected = true
        try await waitForTimer(true)
        await model.prepareForTermination()
        model.auth.connected = false
        model.auth.connected = true
        await Task.yield()
        XCTAssertFalse(model.hasScheduledSync)
    }

    func testRemoteCollectionRemovalClearsOnlyItsAssignmentsInAVisibleLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "test-mac", updateChannelEnabled: false)
        let cloud = AccountCloud()
        model.provider = cloud
        model.auth.connected = true
        try model.createCollection("Remove on peer", select: false)
        try model.createCollection("Keep on peer", select: false)
        let removed = try XCTUnwrap(model.collectionIdentity("Remove on peer"))
        let kept = try XCTUnwrap(model.collectionIdentity("Keep on peer"))
        let first = UUID(), second = UUID()
        for (id, collection) in [(first, removed), (second, kept)] {
            let text = id.uuidString
            let content = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Test",
                                      fingerprint: text)
            XCTAssertTrue(model.change(.insert(content), clip: id))
            XCTAssertTrue(model.change(.collection(collection), clip: id))
        }
        for _ in 0..<3 { await model.synchronize() }
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(model.library.collections[removed]?.map(\.id), [first])
        try cloud.catalog.remove(removed, device: "test-peer")
        await model.synchronize()
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(model.replica.clips[first]?.collection?.value, "")
        XCTAssertEqual(model.replica.clips[second]?.collection?.value, kept)
        XCTAssertEqual(Set(model.library.visible.map(\.id)), [first, second])
    }

    func testAutomaticRetentionWaitsForRemoteFavoriteAndPropagatesPurge() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previousRetention = defaults.object(forKey: "retentionDays")
        defer {
            defaults.set(previousRetention, forKey: "retentionDays")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(30, forKey: "retentionDays")
        let left = AppModel(testDirectory: root.appendingPathComponent("left"), pasteboard: board, deviceID: "left")
        let right = AppModel(testDirectory: root.appendingPathComponent("right"), pasteboard: board, deviceID: "right")
        let cloud = AccountCloud()
        for model in [left, right] {
            model.provider = cloud
            model.auth.connected = true
        }

        let saved = UUID(), expired = UUID()
        let old = Date().addingTimeInterval(-10 * 86400)
        for (id, text) in [(saved, "saved"), (expired, "expired")] {
            let content = ClipContent(kind: .text, text: text, source: "Test", deviceName: "left",
                                      copiedAt: old, fingerprint: text)
            XCTAssertTrue(left.change(.insert(content), clip: id))
        }
        for _ in 0..<3 {
            await left.synchronize()
            await right.synchronize()
        }
        XCTAssertEqual(Set(right.replica.visible.map(\.id)), [saved, expired])
        XCTAssertTrue(right.change(.favorite(true), clip: saved))
        await right.synchronize()
        XCTAssertFalse(right.syncFailed)
        XCTAssertEqual(left.replica.clips[saved]?.isFavorite, false)

        // A settings change and periodic maintenance must not race the next download.
        left.retentionDays = 1
        await left.waitForPendingEdits()
        await left.pruneHistoryAsync()
        XCTAssertEqual(Set(left.replica.visible.map(\.id)), [saved, expired])
        for cancelled in [false, true] {
            left.provider = InterruptedRetentionProvider(cancelled: cancelled)
            await left.synchronize()
            XCTAssertEqual(left.syncFailed, cancelled)
            XCTAssertEqual(left.syncWaitingForNetwork, !cancelled)
            XCTAssertEqual(Set(left.replica.visible.map(\.id)), [saved, expired])
        }

        left.provider = cloud
        await left.synchronize()
        XCTAssertFalse(left.syncFailed)
        XCTAssertEqual(left.replica.visible.map(\.id), [saved])
        XCTAssertEqual(left.replica.clips[saved]?.isFavorite, true)

        // The same exchange uploaded the purge. The other Mac still retains 30 days.
        await right.synchronize()
        XCTAssertEqual(right.replica.visible.map(\.id), [saved])
        for _ in 0..<2 {
            await left.synchronize()
            await right.synchronize()
        }
        for model in [left, right] {
            XCTAssertFalse(model.syncFailed)
            XCTAssertEqual(model.replica.visible.map(\.id), [saved])
            XCTAssertEqual(model.replica.clips[saved]?.isFavorite, true)
        }

        let recent = UUID()
        XCTAssertTrue(left.change(.insert(ClipContent(kind: .text, text: "recent", source: "Test",
                                                     deviceName: "left", fingerprint: "recent")), clip: recent))
        left.requestPruneHistory(all: true)
        await left.waitForPendingEdits()
        XCTAssertEqual(left.replica.visible.map(\.id), [saved])
    }
}
