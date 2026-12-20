import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class Release25Tests: XCTestCase {
    @MainActor func testColdOpenDefersWritesAndPreservesDamagedJournal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let source = AppModel(testDirectory: root, pasteboard: board, deviceID: "test")
        let id = UUID()
        let content = ClipContent(kind: .text, text: "persist", source: "app", deviceName: "test",
                                  copiedAt: Date(), fingerprint: id.uuidString)
        XCTAssertTrue(source.change(.insert(content), clip: id))
        let reading = AppModel(testDirectory: root, pasteboard: board, deviceID: "test", deferHistory: true)
        XCTAssertTrue(reading.paused)
        XCTAssertFalse(reading.change(.favorite(true), clip: id))
        await reading.openInitialHistory()
        XCTAssertFalse(reading.temporaryStorage)
        XCTAssertEqual(reading.clips.map(\.id), [id])
        let filename = OperationCodec.filename(try XCTUnwrap(source.replica.operations.keys.first))
        let path = root.appendingPathComponent("Local/Journal").appendingPathComponent(filename)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: path)
        let recovery = AppModel(testDirectory: root, pasteboard: board, deviceID: "test", deferHistory: true)
        await recovery.openInitialHistory()
        XCTAssertTrue(recovery.temporaryStorage)
        XCTAssertNotNil(recovery.storageWarning)
        XCTAssertEqual(try Data(contentsOf: path), damaged)
    }

    @MainActor func testLargeTextUsesCancellableSearchAndBackRestoresQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "test")
        let id = UUID()
        let content = ClipContent(kind: .text, text: String(repeating: "A", count: 530_000) + "marker",
                                  source: "app", deviceName: "test", copiedAt: Date(), fingerprint: id.uuidString)
        XCTAssertTrue(model.change(.insert(content), clip: id))
        model.query = "missing"
        XCTAssertTrue(model.searching)
        model.query = "marker"
        model.openSection("Избранное")
        XCTAssertTrue(model.clips.isEmpty)
        XCTAssertFalse(model.searching)
        model.restoreSearch()
        XCTAssertEqual(model.query, "marker")
        for _ in 0..<200 where model.searching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.searching)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [id])
    }

    @MainActor func testEncryptedCloudSettingsAreBoundToNameAndReadLegacyBackups() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "test")
        let cipher = try Vault(rawKey: Vault.randomKey())
        var snapshot = SettingsSnapshot(model: model)
        snapshot.excludedApps = "private.fixture.app"
        let name = "settings-a.json"
        let sealed = try CloudSettingsBackup.seal(snapshot, name: name, cipher: cipher)
        XCTAssertNil(sealed.range(of: Data(snapshot.excludedApps.utf8)))
        XCTAssertEqual(try CloudSettingsBackup.open(sealed, name: name, cipher: cipher), try snapshot.data())
        XCTAssertThrowsError(try CloudSettingsBackup.open(sealed, name: "b.json", cipher: cipher))
        var tampered = sealed
        tampered[tampered.endIndex - 1] ^= 1
        XCTAssertThrowsError(try CloudSettingsBackup.open(tampered, name: name, cipher: cipher))
        let legacy = try snapshot.data()
        XCTAssertThrowsError(try CloudSettingsBackup.open(legacy, name: "lenta-settings-v2-a.json", cipher: cipher))
        XCTAssertEqual(try CloudSettingsBackup.open(legacy, name: name, cipher: cipher), legacy)
    }
}
