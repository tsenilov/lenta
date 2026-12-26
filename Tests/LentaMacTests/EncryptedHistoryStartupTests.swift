import AppKit
import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class EncryptedHistoryStartupTests: XCTestCase {
    @MainActor func testDeferredOpenSearchesStoredOCRAndRejectsStaleFingerprints() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let preference = "search.ocr.enabled"
        let previous = UserDefaults.standard.object(forKey: preference)
        defer {
            UserDefaults.standard.set(previous, forKey: preference)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        UserDefaults.standard.set(false, forKey: preference)
        let source = AppModel(testDirectory: root, pasteboard: board, deviceID: "test")
        let kept = UUID(), changed = UUID()
        for id in [kept, changed] {
            let image = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                    fingerprint: id.uuidString, representations: ["public.png": Data([1])])
            XCTAssertTrue(source.change(.insert(image), clip: id))
        }
        let store = try LocalSecretStore(directory: root.appendingPathComponent("Local"))
        let entry = LocalTextIndex.Entry(fingerprint: kept.uuidString, text: "needle", formatVersion: 2)
        try store.set(JSONEncoder().encode([kept: entry, changed: entry]), account: "ocr-index")

        UserDefaults.standard.set(true, forKey: preference)
        let index = LocalTextIndex(store: MemorySecretStore(), isLowPower: { true })
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "test", testTextIndex: index, deferHistory: true)
        defer { index.enabled = false; try? index.clear() }
        model.query = "needle"
        XCTAssertTrue(model.clips.isEmpty)
        await model.openInitialHistory()
        XCTAssertEqual(model.clips.map(\.id), [kept])
        XCTAssertNil(index.entries[changed])
        XCTAssertFalse(index.needsRetry)
        XCTAssertNil(try store.get("ocr-index"), "Remove the stale snapshot before the coalesced save")
    }

    @MainActor func testFirstOpenIgnoresUnrenamedJournalSibling() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: directory) }
        let vault = try Vault(rawKey: Vault.randomKey())
        let device = "startup-test"
        let committedID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000581"))
        // A single red pixel.
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
        do {
            let journal = try EncryptedFileJournal(directory: directory, cipher: vault)
            let session = try HistorySession(device: device, journal: journal, cipher: vault)
            let content = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                      copiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                      fingerprint: "red-pixel", representations: ["public.png": png])
            try session.change(.insert(content), clipID: committedID)
        }

        // Simulate an interrupted write before the next record was renamed into place.
        let temporary = directory.appendingPathComponent(".lenta-journal-00000000-0000-4000-8000-000000000582.tmp")
        let partial = Data([0xDE, 0xAD])
        try partial.write(to: temporary)

        let journal = try EncryptedFileJournal(directory: directory, cipher: vault)
        let session = try HistorySession(device: device, journal: journal, cipher: vault)
        let snapshot = LibrarySnapshot(replica: session.replica)
        XCTAssertEqual(snapshot.visible.map(\.id), [committedID])
        let content = try XCTUnwrap(snapshot.visible.first?.content?.value)
        XCTAssertEqual(content.kind, .image)
        XCTAssertEqual(content.representations["public.png"], png)
        XCTAssertEqual(try journal.load().count, 1)
        XCTAssertEqual(try Data(contentsOf: temporary), partial)
    }

    @MainActor func testWrongVaultKeyDoesNotModifyEncryptedHistory() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: directory) }

        let originalVault = try Vault(rawKey: Vault.randomKey())
        let otherVault = try Vault(rawKey: Vault.randomKey())
        let clipID = UUID()
        let device = "wrong-key-test"
        let content = ClipContent(kind: .text, text: "Preserve this clip", source: "Test", deviceName: "Mac",
                                  copiedAt: Date(timeIntervalSince1970: 1_700_000_000), fingerprint: "preserve-this-clip")
        do {
            let journal = try EncryptedFileJournal(directory: directory, cipher: originalVault)
            let session = try HistorySession(device: device, journal: journal, cipher: originalVault)
            try session.change(.insert(content), clipID: clipID)
        }

        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let record = try XCTUnwrap(files.first)
        let originalName = record.lastPathComponent
        let originalBytes = try Data(contentsOf: record)

        let wrongKeyError: HistoryError
        do {
            let journal = try EncryptedFileJournal(directory: directory, cipher: otherVault)
            _ = try HistorySession(device: device, journal: journal, cipher: otherVault)
            XCTFail("Opening history with a different Vault key should fail")
            return
        } catch let error as HistoryError {
            wrongKeyError = error
        }
        XCTAssertEqual(wrongKeyError, .corruptRecord)

        let filesAfterAttempt = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(filesAfterAttempt.map(\.lastPathComponent), [originalName])
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(filesAfterAttempt.first)), originalBytes)

        let originalJournal = try EncryptedFileJournal(directory: directory, cipher: originalVault)
        let reopenedSession = try HistorySession(device: device, journal: originalJournal, cipher: originalVault)
        let snapshot = LibrarySnapshot(replica: reopenedSession.replica)
        XCTAssertEqual(snapshot.visible.map(\.id), [clipID])
    }

    @MainActor func testTemporaryHistoryCannotOverwriteSavedOCRBeforeTheKeyIsRestored() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally(); try? manager.removeItem(at: root) }
        let preference = "search.ocr.enabled"
        let savedPreference = UserDefaults.standard.object(forKey: preference)
        defer { UserDefaults.standard.set(savedPreference, forKey: preference) }

        let local = root.appendingPathComponent("Local", isDirectory: true)
        let directory = local.appendingPathComponent("Journal", isDirectory: true)
        let store = try LocalSecretStore(directory: local)
        let correctKey = Data(repeating: 1, count: 32)
        let otherKey = Data(repeating: 2, count: 32)
        let vault = try Vault(rawKey: correctKey)
        let device = "storage-recovery-fixture"
        let savedID = UUID(), temporaryID = UUID()
        let savedContent = ClipContent(kind: .image, text: "Saved image", source: "Fixture", deviceName: "Mac",
                                       fingerprint: "saved-image", representations: ["public.png": Data([1])])
        let journal = try EncryptedFileJournal(directory: directory, cipher: vault)
        let originalOperation = try HistorySession(device: device, journal: journal, cipher: vault)
            .change(.insert(savedContent), clipID: savedID)
        let originalFile = directory.appendingPathComponent(OperationCodec.filename(originalOperation.id))
        let originalBytes = try Data(contentsOf: originalFile)
        let index = [savedID: LocalTextIndex.Entry(fingerprint: savedContent.fingerprint, text: "Saved OCR",
                                                   formatVersion: 2)]
        try store.set(JSONEncoder().encode(index), account: "ocr-index")
        let indexFile = local.appendingPathComponent("ocr-index.secret")
        let originalIndexBytes = try Data(contentsOf: indexFile)
        try store.set(otherKey, account: "vault-key")

        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: device)
        defer { model.textIndex.enabled = false }
        XCTAssertTrue(model.temporaryStorage)
        let temporaryContent = ClipContent(kind: .text, text: "Temporary clip", source: "Fixture", deviceName: "Mac",
                                           fingerprint: "temporary-clip")
        XCTAssertTrue(model.change(.insert(temporaryContent), clip: temporaryID))
        model.textIndex.enabled = true
        model.textIndex.schedule(model.library.visible)
        // Force the same snapshot write that the normal debounced save would perform.
        try model.textIndex.flush()
        XCTAssertEqual(try Data(contentsOf: originalFile), originalBytes)
        XCTAssertEqual(try Data(contentsOf: indexFile), originalIndexBytes)

        try store.set(correctKey, account: "vault-key")
        XCTAssertTrue(model.loadStorage(interactive: false))
        XCTAssertFalse(model.temporaryStorage)
        XCTAssertEqual(model.replica.clips[savedID]?.content?.value, savedContent)
        XCTAssertEqual(model.replica.clips[temporaryID]?.content?.value, temporaryContent)
        XCTAssertEqual(model.textIndex.entries[savedID]?.text, "Saved OCR")
        XCTAssertEqual(try Data(contentsOf: originalFile), originalBytes)
        XCTAssertEqual(try journal.load().count, 1, "The original journal stays intact for recovery")
        let keys = try store.historyKeys()
        let active = try EncryptedFileJournal(directory: local.appendingPathComponent(keys.journalName),
                                              cipher: Vault(rawKey: keys.journalKey))
        XCTAssertEqual(try active.load().count, 2)
    }

    @MainActor func testOpenEncryptedHistoryAndBuildFirstSnapshot() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: directory) }
        let vault = try Vault(rawKey: Vault.randomKey())
        let device = "startup-test"
        let cardCount = 256
        let ids = try (0..<cardCount).map { index in
            try XCTUnwrap(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)))
        }
        let favoriteID = ids[0]
        do {
            let journal = try EncryptedFileJournal(directory: directory, cipher: vault)
            let session = try HistorySession(device: device, journal: journal, cipher: vault)
            for (index, id) in ids.enumerated() {
                let content = ClipContent(kind: .text, text: "Card \(index)", source: "Test", deviceName: "Mac",
                                          copiedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                                          fingerprint: "card-\(index)")
                try session.change(.insert(content), clipID: id)
            }
            try session.change(.favorite(true), clipID: favoriteID)
        }

        let expectedIDs = Set(ids)
        func measureRead() throws -> (openMS: Double, snapshotMS: Double) {
            let start = ProcessInfo.processInfo.systemUptime
            let journal = try EncryptedFileJournal(directory: directory, cipher: vault)
            let session = try HistorySession(device: device, journal: journal, cipher: vault)
            let opened = ProcessInfo.processInfo.systemUptime
            let snapshot = LibrarySnapshot(replica: session.replica)
            let built = ProcessInfo.processInfo.systemUptime

            XCTAssertEqual(snapshot.visible.count, cardCount)
            XCTAssertEqual(Set(snapshot.visible.map(\.id)), expectedIDs)
            XCTAssertEqual(snapshot.favorites.map(\.id), [favoriteID])
            return ((opened - start) * 1000, (built - opened) * 1000)
        }

        // The first reopen follows fixture writes. Both reads leave the OS cache intact.
        let first = try measureRead()
        let repeated = try measureRead()
        print("LENTA_ENCRYPTED_HISTORY_STARTUP cards=\(cardCount) first_open_ms=\(first.openMS) first_snapshot_ms=\(first.snapshotMS) repeat_open_ms=\(repeated.openMS) repeat_snapshot_ms=\(repeated.snapshotMS)")
    }
}

