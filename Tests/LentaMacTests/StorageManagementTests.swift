import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class StorageManagementTests: XCTestCase {
    @MainActor private func withHistory(_ body: (AppModel, URL, NSPasteboard) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "mac")
        try await body(model, directory, board)
    }

    private func content(_ text: String, date: Date = Date()) -> ClipContent {
        ClipContent(kind: .text, text: text, source: "Test", deviceName: "Mac", copiedAt: date, fingerprint: text)
    }

    func testStorageListingCountsBytesAndKeepsStableOrderForTies() {
        var replica = Replica(device: "mac")
        let a = UUID(), b = UUID(), larger = UUID(), deleted = UUID()
        replica.make(.insert(content("я")), clipID: a)
        replica.make(.insert(content("ab")), clipID: b)
        replica.make(.insert(ClipContent(kind: .image, text: "", source: "", deviceName: "Mac",
                                         fingerprint: "img", representations: ["public.png": Data(count: 12)])), clipID: larger)
        replica.make(.insert(content("deleted")), clipID: deleted)
        replica.make(.delete, clipID: deleted)
        let listing = HistoryStorage.Listing([a, b, larger, deleted].compactMap { replica.clips[$0] })
        XCTAssertEqual(listing.rows.map(\.id), [larger, a, b])
        XCTAssertEqual(listing.totals, [.text: 4, .image: 12])
    }

    func testTrashNeverRemovesAnUnexpectedDirectory() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let trash = LocalTrash(directory: folder)
        let item = TrashItem(id: UUID(), originalID: nil, deletedAt: Date(timeIntervalSince1970: 1), title: "", bytes: 0)
        let unexpected = folder.appendingPathComponent("1-\(item.id.uuidString).trash")
        try files.createDirectory(at: unexpected, withIntermediateDirectories: true)
        let sentinel = unexpected.appendingPathComponent("unrelated")
        try Data([42]).write(to: sentinel)
        let expired = try await trash.scan(now: Date()).expired
        XCTAssertFalse(expired)
        do {
            try await trash.remove(item)
            XCTFail("A directory cannot be discarded as a trash record")
        } catch is POSIXError {}
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([42]))
    }

    func testTrashUsesExactExpirationWhenListing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let trash = LocalTrash(directory: folder)
        let cipher = try Vault(rawKey: Vault.randomKey())
        var replica = Replica(device: "mac")
        replica.make(.insert(content("Trash")), clipID: UUID())
        let clip = try XCTUnwrap(replica.visible.first)
        let item = try await trash.save(clip, pinned: false, cipher: cipher, now: Date(timeIntervalSince1970: 1_700_000_000.75))
        let automatic = try await trash.scan(now: item.expires.addingTimeInterval(-0.25))
        XCTAssertFalse(automatic.expired)
        let before = try await trash.scan(now: item.expires.addingTimeInterval(-0.25), cipher: cipher)
        XCTAssertEqual(before.items.map(\.id), [item.id])
        let after = try await trash.scan(now: item.expires, cipher: cipher)
        XCTAssertTrue(after.expired)
        XCTAssertTrue(after.items.isEmpty)
    }

    func testAutomaticTrashScanExpiresAtDeadlineAndNoticesNewFiles() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let trash = LocalTrash(directory: folder)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let week: TimeInterval = 7 * 86400
        func addRecord(deletedAt: Date) throws -> URL {
            let file = folder.appendingPathComponent("\(Int(deletedAt.timeIntervalSince1970))-\(UUID().uuidString).trash")
            try Data().write(to: file)
            return file
        }
        let current = try addRecord(deletedAt: now)
        let first = try await trash.scan(now: now)
        let repeated = try await trash.scan(now: now.addingTimeInterval(week))
        XCTAssertFalse(first.expired)
        XCTAssertFalse(repeated.expired)
        let added = try addRecord(deletedAt: now.addingTimeInterval(-week - 1))
        let afterAddition = try await trash.scan(now: now)
        XCTAssertTrue(afterAddition.expired)
        XCTAssertFalse(files.fileExists(atPath: added.path))
        let warmedAgain = try await trash.scan(now: now)
        XCTAssertFalse(warmedAgain.expired)
        let afterDeadline = try await trash.scan(now: now.addingTimeInterval(week + 1))
        XCTAssertTrue(afterDeadline.expired)
        XCTAssertFalse(files.fileExists(atPath: current.path))
    }

    @MainActor func testEncryptedTrashSurvivesRestartAndRestoresNewIdentity() async throws {
        try await withHistory { model, directory, board in
            let id = UUID(), text = "Private payload sentinel"
            XCTAssertTrue(model.change(.insert(content(text)), clip: id))
            XCTAssertTrue(model.change(.title("Private title sentinel"), clip: id))
            XCTAssertTrue(model.change(.favorite(true), clip: id))
            try model.setPinned(id, true)
            model.requestChange(.delete, clip: id)
            await model.waitForPendingEdits()
            XCTAssertNil(model.replica.clips[id]?.content)
            XCTAssertFalse(model.isPinned(id))
            let folder = directory.appendingPathComponent("Local/Trash")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let bytes = try Data(contentsOf: XCTUnwrap(files.first))
            XCTAssertNil(bytes.range(of: Data("Private".utf8)))
            let reopened = AppModel(testDirectory: directory, pasteboard: board, deviceID: "mac")
            let items = try await reopened.trashItems()
            XCTAssertEqual(items.count, 1)
            reopened.restoreTrash(try XCTUnwrap(items.first))
            await reopened.waitForPendingEdits()
            let restored = try XCTUnwrap(reopened.replica.visible.first)
            XCTAssertNotEqual(restored.id, id)
            XCTAssertTrue(restored.isFavorite)
            XCTAssertTrue(reopened.isPinned(restored.id))
            XCTAssertEqual(restored.displayTitle, "Private title sentinel")
            XCTAssertEqual(restored.content?.value.text, text)
            let remaining = try await reopened.trashItems()
            XCTAssertTrue(remaining.isEmpty)
        }
    }

    @MainActor func testTrashExpiresEvenWhenDriveConnectedAndSupportsPermanentErase() async throws {
        try await withHistory { model, _, _ in
            for i in 0..<2 { XCTAssertTrue(model.change(.insert(content("History \(i)")), clip: UUID())) }
            model.requestPruneHistory(all: true)
            await model.waitForPendingEdits()
            let items = try await model.trashItems()
            XCTAssertEqual(items.count, 2)
            model.discardTrash([try XCTUnwrap(items.first)])
            await model.waitForPendingEdits()
            let remaining = try await model.trashItems()
            XCTAssertEqual(remaining.count, 1)
            model.auth.connected = true
            await model.pruneHistoryAsync(now: Date().addingTimeInterval(8 * 86400))
            let expired = try await model.trashItems()
            XCTAssertTrue(expired.isEmpty)
        }
    }

    @MainActor func testStorageSelectionRechecksProtectionAndBypassesTrash() async throws {
        try await withHistory { model, _, _ in
            let saved = UUID(), collected = UUID(), discarded = UUID()
            let ids: Set = [saved, collected, discarded]
            for id in ids { XCTAssertTrue(model.change(.insert(content(id.uuidString)), clip: id)) }
            model.eraseStorageSelection(ids)
            XCTAssertTrue(model.change(.favorite(true), clip: saved))
            XCTAssertTrue(model.change(.collection("Shelf"), clip: collected))
            await model.waitForPendingEdits()
            XCTAssertEqual(Set(model.replica.visible.map(\.id)), [saved, collected])
            let items = try await model.trashItems()
            XCTAssertTrue(items.isEmpty)
        }
    }

    @MainActor func testLimitRemovesLeastRecentlyUsedUnsavedLocalItemsOnly() async throws {
        try await withHistory { model, _, _ in
            let older = UUID(), recent = UUID(), pinned = UUID()
            for (index, id) in [pinned, older, recent].enumerated() {
                let date = Date(timeIntervalSince1970: Double(index))
                XCTAssertTrue(model.change(.insert(content("1234", date: date)), clip: id))
            }
            let candidates = model.replica.visible.filter { HistoryStorage.eligible($0, device: "mac", pinned: { $0 == pinned }) }
            XCTAssertEqual(HistoryStorage.overflow(candidates, limit: 4), [older])
            XCTAssertTrue(HistoryStorage.overflow(candidates, limit: 0).isEmpty)
            XCTAssertTrue(HistoryStorage.overflow(candidates, limit: 8).isEmpty)
            XCTAssertEqual(HistoryStorage.overflow(candidates, limit: 1), [older, recent])
        }
    }

    @MainActor func testTrashWriteFailureLeavesCardIntact() async throws {
        try await withHistory { model, directory, _ in
            let id = UUID()
            XCTAssertTrue(model.change(.insert(content("Keep")), clip: id))
            try Data().write(to: directory.appendingPathComponent("Local/Trash"))
            model.requestChange(.delete, clip: id)
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.visible.map(\.id), [id])
            XCTAssertNotNil(model.error)
        }
    }

    @MainActor func testAutomaticRetentionProtectsPinsAndBypassesTrash() async throws {
        try await withHistory { model, _, _ in
            let pinned = UUID(), expired = UUID()
            for id in [pinned, expired] {
                XCTAssertTrue(model.change(.insert(content(id.uuidString, date: Date(timeIntervalSince1970: 0))), clip: id))
            }
            try model.setPinned(pinned, true)
            let previous = model.retentionDays
            model.retentionDays = 1
            await model.waitForPendingEdits()
            model.retentionDays = previous
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.visible.map(\.id), [pinned])
            let items = try await model.trashItems()
            XCTAssertTrue(items.isEmpty)
        }
    }

    @MainActor func testGroupedDeletionDoesNotPopulatePeersTrash() async throws {
        try await withHistory { model, directory, board in
            let peer = AppModel(testDirectory: directory.appendingPathComponent("peer"), pasteboard: board, deviceID: "peer")
            let cloud = AccountCloud()
            model.provider = cloud
            peer.provider = cloud
            model.auth.connected = true
            peer.auth.connected = true
            let ids = [UUID(), UUID()]
            for id in ids { XCTAssertTrue(model.change(.insert(content(id.uuidString)), clip: id)) }
            // The first exchanges pair the local encryption keys.
            for _ in 0..<3 {
                await model.synchronize()
                await peer.synchronize()
            }
            XCTAssertEqual(peer.replica.visible.count, 2)
            model.requestChangeMarked(.delete, confirmedIDs: ids)
            await model.waitForPendingEdits()
            await model.synchronize()
            await peer.synchronize()
            let deleted = try await model.trashItems()
            let received = try await peer.trashItems()
            XCTAssertEqual(deleted.count, 2)
            XCTAssertTrue(received.isEmpty)
            XCTAssertTrue(peer.replica.visible.isEmpty)
            model.discardTrash(deleted)
            await model.waitForPendingEdits()
            let remaining = try await model.trashItems()
            XCTAssertTrue(remaining.isEmpty)
        }
    }
}
