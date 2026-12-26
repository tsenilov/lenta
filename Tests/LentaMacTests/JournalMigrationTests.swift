import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class JournalMigrationTests: XCTestCase {
    @MainActor private struct Profile {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: LocalSecretStore
        let key: Data
        let legacy: HistorySession
        let favorite = UUID()
        let removed = UUID()
        var local: URL { store.directory }
        var original: URL { local.appendingPathComponent("Journal") }
        var active: URL { local.appendingPathComponent("Journal-v3") }

        init() throws {
            store = try LocalSecretStore(directory: root.appendingPathComponent("Local"))
            key = try Vault.randomKey()
            try store.set(key, account: "vault-key")
            let cipher = try Vault(rawKey: key)
            let journal = try EncryptedFileJournal(directory: store.directory.appendingPathComponent("Journal"),
                                                   cipher: cipher)
            legacy = try HistorySession(device: "test", journal: journal, cipher: cipher)
            let image = ClipContent(kind: .image, text: "Example", source: "Fixture", deviceName: "Mac",
                                    fingerprint: "fixture", representations: ["public.png": Data([1, 2, 3])])
            try legacy.change(.insert(image), clipID: favorite)
            try legacy.change(.favorite(true), clipID: favorite)
            try legacy.change(.collection("Sample"), clipID: favorite)
            try legacy.change(.insert(image), clipID: removed)
            try legacy.change(.delete, clipID: removed)
        }

        func files(in folder: URL) throws -> [String: Data] {
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: entries.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        }

        func reopen() throws -> HistoryKeys {
            try LocalSecretStore(directory: local).prepareJournal().open()
        }
    }

    private struct Interrupt: Error {}

    @MainActor func testInterruptedFirstLaunchWithLegacyKeyAndNoJournal() async throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        let store = try LocalSecretStore(directory: local)
        let old = try Vault.randomKey()
        try store.set(old, account: "vault-key")
        let abandoned = local.appendingPathComponent(".write-" + UUID().uuidString)
        try Data([0]).write(to: abandoned)

        let keys = try await store.prepareJournal().openAsync()
        XCTAssertTrue(keys.journalKey != old && keys.cloudSeed == old)
        let cipher = try Vault(rawKey: keys.journalKey)
        let journal = try EncryptedFileJournal(directory: local.appendingPathComponent(keys.journalName), cipher: cipher)
        let session = try HistorySession(device: "test", journal: journal, cipher: cipher)
        XCTAssertTrue(session.replica.operations.isEmpty)
        let id = UUID()
        try session.change(.insert(ClipContent(kind: .text, text: "First copy", source: "Fixture",
                                              deviceName: "Mac", fingerprint: "first")), clipID: id)
        let resumed = try LocalSecretStore(directory: local).prepareJournal().open()
        let live = try EncryptedFileJournal(directory: local.appendingPathComponent(resumed.journalName),
                                           cipher: Vault(rawKey: resumed.journalKey))
        XCTAssertEqual(try live.load().map(\.clipID), [id])
        XCTAssertEqual(try Data(contentsOf: abandoned), Data([0]))
    }

    @MainActor func testMissingOriginalWithHistoryMetadataNeverCreatesEmptyJournal() throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        let store = try LocalSecretStore(directory: local)
        let old = try Vault.randomKey()
        try store.set(old, account: "vault-key")
        try store.set(Data([1]), account: "history-order")
        XCTAssertThrowsError(try store.prepareJournal().open())
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("Journal").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("Journal-v3").path))
        XCTAssertTrue(try store.get("vault-key") == old)
        XCTAssertNil(try store.get("vault-key-migration"))
    }

    @MainActor func testEveryCommitBoundaryIsRetryableAndPreservesLegacyBytes() throws {
        for phase in [JournalMigration.Checkpoint.intent, .record, .verified, .committed] {
            let profile = try Profile()
            defer { try? FileManager.default.removeItem(at: profile.root) }
            let original = try profile.files(in: profile.original)
            let migration = try profile.store.prepareJournal()
            XCTAssertThrowsError(try migration.open { step in
                if phase == step { throw Interrupt() }
            }) { XCTAssertTrue($0 is Interrupt) }
            let attempted = try profile.store.historyKeys()
            XCTAssertEqual(attempted.generation, phase == .committed ? .migrated : .original)
            let intent = try XCTUnwrap(profile.store.get("vault-key-migration"))
            let next = try profile.reopen()
            XCTAssertEqual(next.generation, .migrated)
            XCTAssertTrue(try profile.store.get("vault-key") == Data(intent.suffix(97)))
            XCTAssertNil(try profile.store.get("vault-key-migration"))
            XCTAssertTrue(next.journalKey != profile.key && next.cloudSeed == profile.key)
            XCTAssertTrue(try profile.files(in: profile.original) == original)
            let encrypted = try profile.files(in: profile.active)
            XCTAssertEqual(Set(encrypted.keys), Set(original.keys))
            XCTAssertTrue(encrypted.allSatisfy { original[$0.key] != $0.value })
            let current = try EncryptedFileJournal(directory: profile.active, cipher: Vault(rawKey: next.journalKey))
            let restored = try HistorySession(device: "test", journal: current, cipher: Vault(rawKey: next.journalKey))
            XCTAssertEqual(restored.replica.operations, profile.legacy.replica.operations)
            XCTAssertTrue(restored.replica.clips[profile.favorite]?.isFavorite == true)
            XCTAssertTrue(restored.replica.clips[profile.removed]?.deleted == true)
            let wrong = try EncryptedFileJournal(directory: profile.active, cipher: Vault(rawKey: profile.key))
            XCTAssertThrowsError(try wrong.load())
            XCTAssertTrue(try profile.reopen().journalKey == next.journalKey)
            XCTAssertTrue(try profile.files(in: profile.active) == encrypted)
        }
    }

    @MainActor func testCorruptSourceOrIncompleteStagingCannotBePublished() throws {
        for stage in [false, true] {
            let profile = try Profile()
            defer { try? FileManager.default.removeItem(at: profile.root) }
            if stage {
                XCTAssertThrowsError(try profile.store.prepareJournal().open {
                    if $0 == .record { throw Interrupt() }
                })
            }
            let folder = stage ? profile.active : profile.original
            let name = try XCTUnwrap(profile.files(in: folder).keys.first)
            try Data([0]).write(to: folder.appendingPathComponent(name))
            let old = try profile.files(in: profile.original)
            XCTAssertThrowsError(try profile.reopen())
            XCTAssertTrue(try profile.store.get("vault-key") == profile.key)
            XCTAssertTrue(try profile.files(in: profile.original) == old)
        }
    }

    @MainActor func testStaleKeyOrLateLegacyWritesCannotReplaceNewRecords() throws {
        let profile = try Profile()
        defer { try? FileManager.default.removeItem(at: profile.root) }
        let keys = try profile.reopen()
        let committed = try XCTUnwrap(profile.store.get("vault-key"))
        XCTAssertThrowsError(try Vault(rawKey: committed), "A 0.5.46 client cannot open the migrated profile")
        let current = try EncryptedFileJournal(directory: profile.active, cipher: Vault(rawKey: keys.journalKey))
        let session = try HistorySession(device: "test", journal: current, cipher: Vault(rawKey: keys.journalKey))
        try session.change(.title("New title"), clipID: profile.favorite)
        let active = try profile.files(in: profile.active)
        try profile.store.set(profile.key, account: "vault-key")
        XCTAssertThrowsError(try profile.reopen())
        try profile.store.set(committed, account: "vault-key")
        try profile.legacy.change(.title("Old client"), clipID: profile.favorite)
        let original = try profile.files(in: profile.original)
        XCTAssertThrowsError(try profile.reopen())
        XCTAssertTrue(try profile.files(in: profile.active) == active)
        XCTAssertTrue(try profile.files(in: profile.original) == original)
    }

    @MainActor func testConcurrentInitializerAndWrongGenerationAreRejected() throws {
        let profile = try Profile()
        defer { try? FileManager.default.removeItem(at: profile.root) }
        let migration = try profile.store.prepareJournal()
        let keys = try migration.open { phase in
            if phase == .intent { XCTAssertThrowsError(try migration.open()) }
        }
        let before = try profile.files(in: profile.active)
        let saved = profile.local.appendingPathComponent("Detached")
        try FileManager.default.moveItem(at: profile.active, to: saved)
        XCTAssertThrowsError(try profile.reopen())
        try FileManager.default.createSymbolicLink(at: profile.active, withDestinationURL: saved)
        XCTAssertThrowsError(try profile.reopen())
        XCTAssertTrue(try profile.files(in: saved) == before)
        XCTAssertTrue(try profile.store.historyKeys().journalKey == keys.journalKey)
    }

    @MainActor func testMigrationOfEncryptedOperationsAndPurgeMarkers() async throws {
        let profile = try Profile()
        defer { try? FileManager.default.removeItem(at: profile.root) }
        try await profile.legacy.purgeAsync(profile.removed)
        let cardCount = ProcessInfo.processInfo.environment["LENTA_MEASURE_MIGRATION"] == "1" ? 1_000 : 10
        for index in 0..<cardCount {
            let item = ClipContent(kind: .text, text: "Sample", source: "Fixture", deviceName: "Mac",
                                   fingerprint: "fixture-\(index)")
            try profile.legacy.change(.insert(item), clipID: UUID())
        }
        let start = ProcessInfo.processInfo.systemUptime
        let keys = try await profile.store.prepareJournal().openAsync()
        let switched = ProcessInfo.processInfo.systemUptime
        _ = try await profile.store.prepareJournal().openAsync()
        let reopened = ProcessInfo.processInfo.systemUptime
        let cipher = try Vault(rawKey: keys.journalKey)
        let journal = try EncryptedFileJournal(directory: profile.active, cipher: cipher)
        let session = try HistorySession(device: "test", journal: journal, cipher: cipher)
        XCTAssertEqual(session.replica.operations, profile.legacy.replica.operations)
        XCTAssertEqual(session.replica.purgedOperationIDs, profile.legacy.replica.purgedOperationIDs)
        XCTAssertFalse(session.replica.purgedOperationIDs.isEmpty)
        print("LENTA_MIGRATION synthetic_cards=\(cardCount) switch_ms=\((switched-start)*1000) recheck_ms=\((reopened-switched)*1000)")
    }

    @MainActor func testDeferredMigrationAndPortableRestoreWriteOnlyToActiveJournal() async throws {
        let profile = try Profile()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: profile.root) }
        let original = try profile.files(in: profile.original)
        let model = AppModel(testDirectory: profile.root, pasteboard: board, deviceID: "test", deferHistory: true)
        await model.openInitialHistory()
        XCTAssertFalse(model.temporaryStorage)
        XCTAssertEqual(model.replica.operations, profile.legacy.replica.operations)
        let other = AppModel(testDirectory: profile.root.appendingPathComponent("Other"), pasteboard: board, deviceID: "other")
        let restored = UUID()
        XCTAssertTrue(other.change(.insert(ClipContent(kind: .text, text: "Portable", source: "Fixture",
                                                       deviceName: "Mac", fingerprint: "restore")), clip: restored))
        let url = profile.root.appendingPathComponent("test.lentabackup")
        let password = "Synthetic backup phrase"
        try await other.exportArchive(to: url, password: password)
        try await model.restoreArchive(from: url, password: password)
        XCTAssertTrue(model.change(.title("After restore"), clip: profile.favorite))
        let restarted = AppModel(testDirectory: profile.root, pasteboard: board, deviceID: "test")
        XCTAssertFalse(restarted.temporaryStorage)
        XCTAssertEqual(restarted.replica.operations, model.replica.operations)
        XCTAssertEqual(restarted.replica.clips[restored]?.content?.value.text, "Portable")
        XCTAssertTrue(try profile.files(in: profile.original) == original)
    }
}