extension EncryptedHistoryStartupTests {
    @MainActor func testHistoryKeyCreationIsOneAtomicRecordAndCanResumeBeforeFirstJournal() throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        let store = try LocalSecretStore(directory: local)
        // Simulate interruption after staging but before publishing a secret.
        let staged = local.appendingPathComponent(".write-" + UUID().uuidString)
        try Data([0]).write(to: staged)
        let first = try store.historyKeys()
        XCTAssertNotEqual(first.journalKey, first.cloudSeed)
        let saved = try Data(contentsOf: local.appendingPathComponent("vault-key.secret"))
        // Simulate interruption after publication but before Journal exists.
        let resumed = try LocalSecretStore(directory: local).historyKeys()
        XCTAssertEqual(first.journalKey, resumed.journalKey)
        XCTAssertEqual(first.cloudSeed, resumed.cloudSeed)
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("vault-key.secret")), saved)
    }

    @MainActor func testMissingOrInvalidHistoryKeysNeverReplaceAnOccupiedProfile() throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        let store = try LocalSecretStore(directory: local)
        let original = try store.historyKeys()
        let record = try XCTUnwrap(store.get("vault-key"))
        try FileManager.default.createDirectory(at: local.appendingPathComponent("Journal"), withIntermediateDirectories: false)
        try store.remove("vault-key")
        XCTAssertThrowsError(try store.historyKeys())
        XCTAssertNil(try store.get("vault-key"))
        for bad in [Data(record.dropLast()), Data([3]) + record.dropFirst(), Data([2]) + original.journalKey + original.journalKey] {
            try store.set(bad, account: "vault-key")
            XCTAssertThrowsError(try store.historyKeys())
            XCTAssertEqual(try store.get("vault-key"), bad)
        }
        try store.set(record, account: "vault-key")
        let recovered = try store.historyKeys()
        XCTAssertEqual(recovered.journalKey, original.journalKey)
        XCTAssertEqual(recovered.cloudSeed, original.cloudSeed)
    }

    @MainActor func testLegacyKeyInspectionAloneDoesNotCommitMigration() throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        let store = try LocalSecretStore(directory: local)
        let old = try Vault.randomKey()
        try store.set(old, account: "vault-key")
        let url = local.appendingPathComponent("vault-key.secret")
        let saved = try Data(contentsOf: url)
        let keys = try store.historyKeys()
        XCTAssertEqual(keys.journalKey, old)
        XCTAssertEqual(keys.cloudSeed, old)
        XCTAssertEqual(try Data(contentsOf: url), saved)
    }

    @MainActor func testTwoNewProfilesExchangeOnlyCloudSeedsAndKeepSeparateJournals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let cloud = AccountCloud()
        let models = ["left", "right"].map { id in
            AppModel(testDirectory: root.appendingPathComponent(id), pasteboard: board, deviceID: id)
        }
        for model in models {
            model.provider = cloud
            model.auth.connected = true
        }
        let id = UUID()
        let content = ClipContent(kind: .text, text: "Synthetic", source: "Fixture", deviceName: "left", fingerprint: "fixture")
        XCTAssertTrue(models[0].change(.insert(content), clip: id))
        for _ in 0..<3 {
            for model in models { await model.synchronize() }
        }
        XCTAssertEqual(models[1].replica.clips[id]?.content?.value.text, content.text)
        var seeds = Set<String>()
        for model in models {
            XCTAssertFalse(model.syncFailed)
            let local = root.appendingPathComponent(model.deviceID).appendingPathComponent("Local")
            let keys = try LocalSecretStore(directory: local).historyKeys()
            seeds.insert(CloudVault.identity(keys.cloudSeed))
            let directory = local.appendingPathComponent("Journal")
            let journal = try EncryptedFileJournal(directory: directory, cipher: Vault(rawKey: keys.journalKey))
            XCTAssertFalse(try journal.load().isEmpty)
            let wrong = try EncryptedFileJournal(directory: directory, cipher: Vault(rawKey: keys.cloudSeed))
            XCTAssertThrowsError(try wrong.load())
            model.auth.connected = false
            await model.prepareForTermination()
        }
        XCTAssertEqual(seeds.count, 2)
        XCTAssertEqual(cloud.keys.count, 2)
        for bytes in cloud.keys.values {
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(try XCTUnwrap(record["keyIDs"] as? [String])), seeds)
        }
    }
}

