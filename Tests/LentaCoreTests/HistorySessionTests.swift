import XCTest
import Dispatch
@testable import LentaCore

// Deliberately NOT encryption. A keyed marker exercises error paths without
// claiming to test CryptoKit/AES on a Linux host.
private struct TestCipher: RevisionScopedCipher {
    var revisionKeyScope: String { marker.base64EncodedString() }
    var marker = Data("test-key:".utf8)
    func seal(_ bytes: Data) throws -> Data { marker + bytes }
    func open(_ bytes: Data) throws -> Data {
        guard bytes.starts(with: marker) else { throw HistoryError.corruptRecord }
        return bytes.dropFirst(marker.count)
    }
}

private struct JournalSealGate: Sendable {
    let ready = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)

    func pause() throws {
        ready.signal()
        guard proceed.wait(timeout: .now() + 10) == .success else {
            throw HistoryError.invalidOperation
        }
    }
}

private struct JournalRaceCipher: EnvelopeCipher {
    let marker: UInt8
    var gate: JournalSealGate? = nil

    func seal(_ bytes: Data) throws -> Data {
        try gate?.pause()
        return Data([marker]) + bytes
    }

    func open(_ bytes: Data) throws -> Data {
        guard bytes.first == 1 || bytes.first == 2 else { throw HistoryError.corruptRecord }
        return Data(bytes.dropFirst())
    }
}

@MainActor private class MemoryJournal: OperationJournal {
    var values: [HistoryOperation] = []
    var failAppend = false
    func load() throws -> [HistoryOperation] { values }
    func append(_ operation: HistoryOperation) throws {
        if failAppend { throw HistoryError.corruptRecord }
        values.append(operation)
    }
}

@MainActor private final class AsyncOnlyJournal: MemoryJournal, AsyncOperationJournal {
    var discarded: [Set<UUID>] = []
    func appendAsync(_ operation: HistoryOperation) async throws { try append(operation) }
    func discardAsync(_ ids: Set<UUID>) async throws {
        discarded.append(ids)
        values.removeAll { ids.contains($0.id) }
    }
}

@MainActor private final class InventoryJournal: MemoryJournal, FullyEnumeratedJournal, CompactableJournal {
    var discarded: [Set<UUID>] = []

    func discard(_ ids: Set<UUID>) throws {
        discarded.append(ids)
        values.removeAll { ids.contains($0.id) }
    }
}

@MainActor private final class RetriableJournal: CompactableJournal, AsyncOperationJournal {
    var values: [UUID: HistoryOperation] = [:]
    var failDiscard = false
    var discardedBatches = 0
    var discardedAsyncIDs: [Set<UUID>] = []
    var beforeNextAsyncAppend: (() async -> Void)?
    var beforeNextAsyncDiscard: (() async throws -> Void)?
    var successfulPurgesBeforeFailure: Int?
    func load() throws -> [HistoryOperation] { Array(values.values) }
    func append(_ operation: HistoryOperation) throws {
        if case .purge = operation.change, let remaining = successfulPurgesBeforeFailure {
            guard remaining > 0 else { throw HistoryError.corruptRecord }
            successfulPurgesBeforeFailure = remaining - 1
        }
        values[operation.id] = operation
    }
    func discard(_ ids: Set<UUID>) throws {
        discardedBatches += 1
        if failDiscard { throw HistoryError.corruptRecord }
        for id in ids { values.removeValue(forKey: id) }
    }
    func appendAsync(_ operation: HistoryOperation) async throws {
        if let beforeAppend = beforeNextAsyncAppend {
            beforeNextAsyncAppend = nil
            await beforeAppend()
        }
        try append(operation)
    }
    func discardAsync(_ ids: Set<UUID>) async throws {
        discardedAsyncIDs.append(ids)
        if let beforeDiscard = beforeNextAsyncDiscard {
            beforeNextAsyncDiscard = nil
            try await beforeDiscard()
        }
        try discard(ids)
    }
}

@MainActor private final class MemoryProvider: RemovableSyncProvider {
    let displayName = "Test transport"
    var values: [String: Data] = [:]
    var failList = false
    var failAfterNextUpload = false
    var failBeforeUploading: String?
    var uploads = 0
    var downloads = 0
    var failure: (any Error)?
    var onUpload: (() throws -> Void)?
    var onList: (() -> Void)?
    var onDownload: (() -> Void)?
    var listedObjects: [RemoteObject]?
    func list() async throws -> [RemoteObject] {
        onList?()
        if failList { throw HistoryError.corruptRecord }
        return listedObjects ?? values.keys.sorted().reversed().map { RemoteObject(id: $0, name: $0) }
    }
    func delete(_ object: RemoteObject) async throws { values.removeValue(forKey: object.id) }
    func download(_ object: RemoteObject) async throws -> Data {
        downloads += 1
        if let failure { throw failure }
        onDownload?()
        return values[object.id]!
    }
    func upload(name: String, ciphertext: Data) async throws {
        uploads += 1
        if name == failBeforeUploading { throw HistoryError.corruptRecord }
        values[name] = ciphertext
        if let callback = onUpload { onUpload = nil; try callback() }
        if failAfterNextUpload { failAfterNextUpload = false; throw HistoryError.corruptRecord }
    }
}

@MainActor final class HistorySessionTests: XCTestCase {
    func testBase64JournalSizeDoesNotDependOnSlashFrequency() throws {
        let cipher = TestCipher()
        let id = UUID(), clipID = UUID()
        func operation(_ bytes: Data) -> HistoryOperation {
            let value = ClipContent(kind: .files, text: "sample.pdf", source: "Test", deviceName: "Mac",
                copiedAt: Date(timeIntervalSince1970: 1_600_000_000), fingerprint: "pdf",
                representations: ["com.adobe.pdf": bytes], fileName: "sample.pdf")
            return HistoryOperation(id: id, clipID: clipID, stamp: Stamp(counter: 1, device: "test"), change: .insert(value))
        }
        let overhead = try OperationCodec.encode(operation(Data()), cipher: cipher).count
        let name = OperationCodec.filename(id)
        for size in [1, 2, 3, 4096] {
            let op = operation(Data(repeating: 0xff, count: size))
            let encoded = try OperationCodec.encode(op, cipher: cipher)
            XCTAssertEqual(encoded.count - overhead, 4 * ((size + 2) / 3))
            XCTAssertEqual(try OperationCodec.decode(encoded, name: name, cipher: cipher), op)
            let json = String(decoding: try cipher.open(encoded), as: UTF8.self)
            let legacy = json.replacingOccurrences(of: "/", with: "\\/")
            XCTAssertGreaterThan(legacy.utf8.count, json.utf8.count)
            XCTAssertEqual(try OperationCodec.decode(cipher.seal(Data(legacy.utf8)), name: name, cipher: cipher), op)
        }
    }

