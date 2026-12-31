import XCTest
import LentaCore
@testable import Lenta

final class PortableBackupTests: XCTestCase {
    func testOnlyCurrentArchiveConfirmationCanBeConsumedOnce() throws {
        var choice = ArchiveRestoreChoice()
        let first = URL(fileURLWithPath: "/sample/first"), last = URL(fileURLWithPath: "/sample/last")
        choice.select(.local(first))
        let stale = try XCTUnwrap(choice.pending?.id)
        choice.select(.local(last))
        let current = try XCTUnwrap(choice.pending?.id)
        XCTAssertNil(choice.take(stale))
        guard case .local(let url)? = choice.take(current) else { return XCTFail("Missing latest file") }
        XCTAssertEqual(url, last)
        XCTAssertNil(choice.take(current))

        choice.select(.local(last))
        let reselected = try XCTUnwrap(choice.pending?.id)
        XCTAssertNil(choice.take(current))
        let cloud = CloudArchiveCopy(object: .init(id: "copy", name: "fixture"),
                                     index: .init(device: "test", createdAt: Date(), parts: []))
        choice.select(.cloud(cloud))
        let remote = try XCTUnwrap(choice.pending?.id)
        XCTAssertNil(choice.take(reselected))
        choice.select(.local(first))
        XCTAssertNil(choice.take(remote))
        XCTAssertNotNil(choice.pending)
    }

    @MainActor func testExportImmediatelyAfterQueuedEditIncludesAcceptedCard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = AppModel(testDirectory: root.appendingPathComponent("source"), pasteboard: isolatedPasteboard())
        let archive = root.appendingPathComponent("queued.lentabackup")
        let password = "Synthetic recovery password"
        let id = UUID()
        let done = expectation(description: "Export must not wait on its own archive lock")
        let export = Task { @MainActor in
            defer { done.fulfill() }
            source.requestChange(.insert(CardText.content("Queued before export", device: "Test")), clip: id)
            XCTAssertTrue(source.hasPendingWrites)
            try await source.exportArchive(to: archive, password: password)
        }
        await fulfillment(of: [done], timeout: 10)
        guard !source.archiveBusy else { return }
        try await export.value
        let restored = AppModel(testDirectory: root.appendingPathComponent("restored"), pasteboard: isolatedPasteboard())
        try await restored.restoreArchive(from: archive, password: password)
        XCTAssertEqual(restored.replica.clips[id]?.content?.value.text, "Queued before export")
    }

    @MainActor func testStagingOmitsPurgedOperationWhilePreservingOtherBytesForTheSameClip() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let live = root.appendingPathComponent("Journal")
        try manager.createDirectory(at: live, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }

        let key = try Vault.randomKey(), cipher = try Vault(rawKey: key)
        var replica = Replica(device: "old-mac")
        let clip = UUID()
        let removed = replica.make(.title("Purged title"), clipID: clip)
        let retained = replica.make(.favorite(true), clipID: clip)
        let removedName = OperationCodec.filename(removed.id), retainedName = OperationCodec.filename(retained.id)
        let removedBytes = try OperationCodec.encode(removed, cipher: cipher)
        let retainedBytes = try OperationCodec.encode(retained, cipher: cipher)
        try removedBytes.write(to: live.appendingPathComponent(removedName))
        try retainedBytes.write(to: live.appendingPathComponent(retainedName))

        let archive = root.appendingPathComponent("old.lentabackup"), password = "Long recovery passphrase"
        let manifest = ArchiveManifest(operationCount: 2, catalog: Data(), settings: Data(), devices: Data())
        try await PortableBackupFile.export(to: archive, password: password, manifest: manifest, operations: [removed, retained])
        let staged = try await PortableBackupFile.stage(from: archive, password: password, existingDirectory: live,
                                                        localKey: key, purgedIDs: [removed.id])
        XCTAssertFalse(manager.fileExists(atPath: staged.directory.appendingPathComponent(removedName).path))
        XCTAssertEqual(try Data(contentsOf: staged.directory.appendingPathComponent(retainedName)), retainedBytes)
        XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(removedName)), removedBytes)
        XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(retainedName)), retainedBytes)
    }

    @MainActor func testPasswordArchiveStagesIndependentlyAndBadPasswordKeepsActiveJournal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let key = try Vault.randomKey(), cipher = try Vault(rawKey:key), live = root.appendingPathComponent("Journal")
        let session = try HistorySession(device:"current",journal:EncryptedFileJournal(directory:live,cipher:cipher),cipher:cipher)
        let keep = UUID(); try session.change(.insert(ClipContent(kind:.text,text:"Keep current",source:"Test",deviceName:"Mac",fingerprint:"keep")),clipID:keep)
        var incoming = Replica(device:"old-mac"); let restored = UUID()
        incoming.make(.insert(ClipContent(kind:.text,text:"Restored text",source:"Test",deviceName:"Old",fingerprint:"restored")),clipID:restored)
        incoming.make(.favorite(true),clipID:restored)
        let archive = root.appendingPathComponent("portable.lentabackup"), password = "A long recovery passphrase"
        let operations = Array(incoming.operations.values), manifest = ArchiveManifest(operationCount:operations.count,catalog:Data(),settings:Data(),devices:Data())
        try await PortableBackupFile.export(to:archive,password:password,manifest:manifest,operations:operations)
        XCTAssertFalse(try Data(contentsOf:archive).contains(Data("Restored text".utf8)))
        do { _ = try await PortableBackupFile.stage(from:archive,password:"Wrong recovery passphrase",existingDirectory:live,localKey:key,purgedIDs:[]); XCTFail("Wrong password must fail") } catch {}
        XCTAssertEqual(session.replica.visible.map(\.id),[keep])
        let staged = try await PortableBackupFile.stage(from:archive,password:password,existingDirectory:live,localKey:key,purgedIDs:[])
        let candidate = try HistorySession(device:"current",journal:EncryptedFileJournal(directory:staged.directory,cipher:cipher),cipher:cipher)
        XCTAssertEqual(Set(candidate.replica.visible.map(\.id)),Set([keep,restored]))
        XCTAssertEqual(candidate.replica.clips[restored]?.isFavorite,true)
        XCTAssertEqual(candidate.replica.clips[restored]?.content?.stamp.device,"old-mac")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:live.path).count,1,"Staging must not change active storage")
    }
}