@MainActor private final class HistoryBackupCloud: AutomaticSyncProvider, SettingsBackupTransport {
    let displayName = "History backup fixture"
    let cloud = AccountCloud()
    var bytes = Data()
    func listKeys() async throws -> [RemoteObject] { try await cloud.listKeys() }
    func downloadKey(_ object: RemoteObject) async throws -> Data { try await cloud.downloadKey(object) }
    func uploadKey(name: String, bytes: Data) async throws { try await cloud.uploadKey(name: name, bytes: bytes) }
    func downloadSettingsBackup(_ record: SettingsBackupRecord) async throws -> Data { bytes }
    func settingsBackups() async throws -> [SettingsBackupRecord] { throw HistoryError.invalidOperation }
    func saveSettingsBackup(name: String, bytes: Data, devicePrefix: String, deviceName: String) async throws -> SettingsBackupOutcome {
        throw HistoryError.invalidOperation
    }
    func synchronizeCollections(_ local: CollectionCatalog, device: String, cipher: any EnvelopeCipher) async throws -> CollectionCatalog {
        throw HistoryError.invalidOperation
    }
    func synchronizeDevices(_ current: SyncDevice) async throws -> [SyncDevice] { throw HistoryError.invalidOperation }
    func list() async throws -> [RemoteObject] { throw HistoryError.invalidOperation }
    func download(_ object: RemoteObject) async throws -> Data { throw HistoryError.invalidOperation }
    func upload(name: String, ciphertext: Data) async throws { throw HistoryError.invalidOperation }
}