    func testAttachmentAdmissionAtDecimalByteLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let limit = OperationCodec.maximumRepresentationBytes
        XCTAssertEqual(limit, 100_000_000)
        let journal = MemoryJournal()
        let history = try session("local", journal: journal)
        for size in [limit - 1, limit, limit + 1] {
            let bytes = try sparseBytes(size, in: directory)
            let id = UUID()
            let attachment = ClipContent(kind: .files, text: "sample.pdf", source: "Test", deviceName: "Mac",
                fingerprint: id.uuidString, representations: ["com.adobe.pdf": bytes], fileName: "sample.pdf")
            if size <= limit {
                try history.change(.insert(attachment), clipID: id)
                XCTAssertEqual(history.replica.clips[id]?.content?.value.payloadBytes, size)
            } else {
                XCTAssertThrowsError(try history.change(.insert(attachment), clipID: id)) {
                    XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
                }
                XCTAssertNil(history.replica.clips[id])
            }
        }
        XCTAssertEqual(journal.values.count, 2)
    }

    func testOversizedAndTruncatedRemoteAttachmentsLeaveLocalJournalReadable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = TestCipher()
        let journal = try EncryptedFileJournal(directory: directory.appendingPathComponent("journal"), cipher: cipher)
        let history = try HistorySession(device: "local", journal: journal, cipher: cipher)
        let provider = MemoryProvider()
        let local = UUID(), remote = UUID()
        let pdf = Data("%PDF-1.4\n%%EOF\n".utf8)
        let attachment = ClipContent(kind: .files, text: "sample.pdf", source: "Test", deviceName: "Mac",
            fingerprint: "small-pdf", representations: ["com.adobe.pdf": pdf], fileName: "sample.pdf")
        try history.change(.insert(attachment), clipID: local)
        let operation = HistoryOperation(clipID: remote, stamp: Stamp(counter: 1, device: "remote"), change: .insert(attachment))
        let name = OperationCodec.filename(operation.id)
        let complete = try OperationCodec.encode(operation, cipher: cipher)
        let oversized = try sparseBytes(OperationCodec.maximumBytes + 1, in: directory)

        for (invalid, expected) in [(oversized, HistoryError.oversizedRecord), (Data(complete.dropLast()), .corruptRecord)] {
            provider.values[name] = invalid
            do {
                _ = try await history.synchronize(with: provider)
                XCTFail("Invalid remote attachment was accepted")
            } catch { XCTAssertEqual(error as? HistoryError, expected) }
            XCTAssertEqual(provider.uploads, 0)
            XCTAssertNil(history.replica.clips[remote])
            let reopened = try HistorySession(device: "local", journal: journal, cipher: cipher)
            XCTAssertEqual(reopened.replica.clips[local]?.content?.value.representations["com.adobe.pdf"], pdf)
            XCTAssertNil(reopened.replica.clips[remote])
        }
        provider.values[name] = complete
        let result = try await history.synchronize(with: provider)
        XCTAssertEqual(result.downloaded, 1)
        XCTAssertEqual(result.uploaded, 1)
        XCTAssertEqual(result.pending, 0)
        let reopened = try HistorySession(device: "local", journal: journal, cipher: cipher)
        XCTAssertEqual(reopened.replica.clips[remote]?.content?.value.representations["com.adobe.pdf"], pdf)
    }

    private func sparseBytes(_ count: Int, in directory: URL) throws -> Data {
        let url = directory.appendingPathComponent("sparse-\(count)")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        do {
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(count))
        }
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        XCTAssertEqual(bytes.count, count)
        return bytes
    }

    func testOperationIndexSurvivesSnapshotAndOutOfOrderPurge() throws {
        let a = UUID(), b = UUID()
        var source = Replica(device: "source")
        let first = source.make(.title("one"), clipID: a)
        let second = source.make(.title("two"), clipID: b)
        let survivor = source.make(.favorite(true), clipID: b)
        let delayed = HistoryOperation(clipID: b, stamp: Stamp(counter: 5, device: "peer"), change: .delete)
        let encoded = try JSONEncoder().encode(source)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(legacy["operationIDsByClip"])
        legacy.removeValue(forKey: "purgedOperationIDs")
        let snapshot = try JSONSerialization.data(withJSONObject: legacy)
        var restored = try JSONDecoder().decode(Replica.self, from: snapshot)
        let beforePurge = restored
        XCTAssertEqual(restored.operationIDs(for: a), [first.id])
        XCTAssertEqual(restored.operationIDs(for: b), [second.id, survivor.id])

        // Removal follows the stored operation's owner even for cross-clip references.
        let purge = restored.make(.purge([second.id, delayed.id, second.id]), clipID: a)
        restored.apply(second)
        restored.apply(delayed)
        restored.apply(purge)
        XCTAssertEqual(restored.operationIDs(for: a), [first.id, purge.id])
        XCTAssertEqual(restored.operationIDs(for: b), [survivor.id])
        XCTAssertEqual(Set(restored.operations.keys), [first.id, purge.id, survivor.id])
        XCTAssertEqual(beforePurge.operationIDs(for: b), [second.id, survivor.id])
    }

    func testRetentionRechecksLastUseAfterWaitingForPendingTouch() async throws {
        let journal = RetriableJournal()
        let history = try HistorySession(device: "A", journal: journal, cipher: cipher)
        let id = UUID(), recentID = UUID(), staleID = UUID()
        let cutoff = Date(timeIntervalSince1970: 1_000)
        var old = content()
        old.copiedAt = cutoff.addingTimeInterval(-1)
        _ = try history.change(.insert(old), clipID: id)
        _ = try history.change(.insert(old), clipID: staleID)
        _ = try history.change(.insert(old), clipID: recentID)
        let recent = cutoff.addingTimeInterval(1)
        _ = try history.change(.touch(recent), clipID: recentID)

        let (entered, writing) = AsyncStream<Void>.makeStream()
        let (release, unblock) = AsyncStream<Void>.makeStream()
        journal.beforeNextAsyncAppend = {
            writing.finish()
            for await _ in release {}
        }
        let touch = Task { try await history.changeAsync(.touch(cutoff), clipID: id) }
        for await _ in entered {}
        XCTAssertLessThan(try XCTUnwrap(history.replica.clips[id]).lastUsed, cutoff)
        let (started, queued) = AsyncStream<Void>.makeStream()
        let purge = Task { @MainActor in
            queued.finish()
            return try await history.purgeAsync(id, preservingSaved: true, lastUsedBefore: cutoff)
        }
        for await _ in started {}
        unblock.finish()
        _ = try await touch.value
        let purgedReused = try await purge.value
        let purgedStale = try await history.purgeAsync(staleID, preservingSaved: true, lastUsedBefore: cutoff)
        let purgedRecent = try await history.purgeAsync(recentID, preservingSaved: true, lastUsedBefore: cutoff)
        XCTAssertFalse(purgedReused)
        XCTAssertFalse(purgedRecent)
        XCTAssertTrue(purgedStale)

        let reopened = try HistorySession(device: "A", journal: journal, cipher: cipher)
        XCTAssertEqual(reopened.replica.clips[id]?.lastUsed, cutoff)
        XCTAssertNotNil(reopened.replica.clips[id]?.content)
        XCTAssertEqual(reopened.replica.clips[recentID]?.lastUsed, recent)
        XCTAssertNotNil(reopened.replica.clips[recentID]?.content)
        XCTAssertTrue(reopened.replica.clips[staleID]?.deleted == true)
        XCTAssertNil(reopened.replica.clips[staleID]?.content)
    }

    func testLocalDeleteOfPeerCardResumesAfterFirstPurgeMarkerFails() async throws {
        let journal = RetriableJournal(), remote = MemoryProvider(), clipID = UUID()
        var peer = Replica(device: "peer")
        let insert = peer.make(.insert(content()), clipID: clipID)
        let title = peer.make(.title("original"), clipID: clipID)
        let history = try HistorySession(device: "local", journal: journal, cipher: cipher)
        try history.importOperations([insert, title])
        journal.successfulPurgesBeforeFailure = 0
        do {
            try await history.purgeAsync(clipID)
            XCTFail("Expected failure after committing the delete")
        } catch HistoryError.corruptRecord {}

        let retry = try HistorySession(device: "local", journal: journal, cipher: cipher)
        XCTAssertEqual(retry.localClipIDsAwaitingPurge(), [clipID])
        let report = try await retry.synchronize(with: remote)
        XCTAssertEqual(report.uploaded, 1)
        XCTAssertEqual(report.pending, 0)
        XCTAssertNil(remote.values[OperationCodec.filename(insert.id)])
        XCTAssertNil(remote.values[OperationCodec.filename(title.id)])

        journal.successfulPurgesBeforeFailure = nil
        try await retry.purgeAsync(clipID, preservingSaved: true)
        XCTAssertTrue(retry.localClipIDsAwaitingPurge().isEmpty)
        XCTAssertEqual(retry.replica.purgedOperationIDs, [insert.id, title.id])
        XCTAssertNil(journal.values[insert.id])
        XCTAssertNil(journal.values[title.id])
        let next = try await retry.synchronize(with: remote)
        XCTAssertEqual(next.uploaded, 1)
        XCTAssertEqual(next.pending, 0)
    }

    func testOversizedPurgeResumesAfterFailedSecondMarkerAndReload() async throws {
        for (asynchronous, author) in [(false, "A"), (true, "A"), (true, "B")] {
            let journal = RetriableJournal()
            let clipID = UUID()
            let count = OperationCodec.maximumPurgeIDs + 1
            for counter in 1...count {
                let operation = HistoryOperation(clipID: clipID, stamp: Stamp(counter: UInt64(counter), device: author),
                                                 change: counter == 1 ? .insert(content()) : .touch(Date()))
                journal.values[operation.id] = operation
            }
            let originalIDs = Set(journal.values.keys)
            let history = try HistorySession(device: "A", journal: journal, cipher: cipher)
            journal.successfulPurgesBeforeFailure = 1
            do {
                if asynchronous { try await history.purgeAsync(clipID) }
                else { try history.purge(clipID) }
                XCTFail("Expected the second purge marker to fail")
            } catch HistoryError.corruptRecord {}
            XCTAssertNil(history.replica.clips[clipID]?.content)
            XCTAssertEqual(history.localClipIDsAwaitingPurge(), [clipID])
            XCTAssertEqual(originalIDs.intersection(journal.values.keys).count, 1)

            journal.successfulPurgesBeforeFailure = nil
            let retry = try HistorySession(device: "A", journal: journal, cipher: cipher)
            XCTAssertEqual(retry.localClipIDsAwaitingPurge(), [clipID])
            if asynchronous { try await retry.purgeAsync(clipID, preservingSaved: true) }
            else { try retry.purge(clipID) }
            XCTAssertTrue(retry.localClipIDsAwaitingPurge().isEmpty)
            let durableIDs = Set(journal.values.keys)
            try retry.purge(clipID)
            XCTAssertEqual(Set(journal.values.keys), durableIDs)
            XCTAssertTrue(originalIDs.isDisjoint(with: journal.values.keys))
            let reopened = try HistorySession(device: "A", journal: journal, cipher: cipher)
            XCTAssertTrue(reopened.replica.clips[clipID]?.deleted == true)
            XCTAssertEqual(reopened.replica.purgedOperationIDs, originalIDs)
        }
    }

    private let cipher = TestCipher()
    private func content(_ text: String = "Saved note") -> ClipContent {
        ClipContent(kind: .text, text: text, source: "Notes", deviceName: "Mac", fingerprint: text)
    }
    private func session(_ device: String, journal: MemoryJournal? = nil) throws -> HistorySession {
        try HistorySession(device: device, journal: journal ?? MemoryJournal(), cipher: cipher)
    }
    private func temp(in root: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testFailedDiskWriteDoesNotAdvanceStateOrClock() async throws {
        let journal = MemoryJournal(), id = UUID()
        let history = try session("a", journal: journal)
        journal.failAppend = true
        XCTAssertThrowsError(try history.change(.insert(content()), clipID: id))
        XCTAssertEqual(history.replica.clock, 0)
        XCTAssertTrue(history.replica.visible.isEmpty)
        journal.failAppend = false
        let operation = try history.change(.insert(content()), clipID: id)
        XCTAssertEqual(operation.stamp.counter, 1)
    }

    func testDiskJournalRestartsWithoutChangingDeviceIdentity() async throws {
        let directory = try temp()
        let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        let a = try HistorySession(device: "a", journal: journal, cipher: cipher)
        let id = UUID()
        try a.change(.insert(content()), clipID: id)
        try a.change(.favorite(true), clipID: id)
        let b = try HistorySession(device: "b", journal: journal, cipher: cipher)
        XCTAssertEqual(b.replica.device, "b")
        XCTAssertEqual(b.replica.visible.first?.isFavorite, true)
        XCTAssertEqual(try b.change(.title("Renamed"), clipID: id).stamp.counter, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 3)
    }

    func testRestartIgnoresInterruptedLargeStagingFileAndPreservesCommittedInode() throws {
        let directory = try temp(), id = UUID()
        func reopen() throws -> HistorySession {
            let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
            return try HistorySession(device: "a", journal: journal, cipher: cipher)
        }
        let committed = try reopen().change(.insert(content("saved")), clipID: id)
        let original = directory.appendingPathComponent(OperationCodec.filename(committed.id))
        func inode() throws -> UInt64 {
            let attrs = try FileManager.default.attributesOfItem(atPath: original.path)
            return try XCTUnwrap(attrs[.systemFileNumber] as? NSNumber).uint64Value
        }
        let before = try inode(), bytes = try Data(contentsOf: original)
        let scratch = directory.appendingPathComponent(".lenta-journal-\(UUID().uuidString).tmp")
        try Data(bytes.prefix(8)).write(to: scratch)
        let writer = try FileHandle(forWritingTo: scratch)
        try writer.truncate(atOffset: UInt64(OperationCodec.maximumRepresentationBytes + 1))
        try writer.close()

        let restored = try reopen()
        XCTAssertEqual(restored.replica.visible.map(\.id), [id])
        XCTAssertEqual(restored.replica.visible.first?.content?.value.text, "saved")
        XCTAssertEqual(try inode(), before)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        try restored.change(.favorite(true), clipID: id)
        let next = try reopen()
        XCTAssertEqual(next.replica.visible.map(\.id), [id])
        XCTAssertTrue(next.replica.visible.first?.isFavorite == true)
    }

    func testDuplicateAppendIsIdempotentAndCollisionRefused() async throws {
        let journal = try EncryptedFileJournal(directory: temp(), cipher: cipher)
        var replica = Replica(device: "a")
        let operation = replica.make(.insert(content()), clipID: UUID())
        try journal.append(operation); try journal.append(operation)
        XCTAssertEqual(try journal.load().count, 1)
        var collision = operation; collision.change = .favorite(true)
        XCTAssertThrowsError(try journal.append(collision)) { XCTAssertEqual($0 as? HistoryError, .identityCollision) }
    }

    func testConcurrentMatchingJournalAppendsKeepFirstCiphertext() async throws {
        for winner in 0...1 {
            try await verifyConcurrentJournalAppend(matching: true, winner: winner)
        }
    }

    func testConcurrentConflictingJournalAppendsRefuseSecondWriter() async throws {
        for winner in 0...1 {
            try await verifyConcurrentJournalAppend(matching: false, winner: winner)
        }
    }

    func testExclusiveJournalInstallConsumesOnlyWinningStagingFile() async throws {
        let directory = try temp()
        let manager = FileManager.default
        let canonical = directory.appendingPathComponent(OperationCodec.filename(UUID()))
        let winner = directory.appendingPathComponent(".lenta-journal-winning.tmp")
        let loser = directory.appendingPathComponent(".lenta-journal-losing.tmp")
        let winningBytes = Data([1])
        let losingBytes = Data([2])
        try winningBytes.write(to: winner)
        try losingBytes.write(to: loser)

        // Check at the installation boundary, before the append's deferred cleanup.
        XCTAssertTrue(try EncryptedFileJournal.installWithoutReplacing(winner, at: canonical))
        XCTAssertFalse(manager.fileExists(atPath: winner.path))
        XCTAssertEqual(try Data(contentsOf: canonical), winningBytes)
        XCTAssertFalse(try EncryptedFileJournal.installWithoutReplacing(loser, at: canonical))
        XCTAssertEqual(try Data(contentsOf: canonical), winningBytes)
        XCTAssertEqual(try Data(contentsOf: loser), losingBytes)
    }

    private func verifyConcurrentJournalAppend(matching: Bool, winner: Int) async throws {
        let directory = try temp()
        let first = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 1, device: "source"), change: .title("first"))
        var second = first
        if !matching { second.change = .title("second") }
        let operations = [first, second]
        let gates = [JournalSealGate(), JournalSealGate()]
        defer { gates.forEach { $0.proceed.signal() } }
        let journals = try gates.enumerated().map { index, gate in
            try EncryptedFileJournal(directory: directory, cipher: JournalRaceCipher(marker: UInt8(index + 1), gate: gate))
        }
        let tasks = journals.indices.map { index in
            Task { try await journals[index].appendAsync(operations[index]) }
        }
        // Both writers have observed that the same canonical name is absent.
        let bothReady = await Task.detached {
            let deadline = DispatchTime.now() + 5
            return gates.allSatisfy { $0.ready.wait(timeout: deadline) == .success }
        }.value
        guard bothReady else {
            XCTFail("Both journal writers must reach the seal barrier")
            return
        }

        let loser = 1 - winner
        gates[winner].proceed.signal()
        try await tasks[winner].value
        let filename = OperationCodec.filename(first.id)
        let url = directory.appendingPathComponent(filename)
        let published = try Data(contentsOf: url)
        XCTAssertEqual(published.first, UInt8(winner + 1))

        gates[loser].proceed.signal()
        do {
            try await tasks[loser].value
            XCTAssertTrue(matching, "A conflicting append must fail")
        } catch {
            XCTAssertFalse(matching, "An identical operation should be idempotent")
            XCTAssertEqual(error as? HistoryError, .identityCollision)
        }

        XCTAssertEqual(try Data(contentsOf: url), published)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [filename])
        let reopened = try EncryptedFileJournal(directory: directory, cipher: JournalRaceCipher(marker: 1))
        XCTAssertEqual(try reopened.load(), [operations[winner]])
    }

    func testCorruptJournalIsNotOverwritten() async throws {
        let directory = try temp(), journal = try EncryptedFileJournal(directory: temp(), cipher: cipher)
        var replica = Replica(device: "a")
        let operation = replica.make(.insert(content()), clipID: UUID())
        let file = directory.appendingPathComponent(OperationCodec.filename(operation.id))
        let damaged = Data("damaged".utf8)
        try damaged.write(to: file)
        let corrupt = try EncryptedFileJournal(directory: directory, cipher: cipher)
        XCTAssertThrowsError(try corrupt.load())
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try journal.load().count, 0)
    }

    func testTwoDevicesMergeFavoriteAndNameAfterOfflineChanges() async throws {
        let a = try session("a"), b = try session("b"), remote = MemoryProvider(), id = UUID()
        try a.change(.insert(content()), clipID: id)
        _ = try await a.synchronize(with: remote)
        _ = try await b.synchronize(with: remote)
        try a.change(.title("Useful"), clipID: id)
        try b.change(.favorite(true), clipID: id)
        _ = try await b.synchronize(with: remote)
        _ = try await a.synchronize(with: remote)
        _ = try await b.synchronize(with: remote)
        for device in [a,b] {
            XCTAssertEqual(device.replica.visible.first?.displayTitle, "Useful")
            XCTAssertEqual(device.replica.visible.first?.isFavorite, true)
        }
    }

    func testAmbiguousUploadIsNotDuplicatedOnNextPass() async throws {
        let a = try session("a"), remote = MemoryProvider()
        try a.change(.insert(content()), clipID: UUID())
        remote.failAfterNextUpload = true
        do { _ = try await a.synchronize(with: remote); XCTFail("Expected network failure") } catch {}
        XCTAssertEqual(remote.values.count, 1)
        let report = try await a.synchronize(with: remote)
        XCTAssertEqual(report.uploaded, 0)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(remote.uploads, 1)
        XCTAssertEqual(remote.downloads, 0)
    }

    func testRestartDoesNotRedownloadOwnExistingOperations() async throws {
        let journal = MemoryJournal(), remote = MemoryProvider()
        let a = try session("a", journal: journal)
        try a.change(.insert(content()), clipID: UUID())
        _ = try await a.synchronize(with: remote)
        let restarted = try session("a", journal: journal)
        _ = try await restarted.synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 0)
        XCTAssertEqual(remote.uploads, 1)
    }

    func testCorruptSingleCloudCopyPreservesLocalHistoryAndFailsFreshRestore() async throws {
        let journal = MemoryJournal(), remote = MemoryProvider()
        let history = try session("source", journal: journal)
        let clipID = UUID()
        let text = "Synthetic history entry"
        let operation = try history.change(.insert(content(text)), clipID: clipID)
        let name = OperationCodec.filename(operation.id)

        let initial = try await history.synchronize(with: remote)
        XCTAssertEqual(initial, SyncReport(downloaded: 0, uploaded: 1, pending: 0, journalCount: 1))
        let uploaded = try XCTUnwrap(remote.values[name])
        XCTAssertEqual(remote.values, [name: uploaded])
        XCTAssertEqual(try OperationCodec.decode(uploaded, name: name, cipher: cipher), operation)

        let damaged = Data(uploaded.dropLast())
        remote.values[name] = damaged

        let repeatSync = try await history.synchronize(with: remote)
        XCTAssertEqual(repeatSync, SyncReport(downloaded: 0, uploaded: 0, pending: 0, journalCount: 1))
        XCTAssertEqual(remote.downloads, 0)
        XCTAssertEqual(remote.uploads, 1)
        XCTAssertEqual(remote.values, [name: damaged])
        XCTAssertEqual(journal.values, [operation])
        XCTAssertEqual(history.replica.operations, [operation.id: operation])
        XCTAssertEqual(history.replica.visible.map(\.id), [clipID])
        XCTAssertEqual(history.replica.visible.first?.content?.value.text, text)

        let freshJournal = MemoryJournal()
        let fresh = try session("fresh", journal: freshJournal)
        do {
            _ = try await fresh.synchronize(with: remote)
            XCTFail("Fresh restore must reject the damaged cloud copy")
        } catch {
            XCTAssertEqual(error as? HistoryError, .corruptRecord)
        }
        XCTAssertEqual(remote.downloads, 1)
        XCTAssertEqual(remote.uploads, 1)
        XCTAssertEqual(remote.values, [name: damaged])
        XCTAssertTrue(freshJournal.values.isEmpty)
        XCTAssertTrue(fresh.replica.operations.isEmpty)
        XCTAssertTrue(fresh.replica.visible.isEmpty)
    }

    func testKnownOperationValidatesReplacementOfItsOnlyCloudCopy() async throws {
        let journal = MemoryJournal(), remote = MemoryProvider()
        let history = try session("local", journal: journal)
        var source = Replica(device: "source")
        let original = source.make(.insert(content("original")), clipID: UUID())
        let name = OperationCodec.filename(original.id)
        let first = RemoteObject(id: "first-file", name: name)
        let replacement = RemoteObject(id: "replacement-file", name: name)
        remote.listedObjects = [first]
        remote.values[first.id] = try OperationCodec.encode(original, cipher: cipher)

        let initial = try await history.synchronize(with: remote)
        XCTAssertEqual(initial.downloaded, 1)
        _ = try await history.synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 1)
        XCTAssertEqual(journal.values, [original])

        var different = original
        different.change = .insert(content("different"))
        let conflicting = try OperationCodec.encode(different, cipher: cipher)
        remote.values.removeValue(forKey: first.id)
        remote.listedObjects = [replacement]
        for (bytes, expected) in [(Data("damaged".utf8), HistoryError.corruptRecord),
                                  (conflicting, .identityCollision)] {
            remote.values[replacement.id] = bytes
            do {
                _ = try await history.synchronize(with: remote)
                XCTFail("An invalid replacement must stop synchronization")
            } catch {
                XCTAssertEqual(error as? HistoryError, expected)
            }
            XCTAssertEqual(history.replica.operations[original.id], original)
            XCTAssertEqual(journal.values, [original])
            XCTAssertEqual(remote.values, [replacement.id: bytes])
            XCTAssertEqual(remote.uploads, 0)
        }
        XCTAssertEqual(remote.downloads, 3)

        // Equivalent content can have a different encrypted representation.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        remote.values[replacement.id] = try cipher.seal(encoder.encode(original))
        let recovered = try await history.synchronize(with: remote)
        XCTAssertEqual(recovered, SyncReport(downloaded: 0, uploaded: 0, pending: 0, journalCount: 1))
        XCTAssertEqual(remote.downloads, 4)
        _ = try await history.synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 4)
        XCTAssertEqual(journal.values, [original])
    }

    func testConflictingCloudCopiesPreserveHistoryInBothListingOrders() async throws {
        var source = Replica(device: "source")
        let first = source.make(.insert(content("first")), clipID: UUID())
        var different = first
        different.change = .insert(content("different"))
        let name = OperationCodec.filename(first.id)
        let objects = ["first", "second"].map { RemoteObject(id: $0, name: name) }
        let scenarios: [([HistoryOperation], HistoryOperation?)] = [
            ([first, different], nil),
            ([first, first], different),
        ]
        for (copies, known) in scenarios {
            for listing in [objects, Array(objects.reversed())] {
                let journal = MemoryJournal(), remote = MemoryProvider()
                let history = try session("local", journal: journal)
                if let known { try history.importOperations([known]) }
                try history.change(.insert(content("pending local")), clipID: UUID())
                let journalBefore = journal.values
                let operationsBefore = history.replica.operations
                remote.listedObjects = listing
                for (object, operation) in zip(objects, copies) {
                    remote.values[object.id] = try OperationCodec.encode(operation, cipher: cipher)
                }
                let remoteBefore = remote.values

                do {
                    _ = try await history.synchronize(with: remote)
                    XCTFail("Conflicting cloud copies must stop synchronization")
                } catch {
                    XCTAssertEqual(error as? HistoryError, .identityCollision)
                }
                XCTAssertEqual(journal.values, journalBefore)
                XCTAssertEqual(history.replica.operations, operationsBefore)
                XCTAssertEqual(remote.values, remoteBefore)
                XCTAssertEqual(remote.uploads, 0)
                XCTAssertEqual(remote.downloads, 2)
            }
        }
    }

    func testEqualCloudCopiesAreAcceptedOnceAcrossDistinctHandles() async throws {
        let journal = MemoryJournal(), remote = MemoryProvider()
        let history = try session("local", journal: journal)
        var source = Replica(device: "source")
        let operation = source.make(.insert(content()), clipID: UUID())
        let name = OperationCodec.filename(operation.id)
        let first = RemoteObject(id: "first", name: name)
        let second = RemoteObject(id: "second", name: name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        remote.values[first.id] = try OperationCodec.encode(operation, cipher: cipher)
        remote.values[second.id] = try cipher.seal(encoder.encode(operation))
        XCTAssertNotEqual(remote.values[first.id], remote.values[second.id])
        remote.listedObjects = [first, first, second]

        let initial = try await history.synchronize(with: remote)
        XCTAssertEqual(initial.downloaded, 1)
        XCTAssertEqual(journal.values, [operation])
        XCTAssertEqual(remote.downloads, 2)
        XCTAssertEqual(remote.uploads, 0)

        remote.listedObjects = [second, first]
        let replay = try await history.synchronize(with: remote)
        XCTAssertEqual(replay.downloaded, 0)
        XCTAssertEqual(journal.values, [operation])
        XCTAssertEqual(remote.downloads, 4)
        XCTAssertEqual(remote.uploads, 0)
    }

    func testRestartAndReorderedCloudReplayKeepTheLatestEditWithoutDuplicateRecords() async throws {
        let directory = try temp(), remote = MemoryProvider(), clipID = UUID()
        var sender = Replica(device: "source")
        let original = sender.make(.insert(content("Saved before synchronization")), clipID: clipID)
        let older = sender.make(.favorite(false), clipID: clipID)
        let latest = sender.make(.favorite(true), clipID: clipID)
        func object(_ operation: HistoryOperation, handle: String) throws -> RemoteObject {
            let name = OperationCodec.filename(operation.id)
            remote.values[handle] = try OperationCodec.encode(operation, cipher: cipher)
            return RemoteObject(id: handle, name: name)
        }
        let existing = try object(original, handle: "existing")
        let first = try object(latest, handle: "latest-first")
        let middle = try object(older, handle: "older")
        let last = try object(latest, handle: "latest-second")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        remote.values[last.id] = try cipher.seal(encoder.encode(latest))
        XCTAssertNotEqual(remote.values[first.id], remote.values[last.id])

        do {
            let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
            try journal.append(original)
            let history = try HistorySession(device: "receiver", journal: journal, cipher: cipher)
            XCTAssertFalse(try XCTUnwrap(history.replica.clips[clipID]).isFavorite)
            remote.listedObjects = [existing, first, middle, last]
            let initial = try await history.synchronize(with: remote)
            XCTAssertEqual(initial, SyncReport(downloaded: 2, uploaded: 0, pending: 0, journalCount: 4))
            XCTAssertTrue(try XCTUnwrap(history.replica.clips[clipID]).isFavorite)
        }

        let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        let restarted = try HistorySession(device: "receiver", journal: journal, cipher: cipher)
        remote.listedObjects = [last, middle, first, existing]
        let replay = try await restarted.synchronize(with: remote)
        XCTAssertEqual(replay, SyncReport(downloaded: 0, uploaded: 0, pending: 0, journalCount: 4))
        XCTAssertEqual(restarted.replica.visible.map(\.id), [clipID])
        XCTAssertTrue(try XCTUnwrap(restarted.replica.clips[clipID]).isFavorite)
        let persisted = try journal.load()
        XCTAssertEqual(persisted.count, 3)
        XCTAssertEqual(Set(persisted.map(\.id)), [original.id, older.id, latest.id])
    }

    func testOnlyVerifiedRevisionsSurviveRestartAndCorruptCacheFallsBackToMedia() async throws {
        let directory = try temp(), remote = MemoryProvider()
        func reopen() throws -> HistorySession {
            let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
            return try HistorySession(device: "local", journal: journal, cipher: cipher)
        }
        var source = Replica(device: "remote")
        let operation = source.make(.title("original"), clipID: UUID())
        let name = OperationCodec.filename(operation.id)
        let bytes = try OperationCodec.encode(operation, cipher: cipher)
        remote.listedObjects = [RemoteObject(id: "same", name: name, revision: "a/1")]
        remote.values["same"] = bytes
        _ = try await reopen().synchronize(with: remote)
        _ = try await reopen().synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 1)
        let cache = directory.appendingPathComponent(".lenta-cloud-revisions-v1")
        XCTAssertTrue(try Data(contentsOf: cache).starts(with: cipher.marker))
        try Data([0]).write(to: cache)
        _ = try await reopen().synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 2)
        remote.listedObjects = [RemoteObject(id: "same", name: name, revision: "a/2")]
        remote.values["same"] = Data([0])
        do { _ = try await reopen().synchronize(with: remote); XCTFail("Unverified revision accepted") }
        catch HistoryError.corruptRecord {}
        remote.values["same"] = bytes
        _ = try await reopen().synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 4)
        remote.listedObjects = [RemoteObject(id: "same", name: name, revision: "b/2")]
        _ = try await reopen().synchronize(with: remote)
        XCTAssertEqual(remote.downloads, 5)
        let active = try reopen()
        _ = try await active.synchronize(with: remote, transportCipher: cipher)
        _ = try await active.synchronize(with: remote, transportCipher: cipher)
        XCTAssertEqual(remote.downloads, 6)
        for history in [active, try reopen()] {
            do {
                _ = try await history.synchronize(with: remote, transportCipher: TestCipher(marker: Data([99])))
                XCTFail("Reused a verified revision after loss of its transfer key")
            } catch HistoryError.corruptRecord {}
        }
        XCTAssertEqual(remote.downloads, 8)
    }

    func testTransportFailureStopsAllRemainingDownloads() async throws {
        for status in [429, 503, 401, 403] {
            let history = try session("Mac"), remote = MemoryProvider()
            try history.change(.insert(content("pending")), clipID: UUID())
            for _ in 0..<3 { remote.values[OperationCodec.filename(UUID())] = Data() }
            let failure = GoogleDriveFailure(statusCode: status, body: Data())
            remote.failure = failure
            do { _ = try await history.synchronize(with: remote); XCTFail("Expected failure") }
            catch { XCTAssertEqual(error as? GoogleDriveFailure, failure) }
            XCTAssertEqual(remote.downloads, 1)
            XCTAssertEqual(remote.uploads, 0)
            XCTAssertFalse(history.syncing)
        }
    }

    func testLargeJournalAcceptsAnotherDeviceThenCompactsAndPurgesWithoutResurrection() async throws {
        let local = MemoryJournal(), remote = MemoryProvider(), saved = UUID(), removed = UUID()
        var source = Replica(device: "a")
        func seed(_ change: Change, _ clip: UUID) throws {
            let op = source.make(change, clipID: clip)
            local.values.append(op)
            remote.values[OperationCodec.filename(op.id)] = try OperationCodec.encode(op, cipher: cipher)
        }
        try seed(.insert(content("saved")), saved)
        try seed(.insert(content("purged")), removed)
        for _ in 2..<19_999 { try seed(.insert(content()), UUID()) }
        let a = try session("a", journal: local)
        for expected in [19_999, 20_000, 20_001] {
            if expected == 20_000 { try a.change(.favorite(false), clipID: saved) }
            if expected == 20_001 { try a.change(.title("renamed"), clipID: saved) }
            let report = try await a.synchronize(with: remote)
            XCTAssertEqual(report.journalCount, expected)
            XCTAssertTrue(report.largeJournal)
        }
        let b = try session("b")
        _ = try await b.synchronize(with: remote)
        let winner = try b.change(.favorite(true), clipID: saved)
        remote.failBeforeUploading = OperationCodec.filename(winner.id)
        do { _ = try await b.synchronize(with: remote); XCTFail("Expected failed winner upload") }
        catch HistoryError.corruptRecord {}
        XCTAssertEqual(remote.values.count, 20_001)
        remote.failBeforeUploading = nil
        _ = try await b.synchronize(with: remote)
        XCTAssertEqual(remote.values.count, 20_001, "Only the obsolete favorite should be retired")
        _ = try await a.synchronize(with: remote) {
            XCTAssertTrue(a.replica.clips[saved]?.isFavorite == true)
            try await a.purgeAsync(removed)
        }
        for history in [b, a] {
            let report = try await history.synchronize(with: remote)
            XCTAssertEqual(report.pending + report.uploaded, 0)
            XCTAssertEqual(history.replica.clips[saved]?.displayTitle, "renamed")
            XCTAssertTrue(history.replica.clips[saved]?.isFavorite == true)
            XCTAssertTrue(history.replica.clips[removed]?.deleted == true)
            XCTAssertNil(history.replica.clips[removed]?.content)
        }
        XCTAssertEqual(Set(a.replica.visible.map(\.id)), Set(b.replica.visible.map(\.id)))
    }

    func testMixedCloudRestoreKeepsValidRecordsAndRetriesOnlyRepairedObject() async throws {
        let remote = MemoryProvider(), journal = MemoryJournal()
        let receiver = try session("receiver", journal: journal)
        var source = Replica(device: "source")
        let first = source.make(.insert(content("Before damage")), clipID: UUID())
        let damaged = source.make(.insert(content("Repaired later")), clipID: UUID())
        let last = source.make(.insert(content("After damage")), clipID: UUID())
        let operations = [first, damaged, last]
        remote.listedObjects = try operations.map { operation in
            let name = OperationCodec.filename(operation.id)
            remote.values[name] = try OperationCodec.encode(operation, cipher: cipher)
            return RemoteObject(id: name, name: name)
        }
        let name = OperationCodec.filename(damaged.id)
        let original = try XCTUnwrap(remote.values[name])
        var corrupt = original
        corrupt[corrupt.startIndex] ^= 1
        remote.values[name] = corrupt
        let cloudBefore = remote.values

        do {
            _ = try await receiver.synchronize(with: remote)
            XCTFail("A partial restore must not report success")
        } catch { XCTAssertEqual(error as? HistoryError, .corruptRecord) }
        XCTAssertFalse(receiver.syncing)
        XCTAssertEqual(remote.downloads, 3)
        XCTAssertEqual(remote.uploads, 0)
        XCTAssertEqual(remote.values, cloudBefore)
        XCTAssertEqual(journal.values, [first, last])
        XCTAssertEqual(Set(receiver.replica.visible.map(\.id)), [first.clipID, last.clipID])
        XCTAssertNil(receiver.replica.operations[damaged.id])

        let restarted = try session("receiver", journal: journal)
        XCTAssertEqual(Set(restarted.replica.visible.map(\.id)), [first.clipID, last.clipID])
        remote.values[name] = original
        let retry = try await restarted.synchronize(with: remote)
        XCTAssertEqual(retry, SyncReport(downloaded: 1, uploaded: 0, pending: 0, journalCount: 3))
        XCTAssertEqual(remote.downloads, 4)
        XCTAssertEqual(restarted.replica.operations, source.operations)
        XCTAssertEqual(journal.values, [first, last, damaged])

        let replay = try await restarted.synchronize(with: remote)
        XCTAssertEqual(replay, SyncReport(downloaded: 0, uploaded: 0, pending: 0, journalCount: 3))
        XCTAssertEqual(remote.downloads, 4)
        XCTAssertEqual(remote.uploads, 0)
        XCTAssertEqual(journal.values, [first, last, damaged])
    }

    func testWrongKeyStopsBeforeAnyUpload() async throws {
        let remote = MemoryProvider(), sender = try session("a")
        try sender.change(.insert(content()), clipID: UUID())
        _ = try await sender.synchronize(with: remote)
        let receiver = try HistorySession(device: "b", journal: MemoryJournal(), cipher: TestCipher(marker: Data("other:".utf8)))
        try receiver.change(.insert(content("Local")), clipID: UUID())
        do { _ = try await receiver.synchronize(with: remote); XCTFail("Expected wrong-key failure") }
        catch { XCTAssertEqual(error as? HistoryError, .corruptRecord) }
        XCTAssertEqual(remote.uploads, 1)
        XCTAssertEqual(receiver.replica.visible.count, 1)
    }

    func testFilenameMismatchStopsBeforePublishing() async throws {
        let remote = MemoryProvider(), receiver = try session("b")
        var replica = Replica(device: "a")
        let operation = replica.make(.insert(content()), clipID: UUID())
        remote.values[OperationCodec.filename(UUID())] = try OperationCodec.encode(operation, cipher: cipher)
        do { _ = try await receiver.synchronize(with: remote); XCTFail("Expected identity failure") }
        catch { XCTAssertEqual(error as? HistoryError, .identityCollision) }
        XCTAssertEqual(remote.uploads, 0)
    }

    func testCopyDuringUploadIsReportedPending() async throws {
        let history = try session("a"), remote = MemoryProvider()
        try history.change(.insert(content("First")), clipID: UUID())
        remote.onUpload = { try history.change(.insert(self.content("Second")), clipID: UUID()) }
        let report = try await history.synchronize(with: remote)
        XCTAssertEqual(report.pending, 1)
        XCTAssertEqual(report.uploaded, 1)
        let next = try await history.synchronize(with: remote)
        XCTAssertEqual(next.pending, 0)
    }

    func testCancellationAfterListingStartsNoTransfersAndReleasesSession() async throws {
        let history = try session("a"), remote = MemoryProvider()
        try history.change(.insert(content()), clipID: UUID())
        remote.onList = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { @MainActor in try await history.synchronize(with: remote) }
        do { _ = try await task.value; XCTFail("Cancelled list must stop the exchange") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(remote.uploads, 0); XCTAssertEqual(remote.downloads, 0)
        XCTAssertFalse(history.syncing)
        remote.onList = nil
        let report = try await history.synchronize(with: remote)
        XCTAssertEqual(report.uploaded, 1)
    }

    func testLateDownloadAfterCancellationDoesNotEnterLocalJournal() async throws {
        let sender = try session("source"), receiver = try session("target"), remote = MemoryProvider()
        try sender.change(.insert(content()), clipID: UUID())
        _ = try await sender.synchronize(with: remote)
        remote.onDownload = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { @MainActor in try await receiver.synchronize(with: remote) }
        do { _ = try await task.value; XCTFail("A late download must not be accepted") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(receiver.replica.operations.isEmpty)
        XCTAssertFalse(receiver.syncing); XCTAssertEqual(remote.uploads, 1)
    }

    func testCancellationDuringUploadStopsRemainingTransfersAndCloudCleanup() async throws {
        let history = try session("a"), remote = MemoryProvider(), deletedID = UUID()
        let inserted = try history.change(.insert(content("Keep cloud copy until markers are complete")), clipID: deletedID)
        _ = try await history.synchronize(with: remote)
        try history.purge(deletedID)
        try history.change(.insert(content("New item")), clipID: UUID())
        let uploads = remote.uploads
        remote.onUpload = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { @MainActor in try await history.synchronize(with: remote) }
        do { _ = try await task.value; XCTFail("Cancellation must stop after the completed request") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(remote.uploads, uploads + 1)
        XCTAssertNotNil(remote.values[OperationCodec.filename(inserted.id)])
        XCTAssertFalse(history.syncing)
    }

    func testPeerPurgeSuppressesOfflineTitleAndRetainsDeletionMarkers() async throws {
        let a = try session("a"), b = try session("b"), remote = MemoryProvider(), id = UUID()
        try a.change(.insert(content()), clipID: id)
        _ = try await a.synchronize(with: remote)
        _ = try await b.synchronize(with: remote)
        let title = try b.change(.title("offline edit"), clipID: id)
        try a.purge(id)
        _ = try await a.synchronize(with: remote)
        let markers = Set(remote.values.keys)

        let report = try await b.synchronize(with: remote)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(report.uploaded, 0)
        XCTAssertEqual(b.localClipIDsAwaitingPurge(), [id])
        XCTAssertNil(remote.values[OperationCodec.filename(title.id)])
        try await b.purgeAsync(id)
        XCTAssertTrue(b.localClipIDsAwaitingPurge().isEmpty)
        XCTAssertNil(b.replica.operations[title.id])
        _ = try await b.synchronize(with: remote)
        XCTAssertTrue(markers.isSubset(of: remote.values.keys))
        _ = try await a.synchronize(with: remote)
        XCTAssertTrue(a.localClipIDsAwaitingPurge().isEmpty)
        XCTAssertNil(a.replica.operations[title.id])
    }

    func testDeleteDuringUploadSuppressesRemainingPayloadWithoutWaitingForPurge() async throws {
        let history = try session("a"), remote = MemoryProvider(), id = UUID()
        try history.change(.insert(content("First")), clipID: UUID())
        let insert = try history.change(.insert(content("Removed")), clipID: id)
        remote.onUpload = { try history.change(.delete, clipID: id) }
        let report = try await history.synchronize(with: remote)
        XCTAssertEqual(report.uploaded, 1)
        XCTAssertEqual(report.pending, 1, "Only the deletion marker remains pending")
        XCTAssertNil(remote.values[OperationCodec.filename(insert.id)])
        let next = try await history.synchronize(with: remote)
        XCTAssertEqual(next.uploaded, 1)
        XCTAssertEqual(next.pending, 0)
        XCTAssertNil(remote.values[OperationCodec.filename(insert.id)])
    }

    func testPurgeDuringUploadDoesNotReuploadPayloadFromOldSnapshot() async throws {
        let history = try session("a"), remote = MemoryProvider(), first = UUID(), second = UUID()
        try history.change(.insert(content("First")), clipID: first)
        let removed = try history.change(.insert(content("Removed while first upload waits")), clipID: second)
        remote.onUpload = { try history.purge(second) }
        let report = try await history.synchronize(with: remote)
        XCTAssertNil(remote.values[OperationCodec.filename(removed.id)])
        XCTAssertEqual(report.uploaded, 1)
        XCTAssertEqual(report.pending, 2, "Only the delete and purge markers remain pending")
        let next = try await history.synchronize(with: remote)
        XCTAssertEqual(next.uploaded, 2)
        XCTAssertEqual(next.pending, 0)
        XCTAssertNil(remote.values[OperationCodec.filename(removed.id)])
    }

    func testPurgeDuringUploadRetainsCloudPayloadUntilDeletionMarkersAreUploaded() async throws {
        let history = try session("a"), remote = MemoryProvider(), oldID = UUID()
        let original = try history.change(.insert(content("Previously synchronized")), clipID: oldID)
        _ = try await history.synchronize(with: remote)
        try history.change(.insert(content("Starts the next upload")), clipID: UUID())
        remote.onUpload = { try history.purge(oldID) }
        let report = try await history.synchronize(with: remote)
        XCTAssertGreaterThan(report.pending, 0)
        XCTAssertNotNil(remote.values[OperationCodec.filename(original.id)], "A concurrent purge has no durable cloud marker yet")
        let observer = try session("observer")
        _ = try await observer.synchronize(with: remote)
        XCTAssertNotNil(observer.replica.clips[oldID]?.content)
        _ = try await history.synchronize(with: remote)
        XCTAssertNil(remote.values[OperationCodec.filename(original.id)])
        _ = try await observer.synchronize(with: remote)
        XCTAssertTrue(observer.replica.clips[oldID]?.deleted == true)
        XCTAssertNil(observer.replica.clips[oldID]?.content)
    }

    func testFailedPurgeMarkerUploadKeepsCloudPayloadUntilRetry() async throws {
        let history = try session("a"), remote = MemoryProvider(), id = UUID()
        let original = try history.change(.insert(content()), clipID: id)
        let payload = OperationCodec.filename(original.id)
        _ = try await history.synchronize(with: remote)
        let originalBytes = try XCTUnwrap(remote.values[payload])

        try history.purge(id)
        let marker = try XCTUnwrap(history.replica.operations.values.first {
            if case .purge = $0.change { return true }
            return false
        })
        let markerName = OperationCodec.filename(marker.id)
        remote.failBeforeUploading = markerName

        do {
            _ = try await history.synchronize(with: remote)
            XCTFail("Expected the purge marker upload to fail")
        } catch { XCTAssertEqual(error as? HistoryError, .corruptRecord) }
        XCTAssertEqual(remote.values[payload], originalBytes)
        XCTAssertNil(remote.values[markerName])

        remote.failBeforeUploading = nil
        _ = try await history.synchronize(with: remote)
        XCTAssertNil(remote.values[payload])
        let markerBytes = try XCTUnwrap(remote.values[markerName])
        XCTAssertEqual(try OperationCodec.decode(markerBytes, name: markerName, cipher: cipher), marker)
    }

    func testFailedIncomingSaveIsRetriedAfterStorageRecovers() async throws {
        let sender = try session("a"), journal = MemoryJournal(), remote = MemoryProvider()
        try sender.change(.insert(content()), clipID: UUID())
        _ = try await sender.synchronize(with: remote)
        let receiver = try session("b", journal: journal)
        journal.failAppend = true
        do { _ = try await receiver.synchronize(with: remote); XCTFail("Expected save failure") } catch {}
        XCTAssertTrue(receiver.replica.visible.isEmpty)
        journal.failAppend = false
        _ = try await receiver.synchronize(with: remote)
        XCTAssertEqual(receiver.replica.visible.count, 1)
    }

    func testUnsupportedPasteboardTypesAreRejected() async throws {
        var value = content(); value.representations = ["unknown.executable": Data([1])]
        let history = try session("a")
        XCTAssertThrowsError(try history.change(.insert(value), clipID: UUID()))
        XCTAssertTrue(history.replica.visible.isEmpty)
    }

    func testLogicalDeleteSurvivesRestartAndRemoteReplay() async throws {
        let journal = MemoryJournal(), a = try session("a", journal: journal), remote = MemoryProvider(), id = UUID()
        try a.change(.insert(content()), clipID: id)
        try a.change(.delete, clipID: id)
        _ = try await a.synchronize(with: remote)
        let b = try session("b")
        _ = try await b.synchronize(with: remote)
        XCTAssertTrue(b.replica.visible.isEmpty)
        XCTAssertTrue(try session("a", journal: journal).replica.visible.isEmpty)
    }
    func testPurgePhysicallyRemovesPayloadAndStalePeerCannotResurrectIt() async throws {
        let directory = try temp(), journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        let a = try HistorySession(device: "a", journal: journal, cipher: cipher), remote = MemoryProvider(), id = UUID()
        let insert = try a.change(.insert(content("large private payload")), clipID: id)
        _ = try await a.synchronize(with: remote)
        let stale = try session("stale")
        _ = try await stale.synchronize(with: remote)
        try a.purge(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(OperationCodec.filename(insert.id)).path))
        let restarted = try HistorySession(device: "a", journal: journal, cipher: cipher)
        XCTAssertTrue(restarted.replica.visible.isEmpty)
        try restarted.importOperations([insert])
        XCTAssertNil(restarted.replica.clips[id]?.content)
        remote.failAfterNextUpload = true
        do { _ = try await restarted.synchronize(with: remote); XCTFail("Expected interrupted upload") } catch {}
        XCTAssertNotNil(remote.values[OperationCodec.filename(insert.id)], "Never erase cloud payload before deletion markers are durable")
        _ = try await restarted.synchronize(with: remote)
        XCTAssertNil(remote.values[OperationCodec.filename(insert.id)])
        _ = try await stale.synchronize(with: remote)
        XCTAssertTrue(stale.replica.visible.isEmpty)
        XCTAssertNil(stale.replica.clips[id]?.content)
        _ = try await stale.synchronize(with: remote)
        XCTAssertNil(remote.values[OperationCodec.filename(insert.id)])
    }

    func testReloadRejectsConflictingOperationIdentitiesBeforeCompaction() throws {
        let clipID = UUID(), id = UUID()
        let stamp = Stamp(counter: 1, device: "test")
        let first = HistoryOperation(id: id, clipID: clipID, stamp: stamp, change: .title("first"))
        let second = HistoryOperation(id: id, clipID: clipID, stamp: stamp, change: .title("second"))
        let neighbor = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 2, device: "test"), change: .delete)
        let purge = HistoryOperation(clipID: clipID, stamp: Stamp(counter: 3, device: "test"), change: .purge([id]))

        for records in [
            [first, second, neighbor], [second, first, neighbor],
            [first, purge, second, neighbor], [second, purge, first, neighbor]
        ] {
            let journal = InventoryJournal()
            journal.values = records

            XCTAssertThrowsError(try HistorySession(device: "test", journal: journal, cipher: cipher)) {
                XCTAssertEqual($0 as? HistoryError, .identityCollision)
            }
            XCTAssertEqual(journal.values, records)
            XCTAssertTrue(journal.discarded.isEmpty)
        }
    }

    func testFileJournalDiscardsLoadedFilenameAliases() async throws {
        let id = try XCTUnwrap(UUID(uuidString: "ABCDEF01-2345-4678-9ABC-DEF012345678"))
        let target = HistoryOperation(id: id, clipID: UUID(), stamp: Stamp(counter: 1, device: "test"), change: .delete)
        let conflict = HistoryOperation(id: id, clipID: target.clipID, stamp: target.stamp, change: .title("different"))
        let neighbor = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 2, device: "test"), change: .delete)
        let purge = HistoryOperation(clipID: target.clipID, stamp: Stamp(counter: 3, device: "test"), change: .purge([id]))
        let manager = FileManager.default
        let fixturePath = ProcessInfo.processInfo.environment["LENTA_JOURNAL_ALIAS_FIXTURE_ROOT"]
        let fixtureRoot: URL?
        if let fixturePath, !fixturePath.isEmpty {
            var isDirectory: ObjCBool = false
            guard fixturePath.hasPrefix("/"), manager.fileExists(atPath: fixturePath, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                XCTFail("The journal alias fixture root must be an existing absolute directory")
                return
            }
            fixtureRoot = URL(fileURLWithPath: fixturePath, isDirectory: true)
        } else {
            fixtureRoot = nil
        }
        for asynchronous in [false, true] {
            let directory = try temp(in: fixtureRoot ?? manager.temporaryDirectory)
            let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
            try journal.append(target)
            try journal.append(neighbor)
            let name = OperationCodec.filename(id)
            let canonical = directory.appendingPathComponent(name)
            let alias = directory.appendingPathComponent(name.lowercased())
            if manager.fileExists(atPath: alias.path) {
                if fixtureRoot != nil {
                    XCTFail("The configured journal alias fixture volume is not case-sensitive")
                    return
                }
                throw XCTSkip("Distinct UUID spellings require a case-sensitive volume")
            }
            let purgeFile = directory.appendingPathComponent(OperationCodec.filename(purge.id))
            try journal.append(purge)
            try OperationCodec.encode(conflict, cipher: cipher).write(to: alias)
            let names = try manager.contentsOfDirectory(atPath: directory.path).sorted()
            let snapshot = try names.map { try Data(contentsOf: directory.appendingPathComponent($0)) }

            XCTAssertThrowsError(try HistorySession(device: "test", journal: journal, cipher: cipher)) {
                XCTAssertEqual($0 as? HistoryError, .identityCollision)
            }
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path).sorted(), names)
            XCTAssertEqual(try names.map { try Data(contentsOf: directory.appendingPathComponent($0)) }, snapshot)

            try manager.removeItem(at: purgeFile)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            try cipher.seal(encoder.encode(target)).write(to: alias)
            XCTAssertNotEqual(try Data(contentsOf: canonical), try Data(contentsOf: alias))
            XCTAssertEqual(try journal.load().count, 3)
            let session = try HistorySession(device: "test", journal: journal, cipher: cipher)
            XCTAssertEqual(session.replica.operations, [target.id: target, neighbor.id: neighbor])
            if asynchronous { try await journal.discardAsync([id]) }
            else { try journal.discard([id]) }
            XCTAssertFalse(manager.fileExists(atPath: canonical.path))
            XCTAssertFalse(manager.fileExists(atPath: alias.path))
            let reopened = try EncryptedFileJournal(directory: directory, cipher: cipher)
            XCTAssertEqual(try reopened.load(), [neighbor])
        }
    }

    func testReloadDiscardsOnlyRemainingFilesAndSkipsCleanupOnSecondOpen() throws {
        let journal = InventoryJournal()
        var source = Replica(device: "a")
        let clipID = UUID()
        let remaining = source.make(.insert(content()), clipID: clipID)
        let missing = source.make(.title("removed"), clipID: clipID)
        let survivor = source.make(.insert(content("keep")), clipID: UUID())
        let marker = source.make(.purge([missing.id, remaining.id]), clipID: clipID)
        journal.values = [marker, survivor, remaining]

        _ = try HistorySession(device: "a", journal: journal, cipher: cipher)
        XCTAssertEqual(journal.discarded, [Set([remaining.id])])
        XCTAssertEqual(journal.values, [marker, survivor])

        _ = try HistorySession(device: "a", journal: journal, cipher: cipher)
        XCTAssertEqual(journal.discarded, [Set([remaining.id])])
        XCTAssertEqual(journal.values, [marker, survivor])
    }

    func testReloadRetainsPendingCleanupForAsyncOnlyJournal() async throws {
        let journal = AsyncOnlyJournal()
        let clipID = UUID()
        var source = Replica(device: "a")
        let insert = source.make(.insert(content()), clipID: clipID)
        let absentID = UUID()
        let purge = source.make(.purge([insert.id, absentID]), clipID: clipID)
        journal.values = [insert, purge]

        let history = try HistorySession(device: "a", journal: journal, cipher: cipher)
        try history.compact()
        XCTAssertEqual(journal.values, [insert, purge])
        try await history.compactAsync()
        XCTAssertEqual(journal.values, [purge])
        try await history.compactAsync()
        XCTAssertEqual(journal.discarded, [Set([insert.id, absentID])])
    }

    func testImportRetriesPhysicalCleanupWhenPurgeMarkerIsAlreadyCommitted() throws {
        let journal = RetriableJournal(), clipID = UUID()
        let history = try HistorySession(device: "a", journal: journal, cipher: cipher)
        let insert = try history.change(.insert(content()), clipID: clipID)
        let marker = HistoryOperation(clipID: clipID, stamp: Stamp(counter: 2, device: "b"), change: .purge([insert.id]))

        journal.failDiscard = true
        XCTAssertThrowsError(try history.importOperations([marker]))
        XCTAssertEqual(journal.values[marker.id], marker)
        XCTAssertNotNil(journal.values[insert.id])
        let firstAttempt = journal.discardedBatches

        try history.importOperations([])
        XCTAssertEqual(journal.discardedBatches, firstAttempt)
        XCTAssertThrowsError(try history.importOperations([marker]))
        XCTAssertEqual(journal.discardedBatches, firstAttempt + 1)

        journal.failDiscard = false
        try history.importOperations([marker])
        XCTAssertNil(journal.values[insert.id])
        XCTAssertEqual(journal.values[marker.id], marker)
        XCTAssertEqual(journal.discardedBatches, firstAttempt + 2)

        try history.importOperations([marker])
        XCTAssertEqual(journal.discardedBatches, firstAttempt + 2)
    }

    func testPhysicalCleanupFailureCanBeRetriedWithoutRecheckingCompletedPurges() async throws {
        let journal = RetriableJournal(), id = UUID()
        let history = try HistorySession(device: "a", journal: journal, cipher: cipher)
        let insert = try history.change(.insert(content()), clipID: id)
        journal.failDiscard = true
        var notifications = 0; history.changed = { notifications += 1 }
        XCTAssertThrowsError(try history.purge(id))
        XCTAssertTrue(history.replica.visible.isEmpty); XCTAssertNil(history.replica.clips[id]?.content)
        XCTAssertNotNil(journal.values[insert.id]); XCTAssertGreaterThan(notifications, 0)
        journal.failDiscard = false
        try history.compact(); XCTAssertNil(journal.values[insert.id])
        let batches = journal.discardedBatches
        try history.change(.insert(content("Next copy")), clipID: UUID())
        try history.compact(); XCTAssertEqual(journal.discardedBatches, batches)

        // A later purge marker may reference previously compacted IDs again.
        // Neither synchronous nor asynchronous commits should discard them again.
        try history.change(.purge([insert.id]), clipID: id)
        try await history.changeAsync(.purge([insert.id]), clipID: id)
        XCTAssertEqual(journal.discardedBatches, batches)
    }

    func testSavedEditsReportPendingCleanupWithoutBecomingWriteFailures() async throws {
        let journal = RetriableJournal(), retiredID = UUID(), keptID = UUID()
        let history = try HistorySession(device: "a", journal: journal, cipher: cipher)
        let original = try history.change(.insert(content("Remove me")), clipID: retiredID)
        try history.change(.insert(content("Keep me")), clipID: keptID)
        var warnings: [HistoryError] = []
        history.editCleanupFailed = { error in
            if let error = error as? HistoryError { warnings.append(error) }
        }

        journal.failDiscard = true
        XCTAssertThrowsError(try history.purge(retiredID))
        XCTAssertTrue(warnings.isEmpty, "An explicit purge still reports its own failure")
        let title = try history.change(.title("Saved title"), clipID: keptID)
        let favorite = try await history.changeAsync(.favorite(true), clipID: keptID)

        XCTAssertEqual(warnings, [.corruptRecord, .corruptRecord])
        XCTAssertEqual(journal.values[title.id], title)
        XCTAssertEqual(journal.values[favorite.id], favorite)
        XCTAssertEqual(history.replica.clips[keptID]?.displayTitle, "Saved title")
        XCTAssertTrue(history.replica.clips[keptID]?.isFavorite == true)
        XCTAssertNotNil(journal.values[original.id])

        journal.failDiscard = false
        try await history.compactAsync()
        XCTAssertNil(journal.values[original.id])
        let reopened = try HistorySession(device: "a", journal: journal, cipher: cipher)
        XCTAssertEqual(reopened.replica.clips[keptID]?.displayTitle, "Saved title")
        XCTAssertTrue(reopened.replica.clips[keptID]?.isFavorite == true)
    }

    func testAsyncCleanupRetriesIDsAddedDuringAnOlderDiscard() async throws {
        let journal = RetriableJournal()
        let history = try HistorySession(device: "a", journal: journal, cipher: cipher)
        let firstClip = UUID(), secondClip = UUID()
        let first = try history.change(.insert(content("First")), clipID: firstClip)
        let second = try history.change(.insert(content("Second")), clipID: secondClip)

        journal.failDiscard = true
        XCTAssertThrowsError(try history.change(.purge([first.id]), clipID: firstClip))
        journal.failDiscard = false
        XCTAssertNotNil(journal.values[first.id])

        journal.beforeNextAsyncDiscard = {
            journal.failDiscard = true
            defer { journal.failDiscard = false }
            do {
                try await history.changeAsync(.purge([second.id]), clipID: secondClip)
                XCTFail("Expected the overlapping discard to fail")
            } catch {
                XCTAssertEqual(error as? HistoryError, .corruptRecord)
            }
        }

        try await history.compactAsync()
        XCTAssertEqual(journal.discardedAsyncIDs, [Set([first.id]), Set([first.id, second.id])])
        XCTAssertNil(journal.values[first.id])
        XCTAssertNotNil(journal.values[second.id])
        XCTAssertTrue(history.replica.purgedOperationIDs.contains(second.id))

        try await history.compactAsync()
        try await history.compactAsync()
        XCTAssertEqual(journal.discardedAsyncIDs, [Set([first.id]), Set([first.id, second.id]), Set([second.id])])
        XCTAssertNil(journal.values[second.id])
    }

}