extension PortableBackupTests {
    @MainActor func testModelRestoreKeepsNewWritesInLiveJournalAndRejectsCorruption() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = AppModel(testDirectory:root.appendingPathComponent("source"), pasteboard: isolatedPasteboard(),deviceID:"source"), targetDirectory = root.appendingPathComponent("target")
        let target = AppModel(testDirectory:targetDirectory, pasteboard: isolatedPasteboard(),deviceID:"target"), restored = UUID(), existing = UUID(), after = UUID()
        try source.createCollection("Проект")
        source.change(.insert(ClipContent(kind:.text,text:"Recovered",source:"Test",deviceName:"Old",fingerprint:"recover")),clip:restored)
        source.change(.favorite(true),clip:restored); source.change(.collection("Проект"),clip:restored)
        source.theme = .eleven
        XCTAssertEqual(source.theme, .eleven)
        target.change(.insert(ClipContent(kind:.text,text:"Existing",source:"Test",deviceName:"New",fingerprint:"existing")),clip:existing)
        let url = root.appendingPathComponent("full.lentabackup"), password = "Long archive recovery phrase"
        try await source.exportArchive(to:url,password:password)
        let original = try Data(contentsOf:url)
        try original.dropLast(5).write(to:url)
        do { try await target.restoreArchive(from:url,password:password); XCTFail("Truncated input must fail") } catch {}
        XCTAssertEqual(target.replica.visible.map(\.id),[existing]); XCTAssertFalse(target.collections.contains("Проект"))
        try original.write(to:url); try await target.restoreArchive(from:url,password:password)
        XCTAssertEqual(Set(target.replica.visible.map(\.id)),Set([existing,restored])); XCTAssertTrue(target.collections.contains("Проект"))
        XCTAssertTrue(target.replica.clips[restored]?.isFavorite == true)
        XCTAssertEqual(target.theme, .system)
        XCTAssertNil(target.collectionCatalog.appearance)
        target.change(.insert(ClipContent(kind:.text,text:"After restore",source:"Test",deviceName:"New",fingerprint:"after")),clip:after)
        let restarted = AppModel(testDirectory:targetDirectory, pasteboard: isolatedPasteboard(),deviceID:"target")
        XCTAssertEqual(Set(restarted.replica.visible.map(\.id)),Set([existing,restored,after]),"New writes must land in Journal, never the moved staging URL")
        XCTAssertNil(restarted.fatalError)
    }
    @MainActor func testMetadataFailureRollsDirectoryBackWithoutLosingOriginal() throws {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), live = local.appendingPathComponent("Journal"), staged = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:local) }
        try FileManager.default.createDirectory(at:live,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:staged,withIntermediateDirectories:true)
        try Data("old".utf8).write(to:live.appendingPathComponent("fixture")); try Data("new".utf8).write(to:staged.appendingPathComponent("fixture"))
        let store = ArchiveFailOnceStore(); try store.set(Data("old catalog".utf8),account:"collections")
        store.failNextCatalog = true
        XCTAssertThrowsError(try ArchiveRestoreTransaction.commit(staged:staged,local:local,catalog:Data("new catalog".utf8),devices:Data("[]".utf8),store:store))
        XCTAssertEqual(try Data(contentsOf:live.appendingPathComponent("fixture")),Data("old".utf8))
        XCTAssertEqual(try store.get("collections"),Data("old catalog".utf8)); XCTAssertNil(try store.get("restore-pending"))
    }

    @MainActor func testNextRestoreAfterCompletedIntentLeavesItsLiveMarker() throws {
        let files = FileManager.default
        let local = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: local) }
        let live = local.appendingPathComponent("Journal")
        let staged = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        let marker = live.appendingPathComponent(".lenta-restore-id")
        try files.createDirectory(at: live, withIntermediateDirectories: true)
        try files.createDirectory(at: staged, withIntermediateDirectories: false)
        try Data(UUID().uuidString.utf8).write(to: marker)
        try Data("replacement".utf8).write(to: staged.appendingPathComponent("fixture"))
        let store = MemorySecretStore()
        let catalog = Data("next catalog".utf8), devices = Data("next devices".utf8)

        try ArchiveRestoreTransaction.commit(staged: staged, local: local, catalog: catalog, devices: devices, store: store)
        XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent("fixture")), Data("replacement".utf8))
        XCTAssertEqual(try store.get("collections"), catalog)
        XCTAssertEqual(try store.get("devices"), devices)
        XCTAssertNil(try store.get("restore-pending"))
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertFalse(files.fileExists(atPath: staged.path))
    }

    @MainActor func testCompletedRestorePreservesEncryptedRollbackWhenDirectoryCleanupFails() throws {
        let files = FileManager.default
        let local = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let live = local.appendingPathComponent("Journal")
        let first = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        let second = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        defer {
            // The unavailable directory can be either side if the exchange fails.
            for directory in [live, first] {
                try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            try? files.removeItem(at: local)
        }

        let cipher = try Vault(rawKey: Vault.randomKey())
        func open(_ directory: URL) throws -> HistorySession {
            try HistorySession(device: "cleanup-test", journal: EncryptedFileJournal(directory: directory, cipher: cipher), cipher: cipher)
        }
        func insert(_ text: String, into directory: URL) throws -> UUID {
            let id = UUID(), session = try open(directory)
            try session.change(.insert(ClipContent(kind: .text, text: text, source: "Fixture",
                deviceName: "Test Mac", fingerprint: id.uuidString)), clipID: id)
            try session.change(.favorite(true), clipID: id)
            return id
        }
        func entries(in directory: URL) throws -> [String: Data] {
            let records = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: records.map {
                ($0.lastPathComponent, try Data(contentsOf: $0))
            })
        }

        let initialStore = try LocalSecretStore(directory: local)
        let original = try insert("Original", into: live)
        let originalBytes = try entries(in: live)
        try files.copyItem(at: live, to: first)
        let restored = try insert("Restored", into: first)
        // After the swap, the old journal can be read but its entries cannot be removed.
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: live.path)
        let firstCatalog = Data("first collections".utf8), firstDevices = Data("first devices".utf8)
        try ArchiveRestoreTransaction.commit(staged: first, local: local, catalog: firstCatalog, devices: firstDevices,
                                             store: initialStore)
        XCTAssertEqual(try entries(in: first), originalBytes)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: first.path)

        let reopenedStore = try LocalSecretStore(directory: local)
        XCTAssertNil(try reopenedStore.get("restore-pending"))
        try ArchiveRestoreTransaction.recover(local: local, store: reopenedStore)
        XCTAssertEqual(try reopenedStore.get("collections"), firstCatalog)
        XCTAssertEqual(try reopenedStore.get("devices"), firstDevices)
        XCTAssertEqual(try entries(in: first), originalBytes)
        XCTAssertEqual(Set(try open(live).replica.visible.map(\.id)), [original, restored])

        try files.copyItem(at: live, to: second)
        let later = try insert("Later restore", into: second)
        let secondCatalog = Data("second collections".utf8), secondDevices = Data("second devices".utf8)
        try ArchiveRestoreTransaction.commit(staged: second, local: local, catalog: secondCatalog, devices: secondDevices,
                                             store: reopenedStore)
        try ArchiveRestoreTransaction.recover(local: local, store: reopenedStore)
        XCTAssertEqual(try reopenedStore.get("collections"), secondCatalog)
        XCTAssertEqual(try reopenedStore.get("devices"), secondDevices)
        XCTAssertFalse(files.fileExists(atPath: second.path))
        XCTAssertEqual(try entries(in: first), originalBytes)
        let kept = try open(first).replica.clips[original]
        XCTAssertEqual(kept?.content?.value.text, "Original")
        XCTAssertEqual(kept?.isFavorite, true)
        XCTAssertEqual(Set(try open(live).replica.visible.map(\.id)), [original, restored, later])
    }

    @MainActor func testNewRestorePreservesPendingIntentAndUnrecognizedLiveMarker() throws {
        let files = FileManager.default
        let local = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: local) }
        let live = local.appendingPathComponent("Journal")
        let staged = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        try files.createDirectory(at: live, withIntermediateDirectories: true)
        try files.createDirectory(at: staged, withIntermediateDirectories: false)
        let marker = live.appendingPathComponent(".lenta-restore-id")
        let previous = Data(UUID().uuidString.utf8)
        try previous.write(to: marker)
        let store = ArchiveFailOnceStore()
        func commit() throws {
            try ArchiveRestoreTransaction.commit(staged: staged, local: local, catalog: Data(), devices: Data(), store: store)
        }
        let original = Data("pending restore".utf8)
        try store.set(original, account: "restore-pending")
        XCTAssertThrowsError(try commit())
        XCTAssertEqual(try store.get("restore-pending"), original)
        XCTAssertEqual(try Data(contentsOf: marker), previous)

        try store.remove("restore-pending")
        store.failIntentRead = true
        XCTAssertThrowsError(try commit())
        XCTAssertEqual(try Data(contentsOf: marker), previous)
        store.failIntentRead = false
        let unexpected = Data("incomplete marker".utf8)
        try unexpected.write(to: marker)
        XCTAssertThrowsError(try commit())
        XCTAssertEqual(try Data(contentsOf: marker), unexpected)
        XCTAssertNil(try store.get("restore-pending"))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: staged.path), [])
    }
}
@MainActor private final class ArchiveFailOnceStore: SecretStore {
    var failNextCatalog = false
    var failIntentRead = false
    var intentRemovalFailures = 0
    var removeBeforeFailure = false
    var unreadableAfterFailure = false
    private var values: [String:Data] = [:]
    func get(_ account: String) throws -> Data? {
        if account == "restore-pending" && failIntentRead { throw LentaError.message("Injected intent read failure") }; return values[account]
    }
    func set(_ data: Data, account: String) throws {
        if account == "collections" && failNextCatalog { failNextCatalog = false; throw LentaError.message("Injected metadata write failure") }
        values[account] = data
    }
    func remove(_ account: String) throws {
        if account == "restore-pending", intentRemovalFailures > 0 {
            intentRemovalFailures -= 1
            if unreadableAfterFailure { failIntentRead = true }
            if removeBeforeFailure { values.removeValue(forKey: account) }
            throw LentaError.message("Injected intent removal failure")
        }
        values.removeValue(forKey:account)
    }
}


