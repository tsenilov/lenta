import AppKit
import XCTest
import LentaCore
@testable import Lenta

// Companion to SimpleAccountSyncTests.swift. Use a fresh, isolated XCTest
// profile and run serially because SimpleAccountHTTP.reply is process-wide.
@MainActor final class DriveDeletionReviewTests: XCTestCase {
    private func isolated(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let saved = ["deviceName", "archive.backup.last", "panelPercent"].map { ($0, defaults.object(forKey: $0)) }
        defaults.set("Synthetic Mac", forKey: "deviceName")
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            try? FileManager.default.removeItem(at: root)
        }
        try await body(root)
    }

    private func model(_ name: String, in root: URL, board: NSPasteboard) -> AppModel {
        let model = AppModel(testDirectory: root.appendingPathComponent(name), pasteboard: board,
                             deviceID: "test-" + name, updateChannelEnabled: false, testClipboardAccess: { false })
        model.deviceName = name
        model.setSharesSettings(false)
        return model
    }

    private func insert(_ text: String, on model: AppModel) throws -> HistoryOperation {
        let id = UUID()
        let card = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: model.deviceName,
                               fingerprint: id.uuidString)
        XCTAssertTrue(model.change(.insert(card), clip: id))
        return try XCTUnwrap(model.replica.operations.values.first { $0.clipID == id })
    }

    func testConvertedArchiveIndexStaysLocalToTheAccountDeviceAndConversion() async throws {
        try await isolated { root in
            let store = try LocalSecretStore(directory: root)
            let group = UUID()
            func load(account: String = "fixture", device: String = "source", revision: UInt64 = 2,
                      cutoff: UInt64 = 10) async throws -> ConvertedArchiveIndex {
                try await ConvertedArchiveIndex.load(store: store, account: account, device: device,
                    conversion: .init(group: group, revision: revision, cutoff: cutoff))
            }
            let index = try await load()
            XCTAssertTrue(index.clips.isEmpty)
            let card = UUID(), stamp = Stamp(counter: 11, device: "source")
            let item = ClipContent(kind: .text, text: "Sample", source: "Fixture", deviceName: "Source",
                                   fingerprint: card.uuidString)
            try await index.remember([HistoryOperation(clipID: card, stamp: stamp, change: .insert(item)),
                                      HistoryOperation(clipID: UUID(), stamp: stamp, change: .delete)], in: store)
            let reloaded = try await load()
            XCTAssertEqual(reloaded.clips, [card])
            let otherAccount = try await load(account: "other")
            let otherDevice = try await load(device: "other")
            let newPolicy = try await load(revision: 3)
            let laterCutoff = try await load(cutoff: 11)
            for other in [otherAccount, otherDevice, newPolicy, laterCutoff] {
                XCTAssertTrue(other.clips.isEmpty)
            }
            try store.set(Data("invalid".utf8), account: index.key)
            do {
                _ = try await load()
                XCTFail("Do not silently discard the history of previous backups")
            } catch is DecodingError {}
        }
    }

    func testConvertedArchiveKeepsPurgesAfterJournalHasRemovedOrdinaryPayload() async throws {
        try await checkConvertedArchive(synchronizeJournal: true)
    }

    func testConvertedArchiveKeepsPurgesWhenFirstBackupPredatesFirstJournalUpload() async throws {
        try await checkConvertedArchive(synchronizeJournal: false)
    }

    func testConvertedArchiveKeepsPeerDeletionInEitherRestoreOrder() async throws {
        try await checkConvertedArchive(synchronizeJournal: true, peerDeletes: true)
    }

    private func checkConvertedArchive(synchronizeJournal: Bool, peerDeletes: Bool = false) async throws {
        try await isolated { root in
            let fixture = SimpleAccountSyncTests.DriveFixture()
            let prior = SimpleAccountHTTP.reply
            SimpleAccountHTTP.reply = fixture.handle
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [SimpleAccountHTTP.self]
            let session = URLSession(configuration: config)
            let board = NSPasteboard.withUniqueName(), other = NSPasteboard.withUniqueName()
            defer {
                session.invalidateAndCancel()
                SimpleAccountHTTP.reply = prior
                board.releaseGlobally()
                other.releaseGlobally()
            }
            let source = model("Source", in: root, board: board)
            let restored = model("Restored", in: root, board: other)
            defer { source.beginTermination(); restored.beginTermination() }
            try source.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                expiresAt: Date().addingTimeInterval(3600)), accountID: "drive-deletion-fixture")
            let drive = GoogleDriveProvider(auth: source.auth, session: session, tokenOverride: { "fixture" })
            source.provider = drive
            let reader = try drive.simpleContentProvider { true }
            await source.createOptionalProtection()
            XCTAssertEqual(source.syncEnrollment, .protectedGroup, source.error ?? "")
            let protectedCard = try insert("Before conversion", on: source)
            await source.synchronize()
            await source.convertProtectedSyncToSimple()
            XCTAssertEqual(source.syncEnrollment, .simple, source.error ?? "")

            let ordinary = try insert("To be erased", on: source)
            let kept = try insert("Control", on: source)
            let ordinaryName = "lenta-simple-data-" + OperationCodec.filename(ordinary.id)
            if synchronizeJournal { await source.synchronize() }
            XCTAssertEqual(fixture.names.contains(ordinaryName), synchronizeJournal)
            let password = "Synthetic backup password"
            try await source.saveArchiveToDrive(password: password)
            let firstCopies = try await source.listCloudArchives()
            XCTAssertEqual(firstCopies.count, 1)
            let first = try XCTUnwrap(firstCopies.first)
            let old = root.appendingPathComponent("old.lentabackup")
            try await ArchiveCloud.download(first, to: old, from: reader)

            let checkpoint = root.appendingPathComponent("BeforePeerDeletion")
            if peerDeletes {
                try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: false)
                try FileManager.default.copyItem(at: root.appendingPathComponent("Source"),
                                                 to: checkpoint.appendingPathComponent("Source"))
            }

            // Both markers are newer than the cutoff. Only one belongs in
            // this ordinary backup. The old protected ID must stay private.
            if peerDeletes {
                let peer = model("Peer", in: root, board: isolatedPasteboard())
                defer { peer.beginTermination() }
                try peer.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                    expiresAt: Date().addingTimeInterval(3600)), accountID: "drive-deletion-fixture")
                peer.provider = GoogleDriveProvider(auth: peer.auth, session: session, tokenOverride: { "fixture" })
                await peer.synchronize()
                XCTAssertNotNil(peer.replica.clips[ordinary.clipID]?.content)
                XCTAssertNil(peer.replica.clips[protectedCard.clipID])
                peer.requestChange(.delete, clip: ordinary.clipID)
                await peer.waitForPendingEdits()
                await peer.synchronize()
                XCTAssertFalse(peer.syncFailed, peer.error ?? "")
                await source.synchronize()
                source.eraseStorageSelection([protectedCard.clipID])
            } else {
                source.eraseStorageSelection([ordinary.clipID, protectedCard.clipID])
            }
            await source.waitForPendingEdits()
            XCTAssertTrue(source.replica.purgedOperationIDs.contains(ordinary.id))
            XCTAssertTrue(source.replica.purgedOperationIDs.contains(protectedCard.id))
            if synchronizeJournal { await source.synchronize() }
            XCTAssertFalse(source.syncFailed, source.error ?? "")
            XCTAssertFalse(fixture.names.contains(ordinaryName))
            try await source.saveArchiveToDrive(password: password)
            let all = try await source.listCloudArchives()
            let newest = try XCTUnwrap(all.first { $0.id != first.id })
            let fresh = root.appendingPathComponent("fresh.lentabackup")
            try await ArchiveCloud.download(newest, to: fresh, from: reader)

            let header = try StreamingArchive.header(at: fresh)
            let cipher = try PortableBackupFile.key(password: password, header: header)
            var records = [HistoryOperation]()
            let manifest = try StreamingArchive.read(from: fresh, expectedHeader: header, cipher: cipher) { records.append($0) }
            XCTAssertFalse(records.contains { $0.clipID == protectedCard.clipID })
            XCTAssertTrue(records.contains { $0.id == kept.id })
            XCTAssertEqual(manifest.version, peerDeletes ? 2 : 1)
            XCTAssertEqual(manifest.removedCards, peerDeletes ? [ordinary.clipID] : nil)
            if peerDeletes {
                XCTAssertFalse(records.contains { $0.stamp.device == "test-Peer" })
                // Roll the source profile back to its first backup. Restore
                // the v2 copy and immediately back up, before journal sync
                // can supply the original peer markers again.
                do {
                    let recovered = model("Source", in: checkpoint, board: isolatedPasteboard())
                    defer { recovered.beginTermination() }
                    XCTAssertNotNil(recovered.replica.operations[ordinary.id])
                    try recovered.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture",
                        refreshToken: "fixture", expiresAt: Date().addingTimeInterval(3600)),
                        accountID: "drive-deletion-fixture")
                    recovered.provider = GoogleDriveProvider(auth: recovered.auth, session: session, tokenOverride: { "fixture" })
                    try await recovered.restoreArchive(from: fresh, password: password)
                    XCTAssertTrue(recovered.replica.purgedOperationIDs.contains(ordinary.id))
                    try await recovered.saveArchiveToDrive(password: password)
                    let copies = try await recovered.listCloudArchives()
                    let repeated = try XCTUnwrap(copies.first { $0.id != first.id && $0.id != newest.id })
                    let file = root.appendingPathComponent("repeated.lentabackup")
                    try await ArchiveCloud.download(repeated, to: file, from: reader)
                    let header = try StreamingArchive.header(at: file)
                    let cipher = try PortableBackupFile.key(password: password, header: header)
                    let manifest = try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) {
                        XCTAssertEqual($0.id, kept.id, "Imported markers must stay out of the source journal")
                    }
                    XCTAssertEqual(manifest.version, 2)
                    XCTAssertEqual(manifest.operationCount, 1)
                    XCTAssertEqual(manifest.removedCards, [ordinary.clipID])
                    let target = model("Repeated", in: root, board: isolatedPasteboard())
                    defer { target.beginTermination() }
                    try await target.restoreArchive(from: old, password: password)
                    try await target.restoreArchive(from: file, password: password)
                    XCTAssertEqual(target.replica.visible.map(\.id), [kept.clipID])
                    XCTAssertNil(target.replica.operations[ordinary.id])
                }
                let previousIDs: Set<UUID>
                do {
                    let reverse = model("Reverse", in: root, board: isolatedPasteboard())
                    defer { reverse.beginTermination() }
                    try await reverse.restoreArchive(from: fresh, password: password)
                    previousIDs = Set(reverse.replica.operations.keys)
                    XCTAssertEqual(reverse.replica.clips[ordinary.clipID]?.deleted, true)
                }
                do {
                    let reopened = model("Reverse", in: root, board: isolatedPasteboard())
                    defer { reopened.beginTermination() }
                    XCTAssertFalse(reopened.temporaryStorage)
                    XCTAssertEqual(Set(reopened.replica.operations.keys), previousIDs)
                    try await reopened.restoreArchive(from: old, password: password)
                    XCTAssertEqual(Set(reopened.replica.operations.keys), previousIDs)
                    XCTAssertEqual(reopened.replica.visible.map(\.id), [kept.clipID])
                    XCTAssertNil(reopened.replica.operations[ordinary.id])
                }
                let after = model("Reverse", in: root, board: isolatedPasteboard())
                defer { after.beginTermination() }
                XCTAssertFalse(after.temporaryStorage)
                XCTAssertEqual(after.replica.visible.map(\.id), [kept.clipID])
                XCTAssertEqual(Set(after.replica.operations.keys), previousIDs)
            } else {
                XCTAssertTrue(records.contains { op in
                    guard op.clipID == ordinary.clipID, case .purge(let ids) = op.change else { return false }
                    return ids.contains(ordinary.id)
                }, "Merging a stale archive requires the original purge list")
            }
            XCTAssertFalse(records.contains { $0.id == ordinary.id })

            try await restored.restoreArchive(from: old, password: password)
            XCTAssertEqual(Set(restored.replica.visible.map(\.id)), [ordinary.clipID, kept.clipID])
            try await restored.restoreArchive(from: fresh, password: password)
            XCTAssertEqual(restored.replica.visible.map(\.id), [kept.clipID])
            XCTAssertTrue(restored.replica.purgedOperationIDs.contains(ordinary.id))
            XCTAssertNil(restored.replica.operations[ordinary.id])
            XCTAssertNil(restored.replica.clips[protectedCard.clipID])
            try await restored.restoreArchive(from: old, password: password)
            XCTAssertEqual(restored.replica.visible.map(\.id), [kept.clipID])
            XCTAssertNil(restored.replica.operations[ordinary.id])
        }
    }

    func testUnrelatedImportDoesNotConsumeAnInterruptedLocalDeletion() async throws {
        try await isolated { root in
            let a = model("Live", in: root, board: isolatedPasteboard())
            let b = model("Archive", in: root, board: isolatedPasteboard())
            defer { a.beginTermination(); b.beginTermination() }
            let pending = try insert("Pending local operation", on: a)
            XCTAssertTrue(a.change(.delete, clip: pending.clipID))
            let control = try insert("Control", on: b)
            let file = root.appendingPathComponent("unrelated.lentabackup")
            let password = "Synthetic backup password"
            try await b.exportArchive(to: file, password: password)
            try await a.restoreArchive(from: file, password: password)
            XCTAssertEqual(a.replica.visible.map(\.id), [control.clipID])
            XCTAssertEqual(a.replica.clips[pending.clipID]?.deleted, true)
            XCTAssertNotNil(a.replica.operations[pending.id])
            XCTAssertFalse(a.replica.purgedOperationIDs.contains(pending.id))
        }
    }

    func testPeerDeletionInvalidatesWarmSearchAndQueueAndSuppressesOfflineTitle() async throws {
        try await isolated { root in
            let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
            defer { a.releaseGlobally(); b.releaseGlobally() }
            let owner = model("Owner", in: root, board: a), peer = model("Peer", in: root, board: b)
            defer { owner.beginTermination(); peer.beginTermination() }
            let cloud = AccountCloud()
            for model in [owner, peer] { model.provider = cloud; model.auth.connected = true }
            let first = try insert("ticket 101", on: owner), second = try insert("ticket 102", on: owner)
            for _ in 0..<3 { await owner.synchronize(); await peer.synchronize() }
            XCTAssertEqual(peer.replica.visible.count, 2)
            owner.query = "ticket"
            XCTAssertEqual(owner.clips.count, 2)
            owner.markAll()
            owner.startMarkedSequence()
            let entry = try XCTUnwrap(owner.prepareNextSequenceEntry())
            let removed = entry.clipID, kept = removed == first.clipID ? second.clipID : first.clipID
            let version = a.changeCount
            peer.requestChange(.delete, clip: removed)
            await peer.waitForPendingEdits()
            await peer.synchronize()
            XCTAssertFalse(peer.syncFailed, peer.error ?? "")
            XCTAssertTrue(owner.change(.title("offline title"), clip: removed))
            let title = try XCTUnwrap(owner.replica.operations.values.first { $0.change == .title("offline title") })
            XCTAssertEqual(owner.library.visible.count, 2)
            XCTAssertEqual(owner.clips.count, 2)
            await owner.synchronize()
            XCTAssertFalse(owner.syncFailed, owner.error ?? "")
            XCTAssertEqual(owner.library.visible.map(\.id), [kept])
            XCTAssertEqual(owner.clips.map(\.id), [kept])
            XCTAssertEqual(owner.sequenceRemaining, 1)
            XCTAssertEqual(owner.nextMarkedCardID, kept)
            owner.finishSequenceEntry(entry.id)
            XCTAssertEqual(owner.prepareNextSequenceEntry()?.clipID, kept)
            XCTAssertEqual(a.changeCount, version)
            XCTAssertNil(owner.replica.operations[title.id])
            XCTAssertNil(cloud.objects[OperationCodec.filename(title.id)])
            await owner.synchronize()
            XCTAssertNil(cloud.objects[OperationCodec.filename(title.id)])
            XCTAssertEqual(owner.clips.map(\.id), [kept])
        }
    }
}