extension EncryptedHistoryStartupTests {
    @MainActor func testBackupReadBeforeFirstSyncUsesOnlyCloudSeedWithoutPublishing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "settings")
        let keys = try LocalSecretStore(directory: root.appendingPathComponent("Local")).historyKeys()
        let seedID = CloudVault.identity(keys.cloudSeed)
        let provider = HistoryBackupCloud()
        let record = SettingsBackupRecord(id: "fixture", name: "lenta-settings-v2-fixture.json", date: Date(), device: "settings")
        let snapshot = SettingsSnapshot(model: model)
        provider.bytes = try CloudSettingsBackup.seal(snapshot, name: record.name, cipher: CloudVault(raw: [seedID: keys.cloudSeed]))
        model.provider = provider
        model.auth.connected = true
        let restored = try await model.downloadCloudSettingsBackup(record)
        XCTAssertEqual(try SettingsSnapshot.decode(restored).deviceName, snapshot.deviceName)
        XCTAssertTrue(provider.cloud.keys.isEmpty, "A backup read must never publish a key envelope.")
        let journalCipher = try Vault(rawKey: keys.journalKey)
        XCTAssertThrowsError(try CloudSettingsBackup.open(provider.bytes, name: record.name, cipher: journalCipher))
        model.auth.connected = false
        await model.prepareForTermination()
    }
}