extension PortableBackupTests {
    @MainActor func testIntentRemovalFailureKeepsJournalAndMetadataTogetherAfterRecovery() throws {
        let files = FileManager.default
        for (removeFirst, failures, unreadable) in [(false, 1, false), (false, 2, false), (true, 1, false), (false, 1, true), (true, 1, true)] {
            let local = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? files.removeItem(at: local) }
            let live = local.appendingPathComponent("Journal")
            let staged = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
            let old = Data("old".utf8), incoming = Data("new".utf8)
            for (folder, bytes) in [(live, old), (staged, incoming)] {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try bytes.write(to: folder.appendingPathComponent("fixture"))
            }
            let store = ArchiveFailOnceStore()
            try store.set(old, account: "collections")
            try store.set(old, account: "devices")
            store.intentRemovalFailures = failures
            store.removeBeforeFailure = removeFirst
            store.unreadableAfterFailure = unreadable
            do {
                try ArchiveRestoreTransaction.commit(staged: staged, local: local, catalog: incoming, devices: incoming, store: store)
                XCTAssertTrue(removeFirst && !unreadable)
            } catch {
                XCTAssertTrue(!removeFirst || unreadable)
                XCTAssertEqual(error is ArchiveRestoreTransaction.UnconfirmedSwap, unreadable)
            }
            XCTAssertEqual(ArchiveRestoreTransaction.recoveryRequired(store: store), failures == 2 || unreadable)
            if unreadable {
                // Losing the readback must preserve both directories in their current positions.
                XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("fixture")), old)
                XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent("fixture")), incoming)
                store.failIntentRead = false
                if removeFirst {
                    // A later read now reports no intent. The caller must still
                    // suspend the old session and retain the rollback directory.
                    XCTAssertFalse(ArchiveRestoreTransaction.recoveryRequired(store: store))
                    XCTAssertEqual(try store.get("collections"), incoming)
                    XCTAssertEqual(try store.get("devices"), incoming)
                    // A restart without its authenticated intent cannot claim the old directory.
                    try ArchiveRestoreTransaction.recover(local: local, store: store)
                    XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("fixture")), old)
                    XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent("fixture")), incoming)
                    continue
                }
            }
            if failures == 2 {
                XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("fixture")), incoming)
            }
            try ArchiveRestoreTransaction.recover(local: local, store: store)
            let expected = removeFirst || unreadable ? incoming : old
            XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent("fixture")), expected)
            XCTAssertEqual(try store.get("collections"), expected)
            XCTAssertEqual(try store.get("devices"), expected)
            XCTAssertNil(try store.get("restore-pending"))
            XCTAssertFalse(files.fileExists(atPath: staged.path))
            XCTAssertFalse(files.fileExists(atPath: live.appendingPathComponent(".lenta-restore-id").path))
            // A later directory with the same name is no longer owned by the completed intent.
            try files.createDirectory(at: staged, withIntermediateDirectories: false)
            try old.write(to: staged.appendingPathComponent("unrelated"))
            try ArchiveRestoreTransaction.recover(local: local, store: store)
            XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("unrelated")), old)
        }
    }

    @MainActor func testUnreadableRecoveryIntentNeverAuthorizesStagingCleanup() throws {
        let store = ArchiveFailOnceStore()
        XCTAssertFalse(ArchiveRestoreTransaction.recoveryRequired(store:store))
        try store.set(Data([1]),account:"restore-pending")
        XCTAssertTrue(ArchiveRestoreTransaction.recoveryRequired(store:store))
        try store.remove("restore-pending"); store.failIntentRead = true
        XCTAssertTrue(ArchiveRestoreTransaction.recoveryRequired(store:store),"A read error is not absence: preserve rollback files and stop the old session")
    }
}