@MainActor private final class IncrementalMemoryProvider: IncrementalSyncProvider, RemovableSyncProvider {
    let displayName = "Incremental fixture"
    let store = MemoryProvider()
    private var snapshot: UUID?
    private var objects: [RemoteObject] = []
    private var changes: [RemoteObject] = []

    func append(_ operation: HistoryOperation) throws {
        let name = OperationCodec.filename(operation.id)
        let object = RemoteObject(id: name, name: name, revision: "1")
        store.values[name] = try OperationCodec.encode(operation, cipher: TestCipher())
        objects.append(object)
        changes.append(object)
    }

    func list() async throws -> [RemoteObject] { try await listJournal().objects }
    func listJournal() async throws -> JournalListing {
        let base = snapshot
        snapshot = UUID()
        defer { changes = [] }
        return JournalListing(objects: objects, snapshot: snapshot, base: base, changes: changes)
    }
    func download(_ object: RemoteObject) async throws -> Data { try await store.download(object) }
    func upload(name: String, ciphertext: Data) async throws {
        try await store.upload(name: name, ciphertext: ciphertext)
        objects.append(RemoteObject(id: name, name: name, revision: "1"))
        snapshot = nil
    }
    func delete(_ object: RemoteObject) async throws {
        try await store.delete(object)
        objects.removeAll { $0 == object }
        snapshot = nil
    }
}