extension PortableBackupTests {
    @MainActor func testRecoveryCommitsMetadataWhenMarkerIsInLiveJournal() throws {
        struct FixtureIntent: Codable {
            let id: UUID; let stagingName: String
            let oldCatalog: Data?; let oldDevices: Data?
            let catalog: Data; let devices: Data
        }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:local) }
        let live = local.appendingPathComponent("Journal")
        let staged = local.appendingPathComponent("Journal-restore-" + UUID().uuidString)
        let marker = ".lenta-restore-id"
        let id = UUID()
        try FileManager.default.createDirectory(at:live,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:staged,withIntermediateDirectories:true)
        try Data("new file".utf8).write(to:live.appendingPathComponent("fixture"))
        try Data("old file".utf8).write(to:staged.appendingPathComponent("fixture"))
        try Data(id.uuidString.utf8).write(to:live.appendingPathComponent(marker))

        let oldCatalog = Data("old collections".utf8), oldDevices = Data("old devices".utf8)
        let newCatalog = Data("new collections".utf8), newDevices = Data("new devices".utf8)
        let store = MemorySecretStore()
        try store.set(oldCatalog,account:"collections")
        try store.set(oldDevices,account:"devices")
        let intent = FixtureIntent(id:id,stagingName:staged.lastPathComponent,oldCatalog:oldCatalog,oldDevices:oldDevices,catalog:newCatalog,devices:newDevices)
        try store.set(JSONEncoder().encode(intent),account:"restore-pending")

        try ArchiveRestoreTransaction.recover(local:local,store:store)
        XCTAssertEqual(try store.get("collections"),newCatalog)
        XCTAssertEqual(try store.get("devices"),newDevices)
        try ArchiveRestoreTransaction.recover(local:local,store:store)

        XCTAssertEqual(try Data(contentsOf:live.appendingPathComponent("fixture")),Data("new file".utf8))
        XCTAssertEqual(try store.get("collections"),newCatalog)
        XCTAssertEqual(try store.get("devices"),newDevices)
        XCTAssertNil(try store.get("restore-pending"))
        XCTAssertFalse(FileManager.default.fileExists(atPath:staged.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:live.appendingPathComponent(marker).path))
    }

    @MainActor func testUnreadableLiveMarkerPreservesIntentAndRollbackDirectory() throws {
        struct FixtureIntent: Codable {
            let id: UUID; let stagingName: String
            let oldCatalog: Data?; let oldDevices: Data?
            let catalog: Data; let devices: Data
        }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:local) }
        let live = local.appendingPathComponent("Journal"), staged = local.appendingPathComponent("Journal-restore-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:live.appendingPathComponent(".lenta-restore-id"),withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:staged,withIntermediateDirectories:true)
        try Data("rollback".utf8).write(to:staged.appendingPathComponent("fixture"))
        let store = MemorySecretStore(), intent = FixtureIntent(id:UUID(),stagingName:staged.lastPathComponent,oldCatalog:nil,oldDevices:nil,catalog:Data("new".utf8),devices:Data("[]".utf8))
        try store.set(JSONEncoder().encode(intent),account:"restore-pending")
        XCTAssertThrowsError(try ArchiveRestoreTransaction.recover(local:local,store:store))
        XCTAssertNotNil(try store.get("restore-pending")); XCTAssertNil(try store.get("collections"))
        XCTAssertEqual(try Data(contentsOf:staged.appendingPathComponent("fixture")),Data("rollback".utf8))
        let marker = live.appendingPathComponent(".lenta-restore-id")
        try FileManager.default.removeItem(at: marker)
        for badMarker in [Data(), Data(UUID().uuidString.utf8), Data(repeating: 65, count: 2048)] {
            try badMarker.write(to: marker)
            XCTAssertThrowsError(try ArchiveRestoreTransaction.recover(local: local, store: store))
            XCTAssertNotNil(try store.get("restore-pending"))
            XCTAssertNil(try store.get("collections"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: staged.appendingPathComponent("fixture").path))
        }
        try FileManager.default.removeItem(at: marker)
        XCTAssertThrowsError(try ArchiveRestoreTransaction.recover(local: local, store: store))
        XCTAssertNotNil(try store.get("restore-pending"), "A missing marker on both sides is ambiguous")
        try Data(intent.id.uuidString.utf8).write(to: staged.appendingPathComponent(".lenta-restore-id"))
        try ArchiveRestoreTransaction.recover(local: local, store: store)
        XCTAssertNil(try store.get("restore-pending"))
        XCTAssertNil(try store.get("collections"), "The identified pre-swap journal keeps the old metadata")
    }
}

extension PortableBackupTests {
    @MainActor func testFavoriteFixtureSurvivesRestart() throws {
        let env = ProcessInfo.processInfo.environment
        let output: URL
        let exported: Bool
        if let raw = env["LENTA_EXPORT_SYNTHETIC_PROFILE"] {
            let runner = try XCTUnwrap(env["RUNNER_TEMP"])
            let work = URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath()
            guard work.lastPathComponent.hasPrefix("lenta-release.") else {
                throw HistoryError.invalidOperation
            }
            guard work.deletingLastPathComponent().path == URL(fileURLWithPath: runner).standardizedFileURL.resolvingSymlinksInPath().path else {
                throw HistoryError.invalidOperation
            }
            output = work.appendingPathComponent("seed-home")
            guard !FileManager.default.fileExists(atPath: output.path) else { throw HistoryError.invalidOperation }
            exported = true
        } else {
            output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            exported = false
        }
        defer { if !exported { try? FileManager.default.removeItem(at: output) } }
        let storage = output.appendingPathComponent("Library/Application Support/Lenta", isDirectory: true)
        let clip = UUID()
        do {
            let model = AppModel(testDirectory: storage, pasteboard: .withUniqueName(), deviceID: "upgrade-fixture")
            XCTAssertNil(model.fatalError)
            XCTAssertFalse(model.temporaryStorage)
            let content = ClipContent(kind: .text, text: "Lenta update preservation smoke", source: "Fixture",
                                      deviceName: "Synthetic Mac", fingerprint: clip.uuidString)
            XCTAssertTrue(model.change(.insert(content), clip: clip))
            XCTAssertTrue(model.change(.favorite(true), clip: clip))
        }
        let reopened = AppModel(testDirectory: storage, pasteboard: .withUniqueName(), deviceID: "upgrade-fixture")
        XCTAssertEqual(reopened.replica.clips[clip]?.content?.value.text, "Lenta update preservation smoke")
        XCTAssertEqual(reopened.replica.clips[clip]?.isFavorite, true)
        if exported { try Data(clip.uuidString.utf8).write(to: output.appendingPathComponent("fixture-id"), options: .atomic) }
    }
}