extension HistorySessionTests {
    func testIncrementalPollRecoversAfterSkippedSnapshotReadFailureAndKeyRotation() async throws {
        let session = try HistorySession(device: "local", journal: MemoryJournal(), cipher: TestCipher())
        let provider = IncrementalMemoryProvider()
        var peer = Replica(device: "peer")
        try provider.append(peer.make(.title("first"), clipID: UUID()))
        _ = try await session.synchronize(with: provider)
        try provider.append(peer.make(.title("skipped"), clipID: UUID()))
        _ = try await provider.list()
        let recovered = try await session.synchronize(with: provider)
        XCTAssertEqual(recovered.downloaded, 1)
        try provider.append(peer.make(.title("retry"), clipID: UUID()))
        provider.store.failure = HistoryError.corruptRecord
        do { _ = try await session.synchronize(with: provider); XCTFail("Read failure ignored") }
        catch HistoryError.corruptRecord {}
        provider.store.failure = nil
        let retried = try await session.synchronize(with: provider)
        XCTAssertEqual(retried.downloaded, 1)
        XCTAssertEqual(retried.journalCount, 3)
        do {
            _ = try await session.synchronize(with: provider, transportCipher: TestCipher(marker: Data([1])))
            XCTFail("Old key scope reused")
        } catch HistoryError.corruptRecord {}
        XCTAssertEqual(provider.store.uploads, 0)
    }

    func testIncrementalPollIncludesRetentionWritesAndRemotePurges() async throws {
        let session = try HistorySession(device: "local", journal: MemoryJournal(), cipher: TestCipher())
        let provider = IncrementalMemoryProvider()
        var peer = Replica(device: "peer")
        let clip = UUID()
        let title = peer.make(.title("title"), clipID: clip)
        try provider.append(title)
        _ = try await session.synchronize(with: provider)
        try provider.append(peer.make(.favorite(true), clipID: clip))
        let changed = try await session.synchronize(with: provider)
        XCTAssertEqual(changed.downloaded, 1)
        XCTAssertEqual(changed.journalCount, 2)
        try provider.append(peer.make(.purge([title.id]), clipID: clip))
        let purge = try await session.synchronize(with: provider)
        XCTAssertEqual(purge.journalCount, 2)
        XCTAssertNil(provider.store.values[OperationCodec.filename(title.id)])
        _ = try await session.synchronize(with: provider)
        let idle = try await session.synchronize(with: provider) {
            try session.change(.title("during idle poll"), clipID: UUID())
        }
        XCTAssertEqual(idle.uploaded, 1)
        XCTAssertEqual(idle.pending, 0)
        XCTAssertEqual(idle.journalCount, 3)
    }
}
